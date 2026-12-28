import 'dart:typed_data';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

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
