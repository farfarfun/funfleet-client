import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'common.dart';

String _excerpt(Json message) {
  final text = (message['text'] as String).replaceAll(RegExp(r'\s+'), ' ');
  return '#${message['seq']} · ${message['author_name']} · ${String.fromCharCodes(text.runes.take(26))}${text.runes.length > 26 ? '…' : ''}';
}

Field messageSelection(
  Json selected,
  Iterable<Json> messages, {
  String label = '选择来源消息',
}) => Field(
  'messages',
  label,
  choices: {
    idOf(selected): _excerpt(selected),
    for (final m in messages) idOf(m): _excerpt(m),
  },
  searchText: {for (final m in messages) idOf(m): m['text'] as String},
  initial: [idOf(selected)],
  multiple: true,
  required: true,
  hint: '最多选择 32 条已加载的消息。仅包含所选正文，不包含附件。',
);

// TeamEntry runs only on Web. The Hub checks the age and authority of the
// current cookie session again before returning any content for download.
bool canExportRoom(TeamApi api, Json room) =>
    !api.closed &&
    api.me['session'] is String &&
    (api.me['session'] as String).isNotEmpty &&
    const ['owner', 'admin', 'member'].contains(api.me['role']) &&
    (room['project_id'] == null || room['internal'] == true) &&
    rows(room['members']).any(
      (m) => m['kind'] == 'user' && idOf(m) == api.user && m['guest'] != true,
    );

bool exportable(Json message) =>
    message['withdrawn'] != true &&
    message['task_id'] == null &&
    message['kind'] != 'task' &&
    (message['text'] as String?)?.trim().isNotEmpty == true;

Json exportInput(Json room, List<Json> messages, List<String> selected) {
  final ids = selected.toSet();
  if (ids.isEmpty || ids.length > 32 || ids.length != selected.length) {
    throw const FormatException('请选择 1 至 32 条不同的消息。');
  }
  final chosen = messages
      .where((m) => ids.contains(idOf(m)) && exportable(m))
      .toList();
  if (chosen.length != ids.length) {
    throw const FormatException('部分消息已不可用，请刷新后重新选择。');
  }
  chosen.sort((a, b) => (a['seq'] as int).compareTo(b['seq']));
  return {
    'generation': room['generation'],
    'messages': [
      for (final m in chosen) {'id': idOf(m), 'version': m['version']},
    ],
  };
}

bool matchesExport(Json room, Json request, Json response) {
  final versions = {
    for (final m in rows(request['messages'])) idOf(m): m['version'],
  };
  final returned = rows(response['messages']);
  return response['schemaVersion'] == 1 &&
      response['room'] == idOf(room) &&
      response['exportedAt'] is int &&
      returned.length == versions.length &&
      returned.every(
        (m) =>
            m['id'] is String &&
            m['version'] is int &&
            versions.remove(m['id']) == m['version'],
      ) &&
      versions.isEmpty;
}

Future<void> exportMessages(
  BuildContext context,
  TeamApi api,
  Json room,
  Json selected,
  List<Json> messages, {
  required bool Function() current,
  required DialogScope scope,
}) async {
  if (!canExportRoom(api, room) || !current()) return;
  await editTeam(
    context,
    api,
    '导出所选消息',
    [messageSelection(selected, messages, label: '选择导出消息')],
    (values) async {
      if (!current()) throw const FormatException('来源已变化，请刷新后重新选择。');
      final request = exportInput(
        room,
        messages,
        List<String>.from(values['messages']),
      );
      try {
        final result = await api.post(
          '/conversations/${segment(idOf(room))}/export',
          request,
        );
        if (!current() || !context.mounted) return {};
        if (!matchesExport(room, request, result)) {
          throw const FormatException('返回的内容与所选消息不一致，请刷新后重新选择。');
        }
        final filename = 'funfleet-messages-${result['exportedAt']}.json';
        await XFile.fromData(
          utf8.encode(jsonEncode(result)),
          name: filename,
          mimeType: 'application/json',
        ).saveTo(filename);
        return {};
      } on TeamError catch (e) {
        if (e.status == 403) {
          throw const FormatException('请核对成员权限，并在账号页重新认证后再导出。');
        }
        if (e.status == 409 || e.status == 404) {
          api.refresh();
          throw const FormatException('权限或消息版本已变化，请刷新后重新选择。');
        }
        rethrow;
      }
    },
    note:
        '会话 · ${person(room)}\n需要最近 5 分钟内的网页认证。下载的 JSON 副本无法撤回。权限或消息版本变化后，请刷新并重新选择。',
    action: '确认下载 JSON',
    refresh: false,
    scope: scope,
  );
}
