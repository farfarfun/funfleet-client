import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/common.dart';
import 'package:funfleet_client/team/projects.dart';
import 'package:funfleet_client/team/team.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

final origin = Uri.parse('https://hub.example');
http.Response json(Json value, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), status);

void main() {
  test(
    'cookie requests stay on the selected origin and discard late replies',
    () async {
      final answer = Completer<http.Response>();
      final sent = Completer<void>();
      final api = TeamApi(
        origin,
        MockClient((request) async {
          expect(request.url.toString(), 'https://hub.example/api/v2/projects');
          expect(request.headers['X-FunFleet-Space'], 'studio');
          expect(request.headers['Authorization'], isNull);
          expect(request.headers['Content-Type'], 'application/json');
          expect(request.followRedirects, isFalse);
          expect(jsonDecode(utf8.decode(request.bodyBytes))['name'], '商城');
          sent.complete();
          return answer.future;
        }),
        space: 'studio',
        onExpired: () => fail('old session callback'),
      );
      final reply = api.post('/projects', {'name': '商城'});
      await sent.future;
      api.dispose();
      answer.complete(json({'id': 'private'}));
      await expectLater(reply, throwsA(isA<TeamError>()));
    },
  );

  testWidgets('only a disabled team endpoint shows the personal console', (
    tester,
  ) async {
    var disabled = false;
    await http.runWithClient(() async {
      await tester.pumpWidget(
        TeamEntry(
          origin: origin,
          personal: const SizedBox(key: ValueKey('personal')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('personal')), findsNothing);
      disabled = true;
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('personal')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((_) async => http.Response('', disabled ? 404 : 503)));
  });

  testWidgets('narrow login never turns invite into an admin claim', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 780);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final body = <Json>[];
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          TeamEntry(
            origin: origin,
            personal: const SizedBox(),
            redirect: (_) => throw StateError('untrusted redirect'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, '邀请码'),
          'one-use',
        );
        await tester.tap(find.text('首次部署，认领管理员'));
        await tester.pumpAndSettle();
        final input = find.widgetWithText(TextField, '管理员认领码');
        expect(tester.widget<TextField>(input).controller!.text, isEmpty);
        expect(tester.widget<TextField>(input).obscureText, isTrue);
        await tester.enterText(input, 'claim');
        await tester.tap(find.text('使用 Casdoor 登录'));
        await tester.pumpAndSettle();
        expect(body, [
          {'bootstrap': 'claim'},
        ]);
        expect(find.textContaining('没有这项权限'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
      () => MockClient((r) async {
        switch (r.url.path) {
          case '/api/v2/capabilities':
            return json({'origin': origin.origin, 'team': true});
          case '/api/v2/me':
            return json({}, 401);
          case '/api/v2/auth/oidc/start':
            body.add(jsonDecode(r.body) as Json);
            return json({'url': 'http://remote.example/invalid'});
          default:
            fail(r.url.path);
        }
      }),
    );
  });

  testWidgets('revocation dismisses private project dialogs and clears names', (
    tester,
  ) async {
    var revoked = false;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          TeamEntry(origin: origin, personal: const SizedBox()),
        );
        await tester.pumpAndSettle();
        expect(find.text('项目'), findsOneWidget);
        await tester.tap(find.text('项目'));
        await tester.pumpAndSettle();
        expect(find.text('私有项目'), findsOneWidget);
        await tester.tap(find.text('新建项目'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField), '未提交草稿');
        revoked = true;
        await tester.pump(const Duration(seconds: 16));
        await tester.pumpAndSettle();
        expect(find.text('登录团队空间'), findsOneWidget);
        expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
        expect(find.text('私有项目', skipOffstage: false), findsNothing);
        expect(find.text('未提交草稿', skipOffstage: false), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
      () => MockClient((r) async {
        if (revoked) return json({}, 401);
        switch (r.url.path) {
          case '/api/v2/capabilities':
            return json({'team': true, 'origin': origin.origin});
          case '/api/v2/me':
            return json({
              'id': 'u',
              'name': 'A',
              'space': 'default',
              'role': 'owner',
              'session': 'session',
            });
          case '/api/v2/events':
            return json({}, 503);
          case '/api/v2/conversations':
            return json({'conversations': []});
          case '/api/v2/projects':
            return json({
              'projects': [
                {'id': 'p', 'name': '私有项目', 'role': 'owner'},
              ],
            });
          default:
            fail(r.url.path);
        }
      }),
    );
  });

  testWidgets(
    'a readable project downgrade dismisses the open runner credential',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 840);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var role = 'admin';
      final seen = <String>[];
      final reads = <String>[];
      final api = TeamApi(
        origin,
        MockClient((request) async {
          if (request.url.path == '/api/v2/projects/p/resources' &&
              request.method == 'POST') {
            return json({'token': 'single-use-credential'});
          }
          reads.add('${request.method} ${request.url.path}');
          seen.add(role);
          return json({
            'id': 'p',
            'name': 'Project',
            'role': role,
            'members': [],
            'resources': [
              if (role == 'admin')
                {
                  'id': 'resource',
                  'machine': 'host',
                  'root': '/srv/private',
                  'enabled': true,
                  'actions': ['read'],
                },
            ],
          });
        }),
        onExpired: () => fail('unexpected sign-out'),
      )..me = {'id': 'user'};
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    openPage(context, '项目详情', ProjectDetails(api, 'p')),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.textContaining('/srv/private'), findsOneWidget);
      await tester.ensureVisible(find.text('登记资源'));
      await tester.tap(find.text('登记资源'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, 'host');
      await tester.enterText(find.byType(TextFormField).last, '/srv/second');
      await tester.tap(find.text('登记'));
      await tester.pumpAndSettle();
      expect(find.text('single-use-credential'), findsOneWidget);
      role = 'viewer';
      api.refresh();
      for (var i = 0; i < 20 && seen.last != role; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(seen.last, 'viewer');
      expect(reads, everyElement('GET /api/v2/projects/p'));
      expect(find.text('Open'), findsOneWidget);
      expect(find.byType(ProjectDetails, skipOffstage: false), findsNothing);
      expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
      expect(
        find.text('single-use-credential', skipOffstage: false),
        findsNothing,
      );
      expect(
        find.textContaining('/srv/private', skipOffstage: false),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );
}
