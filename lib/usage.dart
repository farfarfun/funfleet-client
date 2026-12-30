import 'package:material_ui/material_ui.dart';

import 'context_usage.dart';
import 'quotas.dart';
import 'storage.dart';

Future<void> showWorkspaceUsage(
  BuildContext context, {
  required Future<Map> Function(String) load,
  required Future<String?> Function(String, String, int) editLabel,
  required Future<bool> Function(String) configureKimiQuota,
  required bool Function() connected,
  required List Function() quotaMachines,
}) async {
  Future<Map>? quotas;
  var range = '7d', zone = 'UTC';
  Future<List<Map>> fetch() => Future.wait([
    load(
      'usage/summary?range=$range&timeZone=${Uri.encodeQueryComponent(zone)}',
    ),
    load('storage/sqlite'),
  ]);
  var data = fetch();
  await showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const Text('用量与存储'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButton<String>(
                  value: range,
                  items: const [
                    DropdownMenuItem(value: '7d', child: Text('最近 7 天')),
                    DropdownMenuItem(value: '30d', child: Text('最近 30 天')),
                    DropdownMenuItem(value: 'all', child: Text('全部时间')),
                  ],
                  onChanged: (value) {
                    if (value != null && connected())
                      update(() {
                        range = value;
                        data = fetch();
                      });
                  },
                ),
                TextButton.icon(
                  icon: const Icon(Icons.schedule),
                  label: Text('统计时区 · $zone'),
                  onPressed: () async {
                    final next = await editLabel(
                      'IANA 时区，例如 Asia/Shanghai',
                      zone,
                      100,
                    );
                    if (!context.mounted ||
                        !connected() ||
                        next == null ||
                        next == zone)
                      return;
                    update(() {
                      zone = next.isEmpty ? 'UTC' : next;
                      data = fetch();
                    });
                  },
                ),
                FutureBuilder<List<Map>>(
                  future: data,
                  builder: (context, result) {
                    if (result.connectionState != ConnectionState.done)
                      return const LinearProgressIndicator();
                    if (result.hasError)
                      return Text(
                        result.error.toString().contains('仅默认空间')
                            ? '仅默认空间所有者可查看'
                            : result.error.toString().contains('时区不可用')
                            ? '请检查时区名称或改用 UTC。'
                            : '读取统计失败',
                      );
                    final summary = result.requireData.first;
                    final totals = summary['totals'];
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (totals['requests'] == 0) ...[
                          const Text('所选时段暂无已上报的用量。'),
                          const Divider(),
                        ] else ...[
                          Text(
                            "共 ${totals['totalTokens']} tokens · ${totals['sessions']} 个会话",
                          ),
                          Text(
                            "输入 ${totals['inputTokens']} · 输出 ${totals['outputTokens']}",
                          ),
                          Text(
                            "缓存读取 ${totals['cacheReadTokens']} · 写入 ${totals['cacheCreationTokens']}",
                          ),
                          const Divider(),
                          for (final section in {
                            'byAgent': '按 Agent',
                            'byModel': '按请求模型',
                            'daily': "按日期（${summary['timeZone'] ?? 'UTC'}）",
                          }.entries) ...[
                            Text(
                              section.value,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            for (final row in summary[section.key])
                              Text(
                                "${row['key']} · ${row['totalTokens']} tokens",
                              ),
                            const Divider(),
                          ],
                        ],
                        StorageUsage(result.requireData.last),
                        const Text('仅统计保留会话中已上报的用量。'),
                      ],
                    );
                  },
                ),
                FutureBuilder<Map>(
                  future: quotas,
                  builder: (context, result) {
                    final busy =
                        result.connectionState == ConnectionState.waiting;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final item in quotaMachines())
                          if (item['online'] == 1 && item['kimiQuota'] == 1)
                            TextButton(
                              onPressed: busy || !connected()
                                  ? null
                                  : () async {
                                      if (await configureKimiQuota(
                                            item['name'],
                                          ) &&
                                          context.mounted)
                                        update(() => quotas = null);
                                    },
                              child: Text("${item['name']} · Kimi 配额设置"),
                            ),
                        TextButton(
                          onPressed: busy || !connected()
                              ? null
                              : () => update(() {
                                  quotas = load('usage/quotas?refresh=1');
                                }),
                          child: const Text('查询账户配额'),
                        ),
                        if (busy)
                          const LinearProgressIndicator()
                        else if (result.hasError)
                          const Text('无法查询配额，请检查 Hub 版本与权限。')
                        else if (quotas != null && result.hasData)
                          QuotaWindows(result.requireData['machines'] as List),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => update(() {
              data = fetch();
            }),
            child: const Text('刷新统计'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    ),
  );
}

Widget turnUsage(
  BuildContext context,
  String? agent,
  Map usage,
  int? seconds,
  String? turnModel,
) {
  final output = usage['outputTokens'] as int;
  final generation = usage['generationMs'] as int?;
  final turns = usage['turns'];
  final rate = generation != null && generation > 0
      ? ' · 估算生成速率 ${(1000 * output / generation).toStringAsFixed(1)} tokens/s'
      : seconds != null && seconds > 0
      ? ' · 全轮平均 ${(output / seconds).toStringAsFixed(1)} tokens/s'
      : '';
  final reported = usage['contextWindow'] as int?;
  final used = usage['contextUsed'] as int?;
  final window = reported != null && reported > 0
      ? reported
      : used == null
      ? null
      : estimatedWindow(agent, turnModel);
  final fraction = window != null && window > 0 && used != null
      ? (used / window).clamp(0.0, 1.0)
      : null;
  final percent = fraction == null ? null : (fraction * 100).round();
  final label = window == null
      ? used == null
            ? ''
            : ' · 上下文 $used'
      : used == null
      ? ' · 上下文窗口 $window'
      : ' · 上下文 $used / $window（$percent%${reported == window ? "" : "，估算窗口"}）';
  return InkWell(
    onTap: () => showDialog<void>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('本轮用量'),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              [
                if (turnModel != null && turnModel.isNotEmpty) '模型 $turnModel',
                if (agent == 'opencode' && turns == null)
                  'OpenCode 仅报告最后一次调用的用量，速率按整轮生成时间估算。',
                if (seconds != null) '总耗时 $seconds 秒',
                if (generation != null) '估算生成时间 $generation 毫秒',
                if (turns != null) '模型轮数 $turns',
                if (window != null && used != null && window > 0)
                  '剩余上下文 ${(window - used).clamp(0, window)} tokens（${100 - percent!}%）',
                if (window != null && reported != window)
                  '按模型估算，已预留 10000 tokens',
                "缓存读取 ${usage['cacheReadTokens'] ?? 0} · 写入 ${usage['cacheCreationTokens'] ?? 0}",
              ].join('\n'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "输入 ${usage['inputTokens']} · 输出 $output$rate$label",
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (fraction != null)
          LinearProgressIndicator(
            value: fraction,
            semanticsLabel:
                '上下文用量 ${compactTokens(used!)} / ${compactTokens(window!)}，剩余 ${100 - percent!}%',
            color: contextColor(fraction),
          ),
      ],
    ),
  );
}
