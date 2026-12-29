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
