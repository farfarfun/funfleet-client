import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/team/team.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final (binding, joining) in [
    (true, false),
    (false, false),
    (false, true),
  ]) {
    testWidgets(
      'Casdoor is the only login, binding = $binding, invitation = $joining',
      (tester) async {
        final server = Uri.parse(
          joining
              ? 'https://hub.example/?join=1'
              : 'https://hub.example/?personal=1',
        );
        final requests = <Object>[];
        Uri? destination;
        await http.runWithClient(
          () async {
            await tester.pumpWidget(
              TeamEntry(
                origin: server,
                personal: const Text('legacy'),
                console: (session, logout, workspace) => const Text('console'),
                redirect: (uri) async {
                  destination = uri;
                  return true;
                },
              ),
            );
            await tester.pumpAndSettle();
            expect(find.text('legacy'), findsNothing);
            expect(find.text('console'), findsNothing);
            expect(find.text('邀请码'), joining ? findsOneWidget : findsNothing);
            expect(find.byType(FilledButton), findsOneWidget);
            final login = find.text('使用 Casdoor 登录');
            expect(login, findsOneWidget);
            if (binding || joining) {
              final field = find.byType(TextField);
              expect(tester.widget<TextField>(field).obscureText, isTrue);
              await tester.tap(login);
              await tester.pump();
              expect(requests, isEmpty);
              await tester.enterText(field, 'proof');
            } else {
              expect(find.byType(TextField), findsNothing);
            }
            await tester.tap(login);
            await tester.pumpAndSettle();
            expect(requests, [
              {
                if (binding) 'bootstrap': 'proof',
                if (joining) 'invite': 'proof',
              },
            ]);
            expect(destination?.host, 'id.example');
            await tester.pumpWidget(const SizedBox());
          },
          () => MockClient((r) async {
            expect(r.headers['Authorization'], isNull);
            switch (r.url.path) {
              case '/api/v2/capabilities':
                return http.Response(
                  jsonEncode({
                    'login': 'casdoor',
                    'team': true,
                    'origin': server.origin,
                    'bindingRequired': binding,
                  }),
                  200,
                );
              case '/api/v2/me':
                return http.Response('{}', 401);
              case '/api/v2/auth/oidc/start':
                requests.add(jsonDecode(r.body) as Object);
                return http.Response('{"url":"https://id.example/login"}', 200);
              default:
                fail(r.url.path);
            }
          }),
        );
      },
    );
  }
}
