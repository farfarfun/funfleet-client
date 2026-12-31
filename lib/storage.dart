import 'package:material_ui/material_ui.dart';

class StorageUsage extends StatelessWidget {
  const StorageUsage(this.data, {super.key});
  final Map data;

  @override
  Widget build(BuildContext context) {
    final total = data['totalBytes'] as int;
    final parts = [
      ('主数据库', data['databaseBytes'] as int, const Color(0xff475569)),
      ('预写日志 WAL', data['walBytes'] as int, const Color(0xff0d9488)),
      ('共享内存 SHM', data['shmBytes'] as int, const Color(0xffd97706)),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'SQLite 共 $total 字节',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        SelectableText(data['path'] as String),
        if (total > 0) ...[
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 8,
              child: Row(
                children: [
                  for (final part in parts)
                    if (part.$2 > 0)
                      Expanded(
                        flex: part.$2,
                        child: ColoredBox(
                          color: part.$3,
                          child: const SizedBox.expand(),
                        ),
                      ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
        ] else
          const Text('暂无存储占用'),
        for (final part in parts)
          Row(
            children: [
              Icon(Icons.circle, size: 12, color: part.$3),
              const SizedBox(width: 8),
              Expanded(child: Text('${part.$1} · ${part.$2} 字节')),
              if (total > 0)
                Text('${(100 * part.$2 / total).toStringAsFixed(1)}%'),
            ],
          ),
      ],
    );
  }
}
