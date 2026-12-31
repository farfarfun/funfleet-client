import 'dart:async';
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
    '401 removes storage, nested pairing and late replies across logins',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var expired = false, settingsReads = 0;
      final delayed = Completer<http.Response>();
      final settings = jsonEncode({
        'canEdit': true,
        'peerSpawnDefaults': {
          'agent': 'codex',
          'models': {'codex': 'private-model'},
        },
      });
      final client = MockClient((request) async {
        switch (request.url.path) {
          case '/api/auth':
            return http.Response('{"token":"fixture"}', 200);
          case '/api/v1/events':
            return http.Response('', 503);
          case '/api/v1/fleet':
            if (expired) return http.Response('', 401);
            return http.Response(
              '{"owner":true,"readScope":"same","sessions":[],"messages":[],"machines":[]}',
              200,
            );
          case '/api/storage/sqlite':
            return http.Response(
              '{"totalBytes":456,"path":"private.sqlite","databaseBytes":228,"walBytes":128,"shmBytes":100}',
              200,
            );
          case '/api/usage/summary':
            return http.Response(
              '{"totals":{"totalTokens":20},"byAgent":[],"byModel":[],"daily":[]}',
              200,
            );
          case '/api/hub-settings':
            if (++settingsReads == 1) return http.Response(settings, 200);
            return delayed.future;
          case '/api/pairing':
            return http.Response(
              '{"code":"ffpair1.00000000-0000-4000-8000-000000000000.${'a' * 43}"}',
              200,
            );
          default:
            fail(request.url.path);
        }
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const Fleet());
        final host = find.widgetWithText(TextField, 'Hub 地址');
        final token = find.widgetWithText(TextField, 'Hub 访问令牌');
        await tester.enterText(host, 'https://fixture.example');
        Future<void> login() async {
          expired = false;
          expect(
            tester.widget<TextField>(host).controller!.text,
            'https://fixture.example',
          );
          expect(tester.widget<TextField>(token).controller!.text, isEmpty);
          await tester.enterText(token, 'owner');
          await tester.tap(find.text('连接 Hub'));
          await tester.pumpAndSettle();
          expect(find.byTooltip('新会话'), findsOneWidget);
        }

        Future<void> expire() async {
          expired = true;
          await tester.pump(const Duration(seconds: 3));
          await tester.pumpAndSettle();
          expect(find.text('访问令牌无效'), findsOneWidget);
          expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
          expect(find.byType(PairingCode, skipOffstage: false), findsNothing);
          expect(find.textContaining('456 字节'), findsNothing);
        }

        await login();
        await tester.tap(find.byTooltip('用量与存储'));
        await tester.pumpAndSettle();
        expect(find.text('SQLite 共 456 字节'), findsOneWidget);
        await expire();
        await login();
        await tester.tap(find.byTooltip('Hub 设置'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('配对移动设备'));
        await tester.tap(find.text('配对移动设备'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('显示二维码'));
        await tester.pumpAndSettle();
        expect(find.text('重新生成'), findsOneWidget);
        await expire();
        await login();
        await tester.tap(find.byTooltip('Hub 设置'));
        await tester.pump();
        expect(settingsReads, 2);
        await expire();
        await login();
        delayed.complete(http.Response(settings, 200));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('private-model'), findsNothing);
        expect(find.byType(SnackBar), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }, () => client);
    },
  );

  testWidgets(
    'remote control follows Hub acceptance and logout removes private notices',
    (tester) async {
      var controlled = true, switches = 0;
      final client = MockClient((request) async {
        switch (request.url.path) {
          case '/api/auth':
            return http.Response('{"token":"fixture"}', 200);
          case '/api/v1/events':
            return http.Response('', 503);
          case '/api/v1/fleet':
            return http.Response(
              jsonEncode({
                'terminalControlled': controlled,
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
                    'machine': 'alpha',
                    'agent': 'codex',
                    'title': 'Private session',
                    'state': 'done',
                  },
                ],
                'messages': [],
              }),
              200,
            );
          case '/api/sessions/root/switch':
            expectSync(request.method, 'POST');
            expectSync(request.headers['Authorization'], 'Bearer fixture');
            if (++switches == 1) return http.Response('', 409);
            controlled = false;
            return http.Response('{}', 200);
          default:
            fail(request.url.path);
        }
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const Fleet());
        await tester.enterText(
          find.widgetWithText(TextField, 'Hub 地址'),
          'https://fixture.example',
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Hub 访问令牌'),
          'owner',
        );
        await tester.tap(find.text('连接 Hub'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Private session'));
        await tester.tap(find.text('Private session'));
        await tester.pumpAndSettle();
        final takeOver = find.text('本地终端控制中 · 切换到远程');
        await tester.tap(takeOver);
        await tester.pumpAndSettle();
        expect(find.textContaining('操作失败'), findsOneWidget);
        expect(takeOver, findsOneWidget);
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        await tester.tap(takeOver);
        await tester.pumpAndSettle();
        expect(switches, 2);
        expect(takeOver, findsNothing);
        await tester.enterText(
          find.widgetWithText(TextField, '输入消息…'),
          '/model private-model',
        );
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Codex · private-model'), findsOneWidget);
        await tester.tap(find.byTooltip('退出'));
        await tester.pumpAndSettle();
        expect(find.text('连接 Hub'), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        expect(find.text('Private session'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }, () => client);
    },
  );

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
  testWidgets(
    'SSE retries retain the last applied snapshot and pause in background',
    (tester) async {
      final ids = <String?>[];
      var reads = 0;
      final client = MockClient((r) async {
        if (r.url.path == '/api/auth')
          return http.Response('{"token":"fixture"}', 200);
        if (r.url.path.endsWith('/events')) {
          ids.add(r.headers['Last-Event-ID']);
          if (ids.length > 2) return http.Response('', 503);
          return http.Response(
            'id: fixture:${ids.length}\ndata: refresh\n\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }
        reads++;
        if (reads == 2) return http.Response('', 503);
        return http.Response(
          '{"sessions":[],"messages":[],"machines":[]}',
          200,
        );
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const Fleet());
        await tester.enterText(
          find.widgetWithText(TextField, 'Hub 地址'),
          'https://fixture.example',
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Hub 访问令牌'),
          'fixture',
        );
        await tester.tap(find.text('连接 Hub'));
        for (var i = 0; i < 10 && ids.length < 3; i++) {
          await tester.pump(const Duration(milliseconds: 550));
        }
        expect(ids.take(3), [null, null, 'fixture:2']);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        final count = ids.length;
        await tester.pump(const Duration(seconds: 40));
        expect(ids.length, count);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(ids.length, greaterThan(count));
        await tester.pumpWidget(const SizedBox());
      }, () => client);
    },
  );
  testWidgets('credentials required before viewing sessions', (tester) async {
    await tester.pumpWidget(const Fleet());
    expect(find.text('连接 Hub'), findsOneWidget);
    expect(find.byTooltip('新会话'), findsNothing);
    await tester.enterText(
      find.widgetWithText(TextField, 'Hub 地址'),
      'http://unsafe.example',
    );
    await tester.tap(find.text('连接 Hub'));
    await tester.pumpAndSettle();
    expect(find.textContaining('HTTPS'), findsOneWidget);
  });
}
