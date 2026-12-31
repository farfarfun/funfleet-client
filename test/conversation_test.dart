import 'dart:convert';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/main.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

class FixturePicker extends FileSelectorPlatform {
  String name = 'initial.txt';
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => [XFile.fromData(utf8.encode('hello'), name: name, path: name)];
}

void main() {
  testWidgets(
    'iOS keeps the first draft while dismissing the composer keyboard',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 780);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      final prompts = <String>[];
      final client = MockClient((request) async {
        switch (request.url.path) {
          case '/api/auth':
            return http.Response('{"token":"fixture"}', 200);
          case '/api/v1/events':
            return http.Response('', 503);
          case '/api/v1/fleet':
            return http.Response(
              '{"machines":[{"name":"alpha","online":1,"agents":["codex"]}],'
              '"sessions":[],"messages":[]}',
              200,
            );
          case '/api/v1/sessions':
            expectSync(request.method, 'POST');
            prompts.add(jsonDecode(request.body)['prompt'] as String);
            return http.Response('{}', 200);
          default:
            fail(request.url.path);
        }
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const Fleet());
        await tester.enterText(
          find.widgetWithText(TextField, 'Hub 地址'),
          'https://fixture.example',
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Hub 访问令牌'),
          'owner',
        );
        await tester.tap(find.text('连接 Hub'));
        await tester.pumpAndSettle();
        final input = find.widgetWithText(TextField, '输入消息…');
        final dismiss = find.text('收起键盘');
        expect(dismiss, findsNothing);
        await tester.showKeyboard(input);
        tester.view.viewInsets = const FakeViewPadding(bottom: 320);
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'ni',
            selection: TextSelection.collapsed(offset: 2),
            composing: TextRange(start: 0, end: 2),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(input).maxLines, 2);
        await tester.tap(find.byTooltip('发送'));
        await tester.pump();
        expect(prompts, isEmpty);
        await tester.enterText(input, 'mobile123');
        await tester.pumpAndSettle();
        await tester.tap(dismiss);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(input).focusNode!.hasFocus, isFalse);
        expect(dismiss, findsNothing);
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        expect(find.text('mobile123'), findsOneWidget);
        expect(prompts, isEmpty);
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
        expect(prompts, ['mobile123']);
        await tester.pumpWidget(const SizedBox());
      }, () => client);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  test('count only new decisions and observed completion transitions', () {
    const pending = [
      {'task': 'a', 'key': 'k'},
    ];
    const next = [
      ...pending,
      {'task': 'a', 'key': 'k2'},
    ];
    const done = [
      {'thread': 'b', 'active': 0},
      {'thread': 'c', 'active': 0},
    ];
    expect(
      activityChanges(pending, next, [
        {'thread': 'b', 'active': 1},
      ], done),
      (1, 1, 0),
    );
    const blocked = [
      {
        'thread': 'b',
        'active': 0,
        'blocker': {'at': 10},
      },
      {
        'thread': 'hidden',
        'active': 0,
        'blocker': {'at': 10},
      },
    ];
    expect(activityChanges(next, next, done, blocked), (0, 0, 1));
    expect(activityChanges(next, next, blocked, blocked), (0, 0, 0));
    expect(activityChanges(next, next, blocked, done), (0, 0, 0));
  });
  testWidgets('continue a selected thread and start a separate one', (
    tester,
  ) async {
    const pendingKey = 'read:https://fixture.example:space:previous';
    const racingKey = 'read:https://fixture.example:space:race';
    const otherKey = 'read:https://fixture.example:other:previous';
    SharedPreferences.setMockInitialValues({
      pendingKey: <String>['2', '3'],
      racingKey: <String>['1', '2', 'old'],
      otherKey: <String>['0', '1'],
    });
    String? draftId;
    final picker = FileSelectorPlatform.instance;
    addTearDown(() => FileSelectorPlatform.instance = picker);
    final chooser = FixturePicker();
    FileSelectorPlatform.instance = chooser;
    int transcripts = 0;
    var races = 0;
    var deliveries = 0;
    final sent = <Map>[];
    final cursors = <String?>[];
    var exchanges = 0;
    var extraAgentsAvailable = false;
    var storageReads = 0;
    int? usageRequests;
    var screenReads = 0;
    var snapshots = 0;
    var reads = 0;
    var pageRead = false;
    var cancels = 0;
    var steered = false;
    var desktop = false;
    var activeFilter = false;
    const fileId = 'a0000000-0000-4000-b000-000000000001';
    const draftFile = {
      'id': fileId,
      'filename': 'draft.txt',
      'size': 3,
      'mimeType': 'text/plain',
      'path': 'scratch:$fileId',
    };
    final mock = MockClient((request) async {
      expectSync(request.url.origin, 'https://fixture.example');
      if (request.url.path == '/api/auth') {
        expectSync(jsonDecode(request.body), {'accessToken': 'token'});
        expectSync(request.headers['Authorization'], isNull);
        exchanges++;
        return http.Response(jsonEncode({'token': 'signed-$exchanges'}), 200);
      }
      expectSync(request.headers['Authorization'], 'Bearer signed-$exchanges');
      if (request.url.path == '/api/machines/alpha/opencode-model-variants') {
        expectSync(request.url.queryParameters['cwd'], isNotEmpty);
        return http.Response(
          jsonEncode({
            'success': true,
            'variants': {
              'provider/demo': ['medium', 'custom'],
            },
          }),
          200,
        );
      }
      final alias = const {
        '/api/machines/alpha/kimi-models': 'local-alias',
        '/api/machines/alpha/agy-models': 'gemini-3.5',
        '/api/machines/alpha/dsh-models': '["deepseek","demo"]',
        '/api/machines/alpha/copilot-models': 'provider/copilot',
        '/api/machines/alpha/grok-models': 'local-grok',
        '/api/machines/alpha/opencode-models': 'provider/demo',
      }[request.url.path];
      if (alias != null) {
        expectSync(
          request.url.queryParameters['cwd'],
          request.url.path.endsWith('/agy-models') ? isNull : isNotEmpty,
        );
        return http.Response(
          jsonEncode({
            'success': true,
            'availableModels': [
              {'modelId': alias},
            ],
          }),
          200,
        );
      }
      if (request.url.path == '/api/machines/alpha/claude-models') {
        expectSync(request.method, 'GET');
        return http.Response(
          '{"success":true,"availableModels":[{"value":"opus","effortLevels":["medium","max"]}]}',
          200,
        );
      }
      if (request.url.path == '/api/machines/alpha/pi-models') {
        expectSync(request.method, 'GET');
        return http.Response(
          '{"success":true,"availableModels":[{"provider":"local","modelId":"demo","supportedReasoningEfforts":["off","medium","max"]}]}',
          200,
        );
      }
      if (request.url.path == '/api/voice/transcription') {
        transcripts++;
        expectSync(request.body, contains('filename="audio.wav"'));
        expectSync(request.body, isNot(contains("private.wav")));
        expectSync(request.body, contains("openai-compatible"));
        return http.Response('{"text":"transcribed"}', 200);
      }
      if (request.url.path.startsWith('/api/sessions/draft-')) {
        final id = request.url.pathSegments[2].substring(6);
        draftId ??= id;
        expectSync(id, draftId);
        switch (request.url.pathSegments.skip(3).join('/')) {
          case 'uploads':
            expectSync(jsonDecode(request.body)['size'], 5);
            return http.Response(
              '{"success":true,"chunkSize":5,"uploadId":"u"}',
              200,
            );
          case 'uploads/u/chunk':
            expectSync(request.bodyBytes, utf8.encode('hello'));
            return http.Response('{"success":true,"receivedBytes":5}', 200);
          case 'uploads/u/finalize':
            return http.Response('{"success":true,"path":"staged"}', 200);
          default:
            fail(request.url.path);
        }
      }
      if (request.url.path.endsWith('/events')) {
        cursors.add(request.headers['Last-Event-ID']);
        if (cursors.length == 1 || snapshots < 2 || cursors.last != null)
          return http.Response('temporarily unavailable', 503);
        return http.Response(
          'id: fixture:1\ndata: refresh\n\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }
      if (request.url.path == '/api/v1/sessions/root/screens/2/input') {
        expectSync(jsonDecode(request.body), {
          'code': 'fixture',
          'challenge': 'two',
          'input': {'text': 'test'},
        });
        return http.Response('{"queued":true}', 200);
      }
      if (request.url.path == '/api/v1/sessions/root/screens/2') {
        screenReads++;
        return http.Response(
          '{"text":"second","cols":80,"rows":24,"readOnly":false,"challenge":"two"}',
          200,
        );
      }
      if (request.url.path == '/api/v1/sessions/root/screen') {
        return http.Response(
          '{"text":"pane fixture","runs":[{"text":"pane fixture","fg":16711680,"bold":true,"italic":true,"underline":true}],"cols":92,"rows":12,"readOnly":true}',
          200,
        );
      }
      if (request.url.path == '/api/sessions/root/jobs')
        return http.Response(
          jsonEncode({
            'jobs': [
              {
                'key': 'import',
                'status': 'running',
                'label': 'sample',
                'stale': true,
                'runId': 'r',
                'startedAt': 10,
                'heartbeatAt': 20,
              },
            ],
          }),
          200,
        );
      if (request.url.path == '/api/hub-settings') {
        if (request.method == 'PUT') sent.add(jsonDecode(request.body));
        return http.Response(
          '{"canEdit":true,"translationAvailable":true,"translateInputByDefault":false,"githubPrAwareness":false,"piSummaryContract":false,"sessionSummaryContract":false,"sessionSummaryInChat":false,"followUpDefault":"queue","agentTitlePolicy":"allow_rename","peerSpawnDefaults":{"agent":"codex","permissionMode":"default","models":{}}}',
          200,
        );
      }
      if (request.url.path == '/api/work-graph/open-loops')
        return http.Response(
          jsonEncode({
            'counts': {'total': 1},
            'openLoops': [
              {
                'sessionId': 'root',
                'summary': 'Review plan',
                'status': 'needs_decision',
                'ageDays': 1,
                'bucket': 'waiting_on_you',
              },
            ],
          }),
          200,
        );
      if (request.url.path == '/api/storage/sqlite') {
        storageReads++;
        return http.Response(
          '{"totalBytes":456,"path":"funfleet.sqlite","databaseBytes":228,"walBytes":128,"shmBytes":100}',
          200,
        );
      }
      if (request.url.path == '/api/machines/alpha/usage-query/settings') {
        if (request.method == 'PUT') {
          expectSync(jsonDecode(request.body), {
            'agent': 'kimi',
            'templateId': 'kimi-coding-plan',
            'template': {'id': 'kimi-coding-plan'},
            'enabled': false,
          });
          return http.Response('{"enabled":false}', 200);
        }
        expectSync(request.url.queryParameters['agent'], 'kimi');
        return http.Response(
          '{"enabled":true,"templateId":"kimi-coding-plan","template":{"id":"kimi-coding-plan"}}',
          200,
        );
      }
      if (request.url.path == '/api/usage/quotas') {
        expectSync(request.url.queryParameters['refresh'], '1');
        return http.Response(
          jsonEncode({
            'machines': [
              {
                'machineName': 'beta',
                'supported': true,
                'accounts': [
                  {'agent': 'agy', 'status': 'error', 'buckets': []},
                  {
                    'agent': 'claude',
                    'status': 'custom_provider',
                    'buckets': [],
                  },
                  {
                    'agent': 'codex',
                    'status': 'error',
                    'planLabel': 'Plus',
                    'note': 'Spend control limit reached',
                    'creditsLabel': '1,234.5 credits · 2 free resets',
                    'buckets': [
                      {
                        'label': '5h',
                        'usedPercent': 25,
                        'remainingPercent': 75,
                        'resetsAt': 1900000000000,
                        'pace': {'status': 'runsOut', 'at': 1899999999000},
                      },
                    ],
                  },
                ],
              },
              {'machineName': 'older', 'supported': false, 'accounts': []},
              {'machineName': 'empty', 'supported': true, 'accounts': []},
            ],
          }),
          200,
          headers: {"content-type": "application/json; charset=utf-8"},
        );
      }
      if (request.url.path == '/api/usage/summary') {
        final requests = usageRequests;
        final tokens = requests == null ? 14 : 0;
        return http.Response(
          jsonEncode({
            'timeZone': request.url.queryParameters['timeZone'],
            'totals': {
              if (requests != null) 'requests': requests,
              'inputTokens': requests == null ? 10 : 0,
              'outputTokens': requests == null ? 4 : 0,
              'sessions': requests ?? 1,
              'totalTokens': tokens,
              'cacheReadTokens': 0,
              'cacheCreationTokens': 0,
            },
            'byAgent': [
              if (requests != 0) {'key': 'codex', 'totalTokens': tokens},
            ],
            'byModel': [],
            'daily': [],
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/fleet')) {
        if (request.url.queryParameters.containsKey('next_after')) {
          expectSync(request.url.queryParameters['next_after'], '');
          expectSync(request.url.queryParameters['progress'], 'off');
          return http.Response(
            jsonEncode({
              'sessions': [
                {
                  'thread': 'root',
                  'machine': 'alpha',
                  'agent': 'codex',
                  'workspace': 'docs',
                },
              ],
            }),
            200,
          );
        }
        if (request.url.queryParameters['q'] == 'distant') {
          expectSync(request.url.queryParameters['compact'], 'true');
          expectSync(request.url.queryParameters['offset'], '0');
          return http.Response(
            '{"sessions":[{"thread":"far","title":"Distant","machine":"beta","active":0}]}',
            200,
          );
        }
        snapshots++;
        if (snapshots == 2) return http.Response("", 401);
        activeFilter = request.url.queryParameters['active'] == 'true';
      }
      if (request.url.path == '/api/sessions/race/read-state') {
        races++;
        final prefs = await SharedPreferences.getInstance();
        if (races == 1) {
          expectSync(jsonDecode(request.body)['readRevision'], 2);
          await prefs.setStringList(racingKey, ['1', '3', 'new']);
          return http.Response('{}', 200);
        }
        expectSync(jsonDecode(request.body)['readRevision'], 3);
        return http.Response('{}', 403);
      }
      if (request.url.path == '/api/sessions/previous/read-state') {
        expectSync(jsonDecode(request.body), {
          'type': 'read',
          'expectedVersion': 2,
          'readRevision': 3,
        });
        deliveries++;
        return http.Response('{}', deliveries == 1 ? 503 : 200);
      }
      if (request.method == 'PUT' &&
          request.url.path == '/api/sessions/root/read-state') {
        if (!pageRead) {
          expectSync(jsonDecode(request.body), {
            'type': 'read',
            'expectedVersion': 0,
            'readRevision': 1,
          });
          pageRead = true;
          return http.Response('{}', 200);
        }
        expectSync(jsonDecode(request.body), {
          'type': 'read',
          'expectedVersion': 0,
          'readRevision': 2,
        });
        reads++;
        return http.Response('{}', 200);
      }
      if (request.url.path == '/api/v1/machines/alpha/project') {
        if (jsonDecode(request.body)['action'] == 'suggestions') {
          expectSync(jsonDecode(request.body)['agent'], 'codex');
          return http.Response(
            jsonEncode({
              'success': true,
              'output': r'$format',
              'descriptions': {r'$format': 'Format sources'},
            }),
            200,
          );
        }
        expectSync(jsonDecode(request.body), {
          'action': 'references',
          'workspace': 'default',
        });
        return http.Response(
          jsonEncode({'success': true, 'output': 'file with spaces.md\x00'}),
          200,
        );
      }
      if (request.url.path == '/api/v1/sessions/turn/cancel') {
        cancels++;
        return http.Response('{}', 200);
      }
      if (request.url.path == '/api/v1/sessions/turn/steer') steered = true;
      if (request.url.path ==
          '/api/sessions/root/scratchlist/attachments/$fileId') {
        return http.Response.bytes(
          utf8.encode('abc'),
          200,
          headers: {'content-type': 'text/plain'},
        );
      }
      if (request.url.path == '/api/sessions/root/scratchlist/upload') {
        expectSync(jsonDecode(request.body), {
          'filename': 'draft.txt',
          'mimeType': 'text/plain',
          'content': 'YWJj',
        });
        return http.Response(
          jsonEncode({'success': true, 'attachment': draftFile}),
          200,
        );
      }
      if (request.url.path == '/api/sessions/root/scratchlist') {
        final body = jsonDecode(request.body);
        sent.add(body);
        return http.Response(jsonEncode({'entry': body}), 201);
      }
      if (request.url.path == '/api/sessions/root/fork-preview') {
        if (jsonDecode(request.body)['intent'] == 'rewind') {
          expect(jsonDecode(request.body)['messageId'], 'turn');
          return http.Response(
            '{"mode":"rewind","boundary":{"mode":"rewind","messageId":"turn"},"counts":{"kept":2,"excluded":2}}',
            200,
          );
        }
        if (jsonDecode(request.body)['intent'] == 'message') {
          expect(jsonDecode(request.body)['messageId'], 'turn');
          return http.Response(
            '{"mode":"message","boundary":{"messageId":"turn"},"counts":{"kept":2,"excluded":2}}',
            200,
          );
        }
        expect(jsonDecode(request.body), {'intent': 'current'});
        return http.Response(
          '{"mode":"latestCompleted","boundary":{"tailSeq":255},"counts":{"kept":2,"excluded":0}}',
          200,
        );
      }
      if (request.url.path == '/api/sessions/root/rewind') {
        sent.add(jsonDecode(request.body));
        return http.Response('{"success":true}', 200);
      }
      if (request.url.path == '/api/sessions/root/fork') {
        sent.add(jsonDecode(request.body));
        return http.Response('', 409);
      }
      if (request.url.path == '/api/sessions/root/branch') {
        sent.add(jsonDecode(request.body));
        return http.Response('{"sessionId":"branch-child"}', 200);
      }
      if (request.method == 'POST') {
        sent.add(jsonDecode(request.body));
        return http.Response('{}', 200);
      }
      return http.Response(
        jsonEncode({
          if (request.url.queryParameters['notes'] == 'true')
            'notes': [
              {
                'entryId': 'note-a',
                'text': 'saved text',
                'attachments': [draftFile],
              },
            ],
          'desktopView':
              desktop && request.url.queryParameters['thread'] == 'root',
          'owner': exchanges == 2,
          'transcriptionProviders': [
            {'id': 'deepgram', 'label': 'Deepgram'},
            {'id': 'openai-compatible', 'label': '内网服务'},
          ],
          'readScope': 'space',
          'maxInlineBytes': 4,
          'maxUploadBytes': 5,
          'draftUploads': true,
          'approvals': [
            if (snapshots == 1)
              {
                'task': 'task',
                'thread': 'root',
                'key': 'key',
                'question': 1,
                'agent': 'codex',
                'machine': 'alpha',
                'details': jsonEncode({
                  'question': 'Choose a color',
                  'options': [
                    {'label': 'Blue'},
                  ],
                }),
              },
          ],
          'machines': [
            {
              'name': 'alpha',
              'project': 1,
              'opencodeModels': 1,
              'kimiModels': 1,
              'kimiQuota': 1,
              'grokModels': 1,
              'antigravityModels': 1,
              'dshModels': 1,
              'copilotModels': 1,
              'worktrees': 1,
              'codexModels': ['gpt-5.4'],
              'codexCatalog': [
                {
                  'id': 'gpt-5.4',
                  'isDefault': true,
                  'supportedReasoningEfforts': ['minimal', 'medium', 'xhigh'],
                },
              ],
              'codexPlan': true,
              'workspaces': ['default', 'docs'],
              'online': 1,
              'agents': [
                'codex',
                'opencode',
                'pi',
                if (extraAgentsAvailable) ...[
                  'claude',
                  'kimi',
                  'grok',
                  'dsh',
                  'antigravity',
                  'copilot',
                ],
              ],
              'toolApprovalAgents': ['opencode'],
            },
          ],
          'sessions': [
            {
              'thread': 'root',
              'workspace': 'docs',
              'title': 'Example',
              if (activeFilter && !pageRead) ...{
                'unread': 1,
                'contentRevision': 1,
                'readState': {'version': 0},
              },
              'attachedJob': {
                'label': 'import',
                'stale': 1,
                'done': 2,
                'total': 10,
              },
              'machine': 'alpha',
              'agent': 'codex',
              'state': 'done',
              'resumable': 1,
            },
          ],
          if (request.url.queryParameters['thread'] == 'root')
            'page': {
              'readThroughRevision': 2,
              'manualUnread': false,
              'version': reads,
              'readRevision': reads == 0 ? 0 : 2,
            },
          'messages': request.url.queryParameters['thread'] == 'root'
              ? [
                  {
                    'prompt': 'first',
                    if (steered) 'sentFrom': 'hapi-system',
                    'tools': [
                      {
                        'id': 't1',
                        'title': 'fixture tool',
                        'parentId': 'task1',
                        'durationMs': 153,
                        'exitCode': 0,
                        'command': 'pwd',
                        'output': '/example',
                        'status': 'completed',
                      },
                    ],
                    'contentRevision': 2,
                    'usage': {
                      'inputTokens': 10,
                      'outputTokens': 4,
                      'contextWindow': 200000,
                      'contextUsed': 14,
                      if (steered) 'generationMs': 500,
                    },
                    'elapsedSeconds': 2,
                    'translatedPrompt': 'translated task',
                    'output': 'reply with raw marker',
                    'chatOutput': 'reply',
                    'chatSummary': 'review now',
                    'id': 'turn',
                    'canForkLatest': steered && !desktop,
                    'canForkBefore': steered && !desktop,
                    'canRewind': steered && !desktop,
                    'state': steered ? 'done' : 'running',
                    'steerable': 1,
                    if (steered)
                      'steering': [
                        {'text': 'focus', 'state': 'accepted'},
                      ],
                  },
                ]
              : [],
        }),
        200,
        headers: {"content-type": "application/json; charset=utf-8"},
      );
    });
    await http.runWithClient(() async {
      await tester.pumpWidget(const Fleet());
      await tester.enterText(
        find.widgetWithText(TextField, 'Hub 地址'),
        'https://fixture.example',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Hub 访问令牌'),
        'token',
      );
      await tester.tap(find.text('连接 Hub'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('用量与存储'), findsNothing);
      expect(find.byTooltip('转写音频文件'), findsNothing);
      await tester.tap(find.text('待回答 1 · alpha'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Blue'));
      await tester.pumpAndSettle();
      expect(sent.removeLast(), {
        'key': 'key',
        'allow': true,
        'answer': 'Blue',
      });
      final input = find.widgetWithText(TextField, '输入消息…');
      final beforeCommands = sent.length;
      Future<void> chord(
        LogicalKeyboardKey modifier,
        LogicalKeyboardKey key,
      ) async {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(modifier);
        await tester.pumpAndSettle();
      }

      await tester.showKeyboard(input);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'ni',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 0, end: 2),
        ),
      );
      await tester.pump();
      await chord(LogicalKeyboardKey.altLeft, LogicalKeyboardKey.keyS);
      await chord(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.enter);
      await chord(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyK);
      await chord(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyG);
      expect(find.text('搜索会话'), findsNothing);
      expect(sent.length, beforeCommands);
      expect(find.text('ni'), findsOneWidget);
      await tester.enterText(input, '');
      await chord(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyK);
      expect(find.text('搜索会话'), findsOneWidget);
      expect(find.text('Example · alpha'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('取消'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.showKeyboard(input);
      await chord(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyM);
      expect(find.textContaining('已切换到 gpt-5.4'), findsOneWidget);
      await tester.enterText(input, '/');
      await tester.pumpAndSettle();
      await tester.tap(find.text('/model'));
      await tester.pumpAndSettle();
      expect(find.text('/model '), findsOneWidget);
      await tester.enterText(input, '/model demo');
      await chord(LogicalKeyboardKey.altLeft, LogicalKeyboardKey.keyS);
      await tester.pumpAndSettle();
      expect(find.textContaining('Codex · demo'), findsOneWidget);
      await tester.enterText(input, '/reasoning xhigh');
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(find.textContaining('推理 xhigh'), findsOneWidget);
      for (final alias in ['/default', '/execute']) {
        await tester.enterText(input, '/plan on');
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
        expect(find.text('本轮计划模式 · 关闭协作写入'), findsOneWidget);
        await tester.enterText(input, alias);
        await tester.tap(find.byTooltip('发送'));
        await tester.pumpAndSettle();
        expect(find.textContaining('本轮计划模式'), findsNothing);
        expect(find.textContaining('推理 xhigh'), findsOneWidget);
      }
      await tester.enterText(input, '/permission read-only');
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Codex 文件沙箱只读'), findsOneWidget);
      await tester.enterText(input, '/permissions yolo');
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(find.textContaining('无法提高沙箱权限'), findsOneWidget);
      expect(find.text('/permissions yolo'), findsOneWidget);
      await tester.enterText(input, '/undo');
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(find.textContaining('需要在本机 Codex'), findsOneWidget);
      expect(find.text('/undo'), findsOneWidget);
      expect(sent.length, beforeCommands);
      await tester.enterText(input, '/model auto');
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, '输入消息…'), '@');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Example · alpha'));
      await tester.pumpAndSettle();
      expect(find.text('@root '), findsOneWidget);
      expect(find.byTooltip('@root'), findsOneWidget);
      await tester.tap(find.byTooltip('引用会话或文件'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(find.text('@root @"file with spaces.md" '), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, '输入消息…'), '');
      await tester.tap(find.byTooltip('引用会话或文件'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'distant',
      );
      await tester.tap(find.byTooltip('跨页搜索会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('收起非活跃会话'));
      await tester.pumpAndSettle();
      expect(find.text('Distant · beta'), findsNothing);
      await tester.tap(find.text('展开非活跃会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Distant · beta'));
      await tester.pumpAndSettle();
      expect(find.text('@far '), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, '输入消息…'), '');
      await tester.pumpAndSettle();
      final sidebar = Scrollable.of(
        tester.element(find.byType(Draggable<String>)),
      ).position;
      final initialOffset = sidebar.pixels;
      await tester.ensureVisible(find.byType(Draggable<String>));
      await tester.pumpAndSettle();
      final drag = await tester.startGesture(
        tester.getCenter(find.byType(Draggable<String>)),
      );
      await drag.moveBy(const Offset(30, 0));
      await tester.pump();
      await drag.moveTo(
        tester.getCenter(find.widgetWithText(TextField, '输入消息…')),
      );
      await tester.pump();
      await drag.up();
      sidebar.jumpTo(initialOffset);
      await tester.pumpAndSettle();
      expect(find.text('@root '), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, '输入消息…'), r'$');
      await tester.pumpAndSettle();
      expect(find.text('Format sources'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text(r'$format '), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, '输入消息…'), '');
      await tester.binding.setSurfaceSize(const Size(360, 740));
      await tester.pumpAndSettle();
      for (final option in ['Example · alpha', 'file with spaces.md']) {
        await tester.tap(find.byTooltip('引用会话或文件'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(option));
        await tester.tap(find.text(option));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(sent.removeLast()['prompt'], '@root @"file with spaces.md"');
      await tester.binding.setSurfaceSize(null);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Hub 设置'));
      await tester.pumpAndSettle();
      final writes = sent.length;
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(sent.length, writes);
      await tester.tap(find.byTooltip('Hub 设置'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'gpt-5.4',
      );
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(DropdownButton<String>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('opencode').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'provider/model',
      );
      await tester.ensureVisible(find.text('新协作会话使用计划模式'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('新协作会话使用计划模式'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Agent 仅可命名一次'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Agent 仅可命名一次'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('优先转向运行中的会话'));
      await tester.tap(find.text('优先转向运行中的会话'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('默认将输入翻译为英文'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('默认将输入翻译为英文'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('请求 Claude 生成摘要'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('请求 Claude 生成摘要'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('请求 Pi 生成摘要'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('请求 Pi 生成摘要'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('在聊天中显示 Agent 摘要'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('在聊天中显示 Agent 摘要'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('允许关联 GitHub PR'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('允许关联 GitHub PR'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(sent.last['translateInputByDefault'], true);
      expect(sent.last['githubPrAwareness'], true);
      expect(sent.last['piSummaryContract'], true);
      expect(sent.last['sessionSummaryContract'], true);
      expect(sent.last['sessionSummaryInChat'], true);
      expect(sent.last['followUpDefault'], 'steer');
      expect(sent.last['agentTitlePolicy'], 'name_once');
      expect(sent.removeLast()['peerSpawnDefaults'], {
        'agent': 'opencode',
        'permissionMode': 'plan',
        'models': {'codex': 'gpt-5.4', 'opencode': 'provider/model'},
      });
      final first = snapshots;
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(snapshots, greaterThan(first));
      for (var i = 0; i < 26 && !cursors.contains('fixture:1'); i++) {
        await tester.pump(const Duration(seconds: 3));
      }
      await tester.pumpAndSettle();
      expect(cursors, contains('fixture:1'));
      expect(exchanges, 2);
      expect(deliveries, 2);
      final saved = await SharedPreferences.getInstance();
      expect(saved.containsKey(pendingKey), isFalse);
      expect(races, 2);
      expect(saved.containsKey(racingKey), isFalse);
      expect(saved.containsKey(otherKey), isTrue);
      expect(find.byTooltip('用量与存储'), findsOneWidget);
      await tester.tap(find.byTooltip('筛选会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部会话').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('运行中和排队中').last);
      await tester.pumpAndSettle();
      expect(activeFilter, true);
      expect(
        (await SharedPreferences.getInstance()).getString('sessionFilter'),
        'active',
      );
      expect(find.textContaining('心跳超时 · import · 2/10'), findsOneWidget);
      expect(find.text('进行中 · '), findsOneWidget);
      await tester.tap(find.byTooltip('置顶进行中的会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭自动置顶'));
      await tester.pumpAndSettle();
      expect(saved.getString('pinInProgress'), 'off');
      expect(find.text('进行中 · '), findsNothing);
      await tester.tap(find.byTooltip('本页全部标为已读'));
      await tester.pumpAndSettle();
      expect(pageRead, false);
      await tester.tap(find.text('标为已读'));
      await tester.pumpAndSettle();
      expect(pageRead, true);
      expect(reads, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.showKeyboard(input);
      await chord(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyG);
      expect(find.text('reply', findRichText: true), findsOneWidget);
      expect(
        find.text('reply with raw marker', findRichText: true),
        findsNothing,
      );
      expect(find.text('Agent 摘要 · review now'), findsOneWidget);
      expect(find.text('英文译文 · translated task'), findsOneWidget);
      expect(reads, 1);
      await tester.showKeyboard(input);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(cancels, 1);
      expect(find.textContaining('上下文 14 / 200000'), findsOneWidget);
      expect(find.textContaining('全轮平均 2.0 tokens/s'), findsOneWidget);
      await tester.tap(find.textContaining('上下文 14 / 200000'));
      await tester.pumpAndSettle();
      expect(find.textContaining('剩余上下文 199986 tokens'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('未收尾任务'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review plan'));
      await tester.pumpAndSettle();
      expect(find.text('reply', findRichText: true), findsOneWidget);
      await tester.tap(find.byTooltip('用量与存储'));
      await tester.pumpAndSettle();
      // Older Hubs omit the request count.
      expect(find.text('共 14 tokens · 1 个会话'), findsOneWidget);
      expect(find.text('codex · 14 tokens'), findsOneWidget);
      expect(find.text('SQLite 共 456 字节'), findsOneWidget);
      expect(find.text('50.0%'), findsOneWidget);
      expect(find.text('预写日志 WAL · 128 字节'), findsOneWidget);
      await tester.tap(find.text('刷新统计'));
      await tester.pumpAndSettle();
      expect(storageReads, 2);
      await tester.ensureVisible(find.text('统计时区 · UTC'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('统计时区 · UTC'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.widgetWithText(AlertDialog, 'IANA 时区，例如 Asia/Shanghai'),
          matching: find.byType(TextFormField),
        ),
        'Asia/Shanghai',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('按日期（Asia/Shanghai）'), findsOneWidget);
      expect(find.textContaining('剩余 75%'), findsNothing);
      await tester.ensureVisible(find.text('alpha · Kimi 配额设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('alpha · Kimi 配额设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('停用 Kimi 配额查询'));
      await tester.pumpAndSettle();
      expect(find.text('已停用 Kimi 配额查询'), findsOneWidget);
      await tester.ensureVisible(find.text('查询账户配额'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查询账户配额'));
      await tester.pumpAndSettle();
      expect(find.text('beta · codex · Plus'), findsOneWidget);
      expect(find.text('beta · codex · 账户信息读取失败，以下配额仍可用'), findsOneWidget);
      expect(find.text('beta · agy · 配额查询失败，请稍后重试'), findsOneWidget);
      expect(find.text('beta · claude · 自定义服务，无配额窗口'), findsOneWidget);
      expect(find.text('已达到支出上限'), findsOneWidget);
      expect(find.textContaining('codex · 5h · 剩余 75%'), findsOneWidget);
      expect(find.textContaining('按当前用量预计于'), findsOneWidget);
      expect(
        find.text('beta · codex · 1,234.5 credits · 2 free resets'),
        findsOneWidget,
      );
      expect(find.text('older · 未启用配额查询'), findsOneWidget);
      expect(find.text('empty · 暂无可用配额信息'), findsOneWidget);
      expect(find.textContaining('剩余 0%'), findsNothing);
      expect(storageReads, 3);
      usageRequests = 0;
      await tester.tap(find.text('刷新统计'));
      await tester.pumpAndSettle();
      final emptyUsage = find.text('所选时段暂无已上报的用量。');
      expect(emptyUsage, findsOneWidget);
      expect(find.textContaining('共 0 tokens'), findsNothing);
      expect(find.text('codex · 14 tokens'), findsNothing);
      expect(find.text('按 Agent'), findsNothing);
      expect(find.text('SQLite 共 456 字节'), findsOneWidget);
      usageRequests = 1;
      await tester.tap(find.text('刷新统计'));
      await tester.pumpAndSettle();
      expect(emptyUsage, findsNothing);
      expect(find.text('共 0 tokens · 1 个会话'), findsOneWidget);
      expect(find.text('codex · 0 tokens'), findsOneWidget);
      expect(find.text('SQLite 共 456 字节'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('补充指令'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'focus',
      );
      await tester.tap(find.text('追加'));
      await tester.pumpAndSettle();
      expect(sent.removeLast()['text'], 'focus');
      expect(find.textContaining('估算生成速率 8.0 tokens/s'), findsOneWidget);
      expect(find.text('后台任务通知 · first', findRichText: true), findsOneWidget);
      expect(find.textContaining('已接收'), findsOneWidget);
      expect(find.text('fixture tool'), findsOneWidget);
      await tester.ensureVisible(find.text('fixture tool'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('fixture tool'));
      await tester.pumpAndSettle();
      expect(find.text('上级调用 · task1'), findsOneWidget);
      expect(find.text('调用链 · task1'), findsOneWidget);
      expect(find.text('耗时 153 毫秒'), findsOneWidget);
      expect(find.text('退出码 0'), findsOneWidget);
      expect(find.text('输出\n/example', findRichText: true), findsOneWidget);
      await Scrollable.ensureVisible(
        tester.element(find.text('fixture tool')),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('fixture tool'));
      await tester.pumpAndSettle();
      expect(find.text('调用链 · task1'), findsNothing);
      await tester.tap(find.byTooltip('精简视图'));
      await tester.pumpAndSettle();
      expect((await SharedPreferences.getInstance()).getBool('concise'), true);
      expect(find.text('fixture tool'), findsNothing);
      expect(find.text('reply', findRichText: true), findsOneWidget);
      await tester.ensureVisible(find.text('回退到此条前'));
      await tester.tap(find.text('回退到此条前'));
      await tester.pumpAndSettle();
      expect(find.textContaining('工作区文件不会回退'), findsOneWidget);
      await tester.tap(find.text('归档并回退'));
      await tester.pumpAndSettle();
      expect(sent.removeLast(), {
        'messageId': 'turn',
        'boundary': {'mode': 'rewind', 'messageId': 'turn'},
      });
      expect(find.text('已回退，原对话已归档。'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('在此条前分支'));
      await tester.tap(find.text('在此条前分支'));
      await tester.pumpAndSettle();
      expect(find.textContaining('排除本条及之后的 2 条消息'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('原生分支'));
      await tester.tap(find.text('原生分支'));
      await tester.pumpAndSettle();
      expect(find.textContaining('共 2 条消息'), findsOneWidget);
      await tester.tap(find.text('创建并打开'));
      await tester.pumpAndSettle();
      expect(sent.removeLast(), {
        'latestCompleted': true,
        'boundary': {'tailSeq': 255},
      });
      expect(find.textContaining('无法复制当前会话'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('草稿清单'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, '输入草稿…'), 'note');
      await tester.tap(find.byTooltip('添加草稿'));
      await tester.pumpAndSettle();
      expect(sent.removeLast()['text'], 'note');
      expect(find.text('附件 · draft.txt'), findsOneWidget);
      await tester.ensureVisible(find.text('加入输入框'));
      await tester.tap(find.text('加入输入框'));
      await tester.pumpAndSettle();
      expect(find.text('saved text'), findsOneWidget);
      await tester.tap(find.byTooltip('草稿清单'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('添加草稿'));
      await tester.pumpAndSettle();
      final savedNote = sent.removeLast();
      expect(savedNote['text'], 'saved text');
      expect(savedNote['attachments'], [draftFile]);
      await tester.tap(find.byTooltip('返回会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(RegExp('^模型设置')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'gpt-5.4',
      );
      await tester.tap(find.text('快速模式（仅本轮）'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('计划模式（仅本轮）'));
      await tester.tap(find.text('计划模式（仅本轮）'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('默认').last);
      await tester.tap(find.text('默认').last);
      await tester.pumpAndSettle();
      expect(find.text('minimal'), findsWidgets);
      expect(find.text('high'), findsNothing);
      await tester.tap(find.text('medium').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      for (final text in ['continue', 'fresh']) {
        if (text == 'fresh') {
          await tester.tap(find.byTooltip(RegExp('^模型设置')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('隔离 Git 工作树'));
          await tester.ensureVisible(find.text('允许会话协作写入（仅本轮）'));
          await tester.tap(find.text('允许会话协作写入（仅本轮）'));
          await tester.ensureVisible(find.text('Enter 发送消息'));
          await tester.tap(find.text('Enter 发送消息'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('保存'));
          await tester.pumpAndSettle();
          chooser.name = 'private.wav';
          final beforeVoice = sent.length;
          await tester.enterText(input, 'draft ');
          for (final action in ['取消', '上传并转写 · 内网服务']) {
            await tester.ensureVisible(find.byTooltip('转写音频文件'));
            await tester.pumpAndSettle();
            await tester.tap(find.byTooltip('转写音频文件'));
            await tester.pumpAndSettle();
            expect(transcripts, 0);
            await tester.tap(find.text(action));
            await tester.pumpAndSettle();
          }
          expect(transcripts, 1);
          expect(find.text('draft transcribed'), findsOneWidget);
          expect(sent.length, beforeVoice);
          chooser.name = 'initial.txt';
          await tester.tap(find.byTooltip('添加附件'));
          await tester.pumpAndSettle();
          expect(find.text('initial.txt'), findsOneWidget);
        }
        await tester.enterText(find.widgetWithText(TextField, '输入消息…'), text);
        if (text == 'continue') {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        }
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('新会话'));
        await tester.pumpAndSettle();
      }
      expect(find.text('alpha / docs'), findsOneWidget);
      expect(sent.first['workspace'], 'docs');
      expect(sent.last['workspace'], 'default');
      expect(sent.last['worktreeName'], 'session');
      expect(draftId, isNotNull);
      expect(sent.last['id'], draftId);
      expect(sent.last.containsKey('files'), isFalse);
      expect(sent.last['uploads'].single['path'], 'staged');
      expect(sent.first['thread'], 'root');
      expect(sent.first['model'], 'gpt-5.4');
      expect(sent.first['effort'], 'medium');
      expect(sent.first['fast'], true);
      expect(sent.first['planMode'], true);
      expect(sent.last.containsKey('planMode'), isFalse);
      expect(sent.first.containsKey('allowPeerWrites'), isFalse);
      expect(sent.last['allowPeerWrites'], true);
      expect(sent.last.containsKey('fast'), isFalse);
      expect(sent.last.containsKey('model'), isFalse);
      await tester.ensureVisible(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('共享终端'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('共享终端'));
      await tester.pumpAndSettle();
      expect(find.text('92 × 12'), findsOneWidget);
      expect(find.text('执行机临时码'), findsNothing);
      final pane = tester.widget<SelectableText>(
        find.byWidgetPredicate(
          (w) =>
              w is SelectableText &&
              w.textSpan?.toPlainText() == 'pane fixture',
        ),
      );
      expect(
        pane.textSpan!.children!.single.style!.color,
        const Color(0xffff0000),
      );
      expect(
        pane.textSpan!.children!.single.style!.fontStyle,
        FontStyle.italic,
      );
      expect(
        pane.textSpan!.children!.single.style!.decoration,
        TextDecoration.underline,
      );
      expect(
        pane.textSpan!.children!.single.style!.fontWeight,
        FontWeight.bold,
      );
      await tester.tap(find.text('终端 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('终端 2').last);
      await tester.pumpAndSettle();
      expect(find.text('80 × 24'), findsOneWidget);
      expect(find.text('92 × 12'), findsNothing);
      expect(find.text('执行机临时码'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, '执行机临时码'),
        'fixture',
      );
      await tester.enterText(find.widgetWithText(TextField, '单行文字'), 'test');
      await tester.ensureVisible(find.byTooltip('发送文字'));
      await tester.pumpAndSettle();
      final beforeInput = screenReads;
      await tester.tap(find.byTooltip('发送文字'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(screenReads, greaterThan(beforeInput));
      await tester.tap(find.text('终端 2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('终端 1').last);
      await tester.pumpAndSettle();
      expect(find.text('执行机临时码'), findsNothing);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('后台任务'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除记录'));
      await tester.pumpAndSettle();
      expect(sent.removeLast(), {
        'runId': 'r',
        'startedAt': 10,
        'heartbeatAt': 20,
      });
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      extraAgentsAvailable = true;
      await tester.tap(find.text('新建子会话'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, '输入消息…'), 'child');
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(sent.last['parentSessionId'], 'root');
      expect(sent.last['workspace'], 'docs');
      await tester.tap(find.byTooltip('新会话'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(DropdownButton<String>, 'codex').last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('pi').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(RegExp('^模型设置')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查询 Pi 可用模型'));
      await tester.pumpAndSettle();
      expect(find.text('快速模式（仅本轮）'), findsNothing);
      final modelChoice = find.widgetWithText(
        DropdownButton<String>,
        '从执行机选择模型',
      );
      await tester.tap(modelChoice);
      await tester.pumpAndSettle();
      await tester.tap(find.text('local/demo').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(DropdownButtonFormField<String>, '推理强度'),
      );
      await tester.pumpAndSettle();
      expect(find.text('xhigh'), findsNothing);
      await tester.tap(find.text('max').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('模型设置 local/demo max'), findsOneWidget);
      await tester.tap(find.widgetWithText(DropdownButton<String>, 'pi').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('claude').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(RegExp('^模型设置')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查询 Claude 可用模型'));
      await tester.pumpAndSettle();
      await tester.tap(modelChoice);
      await tester.pumpAndSettle();
      await tester.tap(find.text('opus').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(DropdownButtonFormField<String>, '推理强度'),
      );
      await tester.pumpAndSettle();
      expect(find.text('low'), findsNothing);
      await tester.tap(find.text('max').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('模型设置 opus max'), findsOneWidget);
      var previousAgent = 'claude';
      for (final (agent, label, model) in const [
        ('antigravity', 'Antigravity', 'gemini-3.5'),
        ('kimi', 'Kimi', 'local-alias'),
        ('grok', 'Grok', 'local-grok'),
        ('copilot', 'Copilot', 'provider/copilot'),
        ('dsh', 'DSH', '["deepseek","demo"]'),
        ('opencode', 'OpenCode', 'provider/demo'),
      ]) {
        await tester.tap(
          find.widgetWithText(DropdownButton<String>, previousAgent).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(agent).last);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(RegExp('^模型设置')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('查询 $label 可用模型'));
        await tester.pumpAndSettle();
        await tester.tap(modelChoice);
        await tester.pumpAndSettle();
        await tester.tap(find.text(model).last);
        await tester.pumpAndSettle();
        if (agent == 'opencode') {
          await tester.tap(
            find.widgetWithText(DropdownButtonFormField<String>, '推理强度'),
          );
          await tester.pumpAndSettle();
          expect(find.text('low'), findsNothing);
          expect(find.text('custom'), findsNothing);
          expect(find.text('medium'), findsWidgets);
          await tester.tap(find.text('默认').last);
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        previousAgent = agent;
      }
      await tester.enterText(input, 'deny test');
      await chord(LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(find.text('本轮拒绝工具审批请求'), findsOneWidget);
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(sent.last['denyToolRequests'], true);
      expect(sent.last['model'], 'provider/demo');
      expect(find.text('本轮拒绝工具审批请求'), findsNothing);
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DrawerButton));
      await tester.pumpAndSettle();
      desktop = true;
      await tester.tap(find.text('Example'));
      await tester.pumpAndSettle();
      expect(find.text('reply', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(sent.last.containsKey('thread'), isFalse);
      expect(find.textContaining('Codex 桌面只读记录'), findsOneWidget);
      final beforeDesktop = sent.length;
      await tester.enterText(input, 'draft only');
      await chord(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.enter);
      final sendButton = find.ancestor(
        of: find.byTooltip('发送'),
        matching: find.byType(IconButton),
      );
      expect(tester.widget<IconButton>(sendButton).onPressed, isNull);
      await tester.tapAt(tester.getCenter(sendButton));
      await tester.pumpAndSettle();
      expect(sent.length, beforeDesktop);
      expect(find.text('draft only'), findsOneWidget);
      await tester.enterText(input, '');
      await tester.ensureVisible(find.text('创建分支'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建分支'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('目标 · alpha / docs').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('目标 · alpha / default').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('可能包含敏感信息'), findsOneWidget);
      await tester.ensureVisible(find.text('复制草稿清单和草稿附件'));
      await tester.tap(find.text('复制草稿清单和草稿附件'));
      await tester.pumpAndSettle();
      final chooseAgent = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(DropdownButton<String>),
      );
      await tester.ensureVisible(chooseAgent);
      await tester.pumpAndSettle();
      await tester.tap(chooseAgent);
      await tester.pumpAndSettle();
      await tester.tap(find.text('pi').last);
      await tester.pumpAndSettle();
      final omitFiles = find.widgetWithText(CheckboxListTile, '跳过历史消息附件');
      await tester.ensureVisible(omitFiles);
      await tester.pumpAndSettle();
      await tester.tap(omitFiles);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(omitFiles).value, true);
      await tester.ensureVisible(find.text('向目标 Agent 发送历史消息附件'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('向目标 Agent 发送历史消息附件'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'new work',
      );
      await tester.tap(find.text('创建并发送'));
      await tester.pumpAndSettle();
      expect(sent.last['messageId'], 'turn');
      expect(sent.last['boundary'], 'after');
      expect(sent.last['copyScratch'], true);
      expect(sent.last['sendAttachments'], true);
      expect(sent.last.containsKey('omitAttachments'), false);
      expect(sent.last['targetMachine'], 'alpha');
      expect(sent.last['agent'], 'pi');
      expect(sent.last['targetWorkspace'], 'default');
      expect(sent.last['instruction'], 'new work');
      await tester.pumpWidget(const SizedBox());
    }, () => mock);
  });
  testWidgets('desktop confirms oversized session export before forcing it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    String? displayName, summary;
    var dismissed = false;
    var unlinked = false;
    var tier = "fast";
    var reopened = false;
    var restarts = 0;
    String? savedModel = "gpt-5.4", savedEffort;
    bool global = false;
    bool manualLock = false;
    bool? translate;
    var mode = 'default';
    String? copilotMode, savedTitle;
    var suggestions = 0;
    final exports = <Uri>[];
    final mock = MockClient((request) async {
      if (request.url.path == '/api/auth')
        return http.Response('{"token":"signed"}', 200);
      if (request.url.path.endsWith('/events')) return http.Response('', 503);
      if (request.url.path == '/api/machines/alpha/restart-runner') {
        expect(request.method, 'POST');
        restarts++;
        return http.Response('{}', 200);
      }
      if (request.url.path == '/api/sessions/root/reopen') {
        expect(request.method, 'POST');
        reopened = true;
        return http.Response(
          '{"ok":true,"sessionId":"root","resumed":true}',
          200,
        );
      }
      if (request.url.path == '/api/sessions/root/model') {
        expect(request.method, 'POST');
        final data = jsonDecode(request.body);
        expect(data.containsKey('model'), isTrue);
        savedModel = data['model'];
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/sessions/root/model-reasoning-effort') {
        expect(request.method, 'POST');
        savedEffort = jsonDecode(request.body)['modelReasoningEffort'];
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/sessions/root/service-tier') {
        expect(request.method, 'POST');
        tier = jsonDecode(request.body)['serviceTier'];
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/sessions/root/blocked-ack') {
        expect(request.method, 'PUT');
        expect(jsonDecode(utf8.decode(request.bodyBytes)), {
          'reason': '已核实',
          'observedAt': 123,
          'observedKey': 'notify:123',
        });
        dismissed = true;
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/sessions/root/collaboration-mode' &&
          request.method == 'POST') {
        mode = jsonDecode(request.body)['mode'];
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/sessions/root/title-suggestion') {
        expect(request.method, 'POST');
        suggestions++;
        return http.Response.bytes(utf8.encode('{"title":"建议标题"}'), 200);
      }
      if (request.url.path == '/api/sessions/root/copilot-agent-mode' &&
          request.method == 'POST') {
        copilotMode = jsonDecode(request.body)['mode'];
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/sessions/root/permission-mode' &&
          request.method == 'POST') {
        mode = jsonDecode(request.body)['mode'];
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/machines/alpha' &&
          request.method == 'PATCH') {
        displayName = jsonDecode(request.body)['displayName'];
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/v1/sessions/root' &&
          request.method == 'POST') {
        final patch = jsonDecode(request.body);
        if (patch.containsKey('translateInput'))
          translate = patch['translateInput'];
        if (patch.containsKey('title')) savedTitle = patch['title'];
        if (patch.containsKey('titleLocked')) manualLock = patch['titleLocked'];
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/sessions/root/pin' &&
          request.method == 'PUT') {
        global = jsonDecode(request.body)['mode'] == 'global';
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path ==
          '/api/sessions/root/external-refs/primary/status') {
        expectSync(request.method, 'POST');
        expectSync(jsonDecode(request.body), {
          'expected': 'https://github.com/owner/repo/pull/8',
        });
        return http.Response(
          '{"state":"merged","checks":{"sampled":3,"total":3,"failed":1,"pending":0}}',
          200,
        );
      }
      if (request.url.path == '/api/sessions/root/external-refs/primary') {
        expectSync(request.method, 'PUT');
        expectSync(jsonDecode(request.body), {
          'expected': 'https://github.com/owner/repo/pull/8',
          'input': null,
        });
        unlinked = true;
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/sessions/root/summary' &&
          request.method == 'PATCH') {
        summary = jsonDecode(request.body)['text'];
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/sessions/root/directory') {
        final root = request.url.queryParameters['path'] == '';
        return http.Response(
          jsonEncode({
            'success': true,
            'entries': [
              {
                'name': root ? 'docs' : 'note.txt',
                'type': root ? 'directory' : 'file',
              },
            ],
          }),
          200,
        );
      }
      if (request.url.path == '/api/sessions/root/file' &&
          request.url.queryParameters['path'] == 'docs/note.txt') {
        return http.Response(
          jsonEncode({
            'success': true,
            'content': base64Encode(utf8.encode('测试预览')),
          }),
          200,
        );
      }
      if (request.url.path == '/api/sessions/root/git-status')
        return http.Response(
          jsonEncode({'success': true, 'stdout': '# branch.head master'}),
          200,
        );
      if (request.url.path == '/api/sessions/root/git-diff-numstat' &&
          request.url.queryParameters['staged'] == 'true')
        return http.Response(
          jsonEncode({
            'success': true,
            'stdout': '1\t0\tfile & name.txt\n0\t0\told => new\n',
          }),
          200,
        );
      if (request.url.path == '/api/sessions/root/git-diff-file' &&
          request.url.queryParameters['staged'] == 'true' &&
          request.url.queryParameters['path'] == 'file & name.txt')
        return http.Response(
          jsonEncode({'success': true, 'stdout': '+new line'}),
          200,
        );
      if (request.url.path.endsWith('/export')) exports.add(request.url);
      if (request.url.path == '/api/sessions/root/export') {
        return request.url.queryParameters['force'] == 'true'
            ? http.Response('{}', 413)
            : http.Response('{"type":"warning","count":20001}', 200);
      }

      return http.Response(
        jsonEncode({
          'readScope': 'space',
          'translationAvailable': true,
          'translateInputByDefault': false,
          'titleSuggestionAvailable': true,
          'owner': true,
          'serviceTier': tier,
          'machines': [
            {
              'name': 'alpha',
              'displayName': displayName,
              'supervisedRestart': true,
              'project': 1,
              'online': 1,
              'agents': ['opencode', 'codex'],
            },
          ],
          'sessions': [
            {
              'thread': 'root',
              'machine': 'alpha',
              'agent': copilotMode != null
                  ? 'copilot'
                  : manualLock
                  ? 'codex'
                  : global
                  ? 'claude'
                  : 'opencode',
              if (manualLock || !global)
                'sessionDefaults': {'model': savedModel, 'effort': savedEffort},
              if (copilotMode != null)
                'copilotAgentMode': copilotMode
              else if (manualLock)
                'collaborationMode': mode
              else
                'permissionMode': mode,
              'title': 'Export me',
              if (!dismissed)
                'blocker': {'at': 123, 'status': 'blocked', 'note': 'review'},
              'globalPinned': global ? 1 : 0,
              'metadata': {
                'externalRefs': [
                  if (!unlinked)
                    {
                      'kind': 'github_pr',
                      'role': 'primary',
                      'source': 'agent',
                      'repo': 'owner/repo',
                      'number': 8,
                      'url': 'https://github.com/owner/repo/pull/8',
                    },
                ],
                'titleLocked': true,
                'titleLockSource': manualLock ? 'user' : 'name_once',
                'translateInput': translate,
                'summary': summary == null ? null : {'text': summary},
              },
              'state': 'done',
              'resumable': 1,
            },
          ],
          'messages': [],
          'approvals': [],
        }),
        200,
      );
    });
    await http.runWithClient(() async {
      await tester.pumpWidget(const Fleet());
      await tester.enterText(
        find.widgetWithText(TextField, 'Hub 地址'),
        'https://fixture.example',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Hub 访问令牌'),
        'token',
      );
      await tester.tap(find.text('连接 Hub'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('机器'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('查看 Git 项目'));
      await tester.pumpAndSettle();
      for (final action in ['取消', '请求重启']) {
        await tester.tap(find.text('重启 Runner'));
        await tester.pumpAndSettle();
        expect(restarts, 0);
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
        if (action == '请求重启') {
          expect(find.text('已请求重启，请确认执行机重新上线。'), findsOneWidget);
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byTooltip('查看 Git 项目'));
        await tester.pumpAndSettle();
      }
      expect(restarts, 1);
      await tester.tap(find.text('修改机器显示名'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        ),
        '  Builder  ',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('待确认 · review'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('待确认 · review'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        ),
        ' 已核实 ',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(dismissed, true);
      expect(find.text('待确认 · review'), findsNothing);
      await tester.ensureVisible(find.text('owner/repo#8'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('owner/repo#8'));
      await tester.pumpAndSettle();
      expect(find.text('Agent 关联的 GitHub PR'), findsOneWidget);
      expect(find.byType(SelectableText), findsWidgets);
      await tester.tap(find.text('使用 Hub 凭据查询 GitHub 状态'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已读取 3/3 项检查，失败 1 项'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('编辑 GitHub PR 关联'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑 GitHub PR 关联'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        ),
        '',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(unlinked, true);
      expect(find.text('owner/repo#8'), findsNothing);
      expect(displayName, 'Builder');
      expect(find.text('Builder · alpha'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('切换至 OpenCode 计划模式'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('切换至 OpenCode 计划模式'));
      await tester.pumpAndSettle();
      expect(mode, 'plan');
      expect(find.textContaining('已完成 · 计划模式'), findsOneWidget);
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('会话默认推理强度'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('会话默认推理强度'));
      await tester.pumpAndSettle();
      expect(find.text('xhigh'), findsNothing);
      await tester.tap(
        find.descendant(
          of: find.byType(SimpleDialog),
          matching: find.text('medium'),
        ),
      );
      await tester.pumpAndSettle();
      expect(savedEffort, 'medium');
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      expect(find.text('恢复 OpenCode 构建模式'), findsOneWidget);
      await tester.ensureVisible(find.text('开启本会话英文翻译'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开启本会话英文翻译'));
      await tester.pumpAndSettle();
      expect(translate, isNull);
      await tester.tap(find.text('启用'));
      await tester.pumpAndSettle();
      expect(translate, isTrue);
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('关闭本会话英文翻译'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭本会话英文翻译'));
      await tester.pumpAndSettle();
      expect(translate, isFalse);
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('全局置顶'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全局置顶'));
      await tester.pumpAndSettle();
      expect(global, isTrue);
      expect(find.text('全局置顶'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      for (final label in ['恢复 Claude 默认模式', '切换至 Claude 计划模式']) {
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        if (label.startsWith('切换')) copilotMode = 'interactive';
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(mode, label.startsWith('恢复') ? 'default' : 'plan');
        await tester.tap(find.byTooltip('会话操作'));
        await tester.pumpAndSettle();
      }
      for (final label in ['切换至 Copilot 计划模式', '恢复 Copilot 交互模式']) {
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(copilotMode, label.startsWith('恢复') ? 'interactive' : 'plan');
        await tester.tap(find.byTooltip('会话操作'));
        await tester.pumpAndSettle();
      }
      copilotMode = null;
      await tester.ensureVisible(find.text('改为手动锁定标题'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('改为手动锁定标题'));
      await tester.pumpAndSettle();
      expect(manualLock, isTrue);
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      expect(find.text('改为手动锁定标题'), findsNothing);
      await tester.ensureVisible(find.text('恢复 Codex 默认模式'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复 Codex 默认模式'));
      await tester.pumpAndSettle();
      expect(mode, 'default');
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('生成标题建议'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('生成标题建议'));
      await tester.pumpAndSettle();
      expect(suggestions, 0);
      await tester.tap(find.text('生成'));
      await tester.pumpAndSettle();
      expect(suggestions, 1);
      expect(savedTitle, isNull);
      expect(find.text('建议标题'), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        ),
        '确认标题',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(savedTitle, '确认标题');
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('编辑摘要'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('编辑摘要'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        ),
        '  Release notes  ',
      );
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(summary, 'Release notes');
      expect(find.text('Release notes'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('会话 Git 变更'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('会话 Git 变更'));
      await tester.pumpAndSettle();
      expect(find.text('# branch.head master'), findsOneWidget);
      for (final label in ['浏览文件', 'docs', 'note.txt']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      expect(find.text('测试预览'), findsOneWidget);
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.text('返回'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('已暂存'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, '0\t0\told => new'))
            .enabled,
        isFalse,
      );
      await tester.tap(find.textContaining('file & name.txt'));
      await tester.pumpAndSettle();
      expect(find.text('+new line'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('导出会话和草稿（JSON）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导出会话和草稿（JSON）'));
      await tester.pumpAndSettle();
      expect(exports.map((u) => u.path), ['/api/sessions/root/export']);
      expect(
        find.text('导出大型会话？'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' '),
      );
      await tester.tap(find.text('继续导出'));
      await tester.pumpAndSettle();
      expect(exports.last.queryParameters['force'], 'true');
      expect(find.textContaining('超出 Hub 导出大小限制'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Export me').first);
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('会话快速模式可能额外计费'));
      await tester.pumpAndSettle();
      expect(tier, 'standard');
      expect(find.textContaining('会话快速模式可能额外计费'), findsNothing);
      for (final label in ['会话默认模型', '会话默认推理强度']) {
        await tester.tap(find.byTooltip('会话操作'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        if (label == '会话默认模型') {
          expect(find.text('gpt-5.4'), findsOneWidget);
          await tester.enterText(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(TextFormField),
            ),
            '',
          );
          await tester.tap(find.text('保存'));
        } else {
          final high = find.descendant(
            of: find.byType(SimpleDialog),
            matching: find.text('xhigh'),
          );
          await tester.ensureVisible(high);
          await tester.pumpAndSettle();
          await tester.tap(high);
        }
        await tester.pumpAndSettle();
      }
      expect(savedModel, isNull);
      expect(savedEffort, 'xhigh');
      await tester.tap(find.byTooltip('筛选会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('已归档'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('会话操作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('恢复并打开会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复并打开会话'));
      await tester.pumpAndSettle();
      expect(reopened, isTrue);
      expect(
        tester
            .widget<SwitchListTile>(find.widgetWithText(SwitchListTile, '已归档'))
            .value,
        isFalse,
      );
      await tester.pumpWidget(const SizedBox());
    }, () => mock);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  for (final (source, name) in [
    ('codex', 'Codex'),
    ('opencode', 'OpenCode'),
    ('pi', 'Pi'),
    ('claude', 'Claude'),
  ]) {
    testWidgets(
      '$name import needs an explicit choice and opens imported history',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        var imports = 0;
        const scope = {'machineId': 'alpha', 'cwd': 'default'};
        final mock = MockClient((request) async {
          http.Response reply(Map body) => http.Response(jsonEncode(body), 200);
          switch (request.url.path.replaceFirst(
            '/api/$source/',
            '/api/history/',
          )) {
            case '/api/auth':
              return reply({'token': 'signed'});
            case '/api/v1/events':
              return http.Response('', 503);
            case '/api/history/sessions':
              expectSync(request.url.queryParameters, scope);
              return reply({
                'sessions': [
                  {
                    'id': 'ses_test',
                    'title': 'Sample',
                    if (source == 'pi') ...{
                      'lastUserMessage': 'Latest follow-up',
                      'messageCount': 4,
                      'model': 'test-model',
                      'thinkingLevel': 'high',
                    },
                  },
                ],
              });
            case '/api/history/sync-session':
            case '/api/history/import-sessions':
              expectSync(
                request.url.pathSegments.last,
                source == 'codex' ? 'sync-session' : 'import-sessions',
              );
              expectSync(jsonDecode(request.body), {
                ...scope,
                'sessionIds': ['ses_test'],
              });
              imports++;
              return reply({
                'success': true,
                'results': [
                  {'hapiSessionId': 'imported'},
                ],
              });
            default:
              return reply({
                'machines': [
                  {
                    'name': 'alpha',
                    'online': 1,
                    'project': 1,
                    'agents': [source],
                  },
                ],
                'sessions': [
                  if (imports > 0)
                    {
                      'thread': 'imported',
                      'machine': 'alpha',
                      'agent': source,
                      'title': 'Sample',
                      'archived': source == 'codex' ? 0 : 1,
                      'state': 'done',
                      'resumable': 1,
                    },
                ],
                'messages': [
                  if (request.url.queryParameters['thread'] == 'imported')
                    {
                      'id': 'imported',
                      'state': 'done',
                      'prompt': 'first',
                      'output': 'imported answer',
                    },
                ],
                'approvals': [],
              });
          }
        });
        await http.runWithClient(() async {
          await tester.pumpWidget(const Fleet());
          await tester.enterText(
            find.widgetWithText(TextField, 'Hub 地址'),
            'https://fixture.example',
          );
          await tester.enterText(
            find.widgetWithText(TextField, 'Hub 访问令牌'),
            'token',
          );
          await tester.tap(find.text('连接 Hub'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('导入 $name 历史'));
          await tester.pumpAndSettle();
          expect(imports, 0);
          if (source == 'pi') {
            expect(find.text('Latest follow-up'), findsOneWidget);
            expect(find.text('4 条消息 · test-model · high'), findsOneWidget);
          }
          await tester.tap(find.text('导入 · Sample'));
          await tester.pumpAndSettle();
          expect(imports, 1);
          expect(
            find.text('imported answer', findRichText: true),
            findsOneWidget,
          );
          await tester.pumpWidget(const SizedBox());
        }, () => mock);
      },
    );
  }
}
