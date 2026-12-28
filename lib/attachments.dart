import 'package:material_ui/material_ui.dart';

typedef Attachment = Map<String, String>;

int attachmentSize(String data) =>
    (data.length ~/ 4) * 3 -
    (data.endsWith('==')
        ? 2
        : data.endsWith('=')
        ? 1
        : 0);

int inlineLimit(Object? advertised) => advertised is int && advertised > 0
    ? advertised.clamp(1, 8 * 1048576).toInt()
    : 1048576;

class AttachmentStrip extends StatefulWidget {
  const AttachmentStrip(
    this.files, {
    super.key,
    required this.enabled,
    required this.onChanged,
  });
  final List<Attachment> files;
  final bool enabled;
  final ValueChanged<List<Attachment>> onChanged;

  @override
  State<AttachmentStrip> createState() => _AttachmentStripState();
}

class _AttachmentStripState extends State<AttachmentStrip> {
  final scroll = ScrollController(keepScrollOffset: false);
  int count = 0;

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void move(Attachment file, int to) {
    final files = widget.files;
    if (!widget.enabled ||
        !files.contains(file) ||
        to < 0 ||
        to >= files.length)
      return;
    final next = [...files]..remove(file);
    next.insert(to, file);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final files = widget.files;
    final enabled = widget.enabled;
    if (files.length > count) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scroll.hasClients)
          scroll.jumpTo(scroll.position.maxScrollExtent);
      });
    }
    count = files.length;
    return SizedBox(
      height: 52,
      child: SingleChildScrollView(
        controller: scroll,
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, file) in files.indexed)
              DragTarget<Attachment>(
                key: ObjectKey(file),
                onWillAcceptWithDetails: (details) =>
                    enabled &&
                    details.data != file &&
                    files.contains(details.data),
                onAcceptWithDetails: (details) => move(details.data, i),
                builder: (context, candidates, _) => Row(
                  children: [
                    if (i > 0)
                      IconButton(
                        tooltip: '前移 ${file["name"]}',
                        icon: const Icon(Icons.chevron_left),
                        onPressed: enabled ? () => move(file, i - 1) : null,
                      ),
                    LongPressDraggable<Attachment>(
                      data: file,
                      maxSimultaneousDrags: enabled && files.length > 1 ? 1 : 0,
                      feedback: Material(
                        child: Chip(label: Text(file['name']!)),
                      ),
                      child: InputChip(
                        selected: candidates.isNotEmpty,
                        avatar: files.length > 1
                            ? const Icon(Icons.drag_indicator)
                            : null,
                        label: Text(file['name']!),
                        onDeleted: enabled
                            ? () => widget.onChanged([...files]..remove(file))
                            : null,
                      ),
                    ),
                    if (i + 1 < files.length)
                      IconButton(
                        tooltip: '后移 ${file["name"]}',
                        icon: const Icon(Icons.chevron_right),
                        onPressed: enabled ? () => move(file, i + 1) : null,
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
