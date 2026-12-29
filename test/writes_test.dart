import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/main.dart';
import 'package:funfleet_client/writes.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const thread = 'd6b2bb03-e642-4fcc-a777-d263232bdd0d';
const root = '/api/v2/writes';
const machine = {
  'name': 'alpha',
  'agents': ['codex'],
  'workspaces': ['docs'],
  'project': 1,
  'online': 1,
  'writeIsolation': 1,
};

http.Response reply(Map data) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), 200);

Finder selectable(String text) => find.byWidgetPredicate(
  (widget) => widget is SelectableText && widget.data?.contains(text) == true,
);

Future<void> tap(
  WidgetTester tester,
  Finder finder, {
  bool twice = false,
}) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  if (twice) await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('only the owner can enter an enabled isolated Codex thread', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1080, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    var owner = false, enabled = true, desktop = false, terminal = false;
    var isolation = 1, online = 1, reads = 0;
    String? tree;
    final client = MockClient((request) async {
      switch (request.url.path) {
        case '/api/auth':
          return reply({'token': 'signed'});
        case '/api/v1/events':
          return http.Response('', 503);
        case '/api/v1/fleet':
          return reply({
            'owner': owner,
            'writesEnabled': enabled,
            'desktopView': desktop,
            'terminalControlled': terminal,
            'worktree': tree,
            'machines': [
              {...machine, 'writeIsolation': isolation, 'online': online},
            ],
            'sessions': [
              {
                'thread': thread,
                'workspace': 'docs',
                'title': 'Example',
                'machine': 'alpha',
                'agent': 'codex',
                'state': 'done',
              },
            ],
            'messages': [],
            'approvals': [],
          });
        case root:
          expectSync(request.headers['Authorization'], 'Bearer signed');
          expectSync(request.url.queryParameters, {'thread': thread});
          reads++;
          return reply({'tasks': []});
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
        'token',
      );
      await tap(tester, find.text('连接 Hub'));
      await tap(tester, find.text('Example'));
      expect(find.textContaining('普通消息只读'), findsOneWidget);
      expect(find.text('单次写入'), findsNothing);
      Future<void> hidden() async {
        await tap(tester, find.byTooltip('刷新'));
        expect(find.text('单次写入'), findsNothing);
        expect(find.text('写入记录'), findsNothing);
        expect(reads, 0);
      }

      owner = true;
      enabled = false;
      await hidden();
      enabled = true;
      isolation = 0;
      await hidden();
      isolation = 1;
      desktop = true;
      await hidden();
      desktop = false;
      tree = 'separate';
      await hidden();
      tree = null;
      terminal = true;
      await hidden();
      terminal = false;
      online = 0;
      await tap(tester, find.byTooltip('刷新'));
      expect(find.text('单次写入'), findsNothing);
      await tap(tester, find.text('写入记录'));
      expect(find.text('核对授权范围'), findsNothing);
      await tap(tester, find.byTooltip('返回会话'));
      online = 1;
      await tap(tester, find.byTooltip('刷新'));
      await tap(tester, find.text('单次写入'));
      expect(find.text('核对授权范围'), findsOneWidget);
      owner = false;
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.byType(WriteReview), findsNothing);
      expect(find.text('单次写入'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }, () => client);
  });

  for (final width in [360.0, 1200.0]) {
    testWidgets(
      'single-use approval, offline stop, discard then keep at $width px',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final tasks = <Map>[];
        final ids = <String>[], actions = <String>[];
        var preparations = 0, approvals = 0, stops = 0;
        const input = {
          'thread': thread,
          'path': 'lib/边界.dart',
          'prompt': '修复边界错误',
          'model': 'codex-test',
        };
        final scope = {
          ...input,
          'machine': 'alpha',
          'workspace': 'docs',
          'head': 'a' * 40,
          'digest': 'b' * 64,
        };
        final client = MockClient((request) async {
          expectSync(request.headers['Authorization'], 'Bearer signed');
          expectSync(request.followRedirects, isFalse);
          if (request.method == 'GET') {
            if (request.url.path == root) {
              expectSync(request.url.queryParameters, {'thread': thread});
              return reply({'tasks': tasks});
            }
            expectSync(request.url.path, '$root/${tasks.first['id']}/diff');
            return reply({
              'path': input['path'],
              'copyId': tasks.first['id'],
              'diff': tasks.length == 1 ? '' : '-old\n+new',
              'drift': tasks.length == 2,
            });
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
          final body = jsonDecode(request.body);
          expectSync(request.method, 'POST');
          if (request.url.path == '$root/prepare') {
            preparations++;
            expectSync(body, input);
            return reply({'scope': scope, 'dirty': true});
          }
          if (request.url.path == root) {
            expectSync(body['scope'], scope);
            ids.add(body['id']);
            if (ids.length == 1 && width == 1200)
              throw TimeoutException('before');
            tasks.insert(0, {
              'id': body['id'],
              'generation': tasks.length + 1,
              'scope': scope,
              'expires': 2000000000,
              'state': 'requested',
              'dirty': null,
            });
            if (ids.length == 1) throw TimeoutException('after');
            return reply(tasks.first);
          }
          final task = tasks.first;
          expectSync(
            request.url.path,
            '$root/${task['id']}/${request.url.pathSegments.last}',
          );
          expectSync(body['generation'], task['generation']);
          switch (request.url.pathSegments.last) {
            case 'approve':
              expectSync(body['scope'], scope);
              approvals++;
              task['state'] = 'running';
              task['dirty'] = 1;
            case 'stop':
              stops++;
              task['state'] = 'stopping';
            case 'resolve':
              expectSync(task['state'], 'review');
              actions.add(body['action']);
              if (task['decision'] == null) {
                task['decision'] = body['action'];
                throw TimeoutException('decision stored, reply lost');
              }
              expectSync(body['action'], task['decision']);
              task['state'] = body['action'] == 'discard'
                  ? 'discarded'
                  : 'kept';
            default:
              fail(request.url.path);
          }
          return reply(task);
        });

        Future<void> show({bool connected = true, int online = 1}) async {
          await tester.pumpWidget(
            MaterialApp(
              home: WriteReview(
                client: client,
                headers: const {
                  'Authorization': 'Bearer signed',
                  'Content-Type': 'application/json',
                },
                endpoint: Uri.parse('https://fixture.example$root'),
                thread: thread,
                machine: {...machine, 'online': online},
                workspace: 'docs',
                model: '',
                connected: connected,
                onClose: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await show();
        expect(find.text('暂无写入记录'), findsOneWidget);
        for (final discard in [true, false]) {
          await tester.enterText(
            find.widgetWithText(TextField, '已跟踪文件的相对路径'),
            input['path']!,
          );
          await tester.enterText(
            find.widgetWithText(TextField, '本次修改指令'),
            input['prompt']!,
          );
          await tester.enterText(
            find.widgetWithText(TextField, '模型 ID'),
            input['model']!,
          );
          await tap(tester, find.text('核对授权范围'), twice: true);
          if (discard) {
            expect(find.textContaining('请求超时'), findsOneWidget);
            expect(ids, hasLength(1));
            await tap(tester, find.byTooltip('刷新写入状态'));
            if (width == 1200) {
              await tap(tester, find.text('用原编号重试申请'));
              expect(ids, [ids.first, ids.first]);
            }
          }
          expect(find.textContaining('基线包含未提交修改'), findsOneWidget);
          expect(find.textContaining('批准与领取截止'), findsOneWidget);
          expect(approvals, discard ? 0 : 1);
          await tap(tester, find.text('仅批准这一次'), twice: true);
          expect(find.text('正在修改副本'), findsOneWidget);
          if (discard) {
            await show(online: 0);
            await tap(tester, find.text('停止写入'), twice: true);
            expect(find.textContaining('停止中，尚未确认'), findsOneWidget);
            await show(connected: false);
            expect(find.textContaining('Hub 已断开'), findsOneWidget);
            tasks.first['state'] = 'unknown';
            await show();
            expect(find.textContaining('状态未知，尚未确认'), findsOneWidget);
            expect(find.text('查看差异'), findsNothing);
            expect(find.text('丢弃副本'), findsNothing);
          }
          tasks.first['state'] = 'review';
          await tap(tester, find.byTooltip('刷新写入状态'));
          expect(find.text('丢弃副本'), findsNothing);
          await tap(tester, find.text('查看差异'));
          if (discard) {
            expect(find.text('副本没有差异'), findsOneWidget);
            await tap(tester, find.text('丢弃副本'));
            expect(actions, isEmpty);
            await tap(tester, find.text('确认丢弃'), twice: true);
          } else {
            expect(find.textContaining('基线冲突'), findsOneWidget);
            expect(selectable('+new'), findsOneWidget);
            await tap(tester, find.text('保留副本'), twice: true);
          }
          expect(find.textContaining('请求超时'), findsOneWidget);
          await tester.pumpWidget(const SizedBox());
          await show();
          await tap(tester, find.textContaining(discard ? '已请求丢弃' : '已请求保留'));
          expect(find.text('查看差异'), findsNothing);
          expect(find.text(discard ? '重试保留' : '重试丢弃'), findsNothing);
          await tap(tester, find.text(discard ? '重试丢弃' : '重试保留'), twice: true);
          expect(find.text(discard ? '已丢弃副本' : '已保留副本'), findsOneWidget);
          await tap(tester, find.byTooltip('返回写入记录'));
        }
        expect(ids.toSet(), hasLength(2));
        expect(preparations, 2);
        expect(approvals, 2);
        expect(stops, 1);
        expect(actions, ['discard', 'discard', 'keep', 'keep']);
        await tester.pumpWidget(const SizedBox());
        await show();
        await tap(tester, find.textContaining('已保留副本'));
        expect(selectable(tasks.first['id']), findsWidgets);
        await tap(tester, find.text('查看差异'));
        expect(selectable('+new'), findsOneWidget);
        expect(find.text('丢弃副本'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
