import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'common.dart';
import 'legacy.dart';
import 'project_agents.dart';

Future<void> invite(BuildContext context, TeamApi api, {Json? project}) async {
  final result = await editTeam(
    context,
    api,
    '创建邀请',
    [
      Field(
        'role',
        '授予角色',
        initial: project == null ? 'member' : 'viewer',
        choices: project == null
            ? {
                'member': '成员',
                'guest': '访客',
                if (api.me['role'] == 'owner') 'admin': '管理员',
              }
            : {
                'viewer': '只读成员',
                'developer': '开发成员',
                if (project['role'] == 'owner') 'admin': '项目管理员',
              },
      ),
      const Field(
        'ttl',
        '有效期',
        initial: '3600',
        choices: {'900': '15 分钟', '3600': '1 小时', '86400': '24 小时'},
      ),
      const Field(
        'uses',
        '可使用次数',
        initial: '1',
        choices: {'1': '一次', '3': '三次', '5': '五次'},
      ),
    ],
    (v) => api.post('/invitations', {
      if (project != null) 'project': idOf(project),
      'role': v['role'],
      'ttl': int.parse(v['ttl']),
      'uses': int.parse(v['uses']),
    }),
    note: project == null
        ? '用于加入当前空间。'
        : api.manager
        ? '加入项目「${labelOf(project)}」。新用户和空间访客将成为空间正式成员。'
        : '加入项目「${labelOf(project)}」。仅限当前空间的正式成员使用。',
    action: '生成邀请',
  );
  if (context.mounted &&
      result != null &&
      ModalRoute.of(context)?.isActive == true) {
    await showSecret(
      context,
      '邀请码 · ${dateOf(result['expires'])} 到期',
      result['invite'],
    );
  }
}

class Account extends StatelessWidget {
  const Account(this.api, this.reset, this.reauthenticate, {super.key});
  final TeamApi api;
  final void Function([String?]) reset;
  final VoidCallback? reauthenticate;

  Future<void> logout(
    BuildContext context, {
    Json? device,
    bool all = false,
  }) async {
    final current = all || device == null || device['current'] == true;
    final result = await confirmTeam(
      context,
      api,
      all
          ? '退出所有设备？'
          : current
          ? '退出当前设备？'
          : '退出此设备？',
      all ? '此账号的所有 FunFleet 会话都将失效。' : '仅撤销所选设备的 FunFleet 会话，其他登录保持不变。',
      () => api.post('/auth/logout', {
        if (all) 'all': true,
        if (device != null) 'session': idOf(device),
      }),
      action: '确认退出',
    );
    if (result != null && current && !api.closed) reset();
  }

