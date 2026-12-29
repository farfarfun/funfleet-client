import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'asset_editor.dart';
import 'common.dart';
import 'rooms.dart';

const activeStatuses = {'running', 'stopping', 'queued'};
String discussionStatus(Json d) =>
    const {
      'queued': '等待发言',
      'running': '讨论中',
      'stopping': '正在停止',
      'cancelled': '已取消',
      'completed': '已完成',
      'done': '已完成',
      'failed': '失败',
      'stopped': '已停止',
    }[d['status']] ??
    d['status'];

List<Field> _limits([Json? current]) => [
  Field(
    'budget',
    '总 Token 预算',
    initial: current?['budget']?.toString() ?? '12000',
    choices: {'2000': '2,000', '6000': '6,000', '12000': '12,000'},
  ),
  Field(
    'max_calls',
    '最大调用次数',
    initial: current?['max_calls']?.toString() ?? '6',
    choices: {'1': '1 次', '3': '3 次', '6': '6 次'},
  ),
  Field(
    'timeout',
    '总时限',
    initial: current?['timeout']?.toString() ?? '120',
    choices: {'30': '30 秒', '60': '60 秒', '120': '120 秒'},
  ),
];

Future<void> startDiscussion(
  BuildContext context,
  TeamApi api,
  Json room,
  Json message,
) async {
  await editTeam(
    context,
    api,
    '发起${modes[room['mode']]}讨论',
    _limits(),
    (values) => api.post('/discussions', {
      'conversation_id': idOf(room),
      'trigger_id': idOf(message),
      'mode': room['mode'],
      if (room['mode'] == 'host') 'host_id': room['host_id'],
      for (final e in values.entries) e.key: int.parse(e.value),
    }),
    note: '以第 ${message['seq']} 条消息发起。仅进行讨论，不执行开发任务。',
    action: '开始讨论',
  );
}

class StopDiscussion extends StatelessWidget {
  const StopDiscussion(this.api, this.room, this.item, {super.key});
  final TeamApi api;
  final Json room, item;
  @override
  Widget build(BuildContext context) {
    if (!activeStatuses.contains(item['status']) ||
        item['initiator'] != api.user && room['owner_id'] != api.user) {
      return const SizedBox.shrink();
    }
    return TextButton(
      onPressed: item['status'] == 'stopping'
          ? null
          : () async {
              try {
                await api.post('/discussions/${segment(idOf(item))}/stop', {
                  'generation': item['generation'],
                });
                api.refresh();
              } catch (e) {
                if (context.mounted) notice(context, explain(e));
              }
            },
      child: const Text('停止讨论'),
    );
  }
}

class DiscussionList extends StatelessWidget {
  const DiscussionList(this.api, this.room, {super.key});
  final TeamApi api;
  final Json room;
  @override
  Widget build(
    BuildContext context,
  ) => TeamQuery(api, () => api.get('${roomPath(room)}/discussions'), (data) {
    final items = rows(data['discussions']);
    return TeamList([
      if (api.features['discussion'] != true)
        const Section('模型网关未开放', [], note: '当前可以正常与真人讨论。'),
      if (items.isEmpty) const Blank('尚无讨论。开启 AI 后可按身份提及助手。'),
      for (final d in items)
        Section(
          '${modes[d['mode']]} · ${discussionStatus(d)}',
          [
            if (d['preview'] != null)
              ListTile(title: const Text('实时预览'), subtitle: Text(d['preview'])),
            for (final turn in rows(d['turns']))
              ListTile(
                title: Text('${turn['agent_id']} · v${turn['version']}'),
                subtitle: Text(
                  '${turn['status']} · ${turn['model'] ?? ''}\n'
                  '技能 · ${rows(turn['skills']).map((s) => "${s['name']} v${s['version']}").join('、')}',
                ),
              ),
          ],
          note:
              '${d['topic'] == '' ? '主讨论' : d['topic']} · ${d['calls']}/${d['max_calls']} 次 · ${d['tokens']}/${d['budget']} Token\n'
              '截止 ${dateOf(d['deadline'])}${d['reason'] == null ? '' : ' · ${d['reason']}'}',
          actions: [StopDiscussion(api, room, d)],
        ),
    ]);
  });
}

Map<String, String> commonSkills(List<Json> responses) {
  if (responses.isEmpty) return {};
  final usable = rows(responses.first['skills']).where(
    (skill) =>
        skill['policy'] != 'always' &&
        responses
            .skip(1)
            .every(
              (agent) => rows(
                agent['skills'],
              ).any((item) => idOf(item) == idOf(skill)),
            ),
  );
  return options(usable);
}

Future<Json?> previewContext(
  BuildContext context,
  TeamApi api,
  Json room,
  List<Json> agents,
  String text,
  Set<String> selected,
  Json? limits,
) async {
  final urls = [
    for (final agent in agents)
      '${roomPath(room)}/agents/${segment(idOf(agent))}/preview',
  ];
  try {
    final options = commonSkills(await Future.wait(urls.map(api.get)));
    if (!context.mounted) return null;
    final preview = await editTeam(
      context,
      api,
      '技能与讨论预算',
      [
        Field(
          'skills',
          '本轮额外加载',
          initial: selected.where(options.containsKey).toList(),
          choices: options,
          multiple: true,
          hint: options.isEmpty ? '没有共同可选的技能。' : '仅可选择所有被提及角色都能使用的技能。',
        ),
        ..._limits(limits),
      ],
      (v) async {
        final result = await Future.wait([
          for (final url in urls)
            api.post(url, {'text': text, 'skills': v['skills']}),
        ]);
        return {
          'agents': result,
          'selected': v['skills'],
          'limits': <String, dynamic>{
            for (final key in ['budget', 'max_calls', 'timeout'])
              key: int.parse(v[key]),
          },
        };
      },
      action: '预览加载内容',
      refresh: false,
    );
    if (!context.mounted || preview == null) return null;
    final details = <String>[];
    for (final (i, entry) in rows(preview['agents']).indexed) {
      final skills = rows(entry['skills']);
      details.addAll([
        '${labelOf(agents[i])} · v${entry['version']} · 从第 ${entry['visible_from']} 条可见',
        if (skills.isEmpty) '没有可加载的技能。',
        for (final skill in skills)
          '${skill['name']} · v${skill['version']} · ${skillSources[skill['source']] ?? skill['source']} · ${skillPolicies[skill['policy']]} · ${skill['loaded'] == true ? '已加载' : '未选用'}',
        '命中 ${(entry['memory_ids'] as List?)?.length ?? 0} 条可见记忆。\n',
      ]);
    }
    details.add(
      '本轮最多 ${preview['limits']['budget']} Token，${preview['limits']['max_calls']} 次调用，${preview['limits']['timeout']} 秒。发送时按当前消息重新核验。',
    );
    return await editTeam(
      context,
      api,
      '本轮加载预览',
      const [],
      (_) async => preview,
      action: '应用到本轮',
      refresh: false,
      note: details.join('\n'),
    );
  } catch (e) {
    if (context.mounted)
      notice(
        context,
        e is TeamError && e.status == 422
            ? '绑定版本缺失、已停用或超出会话范围，请核对角色配置。'
            : explain(e),
      );
    return null;
  }
}
