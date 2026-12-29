import 'dart:convert';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/api.dart';
import 'package:funfleet_client/team/asset_editor.dart';
import 'package:funfleet_client/team/asset_files.dart';
import 'package:funfleet_client/team/catalog.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

class _Picker extends FileSelectorPlatform {
  _Picker(this.documents);
  final Map<String, String> documents;

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => [
    for (final e in documents.entries)
      XFile.fromData(utf8.encode(e.value), name: e.key, path: e.key),
  ];
}

void main() {
  const identity = {
    'IDENTITY.md': '审阅员',
    'SOUL.md': '关注原始需求',
    'AGENTS.md': '先阅读文档',
  };
  const skill = {
    'SKILL.md': '# 示例',
    'refs/指南.md': '第 1 条',
    'limits.json': '{"max":4}',
    'notes.txt': '附注',
  };
  test('only text files can round trip, including nested skill paths', () {
    for (final kind in ['agents', 'roles', 'skills']) {
      final documents = kind == 'skills' ? skill : identity;
      final encoded = jsonEncode({'files': assetFiles(documents)});
      expect(readAssetPackage(kind, encoded), documents);
      expect(
        () => readAssetPackage(
          kind,
          jsonEncode({'files': assetFiles(documents), 'scope': 'space'}),
        ),
        throwsFormatException,
      );
    }
    expect(
      assetDocuments('agents', assetFiles({'IDENTITY.md': ' 审阅员\r\n'})),
      {'IDENTITY.md': '审阅员'},
    );
    for (final entry in <Json>[
      {'path': 'IDENTITY.md', 'content': 'a\nb'},
      {'path': 'IDENTITY.md', 'content': '文' * 54},
      {'path': 'SOUL.md', 'content': '文' * 1366},
      {'path': 'SOUL.md', 'content': 'a', 'owner_id': 'fake'},
      {'path': 'AGENTS.md', 'content': 'a\u0000'},
      {'path': 'MEMORY.md', 'content': 'a'},
      {'path': 'SKILL.md', 'content': 'a'},
    ]) {
      expect(() => assetDocuments('roles', [entry]), throwsFormatException);
    }
  });

  test('skill imports bound bytes and reject ambiguous or unsafe paths', () {
    final main = {'path': 'SKILL.md', 'content': 'x'};
    for (final path in [
      '../a.md',
      '/a.md',
      'a//b.md',
      r'a\b.md',
      '.git/a.md',
      'skill.md',
      'folder/../a.md',
      'a.sh',
      'x.md.exe',
      '${'x/' * 8}deep.txt',
      '${'文' * 42}.txt',
    ]) {
      expect(
        () => assetDocuments('skills', [
          main,
          {'path': path, 'content': 'x'},
        ]),
        throwsFormatException,
        reason: path,
      );
    }
    for (final files in [
      [],
      assetFiles({'other.txt': 'x'}),
      assetFiles({'SKILL.md': ' '}),
      assetFiles({'SKILL.md': 'x' * (96 * 1024 + 1)}),
      assetFiles({'SKILL.md': 'x', 'a.txt': 'x' * (192 * 1024)}),
      assetFiles({'SKILL.md': 'x', 'a.md': 'x' * (96 * 1024 + 1)}),
      assetFiles({'SKILL.md': 'x', 'a.md': 'x', 'A.md': 'y'}),
      assetFiles({'SKILL.md': 'x', for (var i = 0; i < 16; i++) '$i.txt': ''}),
    ]) {
      expect(() => assetDocuments('skills', files), throwsFormatException);
    }
    final edit = assetInput(
      'skills',
      {'tags': '', 'content': 'x'},
      current: {'version': 2, 'content': 'x', 'files': [main]},
      source: 'local',
    );
    expect(edit['files'], isEmpty);
    expect(edit['source'], 'local');
    expect(edit['version'], 2);
  });

  test('downloads match the reviewed identity, version and complete file set', () {
    final item = <String, dynamic>{
      'id': 'a',
      'version': 4,
      'name': '审阅员',
      'persona': '关注原始需求',
      'rules': '先阅读文档',
      'model': 'not-exported',
      'skills': [{'id': 's'}],
    };
    final export = {'id': 'a', 'version': 4, 'files': assetFiles(identity)};
    expect(checkedExport('agents', item, export), identity);
    for (final wrong in <Json>[
      {...export, 'id': 'b'},
      {...export, 'version': 3},
      {...export, 'files': assetFiles({'SOUL.md': '关注原始需求'})},
      {...export, 'files': assetFiles({...identity, 'SOUL.md': 'changed'})},
    ]) {
      expect(
        () => checkedExport('agents', item, wrong),
        throwsFormatException,
      );
    }
    final preview = {
      'id': 's',
      'version': 1,
      'content': skill['SKILL.md'],
      'files': assetFiles({...skill}..remove('SKILL.md')),
    };
    expect(
      checkedExport('skills', preview, {
        'id': 's',
        'version': 1,
        'files': assetFiles(skill),
      }),
      skill,
    );
  });

  test('publication compares the live release and includes local pins', () {
    Json version(int number, String body, String digest) => {
      'version': number,
      'content': 'same\n$body\nsuffix',
      'file_manifest': [
        {'path': 'refs/a.txt', 'bytes': 10, 'sha256': digest},
      ],
    };
    final review = publicationReview(
      {'published_version': 1},
      [
        version(3, 'next', 'new-digest'),
        version(2, 'intermediate', 'middle-digest'),
        version(1, 'live', 'live-digest'),
      ],
      [
        {
          'kind': 'agent',
          'name': 'Agent',
          'id': 'a',
          'version': 5,
          'project_id': 'project',
          'assignment_version': 2,
          'skill_version': 1,
        },
      ],
    );
    expect(review, contains('第 2 行起'));
    expect(review, contains('− live\n+ next'));
    expect(review, isNot(contains('same')));
    expect(review, isNot(contains('intermediate')));
    expect(review, contains('文件 · refs/a.txt'));
    expect(review, contains('SHA-256 live-digest'));
    expect(review, contains('SHA-256 new-digest'));
    expect(review, contains('项目 project · 项目配置 v2 · 绑定技能 v1'));
  });

  testWidgets('export needs confirmation and stops on authorization failure', (
    tester,
  ) async {
    final writes = <Json>[];
    final api = TeamApi(
      Uri.parse('https://hub.example'),
      MockClient((r) async {
        writes.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
        return http.Response('{}', 403);
      }),
      onExpired: () => fail('unexpected expiry'),
    )..me = {'id': 'user', 'role': 'member'};
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => exportAsset(context, api, 'skills', {
                'id': 's',
                'version': 3,
                'name': 'Guide',
                'content': '# Preview',
              }),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    await tester.tap(find.text('确认下载'));
    await tester.pumpAndSettle();
    expect(writes.single, {'version': 3});
    expect(find.textContaining('请核对所有者权限'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    api.dispose();
  });

  for (final kind in ['agents', 'skills']) {
    testWidgets('local $kind import waits for review and explicit save', (
      tester,
    ) async {
      final original = FileSelectorPlatform.instance;
      addTearDown(() => FileSelectorPlatform.instance = original);
      FileSelectorPlatform.instance = _Picker(
        kind == 'agents'
            ? identity
            : {'funfleet-skills.json': jsonEncode({'files': assetFiles(skill)})},
      );
      final writes = <Json>[];
      final api = TeamApi(
        Uri.parse('https://hub.example'),
        MockClient((r) async {
          if (r.method == 'GET') return http.Response('{}', 200);
          writes.add(jsonDecode(utf8.decode(r.bodyBytes)) as Json);
          return http.Response('{"id":"new"}', 200);
        }),
        onExpired: () => fail('unexpected expiry'),
      )..me = {'id': 'user', 'role': 'member'};
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => editAsset(context, api, kind, source: 'local'),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(writes, isEmpty);
      if (kind == 'skills') {
        expect(find.text('核对附属文本文件'), findsOneWidget);
        await tester.tap(find.text('继续编辑'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField).first, 'Guide');
      } else {
        final fields = tester.widgetList<TextFormField>(find.byType(TextFormField));
        expect(fields.map((f) => f.initialValue), containsAll(identity.values));
      }
      expect(writes, isEmpty);
      await tester.tap(find.text(kind == 'skills' ? '保存草稿' : '保存'));
      await tester.pumpAndSettle();
      final body = writes.single;
      expect(body['scope'], 'personal');
      if (kind == 'agents') {
        expect(body['skills'], isEmpty);
        expect(body['model'], '');
        expect(body['proactive'], isFalse);
        expect(body.containsKey('files'), isFalse);
        expect(expectedDocuments(kind, body), identity);
      } else {
        expect(body['source'], 'local');
        expect(body['name'], 'Guide');
        expect(expectedDocuments(kind, body), skill);
      }
      await tester.pumpWidget(const SizedBox());
      api.dispose();
    });
  }
}
