import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'common.dart';

class LegacyHistory extends StatelessWidget {
  const LegacyHistory(this.api, {super.key});
  final TeamApi api;

  Future<void> show(BuildContext context, Json item) async {
    final title = item['title'] == '' ? '未命名会话' : item['title'] as String;
    if (item['claimed'] != true) {
      final granted = await confirmTeam(
        context,
        api,
        '认领个人历史？',
        '会话 · $title\n来源 · ${item['namespace']} / ${item['thread']}\n仅限当前身份在本空间只读访问，可能需要重新认证。',
        () => api.post('/legacy/claim', {
          'namespace': item['namespace'],
          'thread': item['thread'],
        }),
        action: '认领',
        danger: false,
      );
      if (!context.mounted || granted?['claimed'] != true) return;
    }
    final path =
        '/legacy/${segment(item['namespace'])}/${segment(item['thread'])}';
    await openPage(
      context,
      '个人历史 · 只读',
      TeamQuery(
        api,
        () => api.get(path),
        (data) {
          final turns = rows(data['turns']);
          return TeamList([
            Section(title, const [], note: '仅显示获准的历史记录。后续对话不在本次授权范围内。'),
            for (final (index, turn) in turns.indexed)
              Section('第 ${index + 1} 轮', [
                ListTile(
                  title: const Text('提问'),
                  subtitle: SelectableText(turn['prompt'] ?? ''),
                ),
                ListTile(
                  title: const Text('回复'),
                  subtitle: SelectableText(turn['output'] ?? ''),
                ),
              ], note: '${dateOf(turn['created'])} · ${turn['state']}'),
          ]);
        },
        onDenied: () =>
            Navigator.of(context).popUntil((route) => route.isFirst),
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      TeamQuery(api, () => api.get('/legacy'), (data) {
        final threads = rows(data['threads']);
        if (threads.isEmpty) return const Blank('没有获准认领的个人历史。');
        return TeamList([
          Section('个人历史', [
            for (final item in threads)
              ListTile(
                leading: const Mark(Icons.history),
                title: Text(item['title'] == '' ? '未命名会话' : item['title']),
                subtitle: Text('${item['namespace']} · ${item['thread']}'),
                trailing: TextButton(
                  onPressed: () => show(context, item),
                  child: Text(item['claimed'] == true ? '只读查看' : '认领'),
                ),
              ),
          ], note: '仅列出运维核准给当前身份的旧会话。不会发送到团队聊天或模型。'),
        ]);
      });
}
