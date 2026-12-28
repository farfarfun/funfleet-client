import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/main.dart';

void main() {
  testWidgets('credentials required before viewing sessions', (tester) async {
    await tester.pumpWidget(const Fleet());
    expect(find.text('连接 Hub'), findsOneWidget);
    expect(find.text('会话控制台'), findsNothing);
    await tester.enterText(
      find.widgetWithText(TextField, 'Hub 地址'),
      'http://unsafe.example',
    );
    await tester.tap(find.text('连接 Hub'));
    await tester.pumpAndSettle();
    expect(find.textContaining('HTTPS'), findsOneWidget);
  });
}
