import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:funfleet_client/pairing_code.dart';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/main.dart';

void main() {
  testWidgets(
    'mobile link cannot log in or replace typed credentials without confirmation',
    (tester) async {
      const channel = 'com.llfbandit.app_links/events';
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel(channel),
        (_) async => null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel(channel),
          null,
        ),
      );
      final code = 'ffpair1.00000000-0000-4000-8000-000000000000.${"a" * 43}';
      final link = companionLink('https://hub.example', code);
      Future<void> emit(String raw) async {
        await messenger.handlePlatformMessage(
          channel,
          const StandardMethodCodec().encodeSuccessEnvelope(raw),
          (_) {},
        );
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(const Fleet());
      final input = find.widgetWithText(TextField, 'Hub 访问令牌');
      await tester.enterText(input, 'manual');
      await emit(link.replaceFirst(code, 'permanent'));
      expect(find.text('填入配对码'), findsNothing);
      await emit(link);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('https://hub.example'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, 'manual');
      await emit(link);
      await tester.tap(find.text('填入配对码'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, code);
      expect(find.text('连接 Hub'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Hub 地址'),
        'https://other.example',
      );
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );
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
