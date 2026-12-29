import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/chat.dart';
import 'package:funfleet_client/team/history.dart';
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
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          expect(r.headers['X-FunFleet-Session'], 'device');
          expect(r.headers['X-FunFleet-Space'], 'default');
          if (r.url.path.endsWith('/room'))
            return http.Response(jsonEncode(room), 200);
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
      expect(requests.first, requests.last);
      expect(requests.first['generation'], 7);
      expect(requests.first['text'], '仅讨论');
      expect(requests.first['client_msg_id'], isNotEmpty);
      expect(find.text('message sent'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );
}
