import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'attachments.dart';

Future<void> withStagedFiles(
  http.Client client,
  Uri base,
  Map<String, String> headers,
  List<Attachment> files,
  bool Function() current,
  Future<void> Function(List<Map<String, dynamic>>) submit,
) async {
  final staged = <Map<String, dynamic>>[];
  Future<Map> post(String path, Object body) async {
    final binary = body is Uint8List;
    final reply = await client
        .post(
          base.resolve(path),
          headers: binary
              ? {...headers, 'Content-Type': 'application/octet-stream'}
              : headers,
          body: binary ? body : jsonEncode(body),
        )
        .timeout(const Duration(seconds: 30));
    if (reply.statusCode != 200) throw const FormatException();
    final result = jsonDecode(reply.body) as Map;
    if (result['success'] != true) throw const FormatException();
    return result;
  }

  String? active;
  try {
    for (final file in files) {
      if (!current()) throw const FormatException();
      final data = base64Decode(file['data']!);
      final info = {
        'filename': file['name']!,
        'mimeType': file['mime']!,
        'size': data.length,
      };
      final start = await post('uploads', info);
      final id = start['uploadId'] as String;
      if (!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(id))
        throw const FormatException();
      active = 'uploads/$id';
      final size = start['chunkSize'] as int;
      if (size <= 0 || size > 8 * 1048576) throw const FormatException();
      for (int offset = 0; offset < data.length; offset += size) {
        if (!current()) throw const FormatException();
        final end = (offset + size).clamp(0, data.length);
        final reply = await post(
          '$active/chunk?index=${offset ~/ size}',
          Uint8List.sublistView(data, offset, end),
        );
        if (reply['receivedBytes'] != end) throw const FormatException();
      }
      if (!current()) throw const FormatException();
      final finish = await post('$active/finalize', {});
      staged.add({...info, 'id': id, 'path': finish['path'] as String});
      active = null;
    }
    if (!current()) throw const FormatException();
    await submit(staged);
  } catch (_) {
    // Unreachable Hubs expire unclaimed uploads after 30 minutes.
    if (active != null) {
      try {
        await post('$active/abort', {});
      } catch (_) {}
    }
    for (final item in staged) {
      try {
        await post('upload/delete', {'path': item['path']});
      } catch (_) {}
    }
    rethrow;
  }
}
