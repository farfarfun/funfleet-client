import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'common.dart';
import 'download.dart' if (dart.library.js_interop) 'download_web.dart';

const mimeTypes = {
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'webp': 'image/webp',
  'txt': 'text/plain',
  'md': 'text/markdown',
  'pdf': 'application/pdf',
};

Future<void> savePrivateDownload(
  Uint8List bytes, {
  required String name,
  required String mimeType,
}) async {
  final file = XFile.fromData(bytes, name: name, mimeType: mimeType);
  try {
    await file.saveTo(name);
  } finally {
    releaseDownload(file);
  }
}

Future<Json?> uploadPrivate(TeamApi api, String room) async {
  final file = await openFile(
    acceptedTypeGroups: [
      XTypeGroup(label: '图片、文本或 PDF', extensions: mimeTypes.keys.toList()),
    ],
  );
  if (file == null || api.closed) return null;
  final mime = mimeTypes[file.name.split('.').last.toLowerCase()];
  if (mime == null)
    throw const FormatException('请选择 PNG、JPEG、WebP、TXT、Markdown 或 PDF。');
  if (await file.length() > 1024 * 1024)
    throw const FormatException('单个附件最多 1 MiB。');
  return api.post('$room/attachments', {
    'name': file.name,
    'mime': mime,
    'data': base64Encode(await file.readAsBytes()),
  });
}

class PrivateFile extends StatelessWidget {
  const PrivateFile(this.api, this.room, this.file, {super.key});
  final TeamApi api;
  final String room;
  final Json file;
  @override
  Widget build(BuildContext context) {
    final path = '$room/attachments/${segment(idOf(file))}';
    return TeamQuery(api, () => api.get(path), (data) {
      final mime = data['mime'] as String;
      final bytes = base64Decode(data['data']);
      return TeamList([
        Section(
          data['name'],
          [
            if (mime.startsWith('image/'))
              _Photo(bytes)
            else if (mime.startsWith('text/'))
              Padding(
                padding: const EdgeInsets.all(16),
                child: ReadableText(
                  utf8.decode(bytes, allowMalformed: true),
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 14,
                    height: 1.55,
                  ),
                ),
              )
            else
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('PDF 请下载后查看。'),
              ),
          ],
          note: '$mime · ${bytes.length} 字节',
          actions: [
            OutlinedButton.icon(
              icon: const Icon(Icons.download_outlined),
              onPressed: () async {
                try {
                  final current = await api.get(path);
                  if (!context.mounted) return;
                  await savePrivateDownload(
                    base64Decode(current['data']),
                    name: current['name'],
                    mimeType: mime,
                  );
                } catch (e) {
                  if (context.mounted) notice(context, explain(e));
                }
              },
              label: const Text('下载'),
            ),
          ],
        ),
      ]);
    });
  }
}

class _Photo extends StatefulWidget {
  const _Photo(this.bytes);
  final Uint8List bytes;
  @override
  State<_Photo> createState() => _PhotoState();
}

class _PhotoState extends State<_Photo> {
  // Attachments have immutable IDs. Explicitly remove private image bytes from
  // Flutter's global decoded-image cache when the authorized view goes away.
  late final image = ResizeImage.resizeIfNeeded(
    1200,
    null,
    MemoryImage(widget.bytes),
  );
  @override
  void dispose() {
    image.evict();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Image(
    image: image,
    fit: BoxFit.contain,
    semanticLabel: '私有图片预览',
    errorBuilder: (_, _, _) => const Text('无法预览此图片。'),
  );
}
