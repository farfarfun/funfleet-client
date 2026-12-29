import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'asset_files.dart';
import 'common.dart';

const assetNames = {'agents': 'AI 角色', 'roles': '职业模板', 'skills': '技能'};
const assetScopes = {'personal': '个人', 'space': '空间', 'project': '项目'};
const engineNames = {'codex': 'Codex', 'chat': 'Chat Completions'};

bool taskEngine(Json agent) => (agent['engine'] ?? 'codex') == 'codex';

Map<String, String> availableEngines(Json features) => {
  'codex': engineNames['codex']!,
  if (features['engines'] is List && features['engines'].contains('chat'))
    'chat': 'Chat Completions · 仅讨论',
};

String engineLabel(Json agent, Json features) {
  final engine = agent['engine'] ?? 'codex';
  return availableEngines(features)[engine] ??
      '${engineNames[engine] ?? engine} · 未启用';
}

List<Field> engineFields(Json? current, Json features) {
  final previous = current?['engine'] ?? 'codex';
  final choices = availableEngines(features);
  final enabled = choices.containsKey(previous);
  return [
    Field(
      'engine',
      '引擎',
      required: true,
      initial: enabled ? previous : '',
      choices: choices,
      hint: !enabled
          ? '当前引擎「${engineNames[previous] ?? previous}」未启用。请选择可用引擎，取消编辑可保留原配置。'
          : choices.containsKey('chat')
          ? 'Chat Completions 仅用于纯文本讨论，完整回复一次送达。执行项目任务需使用 Codex。'
          : '当前站点仅启用 Codex。',
    ),
    if (current != null)
      Field(
        'confirm_engine',
        '确认切换引擎并重新核对技能和项目授权',
        initial: false,
        when: (v) => v['engine'] != '' && v['engine'] != previous,
        hint: '切换会中断相关讨论并影响待执行的任务。切换后请重新核对各项目的操作权限。',
      ),
  ];
}

void checkSkillEngine(Json skill, int version, String engine) {
  // A newer draft can require a different engine from the reviewed pin.
  if (skill['version'] != version) return;
  final required = skill['required_engine'];
  if (required != null && required != engine) {
    throw FormatException(
      '「${labelOf(skill)}」v$version 仅支持 ${engineNames[required] ?? required}。请移除该绑定或更换引擎。',
    );
  }
}

const skillSources = {'local': '本地文件', 'manual': '手动编写', 'git': 'Git 固定提交'};
const skillPolicies = {'manual': '手动', 'demand': '按需', 'always': '常驻'};
const skillReasons = {
  'always': '常驻绑定',
  'manual': '本次手选',
  'name': '匹配名称',
  'description': '匹配描述',
  'tag': '匹配标签',
  'trigger': '匹配触发词',
};

List<String> skillTriggers(String text) {
  final phrases = const LineSplitter()
      .convert(text)
      .map((v) => v.trim())
      .where((v) => v.isNotEmpty)
      .toSet()
      .toList();
  if (phrases.length > 32 ||
      phrases.any(
        (s) => utf8.encode(s).length > 96 ||
            RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(s),
      )) {
    throw const FormatException('触发词最多 32 个，每个不超过 96 个 UTF-8 字节，不可含控制字符。');
  }
  return phrases;
}

String skillDescription(Json skill, {bool showLoad = true}) => [
  labelOf(skill),
  'v${skill['version']}',
  if (skill['project_id'] != null) '项目技能',
  if (skill['source'] != null) skillSources[skill['source']] ?? skill['source'],
  if (skill['policy'] != null)
    skillPolicies[skill['policy']] ?? skill['policy'],
  if (showLoad && skill['loaded'] != null)
    skill['loaded'] == true ? '已加载' : '未选用',
  if (showLoad && skill['loaded'] == true) ...[
    if (skillReasons.containsKey(skill['load_reason']))
      skillReasons[skill['load_reason']]!,
    if (skill['reference_count'] is int && skill['reference_count'] > 0)
      '直接引用 ${skill['reference_count']} 份文本',
  ],
].join(' · ');

bool availableAsset(Json item) =>
    item['published_version'] != null &&
    item['enabled'] == true &&
    item['archived'] != true;

String assetPath(String kind, Json item) => '/$kind/${segment(idOf(item))}';

