import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'common.dart';
import 'chat.dart';

const modes = {'mention': '仅明确提及', 'host': '主持人邀请', 'active': '主动参与'};
const externalPolicies = {'off': '关闭', 'notice': '仅提醒', 'full': '允许正文'};

String roomPath(Json room) => '/conversations/${segment(idOf(room))}';
String modelPolicy(Json room) =>
    room['allow_model'] == true ? '允许模型使用群内可见内容' : '禁止发送给模型';
String externalPolicy(Json room) => externalPolicies[room['external']] ?? '关闭';

Future<List<Json>> candidates(TeamApi api, {Json? room}) async {
  final members = rows(room?['members']);
  final people = room?['project_id'] != null
      ? rows(
          (await api.get(
            '/projects/${segment(room!['project_id'])}',
          ))['members'],
        )
      : api.manager
      ? rows((await api.get('/members'))['members'])
      : <Json>[];
  final agents = rows((await api.get('/agents'))['agents']);
  bool eligible(Json m) =>
      idOf(m) != api.user &&
      m['enabled'] != false &&
      m['archived'] != true &&
      m['role'] != 'guest' &&
      !members.any((e) => idOf(e) == idOf(m));
  return [
    for (final p in people.where(eligible)) {...p, 'kind': 'user'},
    for (final a in agents.where(eligible)) {...a, 'kind': 'agent'},
  ];
}

Map<String, String> memberChoices(List<Json> people, Json form) {
  bool allowed(Json m) =>
      m['kind'] == 'user' ||
      switch (m['scope']) {
        'space' => true,
        'personal' => form['kind'] == 'direct',
        'project' =>
          form['kind'] == 'group' &&
              m['project_id'] != null &&
              m['project_id'] == form['project_id'],
        _ => false,
      };
  return {
    for (final m in people.where(allowed))
      '${m['kind']}:${idOf(m)}':
          '${m['kind'] == 'agent' ? 'AI · ' : ''}${person(m)}',
  };
}

Json memberRef(String value) {
  final split = value.indexOf(':');
  return split < 0
      ? {'kind': 'user', 'id': value}
      : {'kind': value.substring(0, split), 'id': value.substring(split + 1)};
}

class Inbox extends StatefulWidget {
  const Inbox(this.api, {super.key});
  final TeamApi api;
  @override
  State<Inbox> createState() => _InboxState();
}

