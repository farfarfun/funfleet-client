import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/admin.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/catalog.dart';
import 'package:funfleet_client/team/projects.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const owner = {'id': 'owner', 'role': 'owner', 'space': 'default'};
const admin = {'id': 'admin', 'role': 'admin', 'space': 'default'};
const alice = {'id': 'a1', 'role': 'member', 'name': 'Alice', 'enabled': true};
const bob = {
  'id': 'b2',
  'role': 'guest',
  'name': 'Bob',
  'enabled': false,
  'can_change_status': false,
};

TeamApi _api(
  Json profile,
  Future<http.Response> Function(http.Request) reply,
) => TeamApi(
  Uri.parse('https://hub.example'),
  MockClient(reply),
  onExpired: () => fail('unexpected sign-out'),
)..me = profile;

void main() {
  test(
    'status controls respect Hub denial and older Hub role restrictions',
    () {
      expect(statusRestriction(admin, admin), isNotNull);
      expect(statusRestriction(admin, owner), isNotNull);
      expect(statusRestriction(admin, {...admin, 'id': 'other'}), isNotNull);
      expect(statusRestriction(admin, bob), isNotNull);
      expect(statusRestriction(admin, alice), isNull);
      expect(statusRestriction(owner, admin), isNull);
      expect(statusRestriction(owner, bob), isNotNull);
      expect(installationOwner(admin), isFalse);
      expect(installationOwner({...owner, 'space': 'second'}), isFalse);
      expect(installationOwner(owner), isTrue);
      expect(healthBytes(null), '无法获取');
      expect(healthBytes(0), '0 B');
      expect(healthBytes(1536), '1.5 KiB');
      expect(healthAge(90061), '1 天 1 小时 1 分 1 秒');
    },
  );

  testWidgets(
    'member search, status filter and confirmation on narrow screens',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 930);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final writes = <String>[];
      final api = _api(admin, (r) async {
        writes.add('${r.method} ${r.url.path} ${r.body}');
        return http.Response('{}', 200);
      });
      Widget page(bool canChange) => MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              MemberDirectory(api, [
                {...alice, 'can_change_status': canChange},
                bob,
              ], () {}),
            ],
          ),
        ),
      );
      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(page(true));
      expect(find.text('恢复'), findsNothing);
      await tap('已停用');
      expect(find.text('Alice'), findsNothing);
      expect(find.text('Bob'), findsOneWidget);
      await tap('全部');
      await tester.enterText(find.byType(TextField), ' A1 ');
      await tester.pumpAndSettle();
      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('Bob'), findsNothing);
      await tap('停用');
      expect(writes, isEmpty);
      await tester.pumpWidget(page(false));
      await tester.pumpAndSettle();
      await tap('确认停用');
      expect(find.textContaining('成员资料或权限已变化'), findsOneWidget);
      expect(writes, isEmpty);
      await tap('取消');
      expect(find.text('停用'), findsNothing);
      await tester.pumpWidget(page(true));
      await tester.pumpAndSettle();
      await tap('停用');
      await tap('确认停用');
      expect(writes, ['POST /api/v2/members/a1/status {"enabled":false}']);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );

  for (final profile in [
    owner,
    admin,
    {...owner, 'space': 'second'},
  ]) {
    testWidgets(
      'health visibility for ${profile['role']} in ${profile['space']}',
      (tester) async {
        final requests = <String>[];
        var expired = false;
        final api = _api(profile, (r) async {
          if (r.url.path != '/api/v2/audit/health')
            return http.Response('{}', 200);
          requests.add(r.method);
          if (expired) return http.Response('{"error":"REAUTH_REQUIRED"}', 403);
          return http.Response(
            jsonEncode({
              'uptime_seconds': 65,
              'database_bytes': 2048,
              'available_bytes': null,
              'last_write_ms': 7,
              'db_lock_count': 4,
              'db_lock_wait_us': 25,
              'max_db_lock_wait_us': 12,
              'private_path': 'not-a-metric',
            }),
            200,
          );
        });
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: Account(api, ([String? _]) {}, null)),
          ),
        );
        await tester.pumpAndSettle();
        expect(requests, isEmpty);
        if (installationOwner(profile)) {
          await tester.tap(find.text('站点状态'));
          await tester.pumpAndSettle();
          expect(requests, ['GET']);
          expect(find.text('1 分 5 秒'), findsOneWidget);
          expect(find.text('2.0 KiB'), findsOneWidget);
          expect(find.text('无法获取'), findsWidgets);
          expect(find.text('7 毫秒'), findsOneWidget);
          expect(find.text('6.3 微秒'), findsOneWidget);
          expect(find.text('12 微秒'), findsOneWidget);
          expect(find.textContaining('not-a-metric'), findsNothing);
          expired = true;
          await tester.ensureVisible(find.text('刷新状态'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('刷新状态'));
          await tester.pump(const Duration(milliseconds: 180));
          await tester.pumpAndSettle();
          expect(requests, ['GET', 'GET']);
          expect(find.text('2.0 KiB'), findsNothing);
          expect(find.textContaining('请前往「我的账号」'), findsOneWidget);
        } else {
          expect(find.text('站点状态'), findsNothing);
        }
        await tester.pumpWidget(const SizedBox());
        api.dispose();
      },
    );
  }

  testWidgets('ordinary owners transfer through shared contacts or exact ID', (
    tester,
  ) async {
    final writes = <Json>[];
    final routes = <String>[];
    final api = _api(alice, (r) async {
      routes.add('${r.method} ${r.url.path}');
      if (r.method == 'GET') {
        return http.Response('{"users":[{"id":"carol","name":"Carol"}]}', 200);
      }
      writes.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
      return http.Response('{}', 200);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => AssetDetails(api, 'agents', 'agent').transfer(
                context,
                {'name': 'Reviewer', 'version': 3, 'scope': 'space'},
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    await tap('Open');
    await tap('按用户 ID 转移');
    await tap('Carol · carol');
    expect(find.byType(TextFormField), findsNothing);
    await tap('确认转移');
    await tap('Open');
    await tester.enterText(find.byType(TextFormField), 'dave');
    await tap('确认转移');
    expect(routes, [
      for (var i = 0; i < 2; i++) ...[
        'GET /api/v2/conversations/contacts',
        'POST /api/v2/agents/agent/action',
      ],
    ]);
    expect(writes, [
      for (final id in ['carol', 'dave'])
        {'action': 'transfer', 'version': 3, 'owner_id': id},
    ]);
    await tester.pumpWidget(const SizedBox());
    api.dispose();
  });
}
