import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/main.dart';

void main() {
  testWidgets('credentials required before viewing sessions', (tester) async {
    await tester.pumpWidget(const Fleet());
    expect(find.text('连接 Hub'), findsOneWidget);
    expect(find.text('会话控制台'), findsNothing);
  });
}
