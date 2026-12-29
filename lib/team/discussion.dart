import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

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
      'interrupted': '已中断',
    }[d['status']] ??
    d['status'];

String discussionTopic(Json d) =>
    (d['topic'] ?? '') == '' ? '主讨论' : '# ${d['topic']}';

String discussionProgress(Json d) =>
    '${d['calls']}/${d['max_calls']} 次 · ${d['tokens']}/${d['budget']} Token';

String discussionReason(String reason) =>
    const {
      'TIMEOUT': '已超过讨论时限。',
      'BUDGET_EXHAUSTED': '剩余 Token 或调用次数不足。',
      'SKILL_UNAVAILABLE': '技能不可用，请核对绑定版本、引擎、直接引用和成员范围。',
      'INVALID_PROPOSAL': '主持人提议的发言名单无效。',
      'HUB_RESTART': '服务重启，讨论已中断。',
      'AUTHORIZATION_CHANGED': '身份、权限或讨论资料已变化。',
      'AUDIENCE_CHANGED': '讨论成员或可见范围已变化。',
      'CONFIGURATION_CHANGED': '角色或技能配置已变化。',
      'MEMORY_CHANGED': '关联记忆已变化。',
      'SOURCE_CHANGED': '来源消息已变化。',
      'NO_MATCH': '没有符合条件的主动发言角色。',
      'STOPPED': '发起者或群主已要求停止。',
      'MODEL_NOT_ALLOWED': '此模型未获授权。',
      'MODEL_DISABLED': '模型网关未开启。',
      'MODEL_UNAVAILABLE': '模型暂时不可用。',
      'UNSAFE_OUTPUT': '模型返回内容未通过安全检查。',
      'INCOMPLETE': '模型回复不完整，未写入历史。',
      'METERING_UNAVAILABLE': '无法确认本次模型用量。',
      'OUTPUT_TOO_LARGE': '模型输出超过限制。',
    }[reason] ??
    reason;

String _turnDescription(Json turn) {
  final skills = rows(turn['skills']);
  const roles = {'speak': '发言', 'invite': '主持人提议', 'summary': '总结'};
  return [
    '${roles[turn['role']] ?? turn['role']} · ${discussionStatus(turn)} · ${turn['model']}',
    if (turn['engine'] is String)
      '引擎 · ${engineNames[turn['engine']] ?? turn['engine']}',
    '预留 ${turn['reserved']} Token${turn['used'] == null ? '' : ' · 实际使用 ${turn['used']} Token'}',
    if (skills.isEmpty) '未加载技能。',
    for (final skill in skills) skillDescription(skill),
  ].join('\n');
}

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
  Json message, {
  DialogScope? scope,
}) async {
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
    scope: scope,
  );
}

bool canInterject(TeamApi api, Json room, Json item) =>
    item['can_interject'] == true &&
    room['can_discuss'] != false &&
    !api.guest &&
    (!isProjectRoom(room) || room['internal'] == true) &&
    (item['status'] == 'queued' || item['status'] == 'running');

Future<void> interject(
  BuildContext context,
  TeamApi api,
  Json room,
  Json item,
) async {
  final key = const Uuid().v4();
  final roomVersion = room['version'];
  const changed = FormatException('会话成员、设置或讨论已变化。请关闭窗口，核对会话后重新补充发言。');
  var stale = false;
  String? uncertain;
  await editTeam(
    context,
    api,
    '补充发言 · ${discussionTopic(item)}',
    const [
      Field(
        'text',
        '补充内容',
        required: true,
        lines: 3,
        hint: '仅限纯文字，最多 2,048 字节。',
      ),
    ],
    (values) async {
      if (stale) throw changed;
      final text = (values['text'] as String).trim();
      if (utf8.encode(text).length > 2048) {
        throw const FormatException('补充内容超过 2,048 字节，请缩短。');
      }
      if (uncertain != null && text != uncertain) {
        throw const FormatException('上次提交结果未确认，请先核对群消息或按原文重试。');
      }
      try {
        return await api.post('${roomPath(room)}/messages', {
          'client_msg_id': key,
          'generation': room['generation'],
          'room_version': roomVersion,
          'discussion_id': idOf(item),
          'discussion_generation': item['generation'],
          'topic': item['topic'],
          'text': text,
        });
      } on TeamError catch (e) {
        if (e.uncertain) uncertain = text;
        if (e.status == 409) {
          stale = true;
          api.refresh();
          throw changed;
        }
        rethrow;
      }
    },
    note: '补充内容会发送到当前话题，并从下一步开始供 AI 参考。普通消息不会加入本轮。若要改变目标，请先停止并重新发起讨论。',
    action: '发送补充',
  );
}

class StopDiscussion extends StatefulWidget {
  const StopDiscussion(
    this.api,
    this.room,
    this.item, {
    super.key,
    this.onStopped,
  });
  final TeamApi api;
  final Json room, item;
  final VoidCallback? onStopped;
  @override
  State<StopDiscussion> createState() => _StopDiscussionState();
}

class _StopDiscussionState extends State<StopDiscussion> {
  bool busy = false;