List<Field> pinFields(
  List<Json> skills,
  List<Json> pins, {
  String hint = '最多 16 个。仅可使用相同范围或空间公开的技能。已固定的版本不会自动升级。',
}) {
  final existing = {for (final pin in pins) idOf(pin): pin};
  final choices = {
    for (final skill in skills.where(availableAsset)) idOf(skill): skill,
  };
  final ids = {...choices.keys, ...existing.keys};
  if (ids.isEmpty) return const [];
  return [
    Field(
      'pins',
      '绑定技能',
      multiple: true,
      initial: existing.keys.toList(),
      hint: hint,
      choices: {
        for (final id in ids)
          id: choices[id] == null
              ? '已不可用 · ${shortId(id)}'
              : '${labelOf(choices[id]!)} · ${assetScopes[choices[id]!['scope']]} · ${shortId(id)}',
      },
    ),
    for (final id in ids) ...[
      Field(
        'policy:$id',
        '${choices[id]?['name'] ?? shortId(id)} · 加载策略',
        choices: skillPolicies,
        initial: existing[id]?['policy'] ?? 'manual',
        when: (values) => values['pins'].contains(id),
      ),
      Field(
        'version:$id',
        '使用版本',
        choices: {
          if (choices[id] != null)
            '${choices[id]!['published_version']}':
                [
                  'v${choices[id]!['published_version']} · 最新发布',
                  if (choices[id]!['version'] == choices[id]!['published_version'] &&
                      choices[id]!['required_engine'] != null)
                    '仅 ${engineNames[choices[id]!['required_engine']] ?? choices[id]!['required_engine']}',
                ].join(' · '),
          if (existing[id] != null)
            '${existing[id]!['version']}':
                'v${existing[id]!['version']} · 当前绑定',
        },
        initial:
            '${existing[id]?['version'] ?? choices[id]?['published_version']}',
        when: (values) => values['pins'].contains(id),
      ),
    ],
  ];
}

List<Json> selectedPins(Json values) {
  final ids = List<String>.from(values['pins'] ?? []);
  if (ids.length > 16) throw const FormatException('最多绑定 16 个技能。');
  return [
    for (final id in ids)
      {
        'id': id,
        'version': int.parse(values['version:$id']),
        'policy': values['policy:$id'],
      },
  ];
}

void checkBindings(Json values, Json? current, List<Json> skills) {
  final scope = values['scope'] ?? current?['scope'];
  final project = values['project_id'] ?? current?['project_id'];
  for (final id in List<String>.from(values['pins'] ?? [])) {
    final skill = skills.where((s) => idOf(s) == id).firstOrNull;
    if (skill == null || !availableAsset(skill)) {
      throw const FormatException('已绑定的技能不可用，请先取消选择或恢复发布。');
    }
    final valid = switch (skill['scope']) {
      'space' => true,
      'personal' => scope == 'personal',
      'project' => scope == 'project' && skill['project_id'] == project,
      _ => false,
    };
    if (!valid)
      throw FormatException('「${labelOf(skill)}」与当前范围不匹配。请选择空间技能或同范围的技能。');
    if (values['engine'] is String) {
      checkSkillEngine(skill, int.parse(values['version:$id']), values['engine']);
    }
  }
}

bool canChangeAgentScope(Json agent, String user, List<Json> projects) =>
    agent['owner_id'] == user &&
    agent['builtin'] != true &&
    agent['archived'] != true &&
    (agent['scope'] != 'project' ||
        projects.any(
          (p) =>
              idOf(p) == agent['project_id'] &&
              const ['owner', 'admin'].contains(p['role']),
        ));

String _scopeKey(Json values) => values['scope'] == 'project'
    ? 'project:${values['project_id']}'
    : values['scope'];

bool _scopeChanged(Json current, Json values) =>
    values['scope'] != null && _scopeKey(current) != _scopeKey(values);

List<Field> _confirmAgentScope(Json current, List<Json> projects) {
  final targets = {
    'personal': '个人',
    'space': '整个空间',
    for (final project in projects) 'project:${idOf(project)}': person(project),
  };
  return [
    for (final target in targets.entries)
      if (_scopeKey(current) != target.key)
        Field(
          'confirm:${target.key}',
          '我已核对人格、规则和技能，确认将角色移至「${target.value}」',
          initial: false,
          hint:
              '新范围可以查看当前人格和规则。旧版本与旧记忆保留在原范围，新范围无法读取。变更范围将清空访客说明，移至整个空间后须重新设置。请先让角色退出所有群聊和单聊，解除不兼容的模板和技能绑定，并更正不适合共享的内容。',
          when: (v) => _scopeKey(v) == target.key,
        ),
  ];
}