  @override
  Widget build(BuildContext context) {
    final me = api.me;
    return TeamQuery(
      api,
      () async => {
        ...await api.get('/devices'),
        if (api.manager) ...await api.get('/members'),
        ...await api.get('/invitations'),
      },
      (data) {
        final members = rows(data['members']);
        final invitations = rows(data['invitations']);
        return TeamList([
          Section('我的账号', [
            ListTile(
              leading: const Mark(Icons.person_outline),
              title: Text(labelOf(me)),
              subtitle: ReadableText(
                '${roleName(me)} · ${idOf(me)}\n当前会话至 ${dateOf(me['expires_at'])}',
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.key_outlined),
                    label: const Text('接受邀请'),
                    onPressed: () => editTeam(
                      context,
                      api,
                      '接受邀请',
                      const [
                        Field('invite', '邀请码', secret: true, required: true),
                      ],
                      (v) => api.post('/invitations/accept', v),
                      action: '加入',
                    ),
                  ),
                  if (!api.guest)
                    TextButton(
                      onPressed: () =>
                          openPage(context, '个人历史', LegacyHistory(api)),
                      child: const Text('个人历史'),
                    ),
                  if (me['space'] == 'default' && me['role'] == 'owner')
                    TextButton(
                      onPressed: () => editTeam(
                        context,
                        api,
                        '创建空间',
                        const [Field('name', '空间名称', required: true)],
                        (v) => api.post('/spaces', v),
                        action: '创建',
                      ),
                      child: const Text('创建空间'),
                    ),
                  if (api.manager)
                    TextButton(
                      onPressed: () => openPage(
                        context,
                        '审计记录',
                        TeamQuery(api, () => api.get('/audit'), (data) {
                          final events = rows(data['events']);
                          if (events.isEmpty) return const Blank('此空间暂无审计记录。');
                          return TeamList([
                            for (final event in events)
                              ListTile(
                                title: Text(
                                  '${event['action']} · ${dateOf(event['created'])}',
                                ),
                                subtitle: ReadableText(
                                  '操作者 ${event['user']}\n对象 ${event['target']}',
                                ),
                              ),
                          ]);
                        }),
                      ),
                      child: const Text('审计记录'),
                    ),
                  TextButton(
                    onPressed: reauthenticate,
                    child: Text(reauthenticate == null ? '正在前往认证…' : '重新认证'),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.logout),
                    label: const Text('退出登录'),
                    onPressed: () => logout(context),
                  ),
                ],
              ),
            ),
          ]),
          Section(
            '登录设备',
            [
              for (final d in rows(data['devices']))
                ListTile(
                  leading: const Icon(Icons.devices_outlined),
                  title: Text(
                    '${d['device'] ?? '浏览器'}${d['current'] == true ? ' · 当前设备' : ''}',
                  ),
                  subtitle: Text(
                    '${dateOf(d['created'])} 登录\n${dateOf(d['expires'])} 到期',
                  ),
                  trailing: IconButton(
                    tooltip: '撤销设备会话',
                    icon: const Icon(Icons.logout),
                    onPressed: () => logout(context, device: d),
                  ),
                ),
            ],
            actions: [
              TextButton(
                onPressed: () => logout(context, all: true),
                child: const Text('退出所有设备'),
              ),
            ],
          ),
          if (api.manager) ...[
            Section(
              '空间成员',
              [
                for (final m in members)
                  ListTile(
                    leading: const Icon(Icons.person_outline),
                    title: Text(labelOf(m)),
                    subtitle: ReadableText('${roleName(m)} · ${idOf(m)}'),
                    trailing: idOf(m) == api.user || m['role'] == 'owner'
                        ? null
                        : TextButton(
                            onPressed: () => confirmTeam(
                              context,
                              api,
                              m['enabled'] == true ? '停用成员？' : '恢复成员？',
                              '${person(m)}\n停用后将失去当前访问资格。',
                              () => api.post(
                                '/members/${segment(idOf(m))}/status',
                                {'enabled': m['enabled'] != true},
                              ),
                            ),
                            child: Text(m['enabled'] == true ? '停用' : '恢复'),
                          ),
                  ),
              ],
              actions: [
                FilledButton.icon(
                  onPressed: () => invite(context, api),
                  icon: const Icon(Icons.person_add_outlined),
                  label: const Text('邀请成员'),
                ),
              ],
            ),
          ],
          if (api.manager || invitations.isNotEmpty)
            Section('邀请记录', [
              for (final item in invitations)
                ListTile(
                  title: Text(
                    '${item['project'] == null ? '空间' : '项目'} · ${roleName(item)} · ${shortId(idOf(item))}',
                  ),
                  subtitle: Text(
                    item['revoked'] == true
                        ? '已撤回'
                        : '余 ${item['remaining']} 次 · ${dateOf(item['expires'])} 到期',
                  ),
                  trailing: item['revoked'] == true
                      ? null
                      : TextButton(
                          child: const Text('撤回'),
                          onPressed: () => confirmTeam(
                            context,
                            api,
                            '撤回邀请？',
                            '未用完的邀请将立即失效。',
                            () => api.post(
                              '/invitations/${segment(idOf(item))}/revoke',
                            ),
                          ),
                        ),
                ),
            ], note: invitations.isEmpty ? '尚未创建邀请。' : null),
        ]);
      },
    );
  }
}

class Projects extends StatelessWidget {
  const Projects(this.api, {super.key});
  final TeamApi api;
  @override
  Widget build(
    BuildContext context,
  ) => TeamQuery(api, () => api.get('/projects'), (data) {
    final projects = rows(data['projects']);
    return TeamList([
      Section(
        '我的项目',
        [
          if (projects.isEmpty)
            const Blank('暂无可见项目。可在账号页接受邀请。', icon: Icons.folder_open_outlined),
          for (final project in projects)
            ListTile(
              leading: const Mark(Icons.folder_outlined),
              title: Text(labelOf(project)),
              subtitle: Text(
                '${roleName(project)} · ${shortId(idOf(project))}',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () =>
                  openPage(context, '项目详情', ProjectDetails(api, idOf(project))),
            ),
        ],
        note: '在项目中分配成员权限，登记可供执行的仓库和机器。',
        actions: [
          if (!api.guest)
            FilledButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('新建项目'),
              onPressed: () => editTeam(
                context,
                api,
                '新建项目',
                const [Field('name', '项目名称', required: true)],
                (v) => api.post('/projects', v),
                action: '创建',
              ),
            ),
        ],
      ),
    ]);
  });
}

class ProjectDetails extends StatefulWidget {
  const ProjectDetails(this.api, this.id, {super.key});
  final TeamApi api;
  final String id;
  @override
  State<ProjectDetails> createState() => _ProjectDetailsState();
}

