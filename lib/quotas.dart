import 'package:material_ui/material_ui.dart';

class QuotaWindows extends StatelessWidget {
  const QuotaWindows(this.machines, {super.key});
  final List machines;

  @override
  Widget build(BuildContext context) {
    if (machines.isEmpty) return const Text('暂无在线机器');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final machine in machines)
          if (machine['supported'] != true)
            Text("${machine['machineName']} · 未启用配额查询")
          else if (machine['error'] != null)
            Text("${machine['machineName']} · 配额查询失败")
          else if (machine['accounts'] is! List || machine['accounts'].isEmpty)
            Text("${machine['machineName']} · 暂无可用配额信息")
          else
            for (final account in machine['accounts']) ...[
              if (account['planLabel'] is String)
                Text(
                  "${machine['machineName']} · ${account['agent']} · ${account['planLabel']}",
                ),
              if (account['note'] == 'Spend control limit reached')
                const Text('已达到支出上限'),
              if (account['creditsLabel'] is String)
                Text(
                  "${machine['machineName']} · ${account['agent']} · ${account['creditsLabel']}",
                ),
              if (account['status'] == 'unauthenticated')
                Text("${machine['machineName']} · ${account['agent']} · 未登录")
              else if (account['status'] == 'custom_provider')
                Text(
                  "${machine['machineName']} · ${account['agent']} · ${account['agent'] == 'codex' ? 'API 密钥登录' : '自定义服务'}，无配额窗口",
                )
              else if (account['status'] == 'error')
                Text(
                  "${machine['machineName']} · ${account['agent']} · ${account['buckets'] is List && account['buckets'].isNotEmpty ? '账户信息读取失败，以下配额仍可用' : '配额查询失败，请稍后重试'}",
                )
              else if (account['status'] != 'ok')
                Text(
                  "${machine['machineName']} · ${account['agent']} · 暂无可用配额信息",
                ),
              if ((account["status"] == "ok" || account["status"] == "error") &&
                  account["buckets"] is List)
                for (final bucket in account['buckets']) ...[
                  Text(
                    "${machine['machineName']} · ${account['agent']} · ${bucket['label']} · 剩余 ${(bucket['remainingPercent'] as num).toStringAsFixed(0)}%",
                  ),
                  LinearProgressIndicator(
                    value: (bucket['remainingPercent'] as num) / 100,
                  ),
                  if (bucket['pace'] case {'status': 'runsOut', 'at': int at})
                    Text(
                      "按当前用量预计于 ${DateTime.fromMillisecondsSinceEpoch(at).toString().split('.').first} 用尽",
                    )
                  else if (bucket['pace']?['status'] == 'tight')
                    const Text('按当前用量，重置前预计剩余不超过 10%')
                  else if (bucket['pace']?['status'] == 'reached')
                    const Text('本周期配额已用尽')
                  else if (bucket['pace']?['status'] == 'onTrack')
                    const Text('按当前用量，预计可用至重置'),
                  if (bucket['resetsAt'] is int)
                    Text(
                      "重置时间 ${DateTime.fromMillisecondsSinceEpoch(bucket['resetsAt']).toString().split('.').first}",
                    ),
                ],
            ],
      ],
    );
  }
}
