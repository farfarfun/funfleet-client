import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/asset_editor.dart';
import 'package:funfleet_client/team/asset_files.dart';
import 'package:funfleet_client/team/catalog.dart';
import 'package:funfleet_client/team/discussion.dart';
import 'package:funfleet_client/team/legacy.dart';
import 'package:funfleet_client/team/memory.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('literal skill triggers round trip, can be cleared and stay bounded', () {
    const values = <String, dynamic>{
      'name': 'Review',
      'tags': '',
      'triggers': ' review receipt \n\n付款，复核\nreview receipt\n',
      'content': 'body',
    };
    final input = assetInput('skills', values);
    expect(input['triggers'], ['review receipt', '付款，复核']);
    final cleared = assetInput(
      'skills',
      {...values, 'triggers': ''},
      current: {...input, 'version': 4},
    );
    expect(cleared['triggers'], isEmpty);
    expect(cleared.containsKey('content'), isFalse);
    expect(versionChanges(input, {...input, 'triggers': []}).single, contains('按需加载触发词'));
    expect(
      assetInput('skills', {...values, 'triggers': ''}).containsKey('triggers'),
      isFalse,
    );
    for (final bad in [
      '文' * 33,
      'contains\u0000control',
      List.generate(33, (i) => 'phrase $i').join('\n'),
    ]) {
      expect(() => skillTriggers(bad), throwsFormatException);
    }
  });

  test('skill previews explain loading and direct references, choices stay short', () {
    for (final reason in skillReasons.entries) {
      final skill = {
        'name': 'Receipt',
        'version': 1,
        'loaded': true,
        'load_reason': reason.key,
        'reference_count': 2,
      };
      expect(skillDescription(skill), contains(reason.value));
      expect(skillDescription(skill), contains('直接引用 2 份文本'));
      expect(skillDescription(skill, showLoad: false), 'Receipt · v1');
      expect(
        skillDescription({...skill, 'loaded': false}),
        'Receipt · v1 · 未选用',
      );
    }
  });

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

  test(
    'scope changes preserve agent identity and cannot carry incompatible pins',
    () {
      const current = <String, dynamic>{
        'id': 'assistant',
        'owner_id': 'owner',
        'version': 4,
        'scope': 'project',
        'project_id': 'old',
        'role_id': 'template',
        'role_version': 2,
      };
      const projects = <Json>[
        {'id': 'old', 'role': 'admin'},
      ];
      expect(canChangeAgentScope(current, 'owner', projects), isTrue);
      expect(canChangeAgentScope(current, 'other', projects), isFalse);
      expect(
        canChangeAgentScope({...current, 'builtin': true}, 'owner', projects),
        isFalse,
      );
      expect(
        canChangeAgentScope(current, 'owner', [
          {'id': 'old', 'role': 'developer'},
        ]),
        isFalse,
      );
      const values = <String, dynamic>{
        'name': 'Reviewer',
        'persona': 'Reviewed text',
        'rules': 'Reviewed rules',
        'scope': 'project',
        'project_id': 'new',
        'detach': true,
        'confirm:project:new': true,
      };
      final moved = assetInput('agents', values, current: current);
      expect(moved['version'], 4);
      expect(moved['scope'], 'project');
      expect(moved['project_id'], 'new');
      expect(moved.containsKey('role_id'), isTrue);
      expect(moved.containsKey('role_version'), isTrue);
      expect(moved['role_id'], isNull);
      expect(moved['role_version'], isNull);
      expect(moved['persona'], 'Reviewed text');
      expect(moved['rules'], 'Reviewed rules');
      for (final key in ['id', 'owner_id', 'detach', 'confirm:project:new']) {
        expect(moved.containsKey(key), isFalse);
      }
      expect(
        assetInput('roles', values, current: current).containsKey('scope'),
        isFalse,
      );
      final shared = assetInput('agents', {
        ...values,
        'scope': 'space',
      }, current: current);
      expect(shared['scope'], 'space');
      expect(shared.containsKey('project_id'), isFalse);
      final privateSkill = <String, dynamic>{
        'id': 'secret',
        'scope': 'project',
        'project_id': 'old',
        'enabled': true,
        'published_version': 1,
      };
      final pinned = {
        ...values,
        'pins': ['secret'],
      };
      expect(
        () => checkBindings(pinned, current, [privateSkill]),
        throwsFormatException,
      );
      checkBindings(pinned, current, [
        {...privateSkill, 'project_id': 'new'},
      ]);
    },
  );

  testWidgets(
    'editing an agent requires explicit consent for the new audience',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 920);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final bodies = <Json>[];
      final paths = <String>[];
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          paths.add('${r.method} ${r.url.path}');
          if (r.url.path.endsWith('/projects'))
            return http.Response('{"projects":[]}', 200);
          if (r.url.path.endsWith('/skills'))
            return http.Response('{"skills":[]}', 200);
          bodies.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
          if (bodies.length == 1) return http.Response('{}', 409);
          return http.Response('{"id":"a","scope":"space","version":5}', 200);
        }),
        onExpired: () => fail('unexpected sign-out'),
      )..me = {'id': 'owner', 'role': 'member'};
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => editAsset(
                  context,
                  api,
                  'agents',
                  current: {
                    'id': 'a',
                    'owner_id': 'owner',
                    'name': 'Reviewer',
                    'version': 4,
                    'scope': 'personal',
                  },
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('个人'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('整个空间').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('旧版本与旧记忆保留在原范围'), findsOneWidget);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(bodies, isEmpty);
      expect(find.textContaining('并确认新的可用范围'), findsOneWidget);
      final consent = find.textContaining('我已核对人格、规则和技能');
      await tester.ensureVisible(consent);
      await tester.pumpAndSettle();
      await tester.tap(consent);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(bodies, hasLength(1));
      expect(find.textContaining('请先让角色退出所有群聊和单聊，再核对'), findsOneWidget);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(paths, [
        'GET /api/v2/projects',
        'GET /api/v2/skills',
        'PATCH /api/v2/agents/a',
        'PATCH /api/v2/agents/a',
      ]);
      expect(bodies.first, bodies.last);
      expect(bodies.last['version'], 4);
      expect(bodies.last['scope'], 'space');
      expect(bodies.last.containsKey('project_id'), isFalse);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    },
  );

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
