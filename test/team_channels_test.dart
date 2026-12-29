import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/channels.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('notification options intersect the app, device and room limits', () {
    const app = {
      'provider': 'telegram',
      'enabled': true,
      'capabilities': {'push': true},
    };
    const link = {'id': 'device', 'active': true};
    const room = {'external': 'full', 'id': 'group'};
    expect(notificationModes(app, room, link).keys, ['off', 'notice', 'full']);
    expect(notificationModes({...app, 'paused': true}, room, link).keys, [
      'off',
    ]);
    expect(notificationModes(app, room, {'active': false}).keys, ['off']);
    expect(notificationModes(app, {'external': 'off'}, link).keys, ['off']);
    expect(notificationModes(app, {'external': 'notice'}, link).keys, [
      'off',
      'notice',
    ]);
    expect(notificationModes({...app, 'provider': 'wechat'}, room, link).keys, [
      'off',
      'notice',
    ]);
    expect(channelPreference(link, room, {'mode': 'off', 'thread': '8'}), {
      'connection_id': 'device',
      'room_id': 'group',
      'mode': 'off',
    });
    expect(
      channelPreference(link, room, {
        'mode': 'notice',
        'thread': '8',
      })['thread'],
      '8',
    );
    expect(
      () => channelPreference(link, room, {'mode': 'full', 'thread': '-3'}),
      throwsFormatException,
    );
  });

  const telegram = <String, dynamic>{
    'app': 'bot',
    'provider': 'telegram',
    'enabled': true,
    'capabilities': {'push': true, 'topics': true},
  };
  const target = <String, dynamic>{
    'id': '12345678-one',
    'name': 'Review',
    'kind': 'group',
    'external': 'full',
  };
  const previous = {
    'room_id': '12345678-one',
    'mode': 'notice',
    'thread': '42',
  };
  const connection = <String, dynamic>{
    'id': 'device',
    'app': 'bot',
    'provider': 'telegram',
    'account': '***42',
    'active': true,
    'subscriptions': [previous],
  };

  test('new subscriptions exclude existing rooms and occupied Telegram topics', () {
    final other = {...target, 'id': '12345678-two'};
    final rooms = <Json>[
      target,
      other,
      {...target, 'external': 'off', 'id': 'closed'},
    ];
    expect(unsubscribedRooms(telegram, connection, rooms), [other]);
    final names = channelRoomNames(rooms);
    expect(names.values.toSet(), hasLength(3));
    expect(names[idOf(target)], contains(idOf(target)));
    for (final thread in ['42', '0', '01', '9223372036854775808']) {
      expect(
        () => channelPreference(connection, other, {'mode': 'notice', 'thread': thread}),
        throwsFormatException,
      );
    }
    final request = channelPreference(connection, target, {
      'mode': 'full',
      'thread': '42',
    });
    final preview = {
      'room_name': 'Review',
      'account': '***42',
      'mode': 'full',
      'thread': '42',
    };
    final state = {'connections': [connection]};
    expect(matchesSubscription(connection, target, previous, request, preview, state), isTrue);
    expect(matchesSubscription(connection, target, null, request, preview, state), isFalse);
    for (final change in [
      {'thread': '7'},
      {'room_name': 'Changed'},
      {'account': '***99'},
      {'mode': 'notice'},
    ]) {
      expect(
        matchesSubscription(connection, target, previous, request, {...preview, ...change}, state),
        isFalse,
      );
    }
  });

  for (final concurrentEdit in [false, true]) {
    testWidgets('route preview verifies the previous subscription, changed=$concurrentEdit', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 1050);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final writes = <Json>[];
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          http.Response reply(Json body) =>
              http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
          if (r.method == 'POST') {
            writes.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
            if (r.url.path.endsWith('/confirm')) return reply({'ok': true});
            return reply({
              'id': 'single-use',
              'room_name': 'Review',
              'account': '***42',
              'mode': 'notice',
              'thread': '43',
              'sample': 'Reminder',
              'expires_at': 180,
            });
          }
          return switch (r.url.pathSegments.last) {
            'channels' => reply({
              'apps': [telegram],
              'connections': [
                {
                  ...connection,
                  if (concurrentEdit && writes.isNotEmpty)
                    'subscriptions': [{...previous, 'thread': '44'}],
                },
              ],
            }),
            'pending' => reply({'pending': []}),
            'conversations' => reply({'conversations': [target]}),
            _ => fail(r.url.path),
          };
        }),
        onExpired: () => fail('unexpected sign-out'),
      )
        ..me = {'id': 'alice'}
        ..features = {'channels': true};
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: Channels(api))),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('更改'));
      await tester.pumpAndSettle();
      expect(find.textContaining('当前订阅 · 仅提醒 · 话题 42'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '43');
      await tester.tap(find.text('预览通知'));
      await tester.pumpAndSettle();
      expect(writes.single, {
        'connection_id': 'device',
        'room_id': '12345678-one',
        'mode': 'notice',
        'thread': '43',
      });
      if (concurrentEdit) {
        expect(find.textContaining('原订阅已变化'), findsOneWidget);
        expect(find.text('确认变更'), findsNothing);
      } else {
        expect(find.textContaining('当前订阅 · 仅提醒 · 话题 42'), findsOneWidget);
        expect(find.textContaining('新设置 · 仅提醒 · 话题 43'), findsOneWidget);
        await tester.tap(find.text('确认变更'));
        await tester.pumpAndSettle();
        expect(writes.last, {'id': 'single-use'});
      }
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    });
  }

  test('retrying a delivery requires explicit reconciliation', () {
    const item = {'id': 'delivery', 'state': 'unknown'};
    expect(
      () => deliveryDecision(item, {'decision': 'retry', 'checked': false}),
      throwsFormatException,
    );
    expect(deliveryDecision(item, {'decision': 'retry', 'checked': true}), {
      'id': 'delivery',
      'decision': 'retry',
    });
    expect(deliveryDecision(item, {'decision': 'cancel'}), {
      'id': 'delivery',
      'decision': 'cancel',
    });
  });

  testWidgets(
    'pairing preview shows the masked account and approval sends only its ID',
    (tester) async {
      tester.view.physicalSize = const Size(375, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final posts = <Json>[];
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((request) async {
          posts.add(jsonDecode(utf8.decode(request.bodyBytes)) as Json);
          if (request.url.path.endsWith('/preview'))
            return http.Response(
              '{"provider":"telegram","account":"***4321","app":"bot","id":"once","expires_at":1}',
              200,
            );
          expect(request.url.path, '/api/v2/channels/pair/approve');
          return http.Response('{"approved":true}', 200);
        }),
        onExpired: () => fail('unexpected sign-out'),
      )..me = {'id': 'alice', 'name': 'Alice'};
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => pairChannel(context, api),
                child: const Text('开始'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('开始'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).obscureText,
        isTrue,
      );
      await tester.enterText(find.byType(TextFormField), '1234567890ABCDEF');
      await tester.tap(find.text('核对身份'));
      await tester.pumpAndSettle();
      expect(posts, [
        {'code': '1234567890ABCDEF'},
      ]);
      expect(find.textContaining('***4321'), findsOneWidget);
      expect(find.textContaining('1234567890ABCDEF'), findsNothing);
      await tester.tap(find.text('批准配对'));
      await tester.pumpAndSettle();
      expect(posts.last, {'id': 'once'});
      expect(find.textContaining('返回原设备'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );
}
