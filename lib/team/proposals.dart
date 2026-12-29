import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'api.dart';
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
  final budget = int.tryParse(values['budget']);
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
    '执行角色 · ${person(agent)} · v${agent['version']}',
    '模型 · ${agent['model']}',
    for (final pin in rows(agent['skills']))
      '技能 · ${idOf(pin)} · v${pin['version']}',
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

Future<Json?> confirmProposal(
  BuildContext context,
  TeamApi api,
  Json preview,
  String summary,
) {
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
  );
}

Future<void> proposeTask(
  BuildContext context,
  TeamApi api,
  Json room,
  Json selected,
  List<Json> messages,
) async {
  try {
    final project = await api.get('/projects/${segment(room['project_id'])}');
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
    if (!context.mounted || api.closed) return;
    if (resources.isEmpty || agents.isEmpty || groups.isEmpty) {
      notice(
        context,
        resources.isEmpty
            ? '请先由项目管理员登记可用执行资源。'
            : agents.isEmpty
            ? '请先将可用 AI 角色添加到本群。'
            : '没有可接收任务卡片的项目群。',
      );
      return;
    }
    final preview = await editTeam(
      context,
      api,
      '生成任务建议',
      [
        Field(
          'messages',
          '选择来源消息',
          choices: {
            for (final m in messages.where(taskSource)) idOf(m): _excerpt(m),
          },
          initial: [idOf(selected)],
          multiple: true,
          required: true,
          hint: '最多选择 32 条已加载的消息。只提交所选正文，不包含附件。',
        ),
        Field(
          'agent',
          '执行角色',
          choices: options(agents),
          required: true,
          initial: agents.length == 1 ? idOf(agents.single) : '',
        ),
        Field(
          'resource',
          '执行机与仓库',
          choices: {
            for (final r in resources)
              idOf(r): '${r['machine']} · ${r['root']}',
          },
          initial: resources.length == 1 ? idOf(resources.single) : '',
          required: true,
        ),
        Field(
          'action',
          '操作范围',
          choices: {
            for (final entry in taskActions.entries)
              if (resources.any(
                (r) => (r['actions'] as List).contains(entry.key),
              ))
                entry.key: entry.value,
          },
          initial: resources.any((r) => (r['actions'] as List).contains('read'))
              ? 'read'
              : '',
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
        return api.post('/proposals', proposalInput(room, v));
      },
      note: '${labelOf(room)} → ${labelOf(project)}\n生成建议后会显示完整范围。确认前不会创建任务。',
      action: '生成预览',
      refresh: false,
    );
    if (preview == null || !context.mounted) return;
    final recipient = groups.firstWhere((r) => idOf(r) == preview['recipient']);
    final confirmed = await confirmProposal(
      context,
      api,
      preview,
      describeProposal(preview, project, room, recipient, api.me),
    );
    if (confirmed != null && context.mounted)
      await openTask(context, api, confirmed['task_id']);
  } catch (e) {
    if (context.mounted) notice(context, explain(e));
  }
}
