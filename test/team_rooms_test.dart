import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/chat.dart';
import 'package:funfleet_client/team/common.dart';
import 'package:funfleet_client/team/message_selection.dart';
import 'package:funfleet_client/team/rooms.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

http.Response response(Json value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), 200);

const owner = {'kind': 'user', 'id': 'alice', 'name': 'Alice'};
const group = <String, dynamic>{
  'id': 'room',
  'name': 'Review',
  'kind': 'group',
  'owner_id': 'alice',
  'project_bound': true,
  'project_id': null,
  'allow_model': true,
  'external': 'notice',
  'mode': 'mention',
  'generation': 2,
  'seq': 7,
  'last_read_seq': 7,
  'visible_from': 7,
  'version': 4,
  'members': [
    owner,
    {'id': 'bob', 'kind': 'user', 'name': 'Bob', 'guest': true},
  ],
};

void main() {
  test('group participants are invited, single chats keep one member', () {
    final form = {
      'kind': 'group',
      'name': 'Review',
      'members': ['agent:help', 'user:bob'],
      'user': 'bob',
      'project_id': 'p',
      'allow_model': true,
    };
    expect(roomInput(form, 'alice'), {
      'kind': 'group',
      'name': 'Review',
      'project_id': 'p',
      'allow_model': true,
      'members': [
        {'kind': 'agent', 'id': 'help'},
      ],
      'invitees': ['bob'],
    });
    expect(
      () => roomInput({...form, 'kind': 'direct'}, 'alice'),
      throwsFormatException,
    );
    final direct = roomInput({
      ...form,
      'kind': 'direct',
      'members': ['user:bob'],
    }, 'alice');
    expect(direct.containsKey('project_id'), isFalse);
    expect(direct.containsKey('invitees'), isFalse);
    expect(direct['members'], [
      {'kind': 'user', 'id': 'bob'},
    ]);
    expect(
      () => roomInput({...form, 'user': 'alice'}, 'alice'),
      throwsFormatException,
    );
  });

  test('members select contacts from shared projects', () async {
    final paths = <String>[];
    final api = TeamApi(
      Uri.parse('https://hub.example'),
      MockClient((r) async {
        paths.add(r.url.path);
        if (r.url.path.endsWith('/contacts')) {
          return response({
            'users': [
              {'id': 'alice'},
              {'id': 'bob', 'projects': ['p']},
              {'id': 'carol', 'projects': []},
              {'id': 'hidden', 'enabled': false},
            ],
          });
        }
        return response({'agents': []});
      }),
      onExpired: () => fail('unexpected sign-out'),
    )..me = {'id': 'alice', 'role': 'member', 'session': 's'};
    final people = await candidates(api);
    expect(paths, ['/api/v2/conversations/contacts', '/api/v2/agents']);
    expect(memberChoices(people, {'kind': 'direct'}).keys, [
      'user:bob',
      'user:carol',
    ]);
    expect(memberChoices(people, {'kind': 'group', 'project_id': 'p'}).keys, [
      'user:bob',
    ]);
    expect(roomProject(group), '项目群');
    expect(isProjectRoom({'project_id': 'older'}), isTrue);
    expect(canExportRoom(api, group), isFalse);
    api.dispose();
  });

  for (final accept in [true, false]) {
    testWidgets('a narrow inbox previews the policy before accept=$accept', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 820);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final replies = <Json>[];
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          switch (r.url.path) {
            case '/api/v2/conversations':
              return response({
                'conversations': [if (accept && replies.isNotEmpty) group],
                'invitations': [
                  if (replies.isEmpty)
                    {
                      ...group,
                      'invitation_id': 'invite',
                      'inviter': owner,
                      'expires': 1900000000,
                    },
                ],
              });
            case '/api/v2/conversations/invites/respond':
              replies.add(jsonDecode(r.body) as Json);
              return response(accept ? group : {'declined': true});
            case '/api/v2/conversations/room':
              return response(group);
            case '/api/v2/conversations/room/messages':
              return response({'messages': [], 'generation': 2, 'seq': 7});
            case '/api/v2/conversations/room/discussions':
              return response({'discussions': []});
            default:
              fail(r.url.path);
          }
        }),
        onExpired: () => fail('unexpected sign-out'),
      )..me = {'id': 'bob', 'role': 'guest', 'session': 's'};
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Inbox(api))));
      await tester.pumpAndSettle();
      expect(find.text('新建会话'), findsNothing);
      await tester.tap(find.text(accept ? '查看并加入' : '拒绝邀请'));
      await tester.pumpAndSettle();
      final preview = tester.widget<ReadableText>(find.byType(ReadableText));
      expect(preview.text, contains('从入群后的第 7 条记录开始可见'));
      expect(preview.text, contains('允许模型使用群内可见内容'));
      expect(preview.text, contains('外部渠道 · 仅提醒'));
      expect(preview.text, contains('项目群'));
      expect(replies, isEmpty);
      await tester.tap(find.text(accept ? '加入群聊' : '确认拒绝'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(replies, [
        {'invitation_id': 'invite', 'accept': accept},
      ]);
      expect(find.byType(Chat), accept ? findsOneWidget : findsNothing);
      expect(find.text('查看并加入', skipOffstage: false), findsNothing);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    });
  }

  test('room policy validates the host and exact audience being confirmed', () {
    final current = {...group, 'allow_model': false, 'external': 'off'};
    final fields = roomPolicyFields(current);
    final state = <String, dynamic>{for (final f in fields) f.key: f.initial};
    expect(fields.singleWhere((f) => f.key == 'mode').choices!.keys, [
      'mention',
    ]);
    expect(fields.any((f) => f.key == 'host_id'), isFalse);
    for (final mode in ['active', 'host']) {
      expect(
        () => roomPolicyInput(current, {...state, 'mode': mode}),
        throwsFormatException,
      );
    }
    expect(
      () => roomPolicyInput(current, {
        ...state,
        'external': 'full',
        'confirm_external:notice': true,
      }),
      throwsFormatException,
    );
    expect(
      () => roomPolicyInput(current, {...state, 'allow_model': true}),
      throwsFormatException,
    );
    final withAI = {
      ...current,
      'members': [
        owner,
        {'kind': 'agent', 'id': 'agent', 'name': 'Reviewer'},
      ],
    };
    final host = {...state, 'mode': 'host', 'host_id': 'agent'};
    expect(
      () => roomPolicyInput(withAI, {...host, 'host_id': 'alice'}),
      throwsFormatException,
    );
    expect(roomPolicyInput(withAI, host)['host_id'], 'agent');
    expect(
      roomPolicyInput(withAI, {...host, 'mode': 'active'}).containsKey('host_id'),
      isFalse,
    );
  });

  testWidgets('host display and wider sharing require owner confirmation', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1100);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final writes = <Json>[];
    final current = <String, dynamic>{
      ...group,
      'allow_model': false,
      'mode': 'host',
      'host_id': 'review',
      'members': [
        owner,
        {'kind': 'agent', 'id': 'review', 'name': 'Reviewer'},
      ],
    };
    final api = TeamApi(
      Uri.parse('https://hub.example'),
      MockClient((r) async {
        if (r.url.path.endsWith('/invites')) return response({});
        if (r.method == 'PATCH') {
          writes.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
        }
        return response(current);
      }),
      onExpired: () => fail('unexpected sign-out'),
    )..me = {'id': 'alice', 'role': 'member'};
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: RoomSettings(api, current))),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String text) async {
      final target = find.text(text).last;
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }
    expect(find.textContaining('主持人 · Reviewer · review'), findsOneWidget);
    await tap('修改设置');
    await tap('允许使用 AI 讨论');
    await tap('仅提醒');
    await tap('允许正文');
    await tap('保存');
    expect(writes, isEmpty);
    expect(find.textContaining('请确认允许模型'), findsOneWidget);
    await tap('确认允许模型接收新的讨论内容');
    await tap('保存');
    expect(writes, isEmpty);
    expect(find.textContaining('请核对并确认放宽'), findsOneWidget);
    await tap('确认可向外部平台发送消息正文');
    await tap('保存');
    expect(writes.single, {
      'name': 'Review',
      'version': 4,
      'mode': 'host',
      'host_id': 'review',
      'allow_model': true,
      'external': 'full',
    });
    await tester.pumpWidget(const SizedBox());
    api.dispose();
  });

  testWidgets('a group owner can invite, revoke and transfer before leaving', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1350);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var invited = false, transferred = false;
    final writes = <String>[];
    final current = <String, dynamic>{
      ...group,
      'project_id': 'p',
      'project_name': 'Lab',
      'members': [
        owner,
        {'id': 'guest', 'kind': 'user', 'guest': true},
        {'id': 'bob', 'kind': 'user', 'name': 'Bob', 'eligible_owner': true},
      ],
    };
    final api = TeamApi(
      Uri.parse('https://hub.example'),
      MockClient((r) async {
        if (r.method != 'GET') {
          writes.add('${r.method} ${r.url.path}?${r.url.query} ${r.body}');
        }
        switch (r.url.path) {
          case '/api/v2/conversations/room':
            return response({
              ...current,
              if (transferred) 'owner_id': 'bob',
            });
          case '/api/v2/conversations/contacts':
            return response({'users': []});
          case '/api/v2/agents':
            return response({'agents': []});
          case '/api/v2/conversations/room/invites':
            if (r.method == 'POST') invited = true;
            return response({
              'invitations': [
                if (invited)
                  {
                    'invitation_id': 'one',
                    'user': 'outside',
                    'name': 'Carol',
                    'expires': 1900000000,
                  },
              ],
            });
          case '/api/v2/conversations/room/invites/one':
            invited = false;
            return response({'revoked': true});
          case '/api/v2/conversations/room/transfer':
            transferred = true;
            return response({...current, 'owner_id': 'bob'});
          default:
            fail(r.url.path);
        }
      }),
      onExpired: () => fail('unexpected sign-out'),
    )..me = {'id': 'alice', 'role': 'member', 'session': 's'};
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: RoomSettings(api, current))),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pumpAndSettle();
    }

    await tap('添加成员');
    expect(find.textContaining('仅以群访客身份加入'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'outside');
    await tap('确认');
    expect(find.text('Carol · outside'), findsOneWidget);
    await tester.tap(find.byTooltip('撤回邀请'));
    await tester.pumpAndSettle();
    await tap('确认撤回');
    expect(find.text('Carol · outside'), findsNothing);
    await tap('转让群主');
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bob · bob').last);
    await tester.pumpAndSettle();
    await tap('确认转让');
    expect(find.text('转让群主'), findsNothing);
    expect(find.text('退出会话'), findsOneWidget);
    expect(writes, [
      'POST /api/v2/conversations/room/invites? {"version":4,"user":"outside"}',
      'DELETE /api/v2/conversations/room/invites/one?version=4 ',
      'POST /api/v2/conversations/room/transfer? {"version":4,"user":"bob"}',
    ]);
    await tester.pumpWidget(const SizedBox());
    api.dispose();
  });
}
