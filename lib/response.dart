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
    imageBuilder: (_, title, alt) => Text(alt ?? title ?? '图片'),
  );
}
