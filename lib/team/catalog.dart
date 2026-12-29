import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'asset_editor.dart';
import 'asset_files.dart';
import 'common.dart';
import 'memory.dart';

const icons = {
  'agents': Icons.smart_toy_outlined,
  'roles': Icons.badge_outlined,
  'skills': Icons.auto_stories_outlined,
};
String versionLabel(Json item) => [
  if (item['builtin'] == true) '内置',
  assetScopes[item['scope']] ?? '未知范围',
  'v${item['version']}',
  if (item['archived'] == true)
    '已归档'
  else if (item['enabled'] == false)
    '已停用'
  else if (item['status'] == 'draft')
    '待审核'
  else
    '已发布',
].join(' · ');

Future<void> openAsset(
  BuildContext context,
  TeamApi api,
  String kind,
  Json item,
) => openPage(
  context,
  '${assetNames[kind]}详情',
  AssetDetails(api, kind, idOf(item)),
);

class Catalog extends StatefulWidget {
  const Catalog(this.api, {super.key});
  final TeamApi api;
  @override
  State<Catalog> createState() => _CatalogState();
}

class _CatalogState extends State<Catalog> {
  TeamApi get api => widget.api;
  String kind = 'agents', scope = '', filter = '';
  bool working = false;
  Future<void> create([String source = 'manual']) async {
    if (working) return;
    setState(() => working = true);
    final target = kind;
    final item = await editAsset(context, api, target, source: source);
    if (!mounted) return;
    setState(() => working = false);
    if (item != null) await openAsset(context, api, target, item);
  }

  @override
  Widget build(
    BuildContext context,
  ) => TeamQuery(api, () => api.get('/$kind'), (data) {
    final visible = rows(data[kind]).where(
      (item) =>
          (scope == '' || scope == item['scope']) &&
          (filter == '' ||
              [
                'name',
                'persona',
                'category',
                'tags',
                'triggers',
                'description',
                'content',
              ].any(
                (key) => (item[key] ?? '').toString().toLowerCase().contains(
                  filter.toLowerCase(),
                ),
              )),
    );
    return TeamList([
      Section(
        'AI 与技能',
        [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    for (final entry in assetNames.entries)
                      ChoiceChip(
                        label: Text(entry.value),
                        selected: kind == entry.key,
                        onSelected: working
                            ? null
                            : (_) => setState(() {
                                kind = entry.key;
                                filter = '';
                              }),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    labelText: '搜索名称、分类、标签、触发词或内容',
                  ),
                  onChanged: (v) => setState(() => filter = v.trim()),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final entry in {'': '全部范围', ...assetScopes}.entries)
                      ChoiceChip(
                        label: Text(entry.value),
                        selected: scope == entry.key,
                        onSelected: (_) => setState(() => scope = entry.key),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
        note: api.guest
            ? null
            : kind == 'skills'
            ? '本地可多选 SKILL.md 和文本资源，或使用导出的 JSON 包保留子目录。'
            : '可导入 IDENTITY.md（名称）、SOUL.md（人格）、AGENTS.md（规则）或导出的 JSON 包。',
        actions: [
          if (!api.guest) ...[
            if (kind != 'skills')
              OutlinedButton.icon(
                onPressed: working ? null : () => create('local'),
                icon: const Icon(Icons.upload_file),
                label: const Text('导入人格文件'),
              ),
            if (kind == 'skills')
              PopupMenuButton<String>(
                tooltip: '导入技能',
                onSelected: working ? null : create,
                enabled: !working,
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'local', child: Text('SKILL.md 和文本资源或 JSON 包')),
                  PopupMenuItem(value: 'git', child: Text('Git 固定提交')),
                ],
                child: const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('导入技能'),
                ),
              ),
            FilledButton.icon(
              onPressed: working ? null : () => create(),
              icon: const Icon(Icons.add),
              label: Text('新建${assetNames[kind]}'),
            ),
          ],
        ],
      ),
      if (visible.isEmpty) const Blank('没有匹配的可见记录。'),
      for (final item in visible)
        Card(
          key: ValueKey(idOf(item)),
          margin: EdgeInsets.zero,
          child: ListTile(
            leading: Mark(icons[kind]!),
            title: Text(
              '${item['avatar'] == null || item['avatar'] == '' ? '' : "${item['avatar']} "}${labelOf(item)}',
            ),
            subtitle: Text(
              [
                versionLabel(item),
                if (kind == 'agents') engineLabel(item, api.features),
                if (kind == 'agents' && (item['guest_persona'] ?? '') != '')
                  '已设访客说明',
                if (kind == 'skills' && item['required_engine'] != null)
                  '仅 ${engineNames[item['required_engine']] ?? item['required_engine']}',
                if (kind == 'skills' && (item['category'] ?? '') != '')
                  item['category'],
                if ((item['description'] ?? item['persona'] ?? '') != '')
                  item['description'] ?? item['persona'],
              ].join(' · '),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openAsset(context, api, kind, item),
          ),
        ),
    ]);
  }, key: ValueKey(kind));
}

