import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/main.dart';

void main() {
  testWidgets(
    'a failed fleet read retries the paired session only at its original Hub',
    (tester) async {
      final code = 'ffpair1.00000000-0000-4000-8000-000000000000.${"a" * 43}';
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/api/auth') {
          if (request.url.host == 'other.example')
            return http.Response('', 401);
          return http.Response('{"token":"paired"}', 200);
        }
        return http.Response('', 503);
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const Fleet());
        final host = find.widgetWithText(TextField, 'Hub 地址');
        await tester.enterText(host, 'https://fixture.example');
        await tester.enterText(
          find.widgetWithText(TextField, 'Hub 访问令牌'),
          code,
        );
        for (var i = 0; i < 2; i++) {
          await tester.tap(find.text('连接 Hub'));
          await tester.pumpAndSettle();
        }
        expect(requests.length, 3);
        expect(jsonDecode(requests.first.body), {'pairingCode': code});
        expect(
          requests
              .skip(1)
              .every((r) => r.headers['Authorization'] == 'Bearer paired'),
          isTrue,
        );
        await tester.enterText(host, 'https://other.example');
        await tester.tap(find.text('连接 Hub'));
        await tester.pumpAndSettle();
        expect(requests.last.url.host, 'other.example');
        expect(requests.last.headers['Authorization'], isNull);
        expect(requests.last.body.contains(code), isFalse);
        await tester.pumpWidget(const SizedBox());
      }, () => client);
    },
  );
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
