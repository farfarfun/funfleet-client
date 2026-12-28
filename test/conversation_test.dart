import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('continue a selected thread and start a separate one', (
    tester,
  ) async {
    final sent = <Map>[];
    final mock = MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer token');
      if (request.method == 'POST') {
        sent.add(jsonDecode(request.body));
        return http.Response('{}', 200);
      }
      return http.Response(
        jsonEncode({
          'machines': [
            {
              'name': 'alpha',
              'online': 1,
              'agents': ['codex'],
            },
          ],
          'sessions': [
            {
              'thread': 'root',
              'title': 'Example',
              'machine': 'alpha',
              'agent': 'codex',
              'state': 'done',
              'resumable': 1,
            },
          ],
          'messages': request.url.queryParameters['thread'] == 'root'
              ? [
                  {'prompt': 'first', 'output': 'reply', 'state': 'done'},
                ]
              : [],
        }),
        200,
      );
    });
    await http.runWithClient(() async {
      await tester.pumpWidget(const Fleet());
      await tester.enterText(find.byType(TextField), 'token');
      await tester.tap(find.text('连接 Hub'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Example'));
      await tester.pumpAndSettle();
      expect(find.text('reply', findRichText: true), findsOneWidget);
      await tester.tap(find.byTooltip('草稿清单'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, '输入草稿…'), 'note');
      await tester.tap(find.text('添加草稿'));
      await tester.pumpAndSettle();
      expect(sent.removeLast()['text'], 'note');
      await tester.tap(find.byTooltip('返回会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.tune));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'gpt-5.4',
      );
      await tester.tap(find.text('默认').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('medium').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      for (final text in ['continue', 'fresh']) {
        await tester.enterText(find.widgetWithText(TextField, '输入消息…'), text);
        await tester.tap(find.text('发送'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('新会话'));
        await tester.pumpAndSettle();
      }
      expect(sent.first['thread'], 'root');
      expect(sent.first['model'], 'gpt-5.4');
      expect(sent.first['effort'], 'medium');
      expect(sent.last.containsKey('model'), isFalse);
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DrawerButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Example'));
      await tester.pumpAndSettle();
      expect(find.text('reply', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(sent.last.containsKey('thread'), isFalse);
      await tester.pumpWidget(const SizedBox());
    }, () => mock);
  });
}