const _fieldNames = {
  'name': '名称',
  'avatar': '头像',
  'persona': '人格',
  'rules': '行为规则',
  'guest_persona': '访客说明',
  'engine': '引擎',
  'required_engine': '技能适用引擎',
  'model': '模型',
  'proactive': '主动参与',
  'role_id': '职业模板',
  'role_version': '模板版本',
  'skills': '技能绑定',
  'description': '描述',
  'category': '分类',
  'tags': '标签',
  'triggers': '按需加载触发词',
  'source': '来源',
  'repository': '仓库',
  'commit': '提交',
  'path': '路径',
  'content': '正文',
  'digest': '内容摘要',
};
String _view(dynamic v) => v == null
    ? '未设置'
    : v is String
    ? v
    : jsonEncode(v);
// Strip unchanged line ranges before display. The scan is linear even for
// large Markdown files with repeated lines, and no changed text is hidden.
String _textChange(String before, String after) {
  final a = before.split('\n'), b = after.split('\n');
  var start = 0, oldEnd = a.length, newEnd = b.length;
  while (start < oldEnd && start < newEnd && a[start] == b[start]) {
    start++;
  }
  while (oldEnd > start && newEnd > start && a[oldEnd - 1] == b[newEnd - 1]) {
    oldEnd--;
    newEnd--;
  }
  return [
    if (a.length > 1 || b.length > 1)
      '第 ${start + 1} 行起 · 原 ${oldEnd - start} 行，新 ${newEnd - start} 行',
    for (var i = start; i < oldEnd; i++) '− ${a[i]}',
    for (var i = start; i < newEnd; i++) '+ ${b[i]}',
  ].join('\n');
}

List<String> _fileChanges(Json older, Json newer) {
  Map<String, Json> entries(Json version) => {
    for (final file in rows(version['file_manifest'])) file['path']: file,
  };
  String describe(Json file) => '${file['bytes']} 字节 · SHA-256 ${file['sha256']}';
  final before = entries(older), after = entries(newer);
  return [
    for (final name in {...before.keys, ...after.keys})
      if (before[name]?['sha256'] != after[name]?['sha256'])
        [
          '文件 · $name',
          if (before.containsKey(name)) '− ${describe(before[name]!)}',
          if (after.containsKey(name)) '+ ${describe(after[name]!)}',
        ].join('\n'),
  ];
}

List<String> versionChanges(Json older, Json newer) => [
  for (final entry in _fieldNames.entries)
    if (jsonEncode(older[entry.key]) != jsonEncode(newer[entry.key]))
      '${entry.value}\n${_textChange(_view(older[entry.key]), _view(newer[entry.key]))}',
  ..._fileChanges(older, newer),
];

String referenceDescription(Json ref) => [
  '${assetNames["${ref['kind']}s"]} · v${ref['version']}',
  if (ref['project_id'] is String) '项目 ${shortId(ref['project_id'])}',
  if (ref['assignment_version'] != null) '项目配置 v${ref['assignment_version']}',
  if (ref['skill_version'] != null) '绑定技能 v${ref['skill_version']}',
].join(' · ');

