import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/asset_editor.dart';
import 'package:funfleet_client/team/asset_files.dart';
import 'package:funfleet_client/team/catalog.dart';
import 'package:funfleet_client/team/chat.dart';
import 'package:funfleet_client/team/rooms.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const Json agent = {
  'id': 'role',
  'name': 'Reviewer',
  'version': 4,
  'scope': 'space',
  'owner_id': 'alice',
  'persona': 'Internal role',
  'guest_persona': 'Public role',
};

Json room({bool ready = true, bool mixed = true}) => {
  'id': 'room',
  'name': 'Group',
  'kind': 'group',
  'generation': 2,
  'seq': 0,
  'last_read_seq': 0,
  'version': 5,
  'owner_id': 'alice',
  'mode': 'mention',
  'allow_model': true,
  'project_bound': false,
  'members': [
    {'id': 'alice', 'name': 'Alice', 'kind': 'user'},
    {'id': 'bob', 'name': 'Bob', 'kind': 'user', 'guest': mixed},
    {'id': 'role', 'kind': 'agent', 'name': 'Reviewer', 'guest_ready': ready},
    {'id': 'hidden', 'kind': 'agent', 'name': 'Private', 'guest_ready': false},
    {'id': 'unknown', 'kind': 'agent', 'name': 'Legacy'},
  ],
};

TeamApi apiFor(Future<http.Response> Function(http.Request) handle) =>
    TeamApi(
        Uri.parse('https://hub.example'),
        MockClient(handle),
        onExpired: () => fail('unexpected sign-out'),
      )
      ..me = {'id': 'alice', 'role': 'member'}
      ..features = {'discussion': true};

void main() {
  test('guest text requires explicit consent and never comes from files or templates', () {
    const values = <String, dynamic>{
      'name': 'Reviewer',
      'scope': 'space',
      'guest_persona': 'Reviewed',
      'confirm_guest': true,
    };
    Json create(String profile) =>
        assetInput('agents', {...values, 'guest_persona': profile});
    expect(create('  Reviewed  ')['guest_persona'], 'Reviewed');
    expect(create('  ').containsKey('guest_persona'), isFalse);
    expect(create('x' * 4096)['guest_persona'], 'x' * 4096);
    expect(() => create('字' * 1366), throwsFormatException);
    expect(
      () => assetInput('agents', {...values, 'confirm_guest': false}),
      throwsFormatException,
    );
    for (final body in [
      assetInput('roles', values),
      assetInput('agents', values, source: 'local'),
      assetInput('agents', values, template: {'id': 't', 'version': 1}),
      assetInput('agents', {...values, 'scope': 'personal'}, current: agent),
      assetInput('agents', values, current: {...agent, 'scope': 'project'}),
      assetInput('agents', agent, current: agent),
    ]) {
      expect(body.containsKey('guest_persona'), isFalse);
      expect(body.containsKey('confirm_guest'), isFalse);
    }
    expect(expectedDocuments('agents', agent).values, isNot(contains('Public role')));
    expect(
      versionChanges(agent, {...agent, 'guest_persona': ''}).single,
      contains('访客说明\n− Public role'),
    );
  });

  testWidgets('an owner reviews guest text or clears it to revoke access', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(700, 1500);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final sent = <Json>[];
    final api = apiFor((request) async {
      if (request.method == 'PATCH') {
        sent.add(jsonDecode(utf8.decode(request.bodyBytes)) as Json);
      }
      return http.Response('{}', 200);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => editAsset(context, api, 'agents', current: agent),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    final field = find.descendant(
      of: find.byKey(const ValueKey('guest_persona')),
      matching: find.byType(TextFormField),
    );
    await tap('Open');
    expect(tester.widget<TextFormField>(field).initialValue, 'Public role');
    await tester.enterText(field, '公开说明');
    await tester.pumpAndSettle();
    await tap('保存');
    expect(sent, isEmpty);
    expect(find.textContaining('请确认访客说明'), findsOneWidget);
    await tap('确认此说明可以用于含访客的群聊');
    await tap('保存');
    expect(sent.single['guest_persona'], '公开说明');
    expect(sent.single['persona'], 'Internal role');
    expect(sent.single.containsKey('confirm_guest'), isFalse);
    await tap('Open');
    await tester.enterText(field, '');
    await tester.pumpAndSettle();
    await tap('保存');
    expect(sent.last['guest_persona'], '');
    expect(sent, hasLength(2));
    await tester.pumpWidget(const SizedBox());
    api.dispose();
  });

  test('only guest-ready members can host a mixed discussion', () {
    expect(hasRoomGuests({...room(mixed: false), 'has_guests': true}), isTrue);
    expect(hasRoomGuests({...room(), 'has_guests': false}), isFalse);
    expect(roomAgents(room()).keys, ['role']);
    expect(roomAgents(room(mixed: false)).keys, ['role', 'hidden', 'unknown']);
    expect(roomAgents(room(ready: false)), isEmpty);
    expect(guestAccessChanged(room(), room(ready: false)), isTrue);
    expect(guestAccessChanged(room(), room(mixed: false)), isTrue);
    expect(guestAccessChanged(room(), room()), isFalse);
    expect(
      () => roomPolicyInput(room(), {
        'mode': 'host',
        'host_id': 'hidden',
        'external': 'off',
      }),
      throwsFormatException,
    );
  });

  testWidgets('guest withdrawal invalidates open mentions and uncertain retries', (
    tester,
  ) async {
    var ready = true;
    final writes = <Json>[];
    final api = apiFor((request) async {
      if (request.method == 'POST') {
        writes.add(jsonDecode(utf8.decode(request.bodyBytes)) as Json);
        return http.Response('', 503);
      }
      final data = switch (request.url.pathSegments.last) {
        'room' => room(ready: ready),
        'messages' => {'generation': 2, 'messages': [], 'seq': 0},
        'discussions' => {'discussions': []},
        _ => fail(request.url.path),
      };
      return http.Response(jsonEncode(data), 200);
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Chat(api, room()))));
    await tester.pumpAndSettle();
    Future<void> change(bool enabled) async {
      ready = enabled;
      api.refresh();
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pumpAndSettle();
    }
    Future<void> mention() async {
      await tester.tap(find.byTooltip('提及成员'));
      await tester.pumpAndSettle();
      expect(find.text('Bob · bob'), findsOneWidget);
      expect(find.textContaining('AI · Private'), findsNothing);
      expect(find.textContaining('AI · Legacy'), findsNothing);
      expect(find.text('AI · Reviewer · role'), findsOneWidget);
    }
    await mention();
    await change(false);
    expect(find.byType(AlertDialog), findsNothing);
    await change(true);
    await mention();
    await tester.tap(find.text('AI · Reviewer · role'));
    await tester.tap(find.text('使用'));
    await tester.pumpAndSettle();
    expect(find.text('访客讨论预算'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();
    expect(writes.single['mentions'], ['role']);
    expect(writes.single['skills'], isEmpty);
    await change(false);
    await change(true);
    expect(find.textContaining('群内受众或访客权限已变化'), findsOneWidget);
    expect(find.text('放弃重试'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    expect(writes, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    api.dispose();
  });
}
