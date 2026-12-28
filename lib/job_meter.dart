import 'package:material_ui/material_ui.dart';

class JobMeter extends StatelessWidget {
  const JobMeter(this.job, {super.key});
  final Map job;

  @override
  Widget build(BuildContext context) {
    final done = job['done'] as num?;
    final total = job['total'] as num?;
    final remaining = job['remaining'] as num?;
    final stale = job['stale'] == 1 || job['stale'] == true;
    final count =
        done ?? (total != null && remaining != null ? total - remaining : null);
    final value = total != null && total > 0 && count != null
        ? (count / total).clamp(0.0, 1.0).toDouble()
        : null;
    final started = job['startedAt'] as int?;
    final minutes = started == null
        ? null
        : (DateTime.now().millisecondsSinceEpoch - started) ~/ 60000;
    final label = [
      stale ? '心跳超时' : '后台运行',
      job['label'],
      if (done != null && total != null)
        '$done/$total'
      else if (remaining != null)
        "剩余 $remaining${job['unit'] ?? ''}",
      if (minutes != null && minutes >= 0) '已运行 $minutes 分钟',
    ].join(' · ');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: stale ? const TextStyle(color: Colors.amber) : null),
        if (!stale || value != null)
          LinearProgressIndicator(
            value: value,
            color: stale ? Colors.amber : null,
            semanticsLabel: label,
          ),
      ],
    );
  }
}
