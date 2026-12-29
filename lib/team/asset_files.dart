import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'common.dart';
import 'files.dart';

const identityFields = {
  'IDENTITY.md': 'name',
  'SOUL.md': 'persona',
  'AGENTS.md': 'rules',
};
const _maxSkillBytes = 192 * 1024;
const _maxPackageBytes = 2 * 1024 * 1024;
final _component = RegExp(r'^[\p{L}\p{N}_.-]+$', unicode: true);

bool _resourcePath(String path) {
  final parts = path.split('/');
  return utf8.encode(path).length <= 512 &&
      parts.length <= 8 &&
      const ['md', 'txt', 'json'].contains(path.split('.').last) &&
      path.contains('.') &&
      parts.every(
        (part) =>
            utf8.encode(part).length <= 128 &&
            !part.startsWith('.') &&
            !part.endsWith('.') &&
            _component.hasMatch(part),
      );
}

// Import text and relative resource names only. Never restore ownership,
// visibility, model preferences, memory, external references or skill grants.
Map<String, String> assetDocuments(String kind, dynamic files) {
  final skill = kind == 'skills';
  if (files is! List ||
      files.isEmpty ||
      files.length > (skill ? 16 : identityFields.length)) {
    throw const FormatException('文件数量不符合要求。技能最多 16 个文件，人格最多 3 个文件。');
  }
  final seen = <String>{};
  final result = <String, String>{};
  var total = 0;
  for (final item in files) {
    if (item is! Json ||
        item.length != 2 ||
        item['path'] is! String ||
        item['content'] is! String) {
      throw const FormatException('文本文件包只接受文件名和正文。');
    }
    final path = item['path'] as String;
    final text = item['content'] as String;
    if (!seen.add(path.toLowerCase()) || text.contains('\u0000')) {
      throw const FormatException('请检查重复文件名或无效字符。');
    }
    final bytes = utf8.encode(text).length;
    total += bytes;
    if (skill) {
      if (!_resourcePath(path) || total > _maxSkillBytes) {
        throw const FormatException('仅接受安全的 Markdown、TXT 或 JSON 相对路径，合计最多 192 KiB。');
      }
      if (path.endsWith('.md') && (bytes > 96 * 1024 || text.trim().isEmpty)) {
        throw const FormatException('Markdown 文件不能为空，每份最多 96 KiB。');
      }
    } else {
      if (!identityFields.containsKey(path)) {
        throw const FormatException('仅接受 IDENTITY.md、SOUL.md 和 AGENTS.md。');
      }
      if (path == 'IDENTITY.md') {
        final name = text.trim();
        if (name.isEmpty ||
            utf8.encode(name).length > 160 ||
            RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(name)) {
          throw const FormatException('IDENTITY.md 只填写单行名称，最多 160 个 UTF-8 字节。');
        }
        result[path] = name;
        continue;
      }
      if (bytes > 4096) {
        throw const FormatException('人格和行为规则每份最多 4096 个 UTF-8 字节。');
      }
    }
    result[path] = text;
  }
  if (skill && !result.containsKey('SKILL.md')) {
    throw const FormatException('请同时选择 SKILL.md。');
  }
  return result;
}

String localMarkdown(String name, List<int> bytes) {
  if (name != 'SKILL.md' || bytes.length > 96 * 1024) {
    throw const FormatException('请选择不超过 96 KiB 的 SKILL.md。');
  }
  try {
    return utf8.decode(bytes);
  } on FormatException {
    throw const FormatException('SKILL.md 需要使用 UTF-8 编码。');
  }
}

List<Json> assetFiles(Map<String, String> documents) => [
  for (final entry in documents.entries)
    {'path': entry.key, 'content': entry.value},
];

Map<String, String> readAssetPackage(String kind, String text) {
  dynamic value;
  try {
    value = jsonDecode(text);
  } on FormatException {
    throw const FormatException('无法读取文本文件包，请选择 FunFleet 导出的 JSON。');
  }
  if (value is! Json || value.length != 1) {
    throw const FormatException('文本文件包中只允许 files 字段。');
  }
  return assetDocuments(kind, value['files']);
}

