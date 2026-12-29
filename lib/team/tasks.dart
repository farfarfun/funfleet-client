import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'asset_editor.dart';
import 'common.dart';

const taskActions = {'read': '只读评审', 'write': '生成隔离修改副本'};

List<String> taskAgentOverview(Json snapshot) => [
  '执行角色 · ${person(snapshot)} · v${snapshot['version']}',
  '模型 · ${snapshot['model']}',
  if (rows(snapshot['skills']).isEmpty) '未绑定技能。',
  for (final skill in rows(snapshot['skills']))
    '技能 · ${skillDescription(skill)}',
];

const taskStates = {
  'queued': '排队中',
  'running': '执行中',
  'waiting': '等待审批',
  'stopping': '正在停止',
  'unknown': '结果待核对',
  'completed': '已完成',
  'cancelled': '已取消',
  'failed': '失败',
};

Future<void> openTask(BuildContext context, TeamApi api, String id) =>
    openPage(context, '任务详情', TaskDetails(api, id));

bool restrictedTask(Json task) =>
    task['redacted'] == true || task['reconcile_only'] == true;
bool canResolve(Json task) =>
    task['state'] == 'unknown' && task['can_resolve'] == true;

const _progress = {
  'QUEUED': '等待执行机领取',
  'CLAIMED': '执行机已领取',
  'APPROVAL_REQUIRED': '等待委托人审批',
  'APPROVED': '本次调用已批准',
  'APPROVAL_DENIED': '审批未通过',
  'APPROVAL_EXPIRED': '审批已过期',
  'EXECUTING': '正在执行批准的操作',
  'COMPLETED': '结果已收到',
  'USER_CANCELLED': '委托人已请求取消',
  'RUNNER_CANCELLED': '执行机已取消',
  'RUNNER_FAILED': '执行失败',
  'RUNNER_UNCERTAIN': '执行机无法确认结果',
  'LEASE_LOST': '执行机失联',
  'HUB_RESTART': 'Hub 已重启',
  'STOP_CONFIRMED': '执行机确认停止',
  'TIMEOUT': '超出预算',
  'AUTHORIZATION_CHANGED': '授权已变化',
  'MANUALLY_CHECKED': '已人工核对',
};
String _progressOf(Json task) =>
    _progress[task['progress']] ?? task['progress'] ?? '暂无更新';

String _title(Json item) => restrictedTask(item)
    ? item['reconcile_only'] == true
          ? '仅可核对结果的任务'
          : '来源不可见的任务'
    : item['instruction'] ?? '';

class Tasks extends StatefulWidget {
  const Tasks(this.api, {super.key});
  final TeamApi api;
  @override
  State<Tasks> createState() => _TasksState();
}

class _TasksState extends State<Tasks> {
  String filter = '';
  @override
  Widget build(BuildContext context) {
    final api = widget.api;
    return TeamQuery(api, () => api.get('/tasks'), (data) {
      final tasks = rows(
        data['tasks'],
      ).where((item) => filter == '' || item['state'] == filter);
      return TeamList([
        Section('项目任务', [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(
              spacing: 8,
              children: [
                for (final entry in {'': '全部', ...taskStates}.entries)
                  ChoiceChip(
                    label: Text(entry.value),
                    selected: filter == entry.key,
                    onSelected: (_) => setState(() => filter = entry.key),
                  ),
              ],
            ),
          ),
        ], note: '在项目群的消息菜单中生成建议。只有明确确认后才会排队。此处展示最近 200 条可见任务。'),
        if (tasks.isEmpty) const Blank('暂无匹配的任务。', icon: Icons.task_alt),
        for (final task in tasks)
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              leading: Mark(switch (task['state']) {
                'waiting' => Icons.gpp_maybe_outlined,
                'unknown' => Icons.warning_amber_outlined,
                'completed' => Icons.task_alt,
                _ => Icons.assignment_outlined,
              }),
              title: Text(
                _title(task),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                [
                  taskStates[task['state']],
                  if (!restrictedTask(task)) taskActions[task['action']],
                  '项目 ${shortId(task['project'])}',
                  shortId(idOf(task)),
                ].join(' · '),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => openTask(context, api, idOf(task)),
            ),
          ),
      ]);
    });
  }
}

String operationText(Json operation) => [
  '操作 · ${taskActions[operation['action']] ?? operation['action']}',
  '服务 · ${operation['provider']}',
  '模型 · ${operation['model']}',
  '文件 · ${operation['path']}',
  'Git 提交 · ${operation['head']}',
  '工作区 · ${operation['dirty'] == true ? '有未提交更改' : '干净'}',
  '文件摘要 · ${operation['file_digest']}',
].join('\n');

Json approvalPayload(Json task, bool allow) {
  final approval = task['approval'] as Json;
  return {
    'generation': task['generation'],
    'id': idOf(approval),
    'digest': approval['digest'],
    'allow': allow,
  };
}