class _InboxState extends State<Inbox> {
  TeamApi get api => widget.api;
  bool working = false;
  String filter = '';
  Future<void> create() async {
    if (working) return;
    setState(() => working = true);
    try {
      final projects = rows(
        (await api.get('/projects'))['projects'],
      ).where((p) => const ['owner', 'admin'].contains(p['role']));
      final people = await candidates(api);
      if (!mounted) return;
      final room = await editTeam(
        context,
        api,
        '新建会话',
        [
          const Field('name', '会话名称', required: true),
          const Field(
            'kind',
            '会话类型',
            initial: 'group',
            choices: {'group': '群聊', 'direct': '单聊'},
          ),
          Field(
            'project_id',
            '关联项目',
            choices: {'': '独立群聊', ...options(projects)},
            when: (v) => v['kind'] == 'group',
          ),
          if (people.isNotEmpty)
            Field(
              'members',
              '添加成员',
              multiple: true,
              choicesFor: (v) => memberChoices(people, v),
              hint: '单聊选择一人。群聊可稍后邀请。',
            ),
          const Field('user', '补充用户 ID', hint: '填写同空间成员的完整 ID，可留空。'),
          const Field(
            'allow_model',
            '允许使用 AI 讨论',
            initial: false,
            hint: '仅在授权后将共享内容发送给模型。',
          ),
        ],
        (v) {
          final ids = <String>{
            ...List<String>.from(v['members'] ?? []),
            if (v['user'] != '') 'user:${v['user']}',
          };
          if (v['kind'] == 'direct' && ids.length != 1)
            throw const FormatException('单聊需要且只能指定一位成员。');
          return api.post('/conversations', {
            'kind': v['kind'],
            'name': v['name'],
            'allow_model': v['allow_model'],
            if ((v['project_id'] ?? '') != '') 'project_id': v['project_id'],
            'members': ids.map(memberRef).toList(),
          });
        },
        action: '创建',
      );
      if (room != null && mounted) openRoom(room);
    } catch (e) {
      if (mounted) notice(context, explain(e));
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> join() async {
    final preview = await editTeam(
      context,
      api,
      '使用群邀请',
      const [Field('token', '群邀请码', secret: true, required: true)],
      (v) async => {
        ...await api.post('/conversations/invites/preview', v),
        ...v,
      },
      action: '预览邀请',
      refresh: false,
    );
    if (!mounted || preview == null) return;
    final room = await confirmTeam(
      context,
      api,
      '加入「${labelOf(preview)}」？',
      '从入群后的第 ${preview['visible_from']} 条记录开始可见。\n${modelPolicy(preview)}\n外部渠道 · ${externalPolicy(preview)}\n有效期至 ${dateOf(preview['expires'])}',
      () => api.post('/conversations/invites/accept', {
        'token': preview['token'],
      }),
      action: '加入群聊',
      danger: false,
    );
    if (mounted && room != null) openRoom(room);
  }

  void openRoom(Json room) => openPage(context, labelOf(room), Chat(api, room));

  @override
  Widget build(
    BuildContext context,
  ) => TeamQuery(api, () => api.get('/conversations'), (data) {
    final rooms = rows(data['conversations'])
        .where((r) => labelOf(r).toLowerCase().contains(filter.toLowerCase()))
        .toList();
    rooms.sort((a, b) {
      int rank(Json r) =>
          (r['pinned'] == true ? 2 : 0) + ((r['unread'] ?? 0) > 0 ? 1 : 0);
      final diff = rank(b) - rank(a);
      return diff != 0
          ? diff
          : (b['updated'] as int? ?? 0).compareTo(a['updated'] as int? ?? 0);
    });
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 920),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: join,
                        icon: const Icon(Icons.key_outlined),
                        label: const Text('使用群邀请'),
                      ),
                      if (!api.guest)
                        FilledButton.icon(
                          onPressed: working ? null : create,
                          icon: const Icon(Icons.add_comment_outlined),
                          label: const Text('新建会话'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      labelText: '搜索会话',
                    ),
                    onChanged: (value) => setState(() => filter = value.trim()),
                  ),
                ],
              ),
            ),
            if (working) const LinearProgressIndicator(),
            Expanded(
              child: rooms.isEmpty
                  ? Blank(
                      filter.isEmpty ? '还没有会话。加入群聊或发起第一场讨论。' : '没有匹配的会话。',
                      icon: Icons.forum_outlined,
                    )
                  : ListView.builder(
                      itemCount: rooms.length,
                      itemBuilder: (_, index) {
                        final r = rooms[index];
                        final unread = r['unread'] as int? ?? 0;
                        return ListTile(
                          key: ValueKey(idOf(r)),
                          leading: Mark(
                            r['kind'] == 'direct'
                                ? Icons.person_outline
                                : Icons.groups_outlined,
                          ),
                          title: Text(
                            labelOf(r),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: unread > 0
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                          subtitle: Text(
                            '${r['pinned'] == true ? '置顶 · ' : ''}${r['kind'] == 'direct' ? '单聊' : '群聊'} · ${rows(r['members']).length} 位成员'
                            '${r['project_id'] != null ? ' · 项目' : ''} · ${shortId(idOf(r))}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: unread > 0
                              ? Badge(label: Text('$unread 条未读'))
                              : const Icon(Icons.chevron_right),
                          onTap: () => openRoom(r),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  });
}

class RoomSettings extends StatelessWidget {
  const RoomSettings(this.api, this.room, {super.key});
  final TeamApi api;
  final Json room;
  String get path => roomPath(room);

  Future<void> add(BuildContext context, Json current) async {
    try {
      final choices = memberChoices(
        await candidates(api, room: current),
        current,
      );
      if (!context.mounted) return;
      await editTeam(
        context,
        api,
        '添加会话成员',
        [
          if (choices.isNotEmpty)
            Field('member', '选择已有成员', choices: {'': '按用户 ID 添加', ...choices}),
          Field(
            'user',
            '用户 ID',
            required: true,
            when: (v) => (v['member'] ?? '') == '',
          ),
        ],
        (v) => api.post('$path/members', {
          'version': current['version'],
          ...memberRef(v['user'] == null ? v['member'] : 'user:${v['user']}'),
        }),
        note: '新增成员从加入时开始阅读。添加 AI 前请核对模型和外发权限。',
        action: '添加',
      );
    } catch (e) {
      if (context.mounted) notice(context, explain(e));
    }
  }

  Future<void> policy(BuildContext context, Json current) {
    final agents = rows(current['members']).where((m) => m['kind'] == 'agent');
    return editTeam(
      context,
      api,
      '修改会话设置',
      [
        Field('name', '会话名称', initial: current['name'], required: true),
        Field(
          'allow_model',
          '允许使用 AI 讨论',
          initial: current['allow_model'] == true,
          hint: '模型只接收经 Hub 授权的讨论内容，不授予执行权限。',
        ),
        Field('mode', '发言方式', initial: current['mode'], choices: modes),
        Field(
          'host_id',
          '主持人',
          initial: current['host_id'] ?? '',
          required: true,
          choices: options(agents),
          when: (v) => v['mode'] == 'host',
          hint: agents.isEmpty ? '请先添加一位 AI 成员。' : null,
        ),
        Field(
          'external',
          '外部平台可接收的内容',
          initial: current['external'],
          choices: externalPolicies,
        ),
      ],
      (v) => api.send(
        path,
        method: 'PATCH',
        body: {...v, 'version': current['version']},
      ),
      note: '修改后，正在进行的讨论会中止。降低外发权限会关闭不符合条件的订阅。',
    ).then((_) {});
  }

  Future<void> leave(BuildContext context, Json current, {Json? member}) async {
    final me = member != null && idOf(member) == api.user;
    final close = member == null;
    final location = close
        ? path
        : '$path/members/${member['kind']}/${segment(idOf(member))}';
    final ok = await confirmTeam(
      context,
      api,
      close
          ? '关闭会话？'
          : me
          ? '退出会话？'
          : '移除成员？',
      close
          ? '所有成员都将无法继续阅读，已授权的执行任务独立保留。'
          : '${person(member)} 将失去当前历史与附件访问权限。',
      () =>
          api.send('$location?version=${current['version']}', method: 'DELETE'),
    );
    if (ok != null && context.mounted && (close || me))
      Navigator.of(context).popUntil((r) => r.isFirst);
  }

  @override
  Widget build(BuildContext context) => TeamQuery(
    api,
    () async {
      final latest = await api.get(path);
      if (latest['generation'] != room['generation'])
        throw const TeamError(403);
      return latest;
    },
    (current) {
      final owner = current['owner_id'] == api.user;
      final group = current['kind'] == 'group';
      return TeamList([
        Section(
          labelOf(current),
          [
            ListTile(
              title: const Text('当前可读范围'),
              subtitle: Text(
                '从第 ${current['visible_from']} 条记录开始 · 本次成员代次 ${current['generation']}',
              ),
            ),
            ListTile(
              title: Text('AI · ${modes[current['mode']]}'),
              subtitle: Text(modelPolicy(current)),
            ),
            ListTile(
              title: Text('外部渠道 · ${externalPolicy(current)}'),
              subtitle: ReadableText(
                '${current['project_id'] == null ? '独立会话' : '项目 ${current['project_id']}'}\n会话 ID · ${idOf(current)}',
              ),
            ),
            SwitchListTile(
              title: const Text('置顶会话'),
              value: current['pinned'] == true,
              onChanged: (b) async {
                try {
                  await api.send(
                    '$path/pin',
                    method: 'PUT',
                    body: {'pinned': b},
                  );
                  api.refresh();
                } catch (e) {
                  if (context.mounted) notice(context, explain(e));
                }
              },
            ),
          ],
          actions: [
            if (owner)
              TextButton(
                onPressed: () => policy(context, current),
                child: const Text('修改设置'),
              ),
          ],
        ),
        Section(
          '会话成员',
          [
            for (final member in rows(current['members']))
              ListTile(
                leading: Mark(
                  member['kind'] == 'agent'
                      ? Icons.smart_toy_outlined
                      : Icons.person_outline,
                ),
                title: Text(
                  '${labelOf(member)}${member['kind'] == 'agent'
                      ? ' · AI'
                      : member['guest'] == true
                      ? ' · 访客'
                      : ''}',
                ),
                subtitle: ReadableText(
                  '${idOf(member)}\n从第 ${member['visible_from']} 条记录可见',
                ),
                trailing: owner && group && idOf(member) != api.user
                    ? IconButton(
                        tooltip: '移除成员',
                        icon: const Icon(Icons.person_remove_outlined),
                        onPressed: () =>
                            leave(context, current, member: member),
                      )
                    : null,
              ),
          ],
          actions: [
            if (owner && group) ...[
              TextButton(
                onPressed: () => add(context, current),
                child: const Text('添加成员'),
              ),
              TextButton(
                onPressed: () async {
                  final data = await confirmTeam(
                    context,
                    api,
                    '生成群邀请？',
                    '仅供一位已登录用户加入。有效期一小时。群成员或策略变更后失效。',
                    () => api.post('$path/invites', {
                      'version': current['version'],
                    }),
                    danger: false,
                  );
                  if (data != null && context.mounted)
                    await showSecret(context, '一次性群邀请', data['token']);
                },
                child: const Text('邀请入群'),
              ),
            ],
          ],
        ),
        TextButton.icon(
          icon: const Icon(Icons.logout),
          onPressed: () => leave(
            context,
            current,
            member: owner
                ? null
                : rows(
                    current['members'],
                  ).firstWhere((m) => idOf(m) == api.user),
          ),
          label: Text(owner ? '关闭会话' : '退出会话'),
        ),
      ]);
    },
    onDenied: () => Navigator.of(context).popUntil((r) => r.isFirst),
  );
}
