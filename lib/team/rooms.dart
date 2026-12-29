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

String roomProject(Json room) {
  if (!isProjectRoom(room)) return '独立会话';
  if (room['project_name'] is String) return '项目 · ${room['project_name']}';
  return room['project_id'] == null ? '项目群' : '项目 · ${room['project_id']}';
}

String invitationDetails(Json invitation) => [
  if (invitation['inviter'] is Json) '邀请人 · ${person(invitation['inviter'])}',
  roomProject(invitation),
  '从入群后的第 ${invitation['visible_from']} 条记录开始可见。',
  modelPolicy(invitation),
  '外部渠道 · ${externalPolicy(invitation)}',
  '有效期至 ${dateOf(invitation['expires'])}',
].join('\n');

Future<List<Json>> candidates(TeamApi api, {Json? room}) async {
  final members = rows(room?['members']);
  final people = await conversationContacts(api);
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

Map<String, String> memberChoices(
  List<Json> people,
  Json form, {
  bool invitations = true,
}) {
  final project = form['project_id'];
  bool allowed(Json m) {
    if (m['kind'] == 'user') {
      if (form['kind'] == 'direct') return true;
      return invitations &&
          (project == null ||
              project == '' ||
              (m['projects'] is List && m['projects'].contains(project)));
    }
    return switch (m['scope']) {
      'space' => true,
      'personal' => form['kind'] == 'direct',
      'project' =>
        form['kind'] == 'group' && project != null && m['project_id'] == project,
      _ => false,
    };
  }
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

Json roomInput(Json form, String user) {
  final direct = form['kind'] == 'direct';
  final selected = <String>{
    ...List<String>.from(form['members'] ?? []),
    if ((form['user'] ?? '') != '') 'user:${form['user']}',
  };
  if (selected.contains('user:$user')) {
    throw const FormatException('无需重复添加自己。');
  }
  if (direct && selected.length != 1) {
    throw const FormatException('单聊需要且只能指定一位成员。');
  }
  final participants = selected.map(memberRef).toList();
  final invitees = [
    if (!direct)
      for (final m in participants)
        if (m['kind'] == 'user') idOf(m),
  ];
  return {
    'kind': form['kind'],
    'name': form['name'],
    'allow_model': form['allow_model'],
    if (!direct && (form['project_id'] ?? '') != '')
      'project_id': form['project_id'],
    'members': [
      for (final m in participants)
        if (direct || m['kind'] == 'agent') m,
    ],
    if (invitees.isNotEmpty) 'invitees': invitees,
  };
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
  Future<void> create(bool invitations) async {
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
              '选择成员',
              multiple: true,
              choicesFor: (v) =>
                  memberChoices(people, v, invitations: invitations),
              searchText: {
                for (final m in people) '${m['kind']}:${idOf(m)}': idOf(m),
              },
              searchLabel: '按名称或完整 ID 搜索成员',
              hint: invitations
                  ? '单聊选择一位成员。群聊中的 AI 直接加入，真人需确认邀请。'
                  : '单聊选择一位成员。群聊创建后可使用群邀请码邀请真人。',
            ),
          Field(
            'user',
            '补充用户 ID',
            when: (v) => invitations || v['kind'] == 'direct',
            hint: '可填同空间成员的完整 ID。项目外用户接受邀请后仅以群访客身份加入。',
          ),
          const Field(
            'allow_model',
            '允许使用 AI 讨论',
            initial: false,
            hint: '仅在授权后将共享内容发送给模型。',
          ),
        ],
        (v) => api.post('/conversations', roomInput(v, api.user)),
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
      invitationDetails(preview),
      () => api.post('/conversations/invites/accept', {
        'token': preview['token'],
      }),
      action: '加入群聊',
      danger: false,
    );
    if (mounted && room != null) openRoom(room);
  }

  Future<void> respond(Json invitation, bool accept) async {
    final result = await confirmTeam(
      context,
      api,
      '${accept ? '加入' : '拒绝加入'}「${labelOf(invitation)}」？',
      invitationDetails(invitation),
      () => api.post('/conversations/invites/respond', {
        'invitation_id': invitation['invitation_id'],
        'accept': accept,
      }),
      action: accept ? '加入群聊' : '确认拒绝',
      danger: !accept,
    );
    if (mounted && result != null && accept) openRoom(result);
  }

  Widget pendingInvite(Json invitation) => Card(
    key: ValueKey(invitation['invitation_id']),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '邀请你加入「${labelOf(invitation)}」',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Text('${person(invitation['inviter'])} · ${roomProject(invitation)}'),
          Text('有效期至 ${dateOf(invitation['expires'])}'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: () => respond(invitation, true),
                child: const Text('查看并加入'),
              ),
              TextButton(
                onPressed: () => respond(invitation, false),
                child: const Text('拒绝邀请'),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  void openRoom(Json room) => openPage(context, labelOf(room), Chat(api, room));

  @override
  Widget build(
    BuildContext context,
  ) => TeamQuery(api, () => api.get('/conversations'), (data) {
    final pending = rows(data['invitations'])
        .where((r) => labelOf(r).toLowerCase().contains(filter.toLowerCase()))
        .toList();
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
                          onPressed: working
                              ? null
                              : () => create(data['invitations'] is List),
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
              child: rooms.isEmpty && pending.isEmpty
                  ? Blank(
                      filter.isEmpty ? '还没有会话。加入群聊或发起第一场讨论。' : '没有匹配的会话。',
                      icon: Icons.forum_outlined,
                    )
                  : ListView.builder(
                      itemCount: pending.length + rooms.length,
                      itemBuilder: (_, index) {
                        if (index < pending.length) {
                          return pendingInvite(pending[index]);
                        }
                        final r = rooms[index - pending.length];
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
                            '${isProjectRoom(r) ? ' · ${roomProject(r)}' : ''} · ${shortId(idOf(r))}',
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

Map<String, String> roomAgents(Json room) => options(availableRoomAgents(room));

bool _moreExternal(Json current, String next) {
  const rank = {'off': 0, 'notice': 1, 'full': 2};
  return (rank[next] ?? 0) > (rank[current['external']] ?? 0);
}

List<Field> roomPolicyFields(Json current) {
  final agents = roomAgents(current);
  return [
    Field('name', '会话名称', initial: current['name'], required: true),
    Field(
      'allow_model',
      '允许使用 AI 讨论',
      initial: current['allow_model'] == true,
      hint: '模型只接收经 Hub 授权的讨论内容，不授予执行权限。',
    ),
    if (current['allow_model'] != true)
      Field(
        'confirm_model',
        '确认允许模型接收新的讨论内容',
        initial: false,
        when: (v) => v['allow_model'] == true,
      ),
    Field(
      'mode',
      '发言方式',
      initial: agents.isEmpty ? 'mention' : current['mode'],
      choices: agents.isEmpty ? {'mention': modes['mention']!} : modes,
      required: true,
      hint: agents.isEmpty
          ? '尚无可见 AI，保存时仅允许明确提及。请先添加 AI，再设置主持或主动参与。'
          : '主动参与仍受 AI 角色自身设置、项目权限和讨论预算限制。',
    ),
    if (agents.isNotEmpty)
      Field(
        'host_id',
        '主持人',
        initial: current['host_id'] ?? '',
        required: true,
        choices: agents,
        when: (v) => v['mode'] == 'host',
      ),
    Field(
      'external',
      '外部平台可接收的内容',
      initial: current['external'],
      choices: externalPolicies,
      required: true,
    ),
    for (final level in ['notice', 'full'])
      if (_moreExternal(current, level))
        Field(
          'confirm_external:$level',
          level == 'notice' ? '确认可向外部平台发送提醒' : '确认可向外部平台发送消息正文',
          initial: false,
          when: (v) => v['external'] == level,
          hint: '成员仍需单独授权订阅，已送达外部平台的内容可能无法收回。',
        ),
  ];
}

Json roomPolicyInput(Json current, Json values) {
  final agents = roomAgents(current);
  final mode = values['mode'];
  final external = values['external'];
  if (!modes.containsKey(mode) ||
      (agents.isEmpty && mode != 'mention') ||
      (mode == 'host' && !agents.containsKey(values['host_id']))) {
    throw const FormatException('请重新核对发言方式和 AI 主持人。');
  }
  if (current['allow_model'] != true &&
      values['allow_model'] == true &&
      values['confirm_model'] != true) {
    throw const FormatException('请确认允许模型接收新的讨论内容。');
  }
  if (!externalPolicies.containsKey(external) ||
      (_moreExternal(current, external) &&
          values['confirm_external:$external'] != true)) {
    throw const FormatException('请核对并确认放宽后的外部发送权限。');
  }
  return {
    'version': current['version'],
    'name': values['name'],
    'allow_model': values['allow_model'],
    'mode': mode,
    if (mode == 'host') 'host_id': values['host_id'],
    'external': external,
  };
}

class RoomSettings extends StatelessWidget {
  const RoomSettings(this.api, this.room, {super.key});
  final TeamApi api;
  final Json room;
  String get path => roomPath(room);

  Future<void> add(BuildContext context, Json current) async {
    try {
      final invites = current.containsKey('project_bound');
      final choices = memberChoices(
        await candidates(api, room: current),
        current,
        invitations: invites,
      );
      if (!context.mounted) return;
      if (!invites && choices.isEmpty) {
        notice(context, '请使用群邀请码邀请成员。');
        return;
      }
      final data = await editTeam(
        context,
        api,
        '添加会话成员',
        [
          if (choices.isNotEmpty)
            Field(
              'member',
              '选择已有成员',
              required: !invites,
              choices: {if (invites) '': '按用户 ID 邀请', ...choices},
            ),
          if (invites)
            Field(
              'user',
              '用户 ID',
              required: true,
              when: (v) => (v['member'] ?? '') == '',
              hint: isProjectRoom(current)
                  ? '项目外用户接受邀请后仅以群访客身份加入。'
                  : '请输入同一空间的完整用户 ID。',
            ),
        ],
        (v) {
          final target = memberRef(
            v['user'] == null ? v['member'] : 'user:${v['user']}',
          );
          if (target['kind'] == 'user') {
            if (rows(current['members']).any((m) => idOf(m) == idOf(target))) {
              throw const FormatException('该用户已经在群内。');
            }
            return api.post('$path/invites', {
              'version': current['version'],
              'user': idOf(target),
            });
          }
          return api.post('$path/members', {
            'version': current['version'],
            ...target,
          });
        },
        note: invites
            ? '真人接受邀请后入群，AI 直接加入。新成员仅能阅读加入后的记录。'
            : '真人请使用群邀请码加入。此处仅能添加 AI。',
        action: '确认',
      );
      if (data != null && context.mounted) {
        notice(context, data['members'] is List ? '已添加 AI。' : '邀请已发出，等待对方确认。');
      }
    } catch (e) {
      if (context.mounted) notice(context, explain(e));
    }
  }

  Future<void> transfer(BuildContext context, Json current) async {
    final eligible = rows(current['members']).where(
      (m) =>
          m['kind'] == 'user' &&
          idOf(m) != api.user &&
          m['guest'] != true &&
          m['eligible_owner'] == true,
    );
    if (eligible.isEmpty) {
      notice(
        context,
        isProjectRoom(current)
            ? '请先邀请项目所有者或管理员入群。'
            : '请先邀请一位正式用户入群。',
      );
      return;
    }
    final result = await editTeam(
      context,
      api,
      '转让群主',
      [Field('user', '新群主', choices: options(eligible), required: true)],
      (v) => api.post('$path/transfer', {
        'version': current['version'],
        'user': v['user'],
      }),
      note: '转让后你将作为普通群成员留在群内，可随时退出。新群主将管理成员、讨论策略和外发渠道。',
      action: '确认转让',
      danger: true,
    );
    if (result != null && context.mounted) notice(context, '已转让群主。');
  }

  Widget sentInvitations(BuildContext context, Json current) => TeamQuery(
    api,
    () => api.get('$path/invites'),
    (data) {
      final invites = rows(data['invitations']);
      if (invites.isEmpty) return const SizedBox.shrink();
      return Section('待确认的邀请', [
        for (final invitation in invites)
          ListTile(
            title: Text(
              invitation['user'] == null
                  ? '一次性群邀请码'
                  : '${invitation['name'] ?? '用户'} · ${shortId(invitation['user'])}',
            ),
            subtitle: Text('有效期至 ${dateOf(invitation['expires'])}'),
            trailing: IconButton(
              tooltip: '撤回邀请',
              icon: const Icon(Icons.cancel_outlined),
              onPressed: () => confirmTeam(
                context,
                api,
                '撤回邀请？',
                '此邀请将立即失效。已经加入的成员不受影响。',
                () => api.send(
                  '$path/invites/${segment(invitation['invitation_id'])}?version=${current['version']}',
                  method: 'DELETE',
                ),
                action: '确认撤回',
              ),
            ),
          ),
      ]);
    },
  );

  Future<void> policy(BuildContext context, Json current) async {
    await editTeam(
      context,
      api,
      '修改会话设置',
      roomPolicyFields(current),
      (v) => api.send(path, method: 'PATCH', body: roomPolicyInput(current, v)),
      note: '保存后正在进行的讨论将停止。放宽模型或外发权限后，旧消息不再自动进入模型。降低外发权限会关闭渠道订阅。',
    );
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
      close || current['kind'] == 'direct'
          ? '关闭会话？'
          : me
          ? '退出会话？'
          : '移除成员？',
      current['kind'] == 'direct'
          ? '关闭单聊后，双方都无法继续阅读历史和附件。'
          : close
          ? '所有成员都将无法继续阅读，已授权的执行任务独立保留。如需保留群聊，请先转让群主。'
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
      final guests = hasRoomGuests(current);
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
              subtitle: Text([
                modelPolicy(current),
                if (guests && current['allow_model'] == true)
                  '本群有访客。所有人都只能使用对访客开放的角色，讨论不加载内部人格、职业、技能或记忆。',
                if (current['allow_model'] == true && current['can_discuss'] == false)
                  '当前身份或模型配置暂不允许发起 AI 讨论。',
                if (current['internal'] == true &&
                    current['allow_model'] == true &&
                    current['can_execute'] == false)
                  '当前项目未开放模型任务执行。',
                if (current['mode'] == 'host')
                  '主持人 · ${roomAgents(current)[current['host_id']] ?? '当前不可见'}',
              ].join('\n')),
            ),
            ListTile(
              title: Text('外部渠道 · ${externalPolicy(current)}'),
              subtitle: ReadableText(
                '${roomProject(current)}\n会话 ID · ${idOf(current)}',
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
                      ? guests && member['guest_ready'] != true
                            ? ' · AI · 本群不可用'
                            : ' · AI'
                      : group && idOf(member) == current['owner_id']
                      ? ' · 群主'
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
                    current.containsKey('project_bound')
                        ? api.manager
                              ? '仅限一人使用，有效期一小时。新用户可凭此码登录，在消息页确认入群。'
                              : '仅限一位现有空间成员使用，有效期一小时。'
                        : '仅供一位已登录用户加入。有效期一小时。群成员或策略变更后失效。',
                    () => api.post('$path/invites', {
                      'version': current['version'],
                    }),
                    danger: false,
                  );
                  if (data != null && context.mounted)
                    await showSecret(context, '一次性群邀请', data['token']);
                },
                child: const Text('生成群邀请码'),
              ),
              if (current.containsKey('project_bound'))
                TextButton(
                  onPressed: () => transfer(context, current),
                  child: const Text('转让群主'),
                ),
            ],
          ],
        ),
        if (owner && group && current.containsKey('project_bound'))
          sentInvitations(context, current),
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
          label: Text(owner || !group ? '关闭会话' : '退出会话'),
        ),
      ]);
    },
    onDenied: () => Navigator.of(context).popUntil((r) => r.isFirst),
  );
}
