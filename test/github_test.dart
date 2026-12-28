import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/github.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('repository throttle preserves the verified account', (
    tester,
  ) async {
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'configured': true,
          'hint': '***1234',
          'check': {
            'login': 'alice',
            'result': 'valid',
            'expiresAt': '2020-01-01T00:00:00Z',
            'visibleReposError':
                'GitHub rate-limited the repository check - retry in 60s',
          },
        }),
        200,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GithubCredential(
            client: client,
            uri: Uri.parse('https://fixture.example'),
            headers: const {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('alice · ***1234'), findsOneWidget);
    expect(find.textContaining('上次检查 60 秒后重试'), findsOneWidget);
    expect(find.textContaining('记录的到期时间已过'), findsOneWidget);
    expect(find.textContaining('可见仓库 0 个'), findsNothing);
  });

  testWidgets(
    'conflicting GitHub edits refresh revision and clear the secret',
    (tester) async {
      final uri = Uri.parse(
        'https://fixture.example/api/settings/github-credential',
      );
      final calls = <String>[];
      final client = MockClient((req) async {
        calls.add(req.method);
        expectSync(req.followRedirects, isFalse);
        expectSync(req.headers['Authorization'], 'Bearer fixture');
        if (req.method == 'PUT') {
          expectSync(jsonDecode(req.body), {
            'token': 'candidate',
            'expectedRevision': 3,
          });
          return http.Response(
            '{"status":{"revision":4,"configured":true,"hint":"***1234","check":{"login":"alice","result":"valid","expiresAt":"2030-01-01T00:00:00Z","visibleRepoCount":1,"visibleRepos":["alice/project"]}}}',
            409,
          );
        }
        if (req.method == 'DELETE') {
          expectSync(req.url.queryParameters['expectedRevision'], '4');
        }
        return http.Response('{"revision":3,"configured":false}', 200);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GithubCredential(
              client: client,
              uri: uri,
              headers: const {'Authorization': 'Bearer fixture'},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'candidate');
      await tester.tap(find.text('验证并保存'));
      await tester.pumpAndSettle();
      expect(find.text('到期时间 2030-01-01T00:00:00Z'), findsOneWidget);
      expect(find.text('alice/project'), findsOneWidget);
      expect(find.text('可见仓库 1 个'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      await tester.tap(find.text('移除凭据'));
      await tester.pumpAndSettle();
      expect(calls, ['GET', 'PUT']);
      await tester.tap(find.text('确认移除'));
      await tester.pumpAndSettle();
      expect(calls, ['GET', 'PUT', 'DELETE']);
    },
  );
}
