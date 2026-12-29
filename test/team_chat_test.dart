import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/chat.dart';
import 'package:funfleet_client/team/common.dart';
import 'package:funfleet_client/team/history.dart';
import 'package:funfleet_client/team/message_browser.dart';
import 'package:funfleet_client/team/message_selection.dart';
import 'package:funfleet_client/team/rooms.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

Json item(String id, int seq, {int version = 1, bool withdrawn = false}) => {
  'id': id,
  'seq': seq,
  'version': version,
  'withdrawn': withdrawn,
  'author_id': 'bob',
  'author_name': 'Bob',
  'author_kind': 'user',
  'text': withdrawn ? '' : 'message $id',
  'topic': '',
  'mentions': [],
  'created': 1,
};

void main() {
  test('filtered events advance, older pages never restore revoked text', () {
    final history = RoomHistory(4);
    final message = item('a', 10);
    final later = item('b', 18);
    history.snapshot({
      'generation': 4,
      'messages': [message],
      'seq': 14,
      'more': true,
    });
    expect(
      history.advance({
        'generation': 4,
        'next': 16,
        'events': [],
        'more': true,
      }),
      isTrue,
    );
    expect(history.cursor, 16);
    expect(
      history.advance({
        'generation': 4,
        'next': 22,
        'events': [
          {'kind': 'message', 'message': later},
          {'kind': 'message', 'message': later},
          {
            'kind': 'withdraw',
            'message': item('a', 10, version: 2, withdrawn: true),
          },
        ],
      }),
      isTrue,
    );
    history.snapshot({
      'generation': 4,
      'messages': [item('z', 8), message],
      'seq': 15,
    }, older: true);
    expect(history.latest.map(idOf), ['b', 'a', 'z']);
    expect(history.byId['a']!['text'], '');
    expect(history.cursor, 22);
    expect(history.advance({'generation': 4, 'reset': true}), isFalse);
    expect(() => history.advance({'generation': 5}), throwsA(isA<TeamError>()));
    expect(history.byId, isEmpty);
    expect(history.cursor, isNull);
  });

  testWidgets(
    'changing to a group excludes an already selected private assistant',
    (tester) async {
      final people = <Json>[
        {
          'id': 'person',
          'kind': 'user',
          'projects': ['p'],
        },
        {'id': 'private', 'scope': 'personal', 'kind': 'agent'},
        {'id': 'space', 'scope': 'space', 'kind': 'agent'},
        {
          'id': 'project',
          'scope': 'project',
          'project_id': 'p',
          'kind': 'agent',
        },
      ];
      expect(memberChoices(people, {'kind': 'group', 'project_id': 'p'}).keys, [
        'user:person',
        'agent:space',
        'agent:project',
      ]);
      expect(memberChoices(people, {'kind': 'group', 'project_id': 'q'}).keys, [
        'agent:space',
      ]);
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async => fail('unexpected request')),
        onExpired: () => fail('unexpected sign-out'),
      );
      Json? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => editTeam(
                  context,
                  api,
                  'room',
                  [
                    const Field(
                      'kind',
                      'kind',
                      initial: 'direct',
                      choices: {'direct': 'single', 'group': 'group'},
                    ),
                    Field(
                      'members',
                      'members',
                      initial: const ['agent:private', 'user:person'],
                      multiple: true,
                      choicesFor: (v) => memberChoices(people, v),
                    ),
                  ],
                  (v) async {
                    saved = v;
                    return v;
                  },
                  refresh: false,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('single'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('group').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(saved?['members'], ['user:person']);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );

  testWidgets(
    'unknown POST result retries the same message in the same membership',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 760);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final room = <String, dynamic>{
        'id': 'room',
        'name': 'Group',
        'owner_id': 'alice',
        'members': [],
        'mode': 'mention',
        'generation': 7,
        'version': 1,
        'seq': 0,
        'last_read_seq': 0,
      };
      final requests = <Json>[];
      final headers = <Map<String, String>>[];
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          headers.add(r.headers);
          if (r.url.path.endsWith('/room'))
            return http.Response(
              jsonEncode({...room, 'version': requests.isEmpty ? 1 : 2}),
              200,
            );
          if (r.method == 'POST') {
            requests.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
            if (requests.length == 1) return http.Response('', 503);
            return http.Response(jsonEncode(item('sent', 1)), 200);
          }
          return http.Response('{"messages":[],"generation":7,"seq":0}', 200);
        }),
        onExpired: () => fail('unexpected sign-out'),
      )..me = {'id': 'bob', 'session': 'device', 'space': 'default'};
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: Chat(api, room))),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '仅讨论');
      await tester.tap(find.text('发送'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重试发送'));
      await tester.pumpAndSettle();
      expect(requests, hasLength(2));
      for (final header in headers) {
        expect(header['X-FunFleet-Session'], 'device');
        expect(header['X-FunFleet-Space'], 'default');
      }
      expect(requests.first, requests.last);
      expect(requests.first['generation'], 7);
      expect(requests.last['room_version'], 1);
      expect(requests.first['text'], '仅讨论');
      expect(requests.first['client_msg_id'], isNotEmpty);
      expect(find.text('message sent'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );

  testWidgets(
    'a room conflict preserves the draft through refresh until the sender reviews the new audience',
    (tester) async {
      final requests = <Json>[];
      var version = 3;
      Json room() => {
        'id': 'room',
        'name': 'Review',
        'generation': 7,
        'version': version,
        'seq': 0,
        'last_read_seq': 0,
        'mode': 'mention',
        'members': [
          {'id': 'bob', 'kind': 'user', 'name': 'Bob'},
          if (version >= 4) {'id': 'carol', 'kind': 'user', 'name': 'Carol'},
        ],
      };
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          if (r.url.path.endsWith('/room')) {
            return http.Response(jsonEncode(room()), 200);
          }
          if (r.method == 'POST') {
            requests.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
            if (requests.length == 1) {
              version = 4;
              return http.Response('{}', 409);
            }
            return http.Response(jsonEncode(item('sent', 1)), 200);
          }
          return http.Response('{"messages":[],"generation":7,"seq":0}', 200);
        }),
        onExpired: () => fail('unexpected sign-out'),
      )..me = {'id': 'bob', 'role': 'member'};
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: Chat(api, room()))),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Review this draft');
      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      await tap('发送');
      expect(requests.single['room_version'], 3);
      expect(find.text('Review this draft'), findsOneWidget);
      expect(find.textContaining('草稿已保留'), findsOneWidget);
      expect(find.text('重试发送'), findsNothing);
      await tap('核对后发送');
      expect(find.textContaining('Carol · carol'), findsOneWidget);
      await tap('取消');
      expect(requests, hasLength(1));
      expect(find.textContaining('草稿已保留'), findsOneWidget);
      await tap('核对后发送');
      version = 5;
      api.refresh();
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(requests, hasLength(1));
      await tap('核对后发送');
      await tap('确认发送');
      expect(requests, hasLength(2));
      expect(requests.last['room_version'], 5);
      expect(requests.last['generation'], 7);
      expect(requests.last['client_msg_id'], isNot(requests.first['client_msg_id']));
      expect(requests.last['text'], 'Review this draft');
      expect(find.textContaining('草稿已保留'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );

  testWidgets(
    'discussion and task permissions vary independently without disabling chat',
    (tester) async {
      final room = <String, dynamic>{
        'id': 'room',
        'name': 'Group',
        'kind': 'group',
        'project_id': 'p',
        'generation': 3,
        'version': 2,
        'seq': 1,
        'last_read_seq': 1,
        'mode': 'active',
        'owner_id': 'alice',
        'allow_model': true,
        'internal': true,
        'members': [
          {'kind': 'agent', 'id': 'review', 'name': 'Reviewer'},
          {'kind': 'user', 'id': 'bob', 'name': 'Bob'},
          {'kind': 'user', 'id': 'alice', 'name': 'Alice'},
        ],
      };
      var discussion = true, execution = false;
      final writes = <Json>[];
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          if (r.method == 'POST') {
            writes.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
            return http.Response(jsonEncode(item('sent', 2)), 200);
          }
          final data = switch (r.url.pathSegments.last) {
            'room' => {...room, 'can_discuss': discussion, 'can_execute': execution},
            'messages' => {
              'messages': [item('one', 1)],
              'seq': 1,
              'generation': 3,
            },
            'discussions' => {'discussions': []},
            'receipt' => {'last_read_seq': 2},
            _ => fail(r.url.path),
          };
          return http.Response(jsonEncode(data), 200);
        }),
        onExpired: () => fail('unexpected sign-out'),
      )
        ..me = {'id': 'bob', 'role': 'member'}
        ..features = {'discussion': true};
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: Chat(api, room))),
      );
      await tester.pumpAndSettle();
      Future<void> refresh() async {
        api.refresh();
        await tester.pump(const Duration(milliseconds: 180));
        await tester.pumpAndSettle();
      }
      Future<void> menu() async {
        await tester.tap(find.byTooltip('消息操作 1'));
        await tester.pumpAndSettle();
      }
      Future<void> dismiss() async {
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();
      }
      await menu();
      expect(find.text('生成任务建议'), findsNothing);
      expect(find.text('发起主动参与讨论'), findsOneWidget);
      await dismiss();
      await tester.tap(find.byTooltip('提及成员'));
      await tester.pumpAndSettle();
      expect(find.textContaining('AI · Reviewer'), findsOneWidget);
      discussion = false;
      execution = true;
      await refresh();
      expect(find.byType(AlertDialog), findsNothing);
      await menu();
      expect(find.text('生成任务建议'), findsOneWidget);
      expect(find.text('发起主动参与讨论'), findsNothing);
      await dismiss();
      execution = false;
      await refresh();
      await tester.tap(find.byTooltip('提及成员'));
      await tester.pumpAndSettle();
      expect(find.textContaining('AI · Reviewer'), findsNothing);
      await tester.tap(find.text('Alice · alice'));
      await tester.tap(find.text('使用'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'ordinary chat');
      await tester.tap(find.text('发送'));
      await tester.pumpAndSettle();
      expect(writes.single['mentions'], ['alice']);
      expect(writes.single['skills'], isEmpty);
      expect(writes.single['text'], 'ordinary chat');
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );

  testWidgets(
    'downgrading a project role clears the active dialog and card even with an unchanged room version',
    (tester) async {
      tester.view.physicalSize = const Size(375, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      var internal = true;
      final current = <String, dynamic>{
        'id': 'room',
        'name': 'Room',
        'generation': 1,
        'version': 1,
        'seq': 2,
        'last_read_seq': 2,
        'members': [],
        'owner_id': 'alice',
        'mode': 'mention',
        'allow_model': true,
        'internal': true,
      };
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          final data = switch (r.url.path.split('/').last) {
            'room' => {...current, 'internal': internal},
            'messages' => {
              'messages': [
                item('a', 1),
                {
                  ...item('t', 2),
                  'author_kind': 'system',
                  'task_id': 'task',
                  'task_state': 'waiting',
                },
              ],
              'generation': 1,
              'seq': 2,
            },
            'discussions' => {
              'discussions': [
                {
                  'id': 'd',
                  'initiator': 'bob',
                  'status': 'running',
                  'preview': 'partial output',
                },
              ],
            },
            _ => fail('unexpected route'),
          };
          return http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
        }),
        onExpired: () => fail('unexpected sign-out'),
      )..me = {'id': 'bob'};
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openPage(context, 'Room', Chat(api, current)),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.textContaining('等待审批'), findsOneWidget);
      expect(find.text('partial output'), findsOneWidget);
      tester.view.viewInsets = const FakeViewPadding(bottom: 510);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('搜索本会话'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, 'private draft');
      internal = false;
      api.refresh();
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pumpAndSettle();
      expect(find.text('Open'), findsOneWidget);
      expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
      expect(find.byType(Chat, skipOffstage: false), findsNothing);
      expect(find.text('private draft', skipOffstage: false), findsNothing);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );

  testWidgets(
    'a withdrawal clears the narrow proposal, memory and export dialogs',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var seq = 6;
      final events = <int>[];
      final requests = <String>[];
      var invalidations = 0;
      final room = <String, dynamic>{
        'id': 'room',
        'name': 'Group',
        'project_id': 'project',
        'kind': 'group',
        'generation': 7,
        'version': 2,
        'owner_id': 'alice',
        'mode': 'mention',
        'allow_model': true,
        'internal': true,
        'members': [
          {'id': 'agent', 'kind': 'agent', 'name': 'Reviewer'},
          {'id': 'bob', 'kind': 'user', 'name': 'Bob'},
        ],
      };
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          // A refresh timer runs outside the tester.pump guard. Record the
          // call here and assert on it once pump has completed.
          requests.add('${r.method} ${r.url.pathSegments.last}@$seq');
          if (r.url.path.endsWith('/events')) {
            events.add(int.parse(r.url.queryParameters['after']!));
          }
          final data = switch (r.url.path.split('/').last) {
            'room' => {...room, 'seq': seq, 'last_read_seq': seq},
            'messages' => {
              'generation': 7,
              'seq': 6,
              'messages': [
                {
                  ...item('1', 1),
                  'text': 'Older message outside initial excerpt. refund',
                },
                for (var i = 2; i <= 6; i++) item('$i', i),
              ],
            },
            'events' => {
              'generation': 7,
              'next': seq,
              'events': [
                {
                  'kind': 'withdraw',
                  'message': switch (seq) {
                    7 => item('1', 1, version: 2, withdrawn: true),
                    8 => item('6', 6, version: 2, withdrawn: true),
                    _ => item('5', 5, version: 2, withdrawn: true),
                  },
                },
              ],
            },
            'discussions' => {'discussions': []},
            'project' => {
              'id': 'project',
              'resources': [
                {
                  'id': 'resource',
                  'enabled': true,
                  'machine': 'test',
                  'root': 'workspace',
                  'actions': ['read'],
                },
              ],
            },
            'conversations' => {
              'conversations': [room],
            },
            'preview' => {'version': 1, 'skills': []},
            _ => fail('unexpected request'),
          };
          return http.Response(jsonEncode(data), 200);
        }),
        onExpired: () => fail('unexpected sign-out'),
      )..me = {'id': 'bob', 'role': 'member', 'session': 'web'};
      api.addListener(() => invalidations++);
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: Chat(api, room))),
      );
      await tester.pumpAndSettle();
      Future<void> open(String name, [int number = 6]) async {
        await tester.tap(find.byTooltip('消息操作 $number'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
      }

      Future<void> withdraw() async {
        seq++;
        final before = invalidations;
        api.refresh();
        // The coalesced refresh and subsequent HTTP streams can finish when
        // there is no animation requesting a new frame behind the dialog.
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          if (events.lastOrNull == seq - 1 &&
              find
                  .byType(AlertDialog, skipOffstage: false)
                  .evaluate()
                  .isEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();
        final trace =
            'refreshes=$invalidations, cursor=$events, requests=$requests';
        expect(invalidations, greaterThan(before), reason: trace);
        expect(requests, everyElement(startsWith('GET ')), reason: trace);
        expect(events.lastOrNull, seq - 1, reason: trace);
        expect(
          find.text('消息已撤回', skipOffstage: false),
          findsWidgets,
          reason: trace,
        );
        expect(
          find.text('会话或来源消息已变化，请重新核对。', skipOffstage: false),
          findsWidgets,
        );
        expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
        expect(find.byType(Chat), findsOneWidget);
      }

      await open('生成任务建议');
      final search = find.widgetWithText(TextField, '搜索已加载的消息');
      await tester.enterText(search, 'ReFuNd');
      await tester.pumpAndSettle();
      expect(find.byType(CheckboxListTile), findsOneWidget);
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pumpAndSettle();
      expect(find.text('选择来源消息 · 已选 2 条'), findsOneWidget);
      await withdraw();
      expect(
        find.textContaining('Older message', skipOffstage: false),
        findsNothing,
      );
      await open('记录为记忆');
      await withdraw();
      expect(
        find.textContaining('message 6', skipOffstage: false),
        findsNothing,
      );
      expect(find.text('消息已撤回'), findsWidgets);
      await open('导出所选消息', 5);
      expect(find.text('确认下载 JSON'), findsOneWidget);
      await withdraw();
      expect(
        find.textContaining('message 5', skipOffstage: false),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );

  test(
    'exports require a browser membership and only carry current identifiers',
    () {
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((_) async => fail('unexpected request')),
        onExpired: () => fail('unexpected sign-out'),
      )..me = {'id': 'bob', 'role': 'member', 'session': 'browser'};
      const room = <String, dynamic>{
        'id': 'r',
        'generation': 9,
        'project_id': 'p',
        'internal': true,
        'members': [
          {'id': 'bob', 'kind': 'user'},
        ],
      };
      expect(canExportRoom(api, room), isTrue);
      expect(canExportRoom(api, {...room, 'internal': false}), isFalse);
      expect(canExportRoom(api, {...room, 'members': []}), isFalse);
      api.me['role'] = 'guest';
      expect(canExportRoom(api, room), isFalse);
      api.me = {'id': 'bob', 'role': 'member'};
      expect(canExportRoom(api, room), isFalse);
      final first = item('old', 2, version: 4), second = item('new', 7);
      final messages = [second, first];
      final request = exportInput(room, messages, ['new', 'old']);
      expect(request, {
        'generation': 9,
        'messages': [
          {'id': 'old', 'version': 4},
          {'id': 'new', 'version': 1},
        ],
      });
      final response = <String, dynamic>{
        'schemaVersion': 1,
        'room': 'r',
        'exportedAt': 1,
        'messages': messages,
      };
      expect(matchesExport(room, request, response), isTrue);
      expect(
        matchesExport(room, request, {...response, 'room': 'other'}),
        isFalse,
      );
      expect(
        matchesExport(room, request, {
          ...response,
          'messages': [first, first],
        }),
        isFalse,
      );
      expect(
        matchesExport(room, request, {
          ...response,
          'messages': [item('old', 2, version: 5), second],
        }),
        isFalse,
      );
      for (final invalid in [
        {...first, 'text': '  '},
        {...first, 'task_id': 'task'},
        {...first, 'kind': 'task'},
        {...first, 'withdrawn': true},
      ]) {
        expect(exportable(invalid), isFalse);
        expect(
          () => exportInput(room, [invalid], ['old']),
          throwsFormatException,
        );
      }
      for (final invalid in <List<String>>[
        [],
        ['old', 'old'],
        List.generate(33, (i) => 'm$i'),
      ]) {
        expect(
          () => exportInput(room, messages, invalid),
          throwsFormatException,
        );
      }
      api.dispose();
    },
  );

  testWidgets(
    'search keeps the topic and reloads a previous page after a withdrawal',
    (tester) async {
      final requests = <Uri>[];
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((request) async {
          requests.add(request.url);
          final old = request.url.queryParameters['before'] != null;
          return http.Response(
            jsonEncode({
              'generation': 1,
              'more': !old,
              'messages': [
                old
                    ? item('older', 2)
                    : item('newest', 77, withdrawn: requests.length > 2),
              ],
            }),
            200,
          );
        }),
        onExpired: () => fail('unexpected sign-out'),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MessageBrowser(
              api,
              '/conversations/r',
              1,
              const {'q': '问题 & 退款', 'topic': '积分/现金'},
              onDenied: () => fail('unexpected denial'),
              onReply: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('message newest'), findsOneWidget);
      await tester.tap(find.text('更早的消息'));
      await tester.pumpAndSettle();
      expect(find.text('message older'), findsOneWidget);
      expect(requests.last.queryParameters, {
        'q': '问题 & 退款',
        'topic': '积分/现金',
        'before': '77',
        'limit': '50',
      });
      await tester.tap(find.text('更新的消息'));
      await tester.pumpAndSettle();
      expect(requests.length, 3);
      expect(requests.first, requests.last);
      expect(find.text('message newest'), findsNothing);
      expect(find.text('消息已撤回'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );
}
