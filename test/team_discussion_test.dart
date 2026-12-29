import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/chat.dart';
import 'package:funfleet_client/team/discussion.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const Json room = {
  'id': 'room',
  'name': 'Group',
  'generation': 7,
  'seq': 0,
  'last_read_seq': 0,
  'version': 3,
  'internal': true,
  'project_id': 'p',
  'mode': 'host',
  'owner_id': 'alice',
  'allow_model': true,
  'members': [
    {'id': 'agent', 'name': '评审员', 'kind': 'agent'},
  ],
};

const Json discussion = {
  'id': 'refund',
  'generation': 9,
  'initiator': 'alice',
  'status': 'running',
  'topic': '退费',
  'mode': 'host',
  'budget': 2000,
  'tokens': 300,
  'max_calls': 6,
  'calls': 2,
  'can_interject': true,
};

TeamApi apiFor(Future<http.Response> Function(http.Request) handle) =>
    TeamApi(
        Uri.parse('https://hub.example'),
        MockClient(handle),
        onExpired: () => fail('unexpected sign-out'),
      )
      ..me = {'id': 'alice', 'role': 'member'}
      ..features = {'discussion': true};

http.Response reply(Json data) =>
    http.Response.bytes(utf8.encode(jsonEncode(data)), 200);

void main() {
  testWidgets(
    'only the chosen topic receives a plain-text supplement or stop',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final sent = <Json>[], stopped = <Json>[];
      final api = apiFor((r) async {
        if (r.url.path.endsWith('/room')) {
          return reply({...room, 'version': sent.isEmpty ? 3 : 4});
        }
        if (r.url.path.endsWith('/discussions')) {
          return reply({
            'discussions': [
              {...discussion, 'preview': '退费分片'},
              {
                ...discussion,
                'id': 'main',
                'topic': '',
                'generation': 3,
                'can_interject': false,
                'preview': '主讨论分片',
              },
            ],
          });
        }
        if (r.url.path.endsWith('/refund/stop')) {
          stopped.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
          return reply({'status': 'stopping'});
        }
        if (r.url.path.endsWith('/messages')) {
          if (r.method == 'GET')
            return reply({'seq': 0, 'generation': 7, 'messages': []});
          sent.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
          if (sent.length == 1) return http.Response('', 503);
          return reply({'id': 'new'});
        }
        fail('unexpected route');
      });
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: Chat(api, room))),
      );
      await tester.pumpAndSettle();
      expect(find.text('主讨论分片'), findsOneWidget);
      expect(find.text('退费分片'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('主讨论分片')).dy,
        lessThan(tester.getTopLeft(find.text('退费分片')).dy),
      );
      expect(find.text('补充发言'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '未发送的草稿');
      await tester.tap(find.text('补充发言'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '字' * 683);
      await tester.tap(find.text('发送补充'));
      await tester.pumpAndSettle();
      expect(find.textContaining('超过 2,048 字节'), findsOneWidget);
      expect(sent, isEmpty);
      await tester.enterText(find.byType(TextFormField), '只检查到账时间');
      await tester.tap(find.text('发送补充'));
      await tester.pumpAndSettle();
      api.refresh();
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pumpAndSettle();
      await tester.tap(find.text('发送补充'));
      await tester.pumpAndSettle();
      expect(sent, hasLength(2));
      expect(sent.first, sent.last);
      expect(sent.first['client_msg_id'], isNotEmpty);
      expect(sent.first, {
        'generation': 7,
        'room_version': 3,
        'client_msg_id': sent.first['client_msg_id'],
        'discussion_id': 'refund',
        'discussion_generation': 9,
        'topic': '退费',
        'text': '只检查到账时间',
      });
      expect(find.text('未发送的草稿'), findsOneWidget);
      final stop = find.descendant(
        of: find.byKey(const ValueKey('refund')),
        matching: find.text('停止讨论'),
      );
      await tester.ensureVisible(stop);
      await tester.tap(stop);
      await tester.pumpAndSettle();
      expect(stopped, [
        {'generation': 9},
      ]);
      await tester.tap(find.text('继续此话题'));
      await tester.pumpAndSettle();
      expect(find.text('# 退费'), findsOneWidget);
      expect(find.text('未发送的草稿'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );

  testWidgets('a conflicting supplement cannot move to a newer audience', (
    tester,
  ) async {
    final sent = <Json>[];
    final current = {...room};
    final api = apiFor((request) async {
      sent.add(jsonDecode(utf8.decode(request.bodyBytes)) as Json);
      if (sent.length == 1) return http.Response('{}', 409);
      return reply({'id': 'ok'});
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => interject(context, api, current, discussion),
              child: const Text('补充'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    await tap('补充');
    current['version'] = 4;
    await tester.enterText(find.byType(TextFormField), '核对公开说明');
    await tap('发送补充');
    expect(sent.single['room_version'], 3);
    expect(find.textContaining('核对会话后重新补充发言'), findsOneWidget);
    await tap('发送补充');
    expect(sent, hasLength(1));
    await tap('取消');
    await tap('补充');
    await tester.enterText(find.byType(TextFormField), '核对公开说明');
    await tap('发送补充');
    expect(sent.last['room_version'], 4);
    expect(sent.last['client_msg_id'], isNot(sent.first['client_msg_id']));
    await tester.pumpWidget(const SizedBox());
    api.dispose();
  });

  testWidgets(
    'history distinguishes pinned and loaded skills and explains interruptions',
    (tester) async {
      final api = apiFor(
        (r) async => reply({
          'discussions': [
            {
              ...discussion,
              'status': 'interrupted',
              'reason': 'HUB_RESTART',
              'turns': [
                {
                  'agent_id': 'agent',
                  'version': 2,
                  'status': 'completed',
                  'role': 'invite',
                  'model': 'codex-test',
                  'reserved': 400,
                  'used': 80,
                  'skills': [
                    {
                      'name': '测试',
                      'source': 'git',
                      'version': 4,
                      'policy': 'always',
                      'loaded': true,
                    },
                    {
                      'name': '审查',
                      'source': 'manual',
                      'version': 3,
                      'policy': 'manual',
                      'loaded': false,
                    },
                  ],
                },
              ],
            },
          ],
        }),
      );
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: DiscussionList(api, room))),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('评审员 · agent · v2'), findsOneWidget);
      expect(find.textContaining('服务重启，讨论已中断。'), findsOneWidget);
      expect(find.textContaining('2/6 次 · 300/2000 Token'), findsOneWidget);
      expect(find.textContaining('主持人提议 · 已完成 · codex-test'), findsOneWidget);
      expect(
        find.textContaining('预留 400 Token · 实际使用 80 Token'),
        findsOneWidget,
      );
      expect(
        find.textContaining('测试 · v4 · Git 固定提交 · 常驻 · 已加载'),
        findsOneWidget,
      );
      expect(find.textContaining('审查 · v3 · 手动编写 · 手动 · 未选用'), findsOneWidget);
      expect(find.text('停止讨论'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );

  test('supplements require explicit admission for this user and room', () {
    final api = apiFor((r) async => fail('unexpected request'));
    expect(canInterject(api, room, discussion), isTrue);
    expect(
      canInterject(api, room, {...discussion, 'can_interject': false}),
      isFalse,
    );
    expect(
      canInterject(api, room, {...discussion, 'status': 'stopping'}),
      isFalse,
    );
    expect(
      canInterject(api, {...room, 'internal': false}, discussion),
      isFalse,
    );
    api.me['role'] = 'guest';
    expect(canInterject(api, room, discussion), isFalse);
    api.dispose();
  });
}
