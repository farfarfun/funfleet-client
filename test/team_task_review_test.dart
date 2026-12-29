import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/tasks.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const task = <String, dynamic>{
  'id': 'job',
  'user': 'alice',
  'project': 'p',
  'generation': 4,
  'state': 'waiting',
  'instruction': 'Review proposal',
  'action': 'read',
  'budget': 60,
  'room': 'source',
  'recipient': 'source',
  'agent': 'review',
  'sources': [
    {'id': 'source-text', 'seq': 1, 'version': 1, 'text': 'one'},
  ],
};
const approval = <String, dynamic>{
  'id': 'first',
  'digest': 'hash',
  'expires': 200,
  'operation': {
    'model': 'test',
    'action': 'read',
    'provider': 'https://models.example',
    'path': 'review.md',
  },
};
const room = <String, dynamic>{
  'id': 'target',
  'kind': 'group',
  'name': 'Delivery',
  'version': 1,
  'members': [
    {'id': 'alice', 'name': 'Alice', 'kind': 'user', 'generation': 1},
  ],
  'external': 'off',
};

class _Fixture {
  Json current = {...task, 'approval': approval};
  Json destination = {...room};
  final writes = <String>[];
  final bodies = <Json>[];

  late final api = TeamApi(
    Uri.parse('https://hub.example'),
    MockClient((r) async {
      http.Response reply(Json body) =>
          http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
      if (r.method == 'POST') {
        writes.add(r.url.path);
        bodies.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
        if (r.url.path.endsWith('/preview')) {
          return reply({
            ...destination,
            ...bodies.last,
            'id': 'preview-${writes.length}',
            'expires': 400,
          });
        }
        return reply({});
      }
      return switch (r.url.path) {
        '/api/v2/tasks/job' => reply(current),
        '/api/v2/tasks' => reply({'tasks': [current]}),
        '/api/v2/projects' => reply({'projects': [{'id': 'p', 'name': 'Ocean'}]}),
        '/api/v2/conversations' => reply({'conversations': [destination]}),
        '/api/v2/conversations/target' => reply(destination),
        '/api/v2/projects/p' => reply({'id': 'p', 'name': 'Ocean'}),
        _ => fail(r.url.path),
      };
    }),
    onExpired: () => fail('unexpected sign-out'),
  )..me = {'id': 'alice', 'role': 'member', 'server_time': 100};

  Future<void> mount(WidgetTester tester, {bool list = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1120, 1400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: list ? Tasks(api) : TaskDetails(api, 'job')),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> refresh(WidgetTester tester) async {
    api.refresh();
    await tester.pump(const Duration(milliseconds: 180));
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    api.dispose();
  }
}

Future<void> tap(WidgetTester tester, String text) async {
  final target = find.text(text).last;
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  test('approval and delivery guards ignore read receipts, never membership changes', () {
    final waiting = {...task, 'approval': approval};
    final guard = TaskReview(waiting)..target({...room, 'room': room['id']});
    for (final changed in <Json>[
      task,
      {...waiting, 'generation': 5},
      {...waiting, 'approval': {...approval, 'digest': 'different'}},
      {...waiting, 'approval': {...approval, 'id': 'other'}},
      {...waiting, 'redacted': true},
      {...waiting, 'sources': [{'id': 'source-text', 'version': 2}]},
    ]) {
      expect(guard.matches(changed), isFalse);
    }
    expect(guard.matches(waiting), isTrue);
    expect(guard.matchesRoom({...room, 'last_read_seq': 20}), isTrue);
    for (final changed in <Json?>[
      null,
      {...room, 'id': 'other'},
      {...room, 'version': 2},
      {...room, 'external': 'full'},
      {...room, 'members': []},
      {...room, 'members': [{...rows(room['members']).single, 'generation': 2}]},
    ]) {
      expect(guard.matchesRoom(changed), isFalse);
    }
  });

  testWidgets('search only uses authorized fields after source removal', (
    tester,
  ) async {
    final f = _Fixture();
    await f.mount(tester, list: true);
    Future<void> search(String term) async {
      await tester.enterText(find.byType(TextField), term);
      await tester.pumpAndSettle();
    }
    await search('Ocean');
    expect(find.text('Review proposal'), findsOneWidget);
    f.current = {...task, 'redacted': true};
    await f.refresh(tester);
    expect(find.text('暂无匹配的任务。'), findsOneWidget);
    await search('proposal');
    expect(find.text('暂无匹配的任务。'), findsOneWidget);
    await search('JOB');
    expect(find.text('来源不可见的任务'), findsOneWidget);
    expect(find.textContaining('Review proposal'), findsNothing);
    expect(find.textContaining('Ocean'), findsNothing);
    expect(f.writes, isEmpty);
    await f.close(tester);
  });

  testWidgets('expiry, a replaced challenge and a silent revoke block approval', (
    tester,
  ) async {
    final f = _Fixture();
    await f.mount(tester);
    await tap(tester, '核对并批准');
    expect(find.text('批准一次'), findsOneWidget);
    f.current = {...task, 'approval': {...approval, 'id': 'second'}};
    await f.refresh(tester);
    expect(find.byType(AlertDialog), findsNothing);
    await tap(tester, '核对并批准');
    f.current = {...task, 'state': 'cancelled'};
    await tap(tester, '批准一次');
    await f.refresh(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('核对并批准'), findsNothing);
    f.current = {...task, 'approval': {...approval, 'expires': 102}};
    await f.refresh(tester);
    await tap(tester, '核对并批准');
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(f.writes, isEmpty);
    await f.close(tester);
  });

  testWidgets('publication requires a fresh preview after an audience change', (
    tester,
  ) async {
    final f = _Fixture()..current = {...task, 'state': 'completed', 'result': 'hidden'};
    await f.mount(tester);
    Future<void> preview() async {
      await tap(tester, '审阅并发布摘要');
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tap(tester, 'Delivery · target');
      await tester.enterText(find.byType(TextFormField), 'Reviewed summary');
      await tap(tester, '预览发布');
      expect(find.text('确认发布'), findsOneWidget);
    }
    await preview();
    f.destination = {...room, 'version': 2, 'external': 'notice'};
    await f.refresh(tester);
    expect(find.byType(AlertDialog), findsNothing);
    await preview();
    f.destination = {...room, 'version': 3, 'external': 'full'};
    await tap(tester, '确认发布');
    await f.refresh(tester);
    expect(find.byType(AlertDialog), findsNothing);
    await preview();
    await tap(tester, '确认发布');
    expect(f.writes, [
      '/api/v2/tasks/job/preview',
      '/api/v2/tasks/job/preview',
      '/api/v2/tasks/job/preview',
      '/api/v2/tasks/job/publish',
    ]);
    expect(f.bodies.last, {'id': 'preview-3', 'version': 3});
    await f.close(tester);
  });
}
