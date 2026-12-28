import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/chat_keys.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('invalid or duplicate assignments restore defaults and null disables a shortcut', () {
    expect(readChatKeys('broken'), chatDefaults);
    expect(readChatKeys('{"send":"mod+c"}'), chatDefaults);
    expect(readChatKeys('{"send":"mod+k"}'), chatDefaults);
    expect(readChatKeys('{"send":null}')['send'], '');
    expect(
      readChatKeys('{"effort":"shift+ArrowUp"}')['effort'],
      'shift+ArrowUp',
    );
    expect(bindChatKey('mod+k', () {}), hasLength(2));
    expect(bindChatKey('', () {}), isEmpty);
  });
  testWidgets('capture a custom chord after rejecting a conflict', (
    tester,
  ) async {
    Map<String, String>? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                changed = await editChatKeys(context, chatDefaults);
              },
              child: const Text('edit'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('发送消息'));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.pumpAndSettle();
    expect(find.text('该快捷键已分配给其他操作。'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(changed?['send'], 'mod+j');
  });
}
