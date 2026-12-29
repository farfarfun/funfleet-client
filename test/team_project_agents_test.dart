import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/asset_editor.dart';
import 'package:funfleet_client/team/project_agents.dart';
import 'package:funfleet_client/team/proposals.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const agent = <String, dynamic>{
  'agent_id': 'review',
  'name': 'Reviewer',
  'scope': 'space',
  'agent_version': 12,
  'version': 0,
  'actions': ['mention', 'host', 'active', 'read', 'write'],
  'skills': [],
};

const skill = <String, dynamic>{
  'id': 'ci',
  'name': 'CI',
  'scope': 'project',
  'project_id': 'p',
  'enabled': true,
  'published_version': 3,
};

void main() {
  test('project skills stay local and do not duplicate global skills', () {
    final fields = {
      'actions': ['mention', 'read'],
      'pins': ['ci'],
      'version:ci': '3',
      'policy:ci': 'demand',
    };
    final expected = {
      'agent_id': 'review',
      'version': 0,
      'actions': ['mention', 'read'],
      'skills': [
        {'id': 'ci', 'version': 3, 'policy': 'demand'},
      ],
    };
    expect(projectAgentInput(agent, fields, 'p', [skill], []), expected);
    expect(
      () => projectAgentInput(agent, fields, 'p', [skill], [skill]),
      throwsFormatException,
    );
    expect(
      () => projectAgentInput(agent, fields, 'other', [skill], []),
      throwsFormatException,
    );
    expect(
      () => projectAgentInput(agent, {...fields, 'actions': []}, 'p', [skill], []),
      throwsFormatException,
    );
    expect(
      () => projectAgentInput(agent, fields, 'p', [
        {...skill, 'published_version': null},
      ], []),
      throwsFormatException,
    );
    expect(
      () => projectAgentInput({...agent, ...expected}, fields, 'p', [skill], []),
      throwsFormatException,
    );
    expect(skillDescription({...skill, 'version': 3}), contains('项目技能'));
  });

  test('task choices intersect project actions and enabled resource actions', () {
    final resources = <Json>[
      {'id': 'both', 'enabled': true, 'actions': ['read', 'write']},
      {'id': 'off', 'enabled': false, 'actions': ['read']},
      {'id': 'write', 'enabled': true, 'actions': ['write']},
    ];
    final filtered = permittedResources(resources, {'read', 'host'});
    expect(filtered.map(idOf), ['both']);
    expect(filtered.single['actions'], ['read']);
    expect(resources.first['actions'], ['read', 'write']);
    expect(permittedResources(resources, {'mention'}), isEmpty);
  });

  testWidgets('project managers configure and reset local agent permissions', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1300);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var manager = true;
    Json current = {...agent};
    final writes = <Json>[];
    final api = TeamApi(
      Uri.parse('https://hub.example'),
      MockClient((r) async {
        http.Response json(Json body) => http.Response(jsonEncode(body), 200);
        switch (r.url.path) {
          case '/api/v2/projects/p/agents':
            if (r.method == 'GET') {
              return json({'can_manage': manager, 'agents': [current]});
            }
            writes.add(jsonDecode(r.body) as Json);
            current = {...agent, ...writes.last, 'version': writes.length};
            return json(current);
          case '/api/v2/skills':
            if (r.url.query != 'project_id=p') fail('wrong skill scope');
            return json({
              'skills': [
                skill,
                {...skill, 'id': 'other', 'project_id': 'other', 'name': 'Hidden'},
                {...skill, 'id': 'private', 'published_version': null, 'name': 'Draft'},
              ],
            });
          case '/api/v2/agents/review':
            return json({'id': 'review', 'version': 12, 'skills': []});
          default:
            fail(r.url.path);
        }
      }),
      onExpired: () => fail('unexpected sign-out'),
    )..me = {'id': 'alice', 'role': 'member', 'session': 'web'};
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectAgents(api, const {'id': 'p', 'name': 'Project'}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String label) async {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
    }

    await tap('配置权限');
    expect(find.textContaining('Hidden'), findsNothing);
    expect(find.textContaining('Draft'), findsNothing);
    await tap('主动参与');
    await tap('CI · 项目 · ci');
    await tap('保存项目权限');
    expect(writes.single, {
      'agent_id': 'review',
      'version': 0,
      'actions': ['mention', 'host', 'read', 'write'],
      'skills': [
        {'id': 'ci', 'version': 3, 'policy': 'manual'},
      ],
    });
    expect(find.textContaining('项目技能 · v3'), findsOneWidget);
    await tap('在此项目停用');
    await tap('确认停用');
    expect(writes.last, {
      'agent_id': 'review',
      'version': 1,
      'actions': [],
      'skills': [],
    });
    expect(find.text('本项目已停用'), findsOneWidget);
    await tap('恢复默认权限');
    await tap('恢复默认');
    expect(writes.last['version'], 2);
    expect(writes.last['actions'], projectAgentActions.keys.toList());
    expect(writes.last['skills'], isEmpty);
    manager = false;
    api.refresh();
    await tester.pump(const Duration(milliseconds: 180));
    await tester.pumpAndSettle();
    expect(find.text('配置权限'), findsNothing);
    expect(find.text('在此项目停用'), findsNothing);
    expect(find.text('Reviewer'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    api.dispose();
  });
}