class TaskDetails extends StatefulWidget {
  const TaskDetails(this.api, this.id, {super.key});
  final TeamApi api;
  final String id;
  @override
  State<TaskDetails> createState() => _TaskDetailsState();
}

class _TaskDetailsState extends State<TaskDetails> {
  TeamApi get api => widget.api;
  String get path => '/tasks/${segment(widget.id)}';
  bool hasDetails = false;
  Future<Json> load() async {
    final item = await api.get(path);
    if (restrictedTask(item) && hasDetails) {
      // Remove any open review dialog containing the previous source text.
      throw const TeamError(403);
    }
    hasDetails = !restrictedTask(item);
    if (!hasDetails) return {'task': item};
    final rooms = rows((await api.get('/conversations'))['conversations']);
    final project = await api.get('/projects/${segment(item['project'])}');
    return {'task': item, 'rooms': rooms, 'project': project};
  }

  Future<void> approve(Json task, bool allow) async {
    final approval = task['approval'] as Json;
    await confirmTeam(
      context,
      api,
      allow ? '批准一次模型调用？' : '拒绝调用？',
      [
        if (allow) '所选消息正文、角色配置、操作说明和下列文件全文将提交给模型。写入仅生成隔离副本。',
        if (task['agent_snapshot'] is Json)
          ...taskAgentOverview(task['agent_snapshot']),
        operationText(approval['operation']),
        '审批摘要 · ${approval['digest']}',
        '有效期至 ${dateOf(approval['expires'])}',
      ].join('\n\n'),
      () => api.post('$path/approve', approvalPayload(task, allow)),
      action: allow ? '批准一次' : '拒绝',
    );
  }

  Future<void> cancel(Json task) async {
    await confirmTeam(
      context,
      api,
      '取消任务？',
      '执行中的任务需要等待停止回执。已发生的外部操作可能无法撤销。',
      () => api.post('$path/cancel', {'generation': task['generation']}),
      action: '请求取消',
    );
  }

  Future<void> resolve(Json task) async {
    if (!canResolve(task)) return;
    final result = await editTeam(
      context,
      api,
      '核对未知结果',
      const [
        Field(
          'outcome',
          '核对结论',
          required: true,
          choices: {'failed': '已确认失败', 'cancelled': '已确认取消'},
        ),
        Field('checked', '我已核对执行机、模型记录和可能的副作用', initial: false),
      ],
      (v) {
        if (v['checked'] != true) throw const FormatException('请先人工核对执行记录。');
        return api.post('$path/resolve', {
          'generation': task['generation'],
          'outcome': v['outcome'],
        });
      },
      note:
          '任务 ${idOf(task)} · 第 ${task['generation']} 代\n连接中断后可能已有外部操作。未核实前请保持未知状态。提交结论会结束任务，不会重新执行。',
      action: '记录结论',
      danger: true,
    );
    if (result != null && mounted && task['reconcile_only'] == true)
      Navigator.of(context).pop();
  }

  Widget reconciliation(Json task) => Section(
    '等待人工核对',
    const [],
    note: '请核实执行机和模型记录。不会自动重试。',
    actions: [
      if (canResolve(task))
        OutlinedButton(
          onPressed: () => resolve(task),
          child: const Text('核对结果'),
        ),
    ],
  );

  Future<void> publish(Json task, List<Json> rooms) async {
    final groups = rooms.where(
      (r) =>
          r['kind'] == 'group' &&
          (r['project_id'] == null || r['project_id'] == task['project']),
    );
    final preview = await editTeam(
      context,
      api,
      '整理交付摘要',
      [
        Field('room', '接收群', choices: options(groups), required: true),
        const Field(
          'summary',
          '审阅后的摘要',
          lines: 6,
          required: true,
          hint: '请手工撰写对外可见的内容。移除文件路径、工具输出、个人资料和密钥。',
        ),
      ],
      (v) => api.post('$path/preview', v),
      note: '只发布审核后的摘要。不会自动附加执行结果、任务卡片或原始消息。',
      action: '预览发布',
      refresh: false,
    );
    if (preview == null || !mounted) return;
    final audience = rows(preview['members']);
    final result = await confirmTeam(
      context,
      api,
      '发布到「${preview['name']}」？',
      [
        '群 ID · ${preview['room']}',
        '当前成员 · ${audience.length} 位',
        if (audience.any((m) => m['guest'] == true)) '含外部访客',
        for (final member in audience)
          '${member['kind'] == 'agent' ? 'AI · ' : ''}${person(member)}',
        if (preview['external'] != 'off')
          preview['external'] == 'full' ? '该群允许外部平台接收正文。' : '该群允许外部通知。',
        '将发布以下内容\n${preview['summary']}',
        '预览有效期至 ${dateOf(preview['expires'])}。目标或受众变化后需重新预览。',
      ].join('\n\n'),
      () => api.post('$path/publish', {
        'id': idOf(preview),
        'version': preview['version'],
      }),
      action: '确认发布',
    );
    if (result != null && mounted) notice(context, '摘要已发布。');
  }

