import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/common.dart';
import 'package:funfleet_client/team/projects.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final role in ['owner', 'admin', 'viewer']) {
    testWidgets('$role project actions respect ownership and revision', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1080, 1300);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final owner = role == 'owner';
      var blocked = true;
      final writes = <String>[];
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          if (r.method != 'GET') {
            writes.add('${r.url.path} ${r.body}');
            if (blocked) return http.Response('{}', 409);
            return http.Response('{}', 200);
          }
          if (r.url.path.endsWith('/contacts')) {
            return http.Response('{"users":[{"id":"bob","name":"Bob"}]}', 200);
          }
          return http.Response(
            jsonEncode({
              'id': 'p',
              'name': 'Project',
              'role': role,
              'version': 9,
              'members': [
                {'id': 'alice', 'name': 'Alice', 'role': role},
              ],
              'resources': [],
              'can_archive': owner && !blocked,
              'archive_blockers': [
                if (blocked && owner) ...['rooms', 'tasks'],
              ],
            }),
            200,
          );
        }),
        onExpired: () => fail('unexpected sign-out'),
      )..me = {'id': 'alice', 'role': 'member', 'session': 'web'};
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                child: const Text('Open'),
                onPressed: () =>
                    openPage(context, '项目详情', ProjectDetails(api, 'p')),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String text) async {
        await tester.ensureVisible(find.text(text));
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      await tap('Open');
      expect(find.byTooltip('调整成员权限'), findsNothing);
      if (owner) {
        expect(find.text('退出项目'), findsNothing);
        expect(find.textContaining('请先关闭所有项目群'), findsOneWidget);
        expect(find.textContaining('核对未知结果'), findsOneWidget);
        final button = find.ancestor(
          of: find.text('归档项目'),
          matching: find.byWidgetPredicate((w) => w is TextButton),
        );
        expect(tester.widget<TextButton>(button).onPressed, isNull);
        blocked = false;
        api.refresh();
        await tester.pump(const Duration(milliseconds: 180));
        await tester.pumpAndSettle();
      } else {
        expect(find.text('归档项目'), findsNothing);
        if (role == 'admin') {
          await tap('添加成员');
          expect(find.text('按用户 ID 添加'), findsWidgets);
          await tester.enterText(find.byType(TextFormField), 'carol');
          await tap('保存');
          expect(find.textContaining('转让群主或关闭该群'), findsOneWidget);
          expect(writes.removeLast(), '/api/v2/projects/p/members {"user":"carol","role":"viewer","version":9}');
          await tap('取消');
        } else {
          expect(find.text('添加成员'), findsNothing);
          expect(find.text('邀请加入'), findsNothing);
        }
        await tap('退出项目');
        await tap('确认退出');
        expect(find.textContaining('转让群主或关闭该群'), findsOneWidget);
        expect(writes.removeLast(), '/api/v2/projects/p/leave {"version":9}');
        await tap('取消');
        blocked = false;
      }
      await tap(owner ? '归档项目' : '退出项目');
      expect(writes, isEmpty);
      await tap(owner ? '确认归档' : '确认退出');
      expect(writes, [
        '/api/v2/projects/p/${owner ? 'archive' : 'leave'} {"version":9}',
      ]);
      expect(find.text('Open'), findsOneWidget);
      expect(find.byType(ProjectDetails, skipOffstage: false), findsNothing);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    });
  }
}