class _ProjectDetailsState extends State<ProjectDetails> {
  TeamApi get api => widget.api;
  String get id => widget.id;
  String get path => '/projects/${segment(id)}';
  String? role;
  bool revoked = false;

  Future<Json> load() async {
    final next = await api.get(path);
    // A project can remain readable after losing management or resource
    // access. Close any open invitation, credential or edit dialog as well.
    const ranks = {'owner': 3, 'admin': 2, 'developer': 1, 'viewer': 0};
    if (revoked || (ranks[next['role']] ?? -1) < (ranks[role] ?? -1)) {
      throw const TeamError(403);
    }
    role = next['role'];
    return next;
  }

  void revoke() {
    if (!mounted || revoked) return;
    revoked = true;
    Navigator.of(context).popUntil((route) => route.isFirst);
    api.refresh();
  }

  Future<void> editMember(
    BuildContext context,
    Json project, [
    Json? member,
  ]) async {
    final roles = {
      'developer': '开发成员',
      'viewer': '只读成员',
      if (project['role'] == 'owner') 'admin': '项目管理员',
    };
    final existing = rows(project['members']);
    Map<String, String>? users;
    if (member == null) {
      try {
        final list = await conversationContacts(api);
        users = options(
          list.where(
            (m) =>
                m['enabled'] != false &&
                m['role'] != 'guest' &&
                !existing.any((e) => idOf(e) == idOf(m)),
          ),
        );
        if (users.isEmpty) users = null;
      } catch (e) {
        if (context.mounted) notice(context, explain(e));
        return;
      }
    }
    if (!context.mounted || revoked) return;
    await editTeam(
      context,
      api,
      member == null ? '添加项目成员' : '调整成员权限',
      [
        if (member == null) ...[
          if (users != null)
            Field(
              'contact',
              '选择成员',
              choices: {'': '按用户 ID 添加', ...users},
            ),
          Field(
            'user',
            '用户 ID',
            required: true,
            when: (v) => (v['contact'] ?? '') == '',
            hint: '请输入同空间正式成员的完整 ID。',
          ),
        ],
        Field(
          'role',
          '项目角色',
          initial: member?['role'] ?? 'viewer',
          choices: {...roles, if (member != null) 'remove': '移出项目'},
        ),
      ],
      (values) {
        final user = member == null
            ? values['user'] ?? values['contact']
            : idOf(member);
        if (member == null && existing.any((m) => idOf(m) == user)) {
          throw const FormatException('该用户已在项目中，请在成员列表调整权限。');
        }
        return change(project, 'members', {'user': user, 'role': values['role']});
      },
      note: member == null
          ? '添加成员不会自动将其加入项目群。'
          : '${person(member)}\n降权或移出前请先交接该成员管理的项目群。',
    );
  }

  Future<Json> change(Json project, String action, [Json body = const {}]) async {
    try {
      return await api.post('$path/$action', {
        ...body,
        if (project['can_archive'] is bool && project['version'] is int)
          'version': project['version'],
      });
    } on TeamError catch (e) {
      if (e.status != 409) rethrow;
      api.refresh();
      throw FormatException(
        action == 'archive'
            ? '项目已变化。请核对未关闭的群聊和未结束的任务后再试。'
            : '请刷新项目资料。如成员仍是项目群群主，请先转让群主或关闭该群。',
      );
    }
  }

  Future<void> endMembership(Json project, {required bool archive}) async {
    final result = await confirmTeam(
      context,
      api,
      '${archive ? '归档' : '退出'}项目「${labelOf(project)}」？',
      archive
          ? '所有成员将失去项目访问权。现有邀请、执行资源和项目专属的 AI 授权将失效。历史记录保留，无法通过应用恢复。'
          : '退出后无法继续访问项目、资源和凭项目成员资格加入的群聊。独立的群访客资格保留。请先交接你管理的项目群。',
      () => change(project, archive ? 'archive' : 'leave'),
      action: archive ? '确认归档' : '确认退出',
    );
    if (result != null && mounted && !api.closed) revoke();
  }

  Widget membership(Json project) {
    final owner = project['role'] == 'owner';
    final blockers = project['archive_blockers'] as List? ?? const [];
    final ready = project['can_archive'] == true && blockers.isEmpty;
    final note = [
      if (owner) '如需退出项目，请先转移所有权。',
      if (owner && blockers.contains('rooms')) '请先关闭所有项目群。',
      if (owner && blockers.contains('tasks')) '请先结束执行中的任务并核对未知结果。',
      if (owner && ready) '归档后所有成员失去访问权，无法通过应用恢复。',
      if (!owner) '退出前请先交接你管理的项目群。退出项目不会退出空间。',
    ];
    return Section(
      owner ? '归档管理' : '项目身份',
      const [],
      note: note.join('\n'),
      actions: [
        TextButton.icon(
          icon: Icon(owner ? Icons.archive_outlined : Icons.logout),
          label: Text(owner ? '归档项目' : '退出项目'),
          onPressed: owner && !ready
              ? null
              : () => endMembership(project, archive: owner),
        ),
      ],
    );
  }

