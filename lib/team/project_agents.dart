import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'asset_editor.dart';
import 'common.dart';
import 'model_policy.dart';

const projectAgentActions = {
  'mention': '回应提及',
  'host': '主持或受邀发言',
  'active': '主动参与',
  'read': '只读评审',
  'write': '生成修改差异',
};

Map<String, String> actionsForAgent(Json agent) => {
  for (final action in projectAgentActions.entries)
    if (taskEngine(agent) || !const ['read', 'write'].contains(action.key))
      action.key: action.value,
};

Json projectAgentInput(
  Json agent,
  Json values,
  String project,
  List<Json> skills,
  List<Json> global,
) {
  final actions = List<String>.from(values['actions']);
  final ids = List<String>.from(values['pins'] ?? []);
  if (!actions.every(actionsForAgent(agent).containsKey) ||
      actions.toSet().length != actions.length) {
    throw const FormatException('请重新核对允许的操作。');
  }
  if (actions.isEmpty && ids.isNotEmpty) {
    throw const FormatException('停用所有操作前，请先解除本项目的技能绑定。');
  }
  if (ids.length + global.length > 16) {
    throw const FormatException('角色和项目合计最多绑定 16 个技能。');
  }
  final allowed = {
    for (final skill in skills)
      if (skill['scope'] == 'project' &&
          skill['project_id'] == project &&
          availableAsset(skill))
        idOf(skill),
  }..removeAll(global.map(idOf));
  if (!ids.every(allowed.remove)) {
    throw const FormatException('仅能添加本项目已发布且角色尚未绑定的技能。');
  }
  final pins = selectedPins(values);
  for (final pin in pins) {
    final skill = skills.firstWhere((s) => idOf(s) == idOf(pin));
    checkSkillEngine(skill, pin['version'], agent['engine'] ?? 'codex');
  }
  final previous = rows(agent['skills']);
  final existingActions = List<String>.from(agent['actions']);
  if (actions.length == existingActions.length &&
      actions.toSet().containsAll(existingActions) &&
      pins.length == previous.length &&
      pins.indexed.every((entry) {
        final (i, pin) = entry;
        return idOf(previous[i]) == idOf(pin) &&
            previous[i]['version'] == pin['version'] &&
            previous[i]['policy'] == pin['policy'];
      })) {
    throw const FormatException('尚未修改项目配置。');
  }
  return {
    'agent_id': agent['agent_id'],
    'version': agent['version'],
    'actions': actions,
    'skills': pins,
  };
}

class ProjectAgents extends StatefulWidget {
  const ProjectAgents(this.api, this.project, {super.key});
  final TeamApi api;
  final Json project;
  @override
  State<ProjectAgents> createState() => _ProjectAgentsState();
}

class _ProjectAgentsState extends State<ProjectAgents> {
  TeamApi get api => widget.api;
  String get project => idOf(widget.project);
  String get path => '/projects/${segment(project)}/agents';
  final dialog = DialogScope();
  Json? reviewing;
  bool busy = false;

  Future<Json> load() async {
    final data = await api.get(path);
    final agents = rows(data['agents']);
    final previous = reviewing;
    if (previous != null &&
        (data['can_manage'] != true ||
            !agents.any(
              (a) =>
                  a['agent_id'] == previous['agent_id'] &&
                  a['version'] == previous['version'] &&
                  a['engine'] == previous['engine'] &&
                  a['agent_version'] == previous['agent_version'],
            ))) {
      reviewing = null;
      dialog.close();
    }
    if (data['can_manage'] == true ||
        agents.any((a) => rows(a['skills']).isNotEmpty)) {
      final response = await api.get('/skills?project_id=${segment(project)}');
      data['skills'] = [
        for (final s in rows(response['skills']))
          if (s['scope'] == 'project' && s['project_id'] == project)
            {
              for (final key in [
                'id',
                'name',
                'scope',
                'project_id',
                'enabled',
                'archived',
                'published_version',
                'version',
                'required_engine',
              ])
                key: s[key],
            },
      ];
    }
    return data;
  }

  Future<Json> save(Json input) async {
    try {
      return await api.post(path, input);
    } on TeamError catch (e) {
      if (e.status != 409) rethrow;
      api.refresh();
      throw const FormatException('配置已变化或角色技能有冲突，请刷新后核对。');
    }
  }

