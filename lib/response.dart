import 'dart:typed_data';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';
import "package:url_launcher/url_launcher.dart";

class _Formula extends md.InlineSyntax {
  _Formula() : super(r'\$\$([\s\S]{1,4096}?)\$\$|\$([^\s$][^\n$]{0,1023})\$');
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(
      md.Element.text(
        match[1] == null ? 'inlineMath' : 'displayMath',
        match[1] ?? match[2]!,
      ),
    );
    return true;
  }
}

class _Tex extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Math.tex(
        element.textContent,
        mathStyle: element.tag == 'displayMath'
            ? MathStyle.display
            : MathStyle.text,
        onErrorFallback: (_) => Text(element.textContent),
      ),
    );
  }
}

class Answer extends StatelessWidget {
  const Answer(this.source, {super.key});
  final String source;
  @override
  Widget build(BuildContext context) => MarkdownBody(
    data: source,
    styleSheet: MarkdownStyleSheet(
      p: const TextStyle(fontSize: 16, height: 1.55, color: Color(0xff24292f)),
      code: const TextStyle(
        fontFamily: 'monospace',
        fontSize: 14,
        backgroundColor: Color(0xfff3f4f6),
      ),
      blockSpacing: 12,
    ),
    selectable: true,
    inlineSyntaxes: [_Formula()],
    builders: {'inlineMath': _Tex(), 'displayMath': _Tex()},
    // Agent text must not trigger third-party requests.
    imageBuilder: (uri, title, alt) {
      final label = alt ?? title ?? '图片';
      final fallback = Text(label);
      if (uri.scheme != 'data' || uri.toString().length > 180022)
        return fallback;
      try {
        final data = uri.data;
        if (data == null || !data.isBase64 || data.mimeType != 'image/png')
          return fallback;
        final bytes = data.contentAsBytes();
        if (bytes.length < 33) return fallback;
        final header = ByteData.sublistView(bytes);
        if (header.getUint32(0) != 0x89504e47 ||
            header.getUint32(4) != 0x0d0a1a0a ||
            header.getUint32(8) != 13 ||
            header.getUint32(12) != 0x49484452)
          return fallback;
        for (final offset in [16, 20]) {
          final size = header.getUint32(offset);
          if (size < 1 || size > 2048) return fallback;
        }
        return Image.memory(
          bytes,
          semanticLabel: label,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => fallback,
        );
      } on FormatException {
        return fallback;
      }
    },
  );
}

class AgentLink extends StatelessWidget {
  const AgentLink(this.link, {super.key});
  final Map link;

  @override
  Widget build(BuildContext context) {
    final uri = Uri.tryParse(link['href'] as String? ?? '');
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty)
      return const SizedBox.shrink();
    return ListTile(
      leading: const Icon(Icons.link),
      title: Text(
        link['title'] ?? uri.host,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(uri.origin),
      onTap: () => showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: const Text('打开 Agent 提供的链接？'),
          content: SelectableText(uri.toString()),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () async {
                Navigator.pop(dialog);
                try {
                  if (await launchUrl(
                    uri,
                    mode: LaunchMode.externalApplication,
                  ))
                    return;
                } catch (_) {}
                if (context.mounted)
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('无法打开链接，请手动复制地址。')),
                  );
              },
              child: const Text('打开链接'),
            ),
          ],
        ),
      ),
    );
  }
}
