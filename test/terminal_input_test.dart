import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/terminal_input.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('direct keys buffer only text and discard it on loss of focus', (
    tester,
  ) async {
    final sent = <Map<String, Object>>[];
    Future<void> show(String challenge) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TerminalInput(
            challenge: challenge,
            send: (code, nonce, input) async {
              expect(nonce, challenge);
              expect(code, 'fixture');
              sent.add(input);
              return challenge != 'failed';
            },
          ),
        ),
      ),
    );
    await show('first');
    await tester.enterText(find.byType(TextField).first, 'fixture');
    final enable = find.text('开启实体键盘输入（回车执行）');
    await tester.tap(enable);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB, character: 'b');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(sent, [
      {'text': 'a'},
    ]);
    await show('second');
    await tester.pumpAndSettle();
    expect(sent, [
      {'text': 'a'},
      {'text': 'b'},
    ]);
    await show('third');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(sent.last, {'key': 'Enter'});
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC, character: 'c');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await show('failed');
    await tester.pumpAndSettle();
    expect(sent, hasLength(3));
    await tester.tap(enable);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(sent.last, {'key': 'Up'});
    expect(enable, findsOneWidget);
    expect(find.textContaining('送达未确认'), findsOneWidget);
  });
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