  Future<void> edit(Json agent, List<Json> skills) async {
    if (busy) return;
    setState(() => busy = true);
    reviewing = agent;
    try {
      final role = await api.get('/agents/${segment(agent['agent_id'])}');
      if (!mounted || api.closed || reviewing != agent) return;
      if (role['version'] != agent['agent_version'] ||
          (role['engine'] ?? 'codex') != (agent['engine'] ?? 'codex')) {
        api.refresh();
        throw const FormatException('角色已更新，请重新打开设置。');
      }
      final global = rows(role['skills']);
      final existing = global.map(idOf).toSet();
      final local = skills.where((s) => !existing.contains(idOf(s))).toList();
      await editTeam(
        context,
        api,
        '设置「${agent['name']}」的项目权限',
        [
          Field(
            'actions',
            '允许的操作',
            multiple: true,
            initial: agent['actions'],
            choices: actionsForAgent(agent),
            hint: '取消所有操作并清空项目技能，可在此项目停用该角色。',
          ),
          ...pinFields(
            local,
            rows(agent['skills']),
            hint: '仅列出本项目技能。角色已绑定 ${global.length} 个，合计最多 16 个。已选版本不会自动升级。',
          ),
        ],
        (v) => save(projectAgentInput(agent, v, project, local, global)),
        note: '只影响「${labelOf(widget.project)}」。保存后相关讨论将停止，在途任务与审批会重新核验。需要最近五分钟内完成认证。',
        action: '保存项目权限',
        scope: dialog,
      );
    } catch (e) {
      if (mounted && !api.closed) notice(context, explain(e));
    } finally {
      reviewing = null;
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> reset(Json agent, {required bool disable}) async {
    if (busy) return;
    setState(() => busy = true);
    reviewing = agent;
    try {
      await confirmTeam(
        context,
        api,
        '${disable ? '停用' : '恢复'}「${agent['name']}」？',
        disable
            ? '将清空该角色的项目技能，并停止在此项目中讨论和执行任务。其他项目不受影响。'
            : '将清空该角色的项目技能，并恢复当前引擎支持的操作。实际调用仍需群、用户和资源授权。',
        () => save({
          'agent_id': agent['agent_id'],
          'version': agent['version'],
          'actions': disable ? <String>[] : actionsForAgent(agent).keys.toList(),
          'skills': [],
        }),
        action: disable ? '确认停用' : '恢复默认',
        scope: dialog,
      );
    } finally {
      reviewing = null;
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => TeamQuery(
    api,
    load,
    (data) {
      final agents = rows(data['agents']);
      final skills = rows(data['skills']);
      final names = {for (final skill in skills) idOf(skill): labelOf(skill)};
      final manager = data['can_manage'] == true;
      return TeamList([
        Section(
          labelOf(widget.project),
          [
            if (agents.isEmpty) const Blank('没有可用的 AI 角色。'),
          ],
          note: [
            '项目设置只限制此处的调用，不修改角色本身，也不会自动将角色加入群聊。',
            '项目技能只用于关闭外发且所有参与者均有内部权限的群聊。',
            if (!manager) '如需调整权限，请联系项目所有者或管理员。',
          ].join('\n'),
          actions: [
            if (widget.project['model_policy'] == true)
              OutlinedButton.icon(
                onPressed: busy
                    ? null
                    : () => openPage(
                        context,
                        '模型策略',
                        ProjectModelPolicy(api, widget.project),
                      ),
                icon: const Icon(Icons.policy_outlined),
                label: const Text('模型策略'),
              ),
          ],
        ),
        for (final agent in agents)
          agentSection(agent, skills, names, manager),
      ]);
    },
    onDenied: () {
      dialog.close();
      Navigator.of(context).popUntil((r) => r.isFirst);
      api.refresh();
    },
  );

  Widget agentSection(
    Json agent,
    List<Json> skills,
    Map<String, String> names,
    bool manager,
  ) {
    final available = actionsForAgent(agent);
    final actions = List<String>.from(agent['actions'])
        .where(available.containsKey)
        .toList();
    final pins = rows(agent['skills']);
    final defaults =
        actions.toSet().containsAll(available.keys) && pins.isEmpty;
    return Section(
      agent['name'],
      [
        ListTile(
          title: Text(actions.isEmpty ? '本项目已停用' : '允许的操作'),
          subtitle: Text(
            actions.isEmpty
                ? '不能在此项目参与讨论或执行任务。'
                : actions.map((a) => projectAgentActions[a] ?? a).join(' · '),
          ),
        ),
        for (final pin in pins)
          ListTile(
            leading: const Icon(Icons.auto_stories_outlined),
            title: Text(names[idOf(pin)] ?? '不可用的技能 · ${shortId(idOf(pin))}'),
            subtitle: Text(
              '项目技能 · v${pin['version']} · ${skillPolicies[pin['policy']]}',
            ),
          ),
      ],
      note: '${assetScopes[agent['scope']]} · ${shortId(agent['agent_id'])} · ${engineLabel(agent, api.features)} · 角色 v${agent['agent_version']} · ${defaults ? '默认权限' : '配置 v${agent['version']}'}',
      actions: [
        if (manager) ...[
          TextButton(
            onPressed: busy ? null : () => edit(agent, skills),
            child: const Text('配置权限'),
          ),
          if (actions.isNotEmpty)
            TextButton(
              onPressed: busy ? null : () => reset(agent, disable: true),
              child: const Text('在此项目停用'),
            ),
          if (!defaults)
            TextButton(
              onPressed: busy ? null : () => reset(agent, disable: false),
              child: const Text('恢复默认权限'),
            ),
        ],
      ],
    );
  }
}
