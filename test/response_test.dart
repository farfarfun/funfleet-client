import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/response.dart';
import 'package:material_ui/material_ui.dart';

void main() {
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