  @override
  Widget build(BuildContext context) => TeamQuery(api, load, (data) {
    final task = data['task'] as Json;
    if (restrictedTask(task)) {
      return TeamList([
        Section(
          '${taskStates[task['state']]} · 第 ${task['generation']} 代',
          [
            Padding(
              padding: const EdgeInsets.all(16),
              child: ReadableText(
                [
                  '任务 · ${idOf(task)}',
                  '项目 · ${task['project']}',
                  if (task['resource_id'] != null)
                    '资源 ID · ${task['resource_id']}',
                  '进度 · ${_progressOf(task)}',
                ].join('\n'),
              ),
            ),
          ],
          note: '来源不可见，已隐藏执行资料。',
          actions: [
            if (task['reconcile_only'] != true &&
                task['user'] == api.user &&
                const ['queued', 'running', 'waiting'].contains(task['state']))
              OutlinedButton(
                onPressed: () => cancel(task),
                child: const Text('取消任务'),
              ),
          ],
        ),
        if (task['state'] == 'unknown') reconciliation(task),
      ]);
    }
    final project = data['project'] as Json;
    final rooms = rows(data['rooms']);
    final names = options(rooms);
    final members = options(rows(project['members']));
    final agents = options(
      rows(rooms.where((r) => idOf(r) == task['room']).firstOrNull?['members']),
    );
    final state = task['state'];
    final mine = task['user'] == api.user;
    final approval = task['approval'] as Json?;
    final resource = task['resource'] as Json?;
    final snapshot = task['agent_snapshot'] as Json?;
    return TeamList([
      Section(
        '${taskStates[state]} · 第 ${task['generation']} 代',
        [
          ListTile(
            title: ReadableText(_title(task)),
            subtitle: ReadableText(
              [
                '任务 · ${idOf(task)}',
                '项目 · ${person(project)}',
                '委托人 · ${members[task['user']] ?? task['user']}',
                if (snapshot == null)
                  '执行角色 · ${agents[task['agent']] ?? task['agent']}',
                '来源 · ${names[task['room']] ?? task['room']}',
                '接收群 · ${names[task['recipient']] ?? task['recipient']}',
                '范围 · ${taskActions[task['action']]} · ${task['budget']} 秒',
                if (resource != null) ...[
                  '执行机 · ${resource['machine']}',
                  '仓库 · ${resource['root']}',
                  '文件 · ${task['path']}',
                ],
                '进度 · ${_progressOf(task)}',
              ].join('\n'),
            ),
          ),
        ],
        actions: [
          if (mine && const ['queued', 'running', 'waiting'].contains(state))
            OutlinedButton(
              onPressed: () => cancel(task),
              child: const Text('取消任务'),
            ),
        ],
      ),
      if (snapshot != null)
        Section('委托时的角色与技能', [
          Padding(
            padding: const EdgeInsets.all(16),
            child: ReadableText(taskAgentOverview(snapshot).join('\n')),
          ),
        ]),
      if (state == 'unknown') reconciliation(task),
      if (mine && state == 'waiting' && approval != null)
        Section(
          '待审批的模型调用',
          [
            Padding(
              padding: const EdgeInsets.all(16),
              child: ReadableText(
                '${operationText(approval['operation'])}\n审批摘要 · ${approval['digest']}',
              ),
            ),
          ],
          note: '仅限本次操作，有效期至 ${dateOf(approval['expires'])}。',
          actions: [
            OutlinedButton(
              onPressed: () => approve(task, false),
              child: const Text('拒绝'),
            ),
            FilledButton(
              onPressed: () => approve(task, true),
              child: const Text('核对并批准'),
            ),
          ],
        ),
      if (task['result'] != null)
        Section(
          '执行结果',
          [
            Padding(
              padding: const EdgeInsets.all(16),
              child: ReadableText(task['result']),
            ),
          ],
          actions: [
            if (state == 'completed' && mine)
              FilledButton.icon(
                onPressed: () => publish(task, rooms),
                icon: const Icon(Icons.outbox_outlined),
                label: const Text('审阅并发布摘要'),
              ),
          ],
        ),
      if (rows(task['sources']).isNotEmpty)
        Section('来源消息', [
          for (final source in rows(task['sources']))
            ListTile(
              title: Text(
                '#${source['seq']} · v${source['version']} · ${agents[source['author_id']] ?? source['author_id']}',
              ),
              subtitle: ReadableText(source['text']),
            ),
        ]),
    ]);
  }, onDenied: () => Navigator.of(context).popUntil((r) => r.isFirst));
}