  Future<void> stop() async {
    if (busy) return;
    setState(() => busy = true);
    final api = widget.api, item = widget.item;
    final onStopped = widget.onStopped;
    try {
      await api.post('/discussions/${segment(idOf(item))}/stop', {
        'generation': item['generation'],
      });
      if (!api.closed) onStopped?.call();
    } catch (e) {
      if (mounted) {
        setState(() => busy = false);
        notice(context, explain(e));
      }
    } finally {
      api.refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = widget.api, item = widget.item, room = widget.room;
    if (!activeStatuses.contains(item['status']) ||
        item['initiator'] != api.user && room['owner_id'] != api.user) {
      return const SizedBox.shrink();
    }
    final stopping = busy || item['status'] == 'stopping';
    return TextButton(
      onPressed: stopping ? null : stop,
      child: Text(stopping ? '停止中' : '停止讨论'),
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
    final names = options(
      rows(room['members']).where((m) => m['kind'] == 'agent'),
    );
    return TeamList([
      if (api.features['discussion'] != true)
        const Section('模型网关未开放', [], note: '当前可以正常与真人讨论。')
      else if (room['can_discuss'] == false)
        const Section('暂不可发起模型讨论', [], note: '请核对会话开关、项目模型策略和成员权限。仍可发送普通消息。'),
      if (items.isEmpty) const Blank('尚无讨论。开启 AI 后可按身份提及助手。'),
      for (final d in items)
        Section(
          '${discussionTopic(d)} · ${modes[d['mode']]} · ${discussionStatus(d)}',
          [
            if ((d['preview'] ?? '') != '')
              ListTile(title: const Text('实时预览'), subtitle: Text(d['preview'])),
            for (final turn in rows(d['turns']))
              ListTile(
                title: Text(
                  '${names[turn['agent_id']] ?? turn['agent_id']} · v${turn['version']}',
                ),
                subtitle: Text(_turnDescription(turn)),
              ),
          ],
          note: [
            discussionProgress(d),
            '截止 ${dateOf(d['deadline'])}',
            if (d['reason'] != null) discussionReason(d['reason']),
          ].join('\n'),
          actions: [StopDiscussion(api, room, d, key: ValueKey(idOf(d)))],
        ),
    ]);
  });
}

Map<String, String> commonSkills(List<Json> responses) {
  if (responses.isEmpty) return {};
  final policies = [
    for (final agent in responses)
      {for (final skill in rows(agent['skills'])) idOf(skill): skill['policy']},
  ];
  return options(
    rows(responses.first['skills']).where((skill) {
      final id = idOf(skill);
      return policies.every((p) => p.containsKey(id)) &&
          policies.any((p) => p[id] != 'always');
    }),
  );
}

Future<Json?> previewContext(
  BuildContext context,
  TeamApi api,
  Json room,
  List<Json> agents,
  String text,
  Set<String> selected,
  Json? limits, {
  DialogScope? scope,
  bool Function()? current,
}) async {
  final urls = [
    for (final agent in agents)
      '${roomPath(room)}/agents/${segment(idOf(agent))}/preview',
  ];
  try {
    final guests = hasRoomGuests(room);
    final options = guests
        ? const <String, String>{}
        : commonSkills(await Future.wait(urls.map(api.get)));
    if (!context.mounted || current?.call() == false) return null;
    final preview = await editTeam(
      context,
      api,
      guests ? '访客讨论预算' : '技能与讨论预算',
      [
        if (!guests)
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
        final requested = guests ? <String>[] : v['skills'];
        final result = await Future.wait([
          for (final url in urls)
            api.post(url, {
              'text': text,
              'skills': requested,
              if (room.containsKey('project_bound')) 'action': 'mention',
            }),
        ]);
        return {
          'agents': result,
          'selected': requested,
          'limits': <String, dynamic>{
            for (final key in ['budget', 'max_calls', 'timeout'])
              key: int.parse(v[key]),
          },
        };
      },
      note: guests ? '仅使用对访客开放的说明和公开名称，不加载内部人格、职业、技能或记忆。' : null,
      action: '预览加载内容',
      refresh: false,
      scope: scope,
    );
    if (!context.mounted || preview == null || current?.call() == false) {
      return null;
    }
    final details = <String>[];
    for (final (i, entry) in rows(preview['agents']).indexed) {
      final skills = rows(entry['skills']);
      if (guests &&
          (skills.isNotEmpty || (entry['memory_ids'] as List?)?.isNotEmpty == true)) {
        throw const FormatException('当前可见范围已变化，请刷新后重新预览。');
      }
      details.addAll([
        '${labelOf(agents[i])} · v${entry['version']} · 从第 ${entry['visible_from']} 条可见',
        if (entry.containsKey('engine')) '引擎 · ${engineLabel(entry, api.features)}',
        if (skills.isEmpty) '没有可加载的技能。',
        for (final skill in skills) skillDescription(skill),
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
      scope: scope,
      note: details.join('\n'),
    );
  } catch (e) {
    if (context.mounted)
      notice(
        context,
        e is TeamError && e.status == 422
            ? '请核对绑定版本、引擎和成员范围。含访客或开放外发时无法加载含直接引用的技能。'
            : e is TeamError && e.status == 403 && isProjectRoom(room)
            ? '请核对项目 AI 权限、允许的讨论方式和群成员范围。'
            : explain(e),
      );
    return null;
  }
}
