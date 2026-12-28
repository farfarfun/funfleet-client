import 'package:material_ui/material_ui.dart';

int? estimatedWindow(String? agent, String? model) {
  final name = model?.trim() ?? '';
  switch (agent) {
    case 'codex':
      return 248400;
    case 'pi':
      return 190000;
    case 'claude':
      if (['default', 'opus', 'fable', 'sonnet', 'haiku'].contains(name) ||
          name.endsWith('[1m]') ||
          name.startsWith('claude-fable'))
        return 990000;
      if (name.isEmpty || name.startsWith('claude-')) return 190000;
    case 'cursor':
      final segment = RegExp(r'\[([^\]]+)\]').firstMatch(name)?[1];
      if (segment == null) return null;
      final match = RegExp(r'(?:^|,)\s*context\s*=\s*(\d+)([kK]?)\s*(?:,|$)')
          .firstMatch(segment);
      if (match == null) return null;
      final size = int.tryParse(match[1]!);
      if (size == null || size <= 0 || size > 1000000000) return null;
      return (size * (match[2]!.isEmpty ? 1 : 1000) - 10000)
          .clamp(1, 1000000000000)
          .toInt();
  }
  return null;
}

Color? contextColor(double fraction) => fraction >= .9
    ? Colors.red
    : fraction >= .7
    ? Colors.amber
    : null;

String compactTokens(int count) {
  if (count >= 1000000) return '${(count / 1000000).toStringAsFixed(1)}M';
  if (count >= 1000) return '${(count / 1000).round()}k';
  return count.toString();
}