/// Translate editor-only fields into the strict v2 request. In particular a
/// Git import never uploads content on behalf of the remote repository.
Json assetInput(
  String kind,
  Json values, {
  Json? current,
  Json? template,
  String source = 'manual',
  Json features = const {},
}) {
  final result = <String, dynamic>{
    'name': values['name'],
    if (current != null)
      'version': current['version']
    else ...{
      'scope': values['scope'],
      if (values['scope'] == 'project') 'project_id': values['project_id'],
    },
    if (kind == 'agents' &&
        current != null &&
        current['builtin'] != true &&
        _scopeChanged(current, values)) ...{
      'scope': values['scope'],
      if (values['scope'] == 'project') 'project_id': values['project_id'],
    },
  };
  if (kind == 'skills') {
    final triggers = skillTriggers(values['triggers'] ?? '');
    result.addAll({
      'description': values['description'],
      'category': values['category'],
      'tags': (values['tags'] as String)
          .split(RegExp(r'[,，]'))
          .map((tag) => tag.trim())
          .where((tag) => tag.isNotEmpty)
          .toSet()
          .toList(),
      if (triggers.isNotEmpty ||
          (values.containsKey('triggers') && current?['triggers'] is List))
        'triggers': triggers,
    });
    if (source == 'git') {
      if (!RegExp(r'^[a-fA-F0-9]{40}$').hasMatch(values['commit'])) {
        throw const FormatException('请填写完整的 40 位 Git 提交 ID。');
      }
      result.addAll({
        'source': source,
        for (final key in ['repository', 'commit', 'path']) key: values[key],
      });
    } else if (source == 'local' || values['content'] != current?['content']) {
      result.addAll({
        'source': source,
        'content': values['content'],
        'path': 'SKILL.md',
        if (source == 'local') 'files': values['files'] ?? <Json>[],
      });
    }
  } else {
    // Only the owner's manual editor may change the public description.
    // Omission preserves the existing policy in an ordinary same-scope edit.
    if (kind == 'agents' &&
        source == 'manual' &&
        template == null &&
        (current == null || current['scope'] == 'space') &&
        (values['scope'] ?? current?['scope']) == 'space' &&
        values.containsKey('guest_persona')) {
      final text = (values['guest_persona'] as String).trim();
      if (utf8.encode(text).length > 4096) {
        throw const FormatException('访客说明最多 4096 个 UTF-8 字节。');
      }
      if (text != (current?['guest_persona'] ?? '')) {
        if (text.isNotEmpty && values['confirm_guest'] != true) {
          throw const FormatException('请确认访客说明可以用于含访客的群聊。');
        }
        result['guest_persona'] = text;
      }
    }
    if (kind == 'agents' && values.containsKey('engine')) {
      final engine = values['engine'];
      if (!availableEngines(features).containsKey(engine)) {
        throw const FormatException('所选引擎未启用，请核对站点设置。');
      }
      if (current != null &&
          engine != (current['engine'] ?? 'codex') &&
          values['confirm_engine'] != true) {
        throw const FormatException('请确认切换引擎。');
      }
      result['engine'] = engine;
    }
    result.addAll({
      'persona': values['persona'],
      'rules': values['rules'],
      'skills': selectedPins(values),
      if (kind == 'agents') ...{
        for (final key in ['avatar', 'model', 'proactive']) key: values[key],
        if (template != null) ...{
          'role_id': idOf(template),
          'role_version': template['version'],
        } else if (current?['role_id'] != null && values['detach'] == true) ...{
          'role_id': null,
          'role_version': null,
        },
      },
    });
  }
  return result;
}