String publicationReview(Json item, List<Json> versions, List<Json> refs) {
  final previous = versions
      .where((v) => v['version'] == item['published_version'])
      .firstOrNull;
  final changes = previous == null
      ? const <String>[]
      : versionChanges(previous, versions.first);
  return [
    if (previous != null) ...[
      '与当前发布版 v${previous['version']} 相比',
      if (changes.isEmpty) '没有可见的字段变更。' else ...changes,
    ] else if (item['published_version'] != null)
      '已发布版本超出最近 50 条可见历史，请手工核对全文。'
    else
      '首次发布此技能。',
    if (refs.isEmpty)
      '暂无可见引用。'
    else ...[
      '可见引用 · ${refs.length} 项',
      for (final ref in refs) '${person(ref)} · ${referenceDescription(ref)}',
    ],
  ].join('\n\n');
}

Future<void> compareVersions(
  BuildContext context,
  TeamApi api,
  List<Json> versions,
) async {
  final choices = {
    for (final v in versions)
      '${v['version']}': 'v${v['version']} · ${labelOf(v)}',
  };
  final selection = await editTeam(
    context,
    api,
    '选择比较版本',
    [
      Field('from', '基准版本', initial: '${versions[1]['version']}', choices: choices),
      Field('to', '目标版本', initial: '${versions[0]['version']}', choices: choices),
    ],
    (v) async {
      if (v['from'] == v['to']) throw const FormatException('请选择两个不同的版本。');
      return v;
    },
    action: '查看差异',
    refresh: false,
  );
  if (!context.mounted || selection == null || api.closed) return;
  Json version(String key) =>
      versions.firstWhere((v) => '${v['version']}' == selection[key]);
  final changes = versionChanges(version('from'), version('to'));
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text('v${selection['from']} → v${selection['to']}'),
      content: SizedBox(
        width: 580,
        child: ReadableText(changes.isEmpty ? '没有可见的字段变更。' : changes.join('\n\n')),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

class AssetDetails extends StatelessWidget {
  const AssetDetails(this.api, this.kind, this.id, {super.key});
  final TeamApi api;
  final String kind, id;
  String get path => '/$kind/${segment(id)}';

  Future<void> upgrade(BuildContext context, Json item) async {
    try {
      final role = await api.get('/roles/${segment(item['role_id'])}');
      if (!context.mounted) return;
      if (!availableAsset(role)) {
        notice(context, '模板不可用，暂时无法升级。');
        return;
      }
      if (item['role_version'] == role['version']) {
        notice(context, '当前已绑定最新的模板版本。');
        return;
      }
      final before = <String, dynamic>{
        for (final key in ['persona', 'rules', 'skills']) key: item[key],
      };
      final after = <String, dynamic>{
        for (final key in before.keys) key: role[key],
      };
      final changes = versionChanges(before, after);
      final next = await editTeam(
        context,
        api,
        '核对模板升级',
        const [],
        (_) async => role,
        note: [
          '${labelOf(role)} · v${item['role_version']} → v${role['version']}',
          if (changes.isEmpty) '模板中的人格、规则和技能与当前角色一致。',
          ...changes,
        ].join('\n\n'),
        action: '调整新配置',
        refresh: false,
      );
      if (context.mounted && next != null)
        await editAsset(context, api, 'agents', current: item, template: next);
    } catch (e) {
      if (context.mounted) notice(context, explain(e));
    }
  }

  Future<void> transfer(BuildContext context, Json item) async {
    try {
      final project = item['project_id'];
      final list = project != null
          ? rows((await api.get('/projects/${segment(project)}'))['members'])
          : await conversationContacts(api);
      final manual = project == null && !api.manager;
      final choices = options(
        list.where(
          (m) =>
              idOf(m) != api.user &&
              m['enabled'] != false &&
              !const ['viewer', 'guest'].contains(m['role']),
        ),
      );
      if (!context.mounted || api.closed) return;
      if (!manual && choices.isEmpty) {
        notice(context, '没有其他可接收的成员。');
        return;
      }
      await editTeam(
        context,
        api,
        '转移所有权',
        [
          if (choices.isNotEmpty)
            Field(
              'contact',
              '新所有者',
              choices: {if (manual) '': '按用户 ID 转移', ...choices},
              required: !manual,
            ),
          if (manual)
            Field(
              'owner_id',
              '新所有者的用户 ID',
              when: (v) => (v['contact'] ?? '') == '',
              hint: '请输入同空间正式成员的完整 ID。',
              required: true,
            ),
        ],
        (v) {
          final receiver = v['owner_id'] ?? v['contact'];
          if (receiver == api.user) throw const FormatException('请选择其他成员。');
          return api.post('$path/action', {
            'version': item['version'],
            'action': 'transfer',
            'owner_id': receiver,
          });
        },
        note: '转移「${labelOf(item)}」后，你将失去所有者权限。请核对接收人并在最近五分钟内完成认证。',
        action: '确认转移',
        danger: true,
      );
    } catch (e) {
      if (context.mounted) notice(context, explain(e));
    }
  }

  Future<void> action(
    BuildContext context,
    Json item,
    String operation, {
    int? target,
    String? review,
  }) async {
    final (title, note) = switch (operation) {
      'enable' => ('启用', '符合范围和版本要求的使用方可以重新加载。'),
      'disable' => ('停用', '使用此配置的讨论可能中止，后续加载将被阻止。'),
      'copy' => ('创建副本', '仅复制配置，副本拥有新的身份。原有私有记录不会复制。'),
      'publish' => ('审核并发布', '请核对正文、来源、触发词与所有附属资源。模型可以读取正文直接引用的已审核文本。已绑定旧版的使用方需要主动升级。'),
      'rollback' => ('回退到 v$target', '将基于所选已发布版本创建新版本，保留此前历史。'),
      _ => ('归档', '此操作不可撤销。已引用该配置的使用方将无法继续加载。'),
    };
    final result = await confirmTeam(
      context,
      api,
      '$title？',
      [
        '${labelOf(item)} · v${item['version']}',
        note,
        if (kind == 'agents' && operation == 'copy')
          '副本默认不参与含访客的群聊，需要另行填写访客说明。',
        if (kind == 'agents' && item['scope'] == 'space' && operation == 'rollback')
          '回退将清空访客说明。恢复后需单独审核并重新填写。',
        if (review != null) review,
      ].join('\n\n'),
      () async {
        try {
          return await api.post('$path/action', {
            'action': operation,
            'version': item['version'],
            if (target != null) 'target_version': target,
          });
        } on TeamError catch (e) {
          if (operation == 'publish' && e.status == 400) {
            throw const FormatException('无法发布，请检查 SKILL.md 格式、直接引用的相对路径和附属文件。');
          }
          rethrow;
        }
      },
      danger: const ['archive', 'rollback', 'disable'].contains(operation),
      action: title,
    );
    if (!context.mounted || result == null) return;
    if (operation == 'copy') await openAsset(context, api, kind, result);
  }

  @override
  Widget build(BuildContext context) => TeamQuery(
    api,
    () async {
      final item = await api.get(path);
      final versions = await api.get('$path/versions');
      if (rows(versions['versions']).firstOrNull?['version'] != item['version'])
        throw const TeamError(409);
      return {'item': item, ...versions};
    },
    (data) {
      final item = data['item'] as Json;
      final owner = item['owner_id'] == api.user;
      final editor =
          !api.guest &&
          item['builtin'] != true &&
          item['archived'] != true &&
          (owner || item['can_review'] == true);
      final published = item['status'] == 'published';
      final enabled = item['enabled'] == true && item['archived'] != true;
      final refs = rows(data['references']);
      final versions = rows(data['versions']);
      final pins = rows(item['skills']);
      return TeamList([
        Section(
          labelOf(item),
          [
            ListTile(
              leading: Mark(icons[kind]!),
              title: Text(versionLabel(item)),
              subtitle: ReadableText(
                [
                  '身份 ID · $id',
                  if (item['builtin'] != true) '所有者 · ${item['owner_id']}',
                  if (item['project_id'] != null) '项目 · ${item['project_id']}',
                  if (!published && item['published_version'] != null)
                    '当前发布 · v${item['published_version']}',
                ].join('\n'),
              ),
            ),
            if (kind == 'agents') ...[
              ListTile(
                title: Text(
                  '${item['avatar'] ?? ''} ${engineLabel(item, api.features)} · ${item['model'] == '' ? '未指定模型' : item['model'] ?? '未指定模型'}',
                ),
                subtitle: Text(
                  item['proactive'] == true ? '允许主动参与' : '仅接受邀请或提及',
                ),
              ),
              if (item['role_id'] != null)
                ListTile(
                  title: Text('职业模板 · v${item['role_version']}'),
                  subtitle: Text(item['role_id']),
                  trailing: editor && owner
                      ? TextButton(
                          onPressed: () => upgrade(context, item),
                          child: const Text('检查升级'),
                        )
                      : null,
                  onTap: () =>
                      openAsset(context, api, 'roles', {'id': item['role_id']}),
                ),
              if (enabled && !api.guest)
                ListTile(
                  leading: const Icon(Icons.psychology_outlined),
                  title: const Text('记忆与协作关系'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () =>
                      openPage(context, '记忆与协作关系', Memories(api, item)),
                ),
            ],
            if (kind != 'skills') ...[
              for (final key in ['persona', 'rules'])
                ListTile(
                  title: Text(_fieldNames[key]!),
                  subtitle: ReadableText(
                    (item[key] ?? '') == '' ? '未设置' : item[key],
                  ),
                ),
              if (kind == 'agents' &&
                  item['scope'] == 'space' &&
                  item['builtin'] != true &&
                  !api.guest)
                ListTile(
                  title: const Text('访客说明'),
                  subtitle: ReadableText(
                    (item['guest_persona'] ?? '') == ''
                        ? '未设置。此角色不参与含访客的群聊。'
                        : '${item['guest_persona']}\n\n群内有访客时，所有人的讨论都只使用此说明和公开名称。内部人格、职业、技能和记忆不会加载。',
                  ),
                ),
              if (kind == 'roles' && enabled && !api.guest)
                ListTile(
                  leading: const Icon(Icons.person_add_alt_1_outlined),
                  title: const Text('用此模板创建 AI'),
                  onTap: () async {
                    final created = await editAsset(
                      context,
                      api,
                      'agents',
                      template: item,
                    );
                    if (context.mounted && created != null)
                      await openAsset(context, api, 'agents', created);
                  },
                ),
            ] else ...[
              ListTile(
                title: Text(
                  '${item['category'] == null || item['category'] == '' ? '未分类' : item['category']} · ${(item['tags'] as List? ?? []).join('、')}',
                ),
                subtitle: ReadableText(item['description'] ?? ''),
              ),
              if ((item['triggers'] as List?)?.isNotEmpty == true)
                ListTile(
                  title: const Text('按需加载触发词'),
                  subtitle: ReadableText((item['triggers'] as List).join('\n')),
                ),
              if (item.containsKey('required_engine'))
                ListTile(
                  title: const Text('技能适用引擎'),
                  subtitle: Text(
                    item['required_engine'] == null
                        ? '通用'
                        : engineNames[item['required_engine']] ?? item['required_engine'],
                  ),
                ),
              ListTile(
                title: Text(skillSources[item['source']] ?? '来源'),
                subtitle: ReadableText(
                  [
                    if (item['repository'] != null) item['repository'],
                    if (item['commit'] != null) item['commit'],
                    item['path'] ?? 'SKILL.md',
                    'SHA-256 · ${item['digest']}',
                  ].join('\n'),
                ),
              ),
            ],
          ],
          actions: [
            if (editor && owner)
              OutlinedButton(
                onPressed: () => editAsset(context, api, kind, current: item),
                child: const Text('编辑'),
              ),
            if (editor && owner) ...[
              OutlinedButton(
                onPressed: () =>
                    editAsset(context, api, kind, current: item, source: 'local'),
                child: Text(kind == 'skills' ? '导入本地文件' : '导入人格文件'),
              ),
              OutlinedButton(
                onPressed: () => exportAsset(context, api, kind, item),
                child: const Text('导出文件'),
              ),
            ],
            if (editor && owner && item['source'] == 'git')
              OutlinedButton(
                onPressed: () =>
                    editAsset(context, api, kind, current: item, source: 'git'),
                child: const Text('更换提交'),
              ),
            if (!api.guest && enabled && (owner || published))
              OutlinedButton(
                onPressed: () => action(context, item, 'copy'),
                child: const Text('复制'),
              ),
          ],
        ),
        if (kind == 'skills')
          Section('SKILL.md 预览', [
            Padding(
              padding: const EdgeInsets.all(16),
              child: ReadableText(item['content']),
            ),
            for (final file in rows(item['files']))
              ExpansionTile(
                title: Text(file['path']),
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: ReadableText(file['content']),
                  ),
                ],
              ),
            if (editor && !published && item['can_review'] == true)
              Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton(
                  onPressed: () => action(
                    context,
                    item,
                    'publish',
                    review: publicationReview(item, versions, refs),
                  ),
                  child: const Text('审核并发布'),
                ),
              ),
          ], note: '预览仅显示文本。加载时只读取正文直接引用的已审核文本，不递归读取。含外部访客或存在外发风险的会话不能使用带引用的技能。'),
        if (kind != 'skills')
          Section('技能绑定', [
            for (final pin in pins)
              ListTile(
                title: Text(
                  '${skillPolicies[pin['policy']]} · v${pin['version']}',
                ),
                subtitle: Text(idOf(pin)),
                onTap: () => openAsset(context, api, 'skills', pin),
                trailing: const Icon(Icons.chevron_right),
              ),
          ], note: pins.isEmpty ? '没有绑定技能。' : null),
        if (kind != 'agents')
          Section('使用此配置的角色', [
            for (final ref in refs)
              ListTile(
                title: Text(labelOf(ref)),
                subtitle: Text(referenceDescription(ref)),
                onTap: () => openAsset(context, api, '${ref['kind']}s', ref),
              ),
          ], note: refs.isEmpty ? '没有可见引用。' : null),
        Section('版本历史', [
          for (final (index, version) in versions.indexed)
            ExpansionTile(
              title: Text('${labelOf(version)} · v${version['version']}'),
              subtitle: Text(version['status'] == 'published' ? '已发布' : '待审核'),
              children: [
                if (index + 1 < versions.length)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: ReadableText(
                      [
                        '与 v${versions[index + 1]['version']} 相比',
                        ...versionChanges(versions[index + 1], version),
                      ].join('\n\n'),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: ReadableText(
                      [
                        for (final entry in _fieldNames.entries)
                          if (version[entry.key] != null)
                            '${entry.value} · ${_view(version[entry.key])}',
                      ].join('\n'),
                    ),
                  ),
                if (editor && index > 0 && version['status'] == 'published')
                  TextButton(
                    onPressed: () => action(
                      context,
                      item,
                      'rollback',
                      target: version['version'],
                    ),
                    child: Text('回退到 v${version['version']}'),
                  ),
              ],
            ),
        ], note: '最近 50 个可见版本。展开查看相邻版本差异。', actions: [
          if (versions.length > 1)
            TextButton(
              onPressed: () => compareVersions(context, api, versions),
              child: const Text('比较版本'),
            ),
        ]),
        if (editor)
          Section('管理', [
            ListTile(
              title: Text(enabled ? '停用' : '启用'),
              leading: const Icon(Icons.power_settings_new),
              onTap: () =>
                  action(context, item, enabled ? 'disable' : 'enable'),
            ),
            if (owner && item['scope'] != 'personal')
              ListTile(
                title: const Text('转移所有权'),
                leading: const Icon(Icons.swap_horiz),
                onTap: () => transfer(context, item),
              ),
            ListTile(
              title: const Text('归档'),
              leading: const Icon(Icons.archive_outlined),
              onTap: () => action(context, item, 'archive'),
            ),
          ]),
      ]);
    },
    onDenied: () => Navigator.of(context).popUntil((r) => r.isFirst),
  );
}
