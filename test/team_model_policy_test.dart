import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/model_policy.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const inherited = <String, dynamic>{
  'version': 0,
  'can_manage': true,
  'available_models': ['Alpha', 'Beta'],
  'models': ['Alpha', 'Beta'],
  'gateway': 'https://models.example',
  'discussion_origin': null,
  'allow_guests': true,
  'runner_origins': [],
};
const choices = <String, dynamic>{
  'models': ['Beta'],
  'discussion': true,
  'allow_guests': true,
  'runner_origins': 'https://runner.example:8443\r\n\nhttps://second.example',
};
const configured = <String, dynamic>{
  'version': 0,
  'models': ['Beta'],
  'discussion_origin': 'https://models.example',
  'allow_guests': true,
  'runner_origins': ['https://runner.example:8443', 'https://second.example'],
};

void main() {
  test('only the Hub gateway, selected models and exact Runner origins survive', () {
    final input = modelPolicyInput(inherited, {
      ...choices,
      'can_manage': false,
      'version': 10,
      'discussion_origin': 'https://wrong.example',
    });
    expect(input, configured);
    expect(
      () => modelPolicyInput({...inherited, 'gateway': null}, choices),
      throwsFormatException,
    );
    expect(
      () => modelPolicyInput({...inherited, 'can_manage': false}, choices),
      throwsA(isA<TeamError>()),
    );
    for (final selection in [['Gamma'], ['Alpha', 'Alpha']]) {
      expect(
        () => modelPolicyInput(inherited, {...choices, 'models': selection}),
        throwsFormatException,
      );
    }
    expect(
      () => modelPolicyInput({
        ...inherited,
        ...configured,
        'version': 2,
      }, choices),
      throwsFormatException,
    );
    expect(
      modelPolicyInput(inherited, {...choices, 'models': []}),
      {
        'version': 0,
        'models': [],
        'discussion_origin': null,
        'allow_guests': false,
        'runner_origins': [],
      },
    );
    final noDiscussion = modelPolicyInput(inherited, {
      ...choices,
      'discussion': false,
    });
    expect(noDiscussion['allow_guests'], isFalse);
    expect(noDiscussion['runner_origins'], configured['runner_origins']);
  });

  test('Runner approvals reject paths, credentials and duplicate or excess origins', () {
    Json input(String origins, {bool loopback = false}) => modelPolicyInput(
      inherited,
      {...choices, 'runner_origins': origins},
      loopback: loopback,
    );
    const local = 'http://127.0.0.1:8181';
    for (final value in [
      'https://host.example/',
      'https://host.example/api',
      'https://user@host.example',
      'https://host.example?token=example',
      'https://host.example#fragment',
      'https://host.example:65536',
      'http://host.example',
      'host.example',
      'https://one.example\nhttps://one.example',
      List.generate(17, (i) => 'https://runner$i.example').join('\n'),
      local,
    ]) {
      expect(() => input(value), throwsFormatException, reason: value);
    }
    expect(input(local, loopback: true)['runner_origins'], [local]);
    expect(
      () => input('http://remote.example', loopback: true),
      throwsFormatException,
    );
    expect(modelPolicyDescription(inherited), contains('无额外来源限制'));
    expect(
      modelPolicyDescription(input(''), preview: true),
      contains('关闭项目模型执行'),
    );
  });

  testWidgets('owner reviews changes, then refreshed authority closes stale dialogs', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1120);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final writes = <Json>[];
    final routes = <String>[];
    Json current = {...inherited};
    final api = TeamApi(
      Uri.parse('https://hub.example'),
      MockClient((r) async {
        routes.add('${r.method} ${r.url.path}');
        if (r.method == 'POST') {
          writes.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
          current = {...current, ...writes.last, 'version': 1};
        }
        return http.Response(jsonEncode(current), 200);
      }),
      onExpired: () => fail('unexpected sign-out'),
    )..me = {'id': 'alice', 'role': 'member'};
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProjectModelPolicy(api, const {'id': 'p', 'name': 'Project'}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String text) async {
      final target = find.text(text).last;
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }
    Future<void> refresh() async {
      api.refresh();
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pumpAndSettle();
    }
    await tap('编辑模型策略');
    await tap('Alpha');
    await tap('允许群讨论使用当前 Hub 网关');
    await tap('允许访客与项目只读成员发起讨论');
    await tester.enterText(
      find.byType(TextFormField),
      (choices['runner_origins'] as String).replaceAll('\r', ''),
    );
    await tap('预览更改');
    expect(find.text('确认修改模型策略？'), findsOneWidget);
    expect(writes, isEmpty);
    await tap('确认保存策略');
    expect(writes, [configured]);
    expect(routes.take(3), [
      'GET /api/v2/projects/p/model-policy',
      'GET /api/v2/projects/p/model-policy',
      'POST /api/v2/projects/p/model-policy',
    ]);
    await refresh();
    expect(find.text('项目策略 v1'), findsOneWidget);
    await tap('编辑模型策略');
    await tap('Beta');
    expect(find.byType(TextFormField), findsNothing);
    await tap('预览更改');
    expect(find.text('确认保存策略'), findsOneWidget);
    current = {...current, 'gateway': 'https://other.example'};
    await refresh();
    expect(find.byType(AlertDialog), findsNothing);
    expect(writes, hasLength(1));
    // No refresh event between this preview and the click. The preflight
    // must detect a changed grant before a second POST can leave the page.
    await tap('编辑模型策略');
    await tap('Beta');
    await tap('预览更改');
    current = {...current, 'gateway': null};
    await tap('确认保存策略');
    await refresh();
    expect(find.byType(AlertDialog), findsNothing);
    expect(writes, hasLength(1));
    await tap('编辑模型策略');
    current = {...current, 'can_manage': false};
    await refresh();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('编辑模型策略'), findsNothing);
    expect(find.text('项目策略 v1'), findsOneWidget);
    expect(writes, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    api.dispose();
  });
}
