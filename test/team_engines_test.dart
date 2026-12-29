import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/asset_editor.dart';
import 'package:funfleet_client/team/catalog.dart';
import 'package:funfleet_client/team/project_agents.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const both = <String, dynamic>{'engines': ['codex', 'chat']};
const agent = <String, dynamic>{
  'id': 'a',
  'name': 'Reviewer',
  'owner_id': 'alice',
  'scope': 'personal',
  'engine': 'chat',
  'version': 4,
};

void main() {
  test('Chat Completions must be explicitly available and selected', () {
    expect(availableEngines({}).keys, ['codex']);
    expect(availableEngines(both).keys, ['codex', 'chat']);
    expect(engineFields(null, both).first.initial, 'codex');
    expect(engineFields(agent, {}).first.initial, '');
    expect(engineLabel(agent, {}), contains('未启用'));
    expect(engineLabel(agent, both), contains('仅讨论'));
    const values = {'name': 'A', 'scope': 'personal', 'engine': 'chat'};
    expect(() => assetInput('agents', values), throwsFormatException);
    final input = assetInput('agents', values, features: both);
    expect(input['engine'], 'chat');
    expect(input.containsKey('engines'), isFalse);
    expect(assetInput('roles', values).containsKey('engine'), isFalse);
    expect(
      () => assetInput('agents', {...values, 'engine': 'codex'}, current: agent),
      throwsFormatException,
    );
    expect(
      versionChanges(agent, {...agent, 'engine': 'codex'}).single,
      contains('引擎\n− chat\n+ codex'),
    );
  });

  test('only reviewed matching versions constrain an agent or a project', () {
    const skill = <String, dynamic>{
      'id': 's',
      'version': 2,
      'published_version': 2,
      'scope': 'project',
      'project_id': 'p',
      'name': 'Docs',
      'enabled': true,
      'required_engine': 'codex',
    };
    final assignment = {
      ...agent,
      'agent_id': 'a',
      'actions': ['mention', 'host', 'active'],
      'skills': [],
    };
    final values = {
      'actions': ['mention'],
      'pins': ['s'],
      'policy:s': 'manual',
      'version:s': '2',
    };
    expect(actionsForAgent(assignment).keys, ['mention', 'host', 'active']);
    expect(taskEngine(agent), isFalse);
    expect(taskEngine({}), isTrue);
    expect(
      () => projectAgentInput(assignment, values, 'p', [skill], []),
      throwsFormatException,
    );
    for (final action in ['read', 'write']) {
      expect(
        () => projectAgentInput(assignment, {'actions': [action]}, 'p', [], []),
        throwsFormatException,
      );
    }
    checkSkillEngine(skill, 1, 'chat');
    checkSkillEngine({...skill, 'required_engine': null}, 2, 'chat');
    expect(
      projectAgentInput(assignment, values, 'p', [
        {...skill, 'required_engine': 'chat'},
      ], [])['actions'],
      ['mention'],
    );
  });

  for (final enabled in [true, false]) {
    testWidgets('editor preserves disabled chat until explicit change, enabled=$enabled', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(700, 1350);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final writes = <Json>[];
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          if (r.method == 'GET') return http.Response('{}', 200);
          writes.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
          return http.Response('{}', 200);
        }),
        onExpired: () => fail('unexpected sign-out'),
      )
        ..features = enabled ? both : {}
        ..me = {'id': 'alice', 'role': 'member'};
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
      Future<void> tap(String text) async {
        final target = find.text(text).last;
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }
      await tap('Open');
      if (enabled) {
        expect(find.text('Chat Completions · 仅讨论'), findsWidgets);
      } else {
        expect(find.textContaining('未启用'), findsOneWidget);
        await tap('保存');
        expect(find.text('请填写引擎'), findsOneWidget);
        expect(writes, isEmpty);
        await tester.tap(
          find.descendant(
            of: find.byKey(const ValueKey('engine')),
            matching: find.byType(DropdownButtonFormField<String>),
          ),
        );
        await tester.pumpAndSettle();
        await tap('Codex');
        await tap('保存');
        expect(find.text('请确认切换引擎。'), findsOneWidget);
        expect(writes, isEmpty);
        await tap('确认切换引擎并重新核对技能和项目授权');
      }
      await tap('保存');
      expect(writes.single['version'], 4);
      expect(writes.single['engine'], enabled ? 'chat' : 'codex');
      expect(writes.single.containsKey('confirm_engine'), isFalse);
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    });
  }
}
