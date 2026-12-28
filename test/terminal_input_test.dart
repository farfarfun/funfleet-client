import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/terminal_input.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('typing and enter require separate challenges', (tester) async {
    final sent = <Map<String, Object>>[];
    Future<void> show(String challenge) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TerminalInput(
            challenge: challenge,
            send: (code, nonce, input) async {
              expect(code, 'fixture');
              expect(nonce, challenge);
              sent.add(input);
              return true;
            },
          ),
        ),
      ),
    );
    await show('first');
    final secret = find.byType(TextField).first;
    expect(tester.widget<TextField>(secret).obscureText, true);
    await tester.enterText(secret, 'fixture');
    await tester.enterText(find.byType(TextField).last, 'hello');
    expect(sent, isEmpty);
    await tester.tap(find.byTooltip('发送文字'));
    await tester.pumpAndSettle();
    expect(sent, [
      {'text': 'hello'},
    ]);
    expect(
      tester
          .widget<PopupMenuButton<String>>(find.byType(PopupMenuButton<String>))
          .enabled,
      false,
    );
    await show('second');
    await tester.tap(find.byTooltip('发送按键'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enter · 回车执行'));
    await tester.pumpAndSettle();
    expect(sent, [
      {'text': 'hello'},
      {'key': 'Enter'},
    ]);
    await show('third');
    await tester.tap(find.byTooltip('发送按键'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('调整窗口 · 80x24'));
    await tester.tap(find.text('调整窗口 · 80x24'));
    await tester.pumpAndSettle();
    expect(sent.last, {
      'resize': [80, 24],
    });
  });
}
