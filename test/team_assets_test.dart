import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/asset_editor.dart';
import 'package:funfleet_client/team/catalog.dart';
import 'package:funfleet_client/team/discussion.dart';
import 'package:funfleet_client/team/legacy.dart';
import 'package:funfleet_client/team/memory.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('markdown imports pin commits without trusting client content', () {
    expect(localMarkdown('SKILL.md', utf8.encode('中文')), '中文');
    expect(() => localMarkdown('../SKILL.md', []), throwsFormatException);
    expect(() => localMarkdown('SKILL.md', [0xff]), throwsFormatException);
    expect(
      () => localMarkdown('SKILL.md', List.filled(96 * 1024 + 1, 0)),
      throwsFormatException,
    );
    final values = <String, dynamic>{
      'name': '测试',
      'category': '研发',
      'tags': '自动化，研发,研发',
      'scope': 'personal',
      'project_id': 'hidden',
      'repository': 'https://github.com/example/repo',
      'path': 'docs',
      'commit': 'a' * 40,
      'content': 'untrusted',
      'files': ['fake'],
    };
    final git = assetInput('skills', values, source: 'git');
    expect(git['commit'], values['commit']);
    expect(git['tags'], ['自动化', '研发']);
    for (final field in ['project_id', 'content', 'files']) {
      expect(git.containsKey(field), isFalse);
    }
    expect(
      () => assetInput('skills', {...values, 'commit': 'main'}, source: 'git'),
      throwsFormatException,
    );
    final metadata = assetInput(
      'skills',
      values,
      current: {'source': 'git', 'version': 3, 'content': 'untrusted'},
    );
    expect(metadata.containsKey('source'), isFalse);
    expect(metadata.containsKey('scope'), isFalse);
    expect(metadata['version'], 3);
  });

  test('template and skill pins stay on the chosen reviewed version', () {
    final fields = pinFields(
      [
        {
          'id': 'ci',
          'name': '流水线',
          'scope': 'space',
          'published_version': 3,
          'version': 4,
          'enabled': true,
        },
        {'id': 'off', 'enabled': false, 'published_version': 2},
        {'id': 'draft', 'enabled': true, 'published_version': null},
      ],
      [
        {'id': 'ci', 'version': 1, 'policy': 'demand'},
      ],
    );
    expect(fields.first.choices!.keys, ['ci']);
    final body = assetInput(
      'agents',
      {
        for (final f in fields) f.key: f.initial,
        'name': '测试工程师',
        'scope': 'project',
        'project_id': 'p',
      },
      template: {
        'id': 'r',
        'version': 2,
        'memories': ['sensitive'],
      },
    );
    expect(body['role_version'], 2);
    expect(body['role_id'], 'r');
    expect(body['project_id'], 'p');
    expect(body['skills'], [
      {'id': 'ci', 'version': 1, 'policy': 'demand'},
    ]);
    expect(body.containsKey('pins'), isFalse);
    expect(body.containsKey('memories'), isFalse);
    expect(
      versionChanges({'content': 'old'}, {'content': 'new'}).single,
      contains('− old\n+ new'),
    );
  });

  test('manual selection is limited to common skills for all mentions', () {
    final responses = <Json>[
      {
        'skills': [
          {'id': 'shared', 'name': '复核', 'policy': 'manual'},
          {'id': 'mixed', 'name': '审阅', 'policy': 'always'},
          {'id': 'always', 'name': '常驻', 'policy': 'always'},
          {'id': 'first', 'policy': 'manual'},
        ],
      },
      {
        'skills': [
          {'id': 'shared', 'name': '复核', 'policy': 'demand'},
          {'id': 'mixed', 'name': '审阅', 'policy': 'manual'},
          {'id': 'always', 'name': '常驻', 'policy': 'always'},
          {'id': 'second', 'policy': 'manual'},
        ],
      },
    ];
    expect(commonSkills(responses).keys, ['shared', 'mixed']);
    expect(commonSkills(responses.reversed.toList()).keys, ['shared', 'mixed']);
    expect(commonSkills([]), isEmpty);
  });

  test(
    'a source-bound memory preserves the reviewed room and message version',
    () {
      const room = {'id': 'r', 'project_id': 'p'};
      const source = {'id': 'm', 'version': 7};
      const values = {
        'kind': 'experience',
        'scope': 'project',
        'text': '脱敏',
        'project': 'other',
        'agent_id': 'a',
      };
      expect(memoryInput(values, room: room, source: source), {
        'agent_id': 'a',
        'scope': 'project',
        'kind': 'experience',
        'target_id': 'p',
        'text': '脱敏',
        'source_id': 'm',
        'source_version': 7,
      });
      expect(
        () => memoryInput(
          {...values, 'kind': 'fact', 'scope': 'self'},
          room: room,
          source: source,
        ),
        throwsFormatException,
      );
      expect(
        memoryInput(
          {...values, 'scope': 'session'},
          room: room,
          source: source,
        )['target_id'],
        'r',
      );
    },
  );

  test('project and personal skills never bind outside the selected scope', () {
    const items = <Json>[
      {
        'id': 'p',
        'name': '研发',
        'scope': 'project',
        'project_id': 'main',
        'published_version': 1,
        'enabled': true,
      },
      {
        'id': 's',
        'name': '个人',
        'scope': 'personal',
        'published_version': 1,
        'enabled': true,
      },
      {
        'id': 'd',
        'name': '停用',
        'scope': 'space',
        'published_version': 1,
        'enabled': false,
      },
    ];
    const current = {'scope': 'project', 'project_id': 'main'};
    checkBindings(
      {
        'pins': ['p'],
      },
      current,
      items,
    );
    for (final pin in ['s', 'd', 'unavailable']) {
      expect(
        () => checkBindings(
          {
            'pins': [pin],
          },
          current,
          items,
        ),
        throwsFormatException,
      );
    }
    expect(
      () => checkBindings(
        {
          'pins': ['p'],
          'scope': 'project',
          'project_id': 'other',
        },
        null,
        items,
      ),
      throwsFormatException,
    );
    expect(
      () => checkBindings(
        {
          'pins': ['s'],
          'scope': 'space',
        },
        null,
        items,
      ),
      throwsFormatException,
    );
    final upgraded = assetInput(
      'agents',
      {'name': 'Alice', 'pins': []},
      current: {'id': 'agent', 'version': 8, 'role_version': 3},
      template: {'id': 'template', 'version': 4},
    );
    expect(upgraded['role_version'], 4);
    expect(upgraded['version'], 8);
    expect(upgraded.containsKey('id'), isFalse);
  });

  testWidgets('legacy content requires a deliberate claim and is read-only', (
    tester,
  ) async {
    final requests = <String>[];
    final api = TeamApi(
      Uri.parse('https://hub.example'),
      MockClient((request) async {
        requests.add('${request.method} ${request.url.path}');
        final body = switch (request.url.path) {
          '/api/v2/legacy' => {
            'threads': [
              {
                'title': 'Original',
                'namespace': 'space',
                'thread': 't',
                'claimed': false,
              },
            ],
          },
          '/api/v2/legacy/claim' => {'claimed': true},
          '/api/v2/legacy/space/t' => {
            'turns': [
              {
                'id': '1',
                'prompt': 'private prompt',
                'output': 'old reply',
                'state': 'completed',
                'created': 1,
              },
            ],
          },
          _ => fail(request.url.path),
        };
        return http.Response(jsonEncode(body), 200);
      }),
      onExpired: () => fail('unexpected sign-out'),
    );
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: LegacyHistory(api))),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('认领'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(requests, ['GET /api/v2/legacy']);
    await tester.tap(find.text('认领'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '认领'));
    await tester.pumpAndSettle();
    expect(
      requests,
      containsAllInOrder([
        'POST /api/v2/legacy/claim',
        'GET /api/v2/legacy/space/t',
      ]),
    );
    expect(find.text('old reply'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.pumpWidget(const SizedBox());
    api.dispose();
  });
}
