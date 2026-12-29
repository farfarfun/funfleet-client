import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'common.dart';

const memoryScopes = {
  'self': '角色自身',
  'user': '我与角色',
  'project': '项目',
  'group': '群聊',
  'session': '个人会话',
  'task': '任务',
};
const memoryKinds = {
  'fact': '事实',
  'relationship': '协作关系',
  'experience': '候选经验',
  'skill': '技能改进建议',
};
const _states = {'pending': '待审核', 'active': '已生效', 'rejected': '已拒绝'};
const _lifetimes = {'1': '1 天', '7': '7 天', '30': '30 天', '90': '90 天'};
String _state(Json item) =>
    item['kind'] == 'skill' && item['status'] == 'active'
    ? '建议已通过'
    : _states[item['status']] ?? '';
String _path(Json item) => '/memories/${segment(idOf(item))}';

Json _text(Json values) => {
  'text': values['text'],
  if ((values['days'] ?? '') != '')
    'expires':
        DateTime.now().millisecondsSinceEpoch ~/ 1000 +
        86400 * int.parse(values['days']),
};

Json memoryInput(Json values, {Json? agent, Json? room, Json? source}) {
  final scope = values['scope'];
  final kind = values['kind'];
  if (source != null &&
      scope == 'self' &&
      !const ['experience', 'skill'].contains(kind)) {
    throw const FormatException('聊天内容写入角色自身前，必须作为候选经验或技能建议提交审核。');
  }
  return {
    'agent_id': agent == null ? values['agent_id'] : idOf(agent),
    'kind': kind,
    'scope': scope,
    if (source != null) ...{
      'source_id': idOf(source),
      'source_version': source['version'],
    },
    if (scope == 'group' || scope == 'session')
      'target_id': room == null ? values['conversation'] : idOf(room),
    if (scope == 'project')
      'target_id': room?['project_id'] ?? values['project'],
    if (scope == 'task') 'target_id': values['task'],
    ..._text(values),
  };
}

Future<void> recordMemory(
  BuildContext context,
  TeamApi api, {
  Json? agent,
  Json? room,
  Json? source,
  DialogScope? dialogs,
}) async {
  try {
    final projects = <Json>[], conversations = <Json>[], tasks = <Json>[];
    final candidates = rows(
      room?['members'],
    ).where((m) => m['kind'] == 'agent');
    if (agent != null) {
      projects.addAll(
        rows(
          (await api.get('/projects'))['projects'],
        ).where((p) => p['role'] != 'viewer'),
      );
      conversations.addAll(
        rows((await api.get('/conversations'))['conversations']).where(
          (c) => rows(
            c['members'],
          ).any((m) => m['kind'] == 'agent' && idOf(m) == idOf(agent)),
        ),
      );
      try {
        tasks.addAll(
          rows((await api.get('/tasks'))['tasks']).where(
            (t) =>
                (t['agent'] is Json ? t['agent']['id'] : t['agent']) ==
                idOf(agent),
          ),
        );
      } on TeamError catch (e) {
        if (!const [403, 404].contains(e.status)) rethrow;
      }
    }
    if (!context.mounted || api.closed) return;
    final scopes = {
      if (agent != null) 'user': '我与角色',
      if (conversations.isNotEmpty || room != null) 'session': '个人会话',
      if (room?['kind'] == 'group' ||
          conversations.any((c) => c['kind'] == 'group'))
        'group': '群聊',
      if (projects.isNotEmpty || room?['project_id'] != null) 'project': '项目',
      if (tasks.isNotEmpty) 'task': '任务',
      'self': '角色自身',
    };
    final result = await editTeam(
      context,
      api,
      source == null ? '新增记忆' : '记录为记忆',
      [
        if (agent == null)
          Field(
            'agent_id',
            'AI 角色',
            choices: options(candidates),
            required: true,
            initial: candidates.length == 1 ? idOf(candidates.first) : '',
          ),
        Field('scope', '作用域', choices: scopes, initial: scopes.keys.first),
        if (room == null) ...[
          Field(
            'conversation',
            '会话',
            choices: options(conversations),
            required: true,
            when: (v) => v['scope'] == 'group' || v['scope'] == 'session',
          ),
          Field(
            'project',
            '项目',
            choices: options(projects),
            required: true,
            when: (v) => v['scope'] == 'project',
          ),
          Field(
            'task',
            '关联任务',
            choices: {
              for (final t in tasks)
                idOf(t): '${shortId(idOf(t))} · ${t['instruction']}',
            },
            required: true,
            when: (v) => v['scope'] == 'task',
          ),
        ],
        Field(
          'kind',
          '类型',
          choices: memoryKinds,
          initial: source == null ? 'fact' : 'experience',
          hint: '候选经验与技能建议需审核。通过建议不会自动更改角色或技能。',
        ),
        Field(
          'text',
          '记忆内容',
          required: true,
          lines: 5,
          initial: source?['text'] ?? '',
          hint: '请移除无关个人信息、访问凭证与链接。',
        ),
        const Field('days', '有效期', choices: {..._lifetimes, '': '长期保留'}),
      ],
      (v) {
        if (v['scope'] == 'group' &&
            room == null &&
            conversations.any(
              (c) => idOf(c) == v['conversation'] && c['kind'] != 'group',
            )) {
          throw const FormatException('群聊记忆需要选择群聊。');
        }
        return api.post(
          '/memories',
          memoryInput(v, agent: agent, room: room, source: source),
        );
      },
      note: source == null
          ? '为「${labelOf(agent!)}」手工维护。项目和群聊中的记录可能被其他授权成员读取。'
          : '来源 · ${labelOf(room!)} 第 ${source['seq']} 条，v${source['version']}。请确认摘要和可见范围。来源变化后记录将失效。',
      scope: dialogs,
    );
    if (context.mounted && result != null)
      notice(context, result['status'] == 'pending' ? '已提交审核。' : '记忆已保存。');
  } catch (e) {
    if (context.mounted) notice(context, explain(e));
  }
}

