import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'api.dart';
import 'asset_editor.dart';
import 'common.dart';
import 'tasks.dart';

bool taskSource(Json message) =>
    message['withdrawn'] != true &&
    message['task_id'] == null &&
    message['kind'] != 'task';
String _excerpt(Json message) {
  final text = (message['text'] as String).replaceAll(RegExp(r'\s+'), ' ');
  return '#${message['seq']} · ${message['author_name']} · ${String.fromCharCodes(text.runes.take(26))}${text.runes.length > 26 ? '…' : ''}';
}

Json proposalInput(Json room, Json values) {
  final messages = List<String>.from(values['messages']);
  final skills = List<String>.from(values['skills'] ?? const []);
  final budget = int.tryParse(values['budget']);
  if (skills.length > 16 || skills.toSet().length != skills.length) {
    throw const FormatException('最多选择 16 个不同的已绑定技能。');
  }
  if (messages.isEmpty || messages.length > 32)
    throw const FormatException('请选择 1 至 32 条消息。');
  if (budget == null || budget < 1 || budget > 300)
    throw const FormatException('预算应为 1 至 300 秒之间的整数。');
  final path = values['path'] as String;
  if (path.contains(RegExp(r'[\\:\r\n]')) ||
      path.split('/').any((part) => part.isEmpty || part.startsWith('.'))) {
    throw const FormatException('请填写仓库内的相对路径，不能包含隐藏目录或上级路径。');
  }
  return {
    'room': idOf(room),
    'project': room['project_id'],
    'messages': messages,
    if (skills.isNotEmpty) 'skills': skills,
    'budget': budget,
    'path': path,
    for (final key in [
      'agent',
      'action',
      'resource',
      'instruction',
      'recipient',
    ])
      key: values[key],
  };
}

String describeProposal(
  Json proposal,
  Json project,
  Json room,
  Json recipient,
  Json me,
) {
  final agent = proposal['agent'] as Json;
  final resource = proposal['resource'] as Json;
  return [
    '委托人 · ${person(me)}',
    '项目 · ${person(project)}',
    '来源 · ${person(room)}',
    '接收群 · ${person(recipient)}',
    ...taskAgentOverview(agent),
    '执行机 · ${resource['machine']}',
    '仓库 · ${resource['root']}',
    '文件 · ${proposal['path']}',
    '范围 · ${taskActions[proposal['action']]} · ${proposal['budget']} 秒',
    '操作说明\n${proposal['instruction']}',
    '来源消息',
    for (final m in rows(proposal['sources']))
      '#${m['seq']} · v${m['version']} · ${m['author_id']}\n${m['text']}',
    '建议有效期至 ${dateOf(proposal['expires'])}。确认后任务入队，模型调用仍需单独审批。关闭此预览可继续讨论。',
  ].join('\n\n');
}

Map<String, String> selectableTaskSkills(Json preview) => {
  for (final skill in rows(preview['skills']))
    if (const ['manual', 'demand'].contains(skill['policy']))
      idOf(skill): skillDescription(skill, showLoad: false),
};

Map<String, String> resourceActions(List<Json> resources, String id) {
  final resource = resources.where((r) => idOf(r) == id).firstOrNull;
  return {
    for (final entry in taskActions.entries)
      if ((resource?['actions'] as List?)?.contains(entry.key) == true)
        entry.key: entry.value,
  };
}

Future<Json?> confirmProposal(
  BuildContext context,
  TeamApi api,
  Json preview,
  String summary, {
  DialogScope? scope,
}) {
  final key = const Uuid().v4();
  return confirmTeam(
    context,
    api,
    '确认任务建议',
    summary,
    () => api.post('/proposals/${segment(idOf(preview))}/confirm', {
      'version': preview['version'],
      'key': key,
    }),
    action: '确认创建任务',
    danger: false,
    scope: scope,
  );
}

