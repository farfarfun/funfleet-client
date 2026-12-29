import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'common.dart';
import 'files.dart';
import 'tasks.dart';

String messageQuery(String path, Json filters, int? before) {
  final uri = Uri(
    queryParameters: {
      'limit': '50',
      if (before != null) 'before': '$before',
      if ((filters['q'] ?? '') != '') 'q': filters['q'] as String,
      if ((filters['topic'] ?? '') != '') 'topic': filters['topic'] as String,
    },
  );
  return '$path/messages?${uri.query}';
}

/// Keep only page boundaries. Returning to a page rechecks the Hub and never
/// reinstates a text snapshot saved before an edit or removal.
class MessageBrowser extends StatefulWidget {
  const MessageBrowser(
    this.api,
    this.path,
    this.generation,
    this.filters, {
    super.key,
    required this.onDenied,
    required this.onReply,
    this.onTopic,
  });
  final TeamApi api;
  final String path;
  final int generation;
  final Json filters;
  final VoidCallback onDenied;
  final ValueChanged<Json>? onReply;
  final VoidCallback? onTopic;
  @override
  State<MessageBrowser> createState() => _MessageBrowserState();
}

class _MessageBrowserState extends State<MessageBrowser> {
  final before = <int>[];
  @override
  Widget build(BuildContext context) {
    final url = messageQuery(widget.path, widget.filters, before.lastOrNull);
    return TeamQuery(
      widget.api,
      () async {
        final page = await widget.api.get(url);
        if (page['generation'] != widget.generation) throw const TeamError(403);
        return page;
      },
      (page) {
        final messages = rows(page['messages']);
        final topic = widget.filters['topic'] ?? '';
        return TeamList([
          Section(
            '第 ${before.length + 1} 页',
            const [],
            note: [
              if (topic != '') '# $topic',
              if ((widget.filters['q'] ?? '') != '')
                '关键词 · ${widget.filters['q']}',
              '本页 ${messages.length} 条可见消息',
            ].join(' · '),
            actions: [
              if (before.isNotEmpty)
                OutlinedButton(
                  onPressed: () => setState(() => before.removeLast()),
                  child: const Text('更新的消息'),
                ),
              if (widget.onTopic != null)
                FilledButton(
                  onPressed: widget.onTopic,
                  child: const Text('参与话题'),
                ),
            ],
          ),
          if (messages.isEmpty) const Blank('没有匹配的可见消息。'),
          for (final item in messages.reversed)
            MessageExcerpt(
              widget.api,
              widget.path,
              item,
              onReply: widget.onReply,
            ),
          if (messages.isNotEmpty && page['more'] == true)
            OutlinedButton.icon(
              onPressed: () =>
                  setState(() => before.add(messages.first['seq'])),
              icon: const Icon(Icons.history),
              label: const Text('更早的消息'),
            ),
        ]);
      },
      key: ValueKey(url),
      onDenied: widget.onDenied,
    );
  }
}

class MessageExcerpt extends StatelessWidget {
  const MessageExcerpt(
    this.api,
    this.path,
    this.item, {
    super.key,
    required this.onReply,
  });
  final TeamApi api;
  final String path;
  final Json item;
  final ValueChanged<Json>? onReply;
  @override
  Widget build(BuildContext context) {
    final withdrawn = item['withdrawn'] == true;
    final task = item['task_id'];
    final topic = item['topic'] ?? '';
    return Section(
      '${item['author_kind'] == 'agent' ? 'AI · ' : ''}${item['author_name']} · #${item['seq']}',
      [
        if (withdrawn)
          const ListTile(title: Text('消息已撤回'))
        else if (task != null)
          ListTile(
            leading: const Icon(Icons.task_alt),
            title: Text('任务 · ${taskStates[item['task_state']] ?? '查看详情'}'),
            onTap: () => openTask(context, api, task),
          )
        else ...[
          if (item['text'] != '')
            Padding(
              padding: const EdgeInsets.all(16),
              child: ReadableText(item['text']),
            ),
          for (final file in rows(item['attachments']))
            ListTile(
              leading: const Icon(Icons.attach_file),
              title: Text(file['name']),
              onTap: () =>
                  openPage(context, '私有附件', PrivateFile(api, path, file)),
            ),
        ],
      ],
      note: [
        dateOf(item['created']),
        'v${item['version']}',
        if (topic != '') '# $topic',
        if (!withdrawn && item['discussion_id'] != null)
          '讨论补充 · ${shortId(item['discussion_id'])}',
      ].join(' · '),
      actions: [
        if (!withdrawn && task == null && onReply != null)
          TextButton.icon(
            onPressed: () => onReply!(item),
            icon: const Icon(Icons.reply),
            label: const Text('回复此消息'),
          ),
      ],
    );
  }
}