  Future<void> resource(BuildContext context) async {
    final result = await editTeam(
      context,
      api,
      '登记资源',
      const [
        Field('machine', '执行机名称', required: true),
        Field('root', '授权仓库的绝对路径', required: true),
        Field(
          'actions',
          '允许的操作',
          choices: {'read': '读取', 'write': '隔离写入'},
          multiple: true,
          required: true,
          initial: ['read'],
        ),
      ],
      (values) => api.post('$path/resources', values),
      note: '请使用独立执行环境。登记资源不会启动 Runner 或创建任务。',
      action: '登记',
    );
    if (context.mounted && !revoked && result != null)
      await showSecret(context, 'Runner 专用凭据', result['token']);
  }

  @override
  Widget build(BuildContext context) => TeamQuery(api, load, (project) {
    final members = rows(project['members']);
    final resources = rows(project['resources']);
    final manager = const ['owner', 'admin'].contains(project['role']);
    return TeamList([
      Section(
        labelOf(project),
        const [],
        note: '${roleName(project)} · $id',
        actions: [
          if (project['can_archive'] is bool &&
              (manager || project['role'] == 'developer'))
            OutlinedButton.icon(
              onPressed: () => openPage(
                context,
                '项目 AI 权限',
                ProjectAgents(api, project),
              ),
              icon: const Icon(Icons.smart_toy_outlined),
              label: const Text('项目 AI 权限'),
            ),
          if (manager)
            OutlinedButton.icon(
              onPressed: () => invite(context, api, project: project),
              icon: const Icon(Icons.person_add_alt_outlined),
              label: const Text('邀请加入'),
            ),
          if (project['role'] == 'owner' && members.length > 1)
            TextButton(
              onPressed: () => editTeam(
                context,
                api,
                '转移项目所有权',
                [
                  Field(
                    'user',
                    '新所有者',
                    required: true,
                    choices: options(
                      members.where((m) => idOf(m) != api.user && m['enabled'] != false),
                    ),
                  ),
                ],
                (v) => api.post('$path/transfer', {
                  ...v,
                  'version': project['version'],
                }),
                note: '新所有者可管理全部成员与资源。此操作可能需要重新认证。',
                action: '确认转移',
                danger: true,
              ),
              child: const Text('转移所有权'),
            ),
        ],
      ),
      Section(
        '项目成员',
        [
          for (final m in members)
            ListTile(
              title: Text(labelOf(m)),
              subtitle: ReadableText('${roleName(m)} · ${idOf(m)}'),
              leading: const Icon(Icons.person_outline),
              trailing:
                  manager &&
                      idOf(m) != api.user &&
                      m['role'] != 'owner' &&
                      (m['role'] != 'admin' || project['role'] == 'owner')
                  ? IconButton(
                      icon: const Icon(Icons.edit_outlined),
                      tooltip: '调整成员权限',
                      onPressed: () => editMember(context, project, m),
                    )
                  : null,
            ),
        ],
        actions: [
          if (manager)
            TextButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('添加成员'),
              onPressed: () => editMember(context, project),
            ),
        ],
      ),
      Section(
        '执行资源',
        [
          for (final r in resources)
            ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: Text(
                '${r['machine']} · ${r['enabled'] == true ? '可用' : '已撤销'}',
              ),
              subtitle: ReadableText(
                '${r['root']}\n${(r['actions'] as List).join(' · ')}',
              ),
              trailing: manager && r['enabled'] == true
                  ? IconButton(
                      icon: const Icon(Icons.link_off),
                      tooltip: '撤销资源',
                      onPressed: () => confirmTeam(
                        context,
                        api,
                        '撤销资源？',
                        '执行机将不能继续领取该资源的新任务。',
                        () => api.post(
                          '$path/resources/${segment(idOf(r))}/revoke',
                        ),
                      ),
                    )
                  : null,
            ),
        ],
        note: resources.isEmpty ? '暂无可见的执行资源。' : null,
        actions: [
          if (manager)
            TextButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('登记资源'),
              onPressed: () => resource(context),
            ),
        ],
      ),
      if (project['can_archive'] is bool) membership(project),
    ]);
  }, onDenied: revoke);
}