Future<String?> proposeTask(
  BuildContext context,
  TeamApi api,
  Json room,
  Json selected,
  List<Json> messages, {
  required bool Function() current,
  required void Function(Iterable<Json>) onPreview,
  required DialogScope scope,
}) async {
  try {
    final project = await api.get('/projects/${segment(room['project_id'])}');
    if (!current()) return null;
    final resources = rows(
      project['resources'],
    ).where((r) => r['enabled'] == true).toList();
    final groups = rows((await api.get('/conversations'))['conversations'])
        .where(
          (r) =>
              r['project_id'] == idOf(project) &&
              r['kind'] == 'group' &&
              r['internal'] == true,
        )
        .toList();
    final agents = rows(
      room['members'],
    ).where((m) => m['kind'] == 'agent').toList();
    if (!context.mounted || api.closed || !current()) return null;
    if (resources.isEmpty || agents.isEmpty || groups.isEmpty) {
      notice(
        context,
        resources.isEmpty
            ? '请先由项目管理员登记可用执行资源。'
            : agents.isEmpty
            ? '请先将可用 AI 角色添加到本群。'
            : '没有可接收任务卡片的项目群。',
      );
      return null;
    }
    final agentId = agents.length == 1
        ? idOf(agents.single)
        : (await editTeam(
                context,
                api,
                '选择执行角色',
                [
                  Field(
                    'agent',
                    '执行角色',
                    choices: options(agents),
                    required: true,
                  ),
                ],
                (v) async => v,
                note: '下一步将核对该角色在本群可用的技能。',
                action: '继续',
                refresh: false,
                scope: scope,
              ))?['agent']
              as String?;
    if (agentId == null || !current()) return null;
    final role = agents.firstWhere((m) => idOf(m) == agentId);
    final binding = await api.get(
      '/conversations/${segment(idOf(room))}/agents/${segment(agentId)}/preview',
    );
    if (!context.mounted || !current()) return null;
    final available = selectableTaskSkills(binding);
    final resourceId = resources.length == 1 ? idOf(resources.single) : '';
    final preview = await editTeam(
      context,
      api,
      '生成任务建议',
      [
        Field(
          'messages',
          '选择来源消息',
          choices: {
            idOf(selected): _excerpt(selected),
            for (final m in messages.where(taskSource)) idOf(m): _excerpt(m),
          },
          searchText: {
            for (final m in messages.where(taskSource))
              idOf(m): m['text'] as String,
          },
          initial: [idOf(selected)],
          multiple: true,
          required: true,
          hint: '最多选择 32 条已加载的消息。只提交所选正文，不包含附件。',
        ),
        if (available.isNotEmpty)
          Field(
            'skills',
            '本次额外加载',
            choices: available,
            multiple: true,
            hint: '常驻技能自动加载。按需技能会匹配操作说明，也可手动指定。请在确认前核对实际加载版本。',
          ),
        Field(
          'resource',
          '执行机与仓库',
          choices: {
            for (final r in resources)
              idOf(r): '${r['machine']} · ${r['root']}',
          },
          initial: resourceId,
          required: true,
        ),
        Field(
          'action',
          '操作范围',
          choicesFor: (values) =>
              resourceActions(resources, values['resource']),
          initial: resourceActions(resources, resourceId).containsKey('read')
              ? 'read'
              : '',
          when: (values) => values['resource'] != '',
          required: true,
        ),
        const Field(
          'path',
          '仓库内相对路径',
          required: true,
          hint: '仅限一个已由 Git 跟踪的文本文件，例如 README.md。',
        ),
        const Field(
          'instruction',
          '操作说明',
          required: true,
          lines: 4,
          hint: '说明希望检查或修改的内容。请勿提交密钥。',
        ),
        const Field(
          'budget',
          '执行预算（秒）',
          initial: '120',
          required: true,
          hint: '1 至 300 秒。',
        ),
        Field(
          'recipient',
          '接收任务卡片的项目群',
          required: true,
          choices: options(groups),
          initial: groups.length == 1 ? idOf(groups.single) : '',
        ),
      ],
      (v) {
        final resource = resources.firstWhere((r) => idOf(r) == v['resource']);
        if (!(resource['actions'] as List).contains(v['action']))
          throw const FormatException('该仓库未授权此操作，请调整范围或执行机。');
        return api.post(
          '/proposals',
          proposalInput(room, {...v, 'agent': agentId}),
        );
      },
      note:
          '${labelOf(room)} → ${labelOf(project)}\n执行角色 · ${person(role)} · v${binding['version']}\n生成建议后会显示完整范围。确认前不会创建任务。',
      action: '生成预览',
      refresh: false,
      scope: scope,
    );
    if (preview == null || !context.mounted || !current()) return null;
    onPreview(rows(preview['sources']));
    final recipient = groups.firstWhere((r) => idOf(r) == preview['recipient']);
    final confirmed = await confirmProposal(
      context,
      api,
      preview,
      describeProposal(preview, project, room, recipient, api.me),
      scope: scope,
    );
    return confirmed?['task_id'];
  } catch (e) {
    if (context.mounted && current()) {
      notice(
        context,
        e is TeamError && e.status == 422
            ? '角色绑定的技能版本不可用，请核对版本和项目范围。'
            : explain(e),
      );
    }
    return null;
  }
}