class Memories extends StatefulWidget {
  const Memories(this.api, this.agent, {super.key});
  final TeamApi api;
  final Json agent;
  @override
  State<Memories> createState() => _MemoriesState();
}

class _MemoriesState extends State<Memories> {
  String state = '', scope = '', filter = '';
  @override
  Widget build(BuildContext context) {
    final api = widget.api;
    final query = Uri(
      queryParameters: {
        'agent_id': idOf(widget.agent),
        if (scope != '') 'scope': scope,
        if (filter != '') 'q': filter,
      },
    ).query;
    return TeamList([
      Section(
        labelOf(widget.agent),
        [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  decoration: const InputDecoration(
                    labelText: '搜索记忆，按回车查找',
                    prefixIcon: Icon(Icons.search),
                  ),
                  textInputAction: TextInputAction.search,
                  onSubmitted: (v) => setState(() => filter = v.trim()),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final entry in {'': '全部范围', ...memoryScopes}.entries)
                      ChoiceChip(
                        label: Text(entry.value),
                        selected: scope == entry.key,
                        onSelected: (_) => setState(() => scope = entry.key),
                      ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final entry in {'': '全部状态', ..._states}.entries)
                      ChoiceChip(
                        label: Text(entry.value),
                        selected: state == entry.key,
                        onSelected: (_) => setState(() => state = entry.key),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
        actions: [
          FilledButton.icon(
            onPressed: () => recordMemory(context, api, agent: widget.agent),
            icon: const Icon(Icons.add),
            label: const Text('新增记忆'),
          ),
        ],
      ),
      TeamQuery(api, () => api.get('/memories?$query'), (data) {
        final items = rows(
          data['memories'],
        ).where((item) => state == '' || state == item['status']);
        return Section('可见记忆', [
          if (items.isEmpty) const Blank('没有匹配的记忆。'),
          for (final item in items)
            ListTile(
              title: Text(
                item['text'],
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${memoryScopes[item['scope']]} · ${memoryKinds[item['kind']]} · ${_state(item)} · ${dateOf(item['updated'])}',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () =>
                  openPage(context, '记忆详情', _MemoryDetails(api, idOf(item))),
            ),
        ], note: '最多显示最近 200 条匹配记录。');
      }, key: ValueKey(query)),
    ]);
  }
}

class _MemoryDetails extends StatelessWidget {
  const _MemoryDetails(this.api, this.id);
  final TeamApi api;
  final String id;
  Future<void> change(BuildContext context, Json item, String action) async {
    final editing = action == 'edit' || action == 'approve';
    final label = const {
      'edit': '更正',
      'approve': '脱敏并通过',
      'reject': '拒绝',
      'forget': '遗忘',
    }[action]!;
    final result = await editTeam(
      context,
      api,
      '$label记忆',
      [
        if (editing) ...[
          Field(
            'text',
            action == 'approve' ? '审核后的内容' : '更正后的内容',
            initial: item['text'],
            required: true,
            lines: 6,
          ),
          const Field('days', '有效期', choices: {'': '保持原有效期', ..._lifetimes}),
        ],
      ],
      (v) => api.send(
        _path(item),
        method: 'PATCH',
        body: {
          'version': item['version'],
          'action': action,
          if (editing) ..._text(v),
        },
      ),
      note: switch (action) {
        'approve' => '仅保留必要信息。请先移除个人资料、网址、密码和令牌。技能建议通过后仍需单独编辑技能。',
        'edit' => '更正后，候选经验和技能建议需要重新审核。',
        'reject' => '拒绝后不会作为记忆加载，也不会自动修改角色。',
        _ => '遗忘会清除这条记忆。原始消息保留。此操作不可撤销。',
      },
      action: label,
      danger: !editing,
    );
    if (context.mounted && result != null && action == 'forget')
      Navigator.of(context).pop();
  }

  @override
  Widget build(
    BuildContext context,
  ) => TeamQuery(api, () => api.get('/memories/${segment(id)}'), (item) {
    final reviewer = item['can_review'] == true;
    final manager = reviewer || item['author_id'] == api.user;
    return TeamList([
      Section(
        '${memoryKinds[item['kind']]} · ${_state(item)}',
        [
          Padding(
            padding: const EdgeInsets.all(16),
            child: ReadableText(item['text']),
          ),
          ListTile(
            title: Text('${memoryScopes[item['scope']]} · v${item['version']}'),
            subtitle: ReadableText(
              [
                '关联身份 · ${item['target_id']}',
                '记录者 · ${item['author_id']}',
                if (item['reviewer_id'] != null) '审核者 · ${item['reviewer_id']}',
                '更新时间 · ${dateOf(item['updated'])}',
                '有效期至 · ${item['expires'] == null ? '长期保留' : dateOf(item['expires'])}',
              ].join('\n'),
            ),
          ),
        ],
        actions: [
          if (manager && item['status'] != 'rejected')
            OutlinedButton(
              onPressed: () => change(context, item, 'edit'),
              child: const Text('更正'),
            ),
          if (manager)
            TextButton(
              onPressed: () => change(context, item, 'forget'),
              child: const Text('遗忘'),
            ),
        ],
      ),
      if (item['source_id'] != null)
        TeamQuery(
          api,
          () => api.get(
            '/conversations/${segment(item['conversation_id'])}/messages/${segment(item['source_id'])}',
          ),
          (message) {
            if (message['withdrawn'] == true ||
                message['version'] != item['source_version'])
              return const Blank('来源已经变化。');
            return Section(
              '来源消息 · 第 ${message['seq']} 条',
              [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: ReadableText(message['text']),
                ),
              ],
              note:
                  '${message['author_name']} · ${dateOf(message['created'])} · v${message['version']}',
            );
          },
        ),
      if (reviewer && item['status'] == 'pending')
        Section(
          '候选审核',
          const [],
          actions: [
            OutlinedButton(
              onPressed: () => change(context, item, 'reject'),
              child: const Text('拒绝'),
            ),
            FilledButton(
              onPressed: () => change(context, item, 'approve'),
              child: const Text('脱敏并通过'),
            ),
          ],
        ),
    ]);
  }, onDenied: () => Navigator.of(context).popUntil((r) => r.isFirst));
}