Future<Map<String, String>?> pickAssetFiles(String kind) async {
  final skill = kind == 'skills';
  final files = await openFiles(
    acceptedTypeGroups: [
      XTypeGroup(
        label: skill ? 'SKILL.md 和文本资源' : '人格与行为规则',
        extensions: skill ? ['md', 'txt', 'json'] : ['md', 'json'],
      ),
    ],
  );
  if (files.isEmpty) return null;
  if (files.length > (skill ? 16 : identityFields.length)) {
    throw const FormatException('所选文件过多。');
  }
  final package = files.length == 1 && files.single.name.endsWith('.json');
  final inputs = <Json>[];
  var remaining = package ? _maxPackageBytes : _maxSkillBytes;
  for (final file in files) {
    if (await file.length() > remaining) {
      throw const FormatException('所选文件超过大小限制。');
    }
    final bytes = await file.readAsBytes();
    remaining -= bytes.length;
    if (remaining < 0) throw const FormatException('所选文件超过大小限制。');
    if (skill && file.name == 'SKILL.md') {
      inputs.add({'path': file.name, 'content': localMarkdown(file.name, bytes)});
      continue;
    }
    String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      throw const FormatException('文件必须采用 UTF-8 编码。');
    }
    if (package) return readAssetPackage(kind, text);
    inputs.add({'path': file.name, 'content': text});
  }
  return assetDocuments(kind, inputs);
}

Map<String, String> expectedDocuments(String kind, Json item) =>
    kind == 'skills'
    ? {
        'SKILL.md': item['content'],
        for (final file in rows(item['files'])) file['path']: file['content'],
      }
    : {
        for (final entry in identityFields.entries)
          entry.key: item[entry.value] ?? '',
      };

Map<String, String> checkedExport(String kind, Json item, Json response) {
  if (response['id'] != idOf(item) || response['version'] != item['version']) {
    throw const FormatException('导出版本已变化，请刷新后核对。');
  }
  final expected = expectedDocuments(kind, item);
  final files = assetDocuments(kind, response['files']);
  if (files.length != expected.length ||
      files.entries.any((e) => expected[e.key] != e.value)) {
    throw const FormatException('导出与当前预览不一致，请刷新后核对。');
  }
  return files;
}

Future<void> exportAsset(
  BuildContext context,
  TeamApi api,
  String kind,
  Json item,
) async {
  final expected = expectedDocuments(kind, item);
  final single = expected.length == 1;
  await editTeam(
    context,
    api,
    '导出「${labelOf(item)}」',
    [
      if (!single)
        Field(
          'file',
          '选择文件',
          initial: '*',
          choices: {
            '*': '全部文本文件（JSON）',
            for (final path in expected.keys) path: path,
          },
        ),
    ],
    (values) async {
      final Json response;
      try {
        response = await api.post('/$kind/${segment(idOf(item))}/export', {
          'version': item['version'],
        });
      } on TeamError catch (e) {
        if (e.status == 403) {
          throw const FormatException('请核对所有者权限、最近五分钟的认证和正文中的敏感凭据。');
        }
        rethrow;
      }
      final files = checkedExport(kind, item, response);
      if (!context.mounted || api.closed || api.expired) {
        throw const TeamError(401);
      }
      final selected = single ? files.keys.single : values['file'] as String;
      final bundle = selected == '*';
      final name = bundle ? 'funfleet-$kind.json' : selected.split('/').last;
      final text = bundle
          ? jsonEncode({'files': assetFiles(files)})
          : files[selected]!;
      await savePrivateDownload(
        utf8.encode(text),
        name: name,
        mimeType: name.endsWith('.json')
            ? 'application/json'
            : name.endsWith('.md')
            ? 'text/markdown'
            : 'text/plain',
      );
      return {};
    },
    note: [
      '版本 v${item['version']} · 需要最近五分钟内完成认证。',
      if (single) '下载 SKILL.md。' else '完整 JSON 可重新导入并保留文件路径，单文件仅保留文件名。',
      '导出仅含文本文件。请核对敏感内容并妥善保管下载副本。',
    ].join('\n'),
    action: '确认下载',
    refresh: false,
  );
}
