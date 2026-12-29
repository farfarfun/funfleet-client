import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/response.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('link cards show the actual origin and require confirmation', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              AgentLink({'href': 'https://example.org/docs', 'title': 'Docs'}),
              AgentLink({'href': 'javascript:alert(1)', 'title': 'unsafe'}),
            ],
          ),
        ),
      ),
    );
    expect(find.text('unsafe'), findsNothing);
    expect(find.text('https://example.org'), findsOneWidget);
    await tester.tap(find.text('Docs'));
    await tester.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('render only valid bounded local PNG answers', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Answer(
            '![sample](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=)\n\n![bad](data:image/png;base64,AAAA)\n\n![blocked](https://example.com/img.png)',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    expect(tester.widget<Image>(find.byType(Image)).semanticLabel, 'sample');
  });
  testWidgets('render formatted answers without fetching external images', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Answer(r"""
**Hello**

```rust
let value = 42;
```

Inline $x^2$ and display $$y=2$$

![image text](https://example.com/a.png)
"""),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Hello', findRichText: true), findsWidgets);
    expect(
      find.textContaining('let value = 42;', findRichText: true),
      findsWidgets,
    );
    expect(find.byType(Math), findsNWidgets(2));
    expect(find.byType(Image), findsNothing);
  });
}