Future<Json?> editAsset(
  BuildContext context,
  TeamApi api,
  String kind, {
  Json? current,
  Json? template,
  String source = 'manual',
}) async {
  final git = source == 'git';
  final local = source == 'local';
  final skill = kind == 'skills';
  final seed = <String, dynamic>{...?(template ?? current)};
  try {
    final documents = local ? await pickAssetFiles(kind) : null;
    if (local && (documents == null || !context.mounted || api.closed)) {
      return null;
    }
    if (documents != null && !skill) {
      for (final entry in documents.entries) {
        seed[identityFields[entry.key]!] = entry.value;
      }
    }
    final content = documents?['SKILL.md'] ?? seed['content'] ?? '';
    final resources = documents == null || !skill
        ? <Json>[]
        : assetFiles({...documents}..remove('SKILL.md'));
    if (resources.isNotEmpty) {
      if (!context.mounted) return null;
      final review = await editTeam(
        context,
        api,
        '核对附属文本文件',
        const [],
        (_) async => {},
        note: [
          '将随 SKILL.md 上传以下 ${resources.length} 份文本。保存草稿前请移除敏感内容。',
          for (final file in resources) '${file['path']}\n${file['content']}',
        ].join('\n\n'),
        action: '继续编辑',
        refresh: false,
      );
      if (!context.mounted || review == null || api.closed) return null;
    }
    final editingAgent =
        kind == 'agents' &&
        current != null &&
        template == null &&
        current['builtin'] != true &&
        current['owner_id'] == api.user &&
        !api.guest;
    final projects = current != null && !editingAgent
        ? <Json>[]
        : rows((await api.get('/projects'))['projects'])
              .where(
                (p) =>
                    const ['owner', 'admin', 'developer'].contains(p['role']),
              )
              .toList();
    final canMove =
        editingAgent && canChangeAgentScope(current, api.user, projects);
    if (current == null &&
        template?['scope'] == 'project' &&
        !projects.any((p) => idOf(p) == template?['project_id'])) {
      throw const FormatException('此模板仅限在原项目中创建角色，需要开发成员及以上权限。');
    }
    final skills = skill
        ? <Json>[]
        : rows((await api.get('/skills'))['skills']);
    if (!context.mounted || api.closed) return null;
    return await editTeam(
      context,
      api,
      '${current != null
          ? '编辑'
          : git || local
          ? '导入'
          : '新建'}${assetNames[kind]}',
      [
        Field(
          'name',
          '名称',
          required: true,
          initial: documents?['IDENTITY.md'] ?? current?['name'] ?? '',
        ),
        if (current == null || canMove) ...[
          Field(
            'scope',
            '可用范围',
            initial:
                current?['scope'] ??
                (template?['scope'] == 'project' ? 'project' : 'personal'),
            required: true,
            choices: {
              if (template?['scope'] != 'project') 'personal': '个人',
              if (template == null || template['scope'] == 'space')
                'space': '整个空间',
              if (projects.isNotEmpty && template?['scope'] != 'personal')
                'project': '指定项目',
            },
          ),
          Field(
            'project_id',
            '项目',
            required: true,
            choices: options(
              projects.where(
                (p) =>
                    template?['project_id'] == null ||
                    template?['project_id'] == idOf(p),
              ),
            ),
            initial: current?['project_id'] ?? template?['project_id'] ?? '',
            when: (v) => v['scope'] == 'project',
          ),
        ],
        if (editingAgent && current['role_id'] != null)
          const Field(
            'detach',
            '解除职业模板绑定',
            initial: false,
            hint: '保留当前人格、规则和技能，请手工核对并移除不适用的内容。',
          ),
        if (skill) ...[
          Field(
            'description',
            '描述',
            initial: seed['description'] ?? '',
            lines: 2,
          ),
          Field('category', '分类', initial: seed['category'] ?? ''),
          Field(
            'tags',
            '标签',
            initial: (seed['tags'] as List? ?? []).join('，'),
            hint: '多个标签用逗号分隔。',
          ),
          Field(
            'triggers',
            '按需加载触发词',
            initial: (seed['triggers'] as List? ?? []).join('\n'),
            lines: 2,
            hint: '每行一个短语，最多 32 个。按需加载时会匹配完整短语，也会检查名称、标签和描述。',
          ),
          if (git) ...[
            Field(
              'repository',
              'GitHub 仓库',
              required: true,
              initial: seed['repository'] ?? '',
              hint: 'https://github.com/owner/repo',
            ),
            Field(
              'commit',
              '40 位提交 ID',
              required: true,
              initial: seed['commit'] ?? '',
            ),
            Field(
              'path',
              '技能目录或文件',
              initial: seed['path'] ?? 'SKILL.md',
              hint: '填写仓库内相对路径。',
            ),
          ] else
            Field(
              'content',
              'SKILL.md 正文',
              required: true,
              initial: content,
              lines: 8,
              hint: '默认适用于所有引擎。可在文件头中用 engine 字段限定为 codex 或 chat。',
            ),
        ] else ...[
          if (kind == 'agents') ...[
            Field(
              'avatar',
              '头像文字',
              initial: current?['avatar'] ?? '',
              hint: '可使用表情，不接受外部图片地址。',
            ),
            ...engineFields(current, api.features),
            Field(
              'model',
              '模型偏好',
              initial: current?['model'] ?? '',
              hint: '填写当前网关允许的模型名称。留空时使用 Hub 的默认模型。',
            ),
          ],
          Field('persona', '人格与职责', initial: seed['persona'] ?? '', lines: 3),
          Field('rules', '行为规则', initial: seed['rules'] ?? '', lines: 3),
          if (kind == 'agents' &&
              !local &&
              template == null &&
              (current == null || editingAgent && current['scope'] == 'space')) ...[
            Field(
              'guest_persona',
              '访客说明（可选）',
              lines: 3,
              initial: current?['guest_persona'] ?? '',
              when: (v) => v['scope'] == 'space',
              hint: '留空或清空后，角色不参与含访客的群聊。填写后仅使用此说明和公开名称，不加载内部人格、职业、技能或记忆。最多 4096 个 UTF-8 字节。',
            ),
            Field(
              'confirm_guest',
              '确认此说明可以用于含访客的群聊',
              initial: false,
              when: (v) {
                final text = (v['guest_persona'] as String).trim();
                return v['scope'] == 'space' &&
                    text.isNotEmpty &&
                    text != (current?['guest_persona'] ?? '');
              },
              hint: '请移除内部资料、个人信息和凭据。',
            ),
          ],
          if (kind == 'agents')
            Field(
              'proactive',
              '允许主动参与',
              initial: current?['proactive'] == true,
              hint: '仅在允许主动发言的会话中生效。',
            ),
          ...pinFields(skills, rows(seed['skills'])),
          if (canMove) ..._confirmAgentScope(current, projects),
        ],
      ],
      (values) async {
        final moving = canMove && _scopeChanged(current, values);
        if (moving && values['confirm:${_scopeKey(values)}'] != true) {
          throw const FormatException('请核对人格、规则和技能，并确认新的可用范围。');
        }
        if (!skill) checkBindings(values, current, skills);
        final data = assetInput(
          kind,
          local && skill ? {...values, 'files': resources} : values,
          current: current,
          template: template,
          source: source,
          features: api.features,
        );
        if (current == null) return api.post('/$kind', data);
        try {
          return await api.send(
            assetPath(kind, current),
            method: 'PATCH',
            body: data,
          );
        } on TeamError catch (e) {
          if (moving && e.status == 409) {
            throw const FormatException('请先让角色退出所有群聊和单聊，再核对最新版本后重试。');
          }
          if (moving && e.status == 403) {
            throw const FormatException('请核对原项目管理权限、新范围权限及职业模板和技能绑定。');
          }
          rethrow;
        }
      },
      note: documents != null
          ? skill
                ? '保存草稿将使用所选 SKILL.md 和 ${resources.length} 份附属文本替换原文件。审核发布后才能加载。'
                : '已读取 ${documents.keys.join('、')}。请核对下方字段后保存。文件不会更改身份 ID、模型偏好、技能或记忆，也不会开通访客讨论。'
          : git
          ? '由 Hub 读取固定提交内的文本文件。导入后先预览，审核发布后才能加载。'
          : skill
          ? '保存为待审核草稿。仅接受文本，不执行脚本或加载外链。${seed['source'] == 'git' ? '修改正文后，来源会改为手动编写。' : ''}'
          : current != null && template != null
          ? '检查并调整模板 v${template['version']} 的新配置。保存后将替换人格、规则和技能绑定，保留角色身份、头像、模型偏好和记忆。'
          : template != null
          ? '使用「${labelOf(template)}」v${template['version']}。新角色拥有自己的身份与记忆。'
          : editingAgent && !canMove
          ? '仅原项目的所有者或管理员可以将角色移出项目。'
          : kind == 'agents'
          ? '可用范围决定谁能查看角色。变更范围前需要重新核对人格、规则和技能。'
          : current == null
          ? '保存后即可在选定范围内使用。范围创建后不可更改。'
          : '保存为新版本，已绑定的使用方保留原版本。',
      action: skill ? '保存草稿' : '保存',
    );
  } catch (e) {
    if (context.mounted) notice(context, explain(e));
    return null;
  }
}
