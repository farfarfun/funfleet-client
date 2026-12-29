import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/proposals.dart';
import 'package:funfleet_client/team/tasks.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('task requests include only elected sources and the source project', () {
    final room = {'id': 'r', 'project_id': 'p'};
    final values = <String, dynamic>{
      'messages': ['one', 'two'],
      'agent': 'a',
      'resource': 'runner',
      'action': 'write',
      'path': 'lib/main.dart',
      'instruction': 'isolate',
      'budget': '300',
      'recipient': 'dest',
      'project': 'untrusted',
      'context': 'private',
    };
    final input = proposalInput(room, values);
    expect(input['project'], 'p');
    expect(input['room'], 'r');
    expect(input['messages'], ['one', 'two']);
    expect(input['budget'], 300);
    expect(input.containsKey('context'), isFalse);
    for (final path in [
      '../readme.md',
      '/etc/file.txt',
      'dir/.env',
      'C:\\files\\secret.txt',
    ]) {
      expect(
        () => proposalInput(room, {...values, 'path': path}),
        throwsFormatException,
      );
    }
    expect(
      () => proposalInput(room, {...values, 'budget': '301'}),
      throwsFormatException,
    );
    expect(
      () => proposalInput(room, {...values, 'messages': []}),
      throwsFormatException,
    );
    expect(taskSource({'task_id': 'task'}), isFalse);
    expect(taskSource({'withdrawn': true}), isFalse);
  });

  test(
    'an approval binds the existing operation, digest and execution generation',
    () {
      const operation = {
        'model': 'example',
        'provider': 'http://127.0.0.1:9001',
        'action': 'read',
        'head': 'headid',
        'file_digest': 'approvedfile',
        'dirty': true,
        'path': 'docs/test.md',
      };
      const task = {
        'generation': 5,
        'approval': {
          'id': 'single-use',
          'digest': 'hash',
          'operation': operation,
        },
      };
      expect(approvalPayload(task, false), {
        'generation': 5,
        'id': 'single-use',
        'digest': 'hash',
        'allow': false,
      });
      final preview = operationText(operation);
      for (final key in ['model', 'provider', 'head', 'file_digest', 'path']) {
        expect(preview, contains(operation[key]));
      }
      expect(preview, contains('未提交'));
    },
  );

  testWidgets(
    'closing a proposal never dispatches, retry keeps the confirmation key',
    (tester) async {
      final sent = <Json>[];
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((request) async {
          expect(request.url.path, '/api/v2/proposals/one/confirm');
          sent.add(jsonDecode(utf8.decode(request.bodyBytes)) as Json);
          if (sent.length == 1) return http.Response('', 503);
          return http.Response('{"task_id":"task"}', 200);
        }),
        onExpired: () => fail('unexpected sign-out'),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => confirmProposal(context, api, {
                  'id': 'one',
                  'version': 7,
                }, '预览内容'),
                child: const Text('预览'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('预览'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      await tester.tap(find.text('预览'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认创建任务'));
      await tester.pumpAndSettle();
      expect(sent, hasLength(1));
      await tester.tap(find.text('确认创建任务'));
      await tester.pumpAndSettle();
      expect(sent, hasLength(2));
      expect(sent.first, sent.last);
      expect(sent.first['key'], isNotEmpty);
      expect(sent.first['version'], 7);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );
}
