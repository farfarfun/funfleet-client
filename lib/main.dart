import 'dart:async';
import 'dart:convert';
import 'dart:math' show Random;

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart'
    show kIsWeb, listEquals, defaultTargetPlatform, TargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart' show MediaType;
import 'package:uuid/uuid.dart';
import 'package:file_selector/file_selector.dart';
import 'package:app_links/app_links.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dictation.dart' if (dart.library.js_interop) 'dictation_web.dart';
import 'response.dart';
import 'personal_style.dart';
import 'terminal_input.dart';
import 'chat_keys.dart';
import 'attachments.dart';
import 'chunk_upload.dart';
import 'github.dart';
import 'job_meter.dart';
import 'question.dart';
import 'usage.dart';
import 'passkeys.dart';
import 'pairing.dart';
import 'pairing_scan.dart';
import 'pairing_code.dart';
import 'share.dart' if (dart.library.js_interop) 'share_web.dart';
import 'writes.dart';
import 'team/team.dart';

void main() {
  runApp(
    kIsWeb
        ? TeamEntry(
            personal: const Fleet(),
            console: (session, onLogout, workspace) => Fleet(
              workspace: workspace,
              key: ValueKey(session),
              session: session,
              onLogout: onLogout,
            ),
          )
        : const Fleet(),
  );
}

class Fleet extends StatefulWidget {
  const Fleet({super.key, this.session, this.onLogout, this.workspace});
  final Widget? workspace;
  final String? session;
  final void Function(String?)? onLogout;
  @override
  State<Fleet> createState() => _FleetState();
}

class _FleetState extends State<Fleet> {
  late Console console = Console(
    onLogout: reset,
    session: widget.session,
    workspace: widget.workspace,
  );

  void reset(String server, String? error, Future<bool>? revocation) {
    if (widget.session != null) {
      widget.onLogout!(error);
      return;
    }
    setState(
      () => console = Console(
        onLogout: reset,
        server: server,
        error: error,
        revocation: revocation,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    // Dispose every route, messenger and request owner together on logout.
    key: ObjectKey(console),
    debugShowCheckedModeBanner: false,
    title: 'FunFleet',
    theme: personalTheme(),
    home: console,
  );
}

class Console extends StatefulWidget {
  const Console({
    super.key,
    required this.onLogout,
    this.session,
    this.workspace,
    this.server,
    this.error,
    this.revocation,
  });
  final void Function(String, String?, Future<bool>?) onLogout;
  final String? server, error, session;
  final Widget? workspace;
  final Future<bool>? revocation;
  @override
  State<Console> createState() => _ConsoleState();
}

class _ConsoleState extends State<Console> with WidgetsBindingObserver {
  final token = TextEditingController(), prompt = TextEditingController();
  final client = http.Client();
  Timer? timer, reconnect, watchdog;
  Completer<void>? events;
  bool live = false;
  String? eventId, pendingEvent;
  int attempts = 0;
  bool background = false;
  DateTime? lastFrame;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) return;
    final hidden = state != AppLifecycleState.resumed;
    if (hidden == background) return;
    background = hidden;
    if (hidden && (recording || requestingMic)) stopRecording(true);
    if (!connected) return;
    reconnect?.cancel();
    if (hidden) return;
    if (lastFrame != null &&
        DateTime.now().difference(lastFrame!) > const Duration(seconds: 45)) {
      watchdog?.cancel();
      events?.complete();
      events = null;
      live = false;
    }
    attempts = 0;
    listen();
    refresh();
  }

  bool notify = false;

  Future<bool> revokePasskey(String session) async {
    final request =
        http.Request(
            'POST',
            endpoint('fleet').resolve('/api/passkey/local/logout'),
          )
          ..followRedirects = false
          ..headers['Content-Type'] = 'application/json'
          ..body = jsonEncode({'passkeySession': session});
    try {
      // The old console's client closes as soon as the login page replaces it.
      final response = await request
          .send()
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 8));
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  void logout([String? reason]) {
    if (!mounted) return;
    final session = passkeySession;
    connected = reload = false;
    disconnect();
    bearer = passkeySession = readPrefix = null;
    token.clear();
    prompt.clear();
    widget.onLogout(
      server.text,
      reason,
      session == null ? null : revokePasskey(session),
    );
  }

  bool managingPush = false;

  Future<void> managePush() async {
    final session = readPrefix;
    final root = endpoint('fleet');
    if (managingPush || root.origin != Uri.base.origin) return;
    setState(() => managingPush = true);
    bool current() => mounted && connected && readPrefix == session;
    String message = '无法更新推送，请检查浏览器通知权限和 Hub 推送配置。';
    try {
      final existing = await webPush('status');
      final enable = existing.isEmpty;
      String key = '';
      if (enable) {
        if (!current()) return;
        final response = await client
            .get(root.resolve('/api/push/vapid-public-key'), headers: headers)
            .timeout(const Duration(seconds: 8));
        if (response.statusCode != 200) throw const FormatException();
        key = jsonDecode(response.body)['publicKey'] as String;
      }
      if (!mounted || !current()) return;
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(enable ? '开启浏览器推送？' : '关闭浏览器推送？'),
          content: Text(
            enable
                ? '当前空间有任务完成、审批或问题时，会通过浏览器推送服务发送通用提醒。关闭网页或退出登录后仍有效。请只在私人设备开启。'
                : '本浏览器已订阅这个站点。关闭后，即使订阅来自其他空间，也会停止此浏览器的推送。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(enable ? '开启' : '关闭'),
            ),
          ],
        ),
      );
      if (approved != true || !current()) return;
      final route = root.resolve('/api/push/subscribe');
      final auth = headers;
      if (enable) {
        final body = await webPush('subscribe', key);
        try {
          if (!current()) throw const FormatException();
          final response = await client
              .post(route, headers: auth, body: body)
              .timeout(const Duration(seconds: 8));
          if (response.statusCode != 200) throw const FormatException();
        } catch (_) {
          await webPush('unsubscribe', jsonDecode(body)['endpoint'] as String);
          rethrow;
        }
        message = '已开启浏览器推送，退出登录后仍有效。';
      } else {
        await webPush('unsubscribe', existing);
        message = '浏览器已停止推送，Hub 清理尚未确认。';
        final response = await client
            .delete(
              route,
              headers: auth,
              body: jsonEncode({'endpoint': existing}),
            )
            .timeout(const Duration(seconds: 8));
        if (response.statusCode == 200) message = '已关闭浏览器推送。';
      }
    } catch (_) {
      // Keep the last confirmed state. Never display the subscription endpoint.
    } finally {
      if (mounted) setState(() => managingPush = false);
    }
    if (mounted && current())
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
  }

  void disconnect() {
    cancelSpeech();
    if (notify) clearNotifications();
    notify = false;
    timer?.cancel();
    reconnect?.cancel();
    watchdog?.cancel();
    timer = null;
    eventId = pendingEvent = null;
    lastFrame = null;
    attempts = 0;
    events?.complete();
    events = null;
    live = false;
  }

  Future<void> listen() async {
    if (!connected || background || events != null) return;
    final stop = Completer<void>();
    events = stop;
    void retry() {
      if (events != stop || !mounted) return;
      watchdog?.cancel();
      events = null;
      stop.complete();
      live = false;
      if (background) return;
      final seconds = const [
        0,
        1,
        2,
        4,
        8,
        16,
        30,
        30,
        300,
      ][attempts.clamp(0, 8)];
      attempts++;
      reconnect = Timer(
        Duration(milliseconds: seconds * 1000 + Random().nextInt(501)),
        listen,
      );
    }

    try {
      final request = http.AbortableRequest(
        'GET',
        endpoint('events'),
        abortTrigger: stop.future,
      )..headers.addAll(headers);
      if (eventId != null) request.headers['Last-Event-ID'] = eventId!;
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 8));
      if (stop.isCompleted) return;
      if (response.statusCode != 200 ||
          !(response.headers['content-type'] ?? '').startsWith(
            'text/event-stream',
          )) {
        unawaited(
          response.stream.listen(null, onError: (Object _) {}).cancel(),
        );
        retry();
        return;
      }
      attempts = 0;
      String? cursor;
      void heartbeat() {
        lastFrame = DateTime.now();
        watchdog?.cancel();
        watchdog = Timer(const Duration(seconds: 90), retry);
      }

      heartbeat();
      response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              if (stop.isCompleted || !mounted) return;
              heartbeat();
              if (line.startsWith('id: ')) cursor = line.substring(4);
              if (line == 'data: refresh') {
                pendingEvent = cursor;
                live = true;
                refresh();
              }
            },
            onError: (Object _) => retry(),
            onDone: retry,
            cancelOnError: true,
          );
    } catch (_) {
      retry();
    }
  }

  StreamSubscription<Uri>? linkSubscription;
  StreamSubscription<dynamic>? shareSubscription;
  bool confirmingLink = false;

  Future<void> confirmPairing(Uri uri) async {
    if (!mounted ||
        connected ||
        refreshing ||
        confirmingLink ||
        uri.scheme != 'funfleet')
      return;
    final pair = pairingLink(uri.toString());
    if (pair == null || ModalRoute.of(context)?.isCurrent != true) return;
    confirmingLink = true;
    try {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('填入设备配对信息？'),
          content: Text('请确认这个 Hub 可信。填入后需要手动连接。\n${pair.origin}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('填入配对码'),
            ),
          ],
        ),
      );
      if (accepted == true) fillPairing(uri.toString());
    } finally {
      confirmingLink = false;
    }
  }

  String? incoming;
  (String, String, int)? incomingFile;
  String progressPin = 'jobs';
  bool concise = false, enterSends = kIsWeb;
  Map<String, String> chatKeys = chatDefaults;
  SharedPreferences? preferences;

  @override
  void initState() {
    super.initState();
    server.text = widget.server ?? preset;
    error = widget.error;
    widget.revocation?.then((revoked) {
      if (mounted && !connected && !revoked)
        setState(() => error = '已退出本机，未能确认服务器撤销。可删除通行密钥以撤销其刷新会话。');
    });
    WidgetsBinding.instance.addObserver(this);
    if (!kIsWeb &&
        preset.isEmpty &&
        [
          TargetPlatform.android,
          TargetPlatform.iOS,
        ].contains(defaultTargetPlatform)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (androidShares) {
          shareSubscription = const EventChannel('funfleet/shared-text')
              .receiveBroadcastStream()
              .listen(
                (text) {
                  if (mounted &&
                      text is String &&
                      text.trim().isNotEmpty &&
                      utf8.encode(text).length <= 16384) {
                    setState(() {
                      incomingFile = null;
                      incoming = text;
                    });
                  } else if (mounted &&
                      text is Map &&
                      text['id'] is String &&
                      text['count'] is int &&
                      (text['count'] as int) >= 1 &&
                      (text['count'] as int) <= 8 &&
                      const ['png', 'jpg', 'txt'].contains(text['ext'])) {
                    setState(() {
                      incoming = null;
                      incomingFile = (
                        text['id'] as String,
                        text['ext'] as String,
                        text['count'] as int,
                      );
                    });
                  }
                },
                onError: (_) {
                  if (mounted)
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('无法接收分享，请手动粘贴。')),
                    );
                },
              );
        }
        linkSubscription = AppLinks().uriLinkStream.listen(
          confirmPairing,
          onError: (_) {
            if (mounted && !connected)
              setState(() => error = '读取配对链接失败，请重新扫码。');
          },
        );
      });
    }
    if (widget.session != null) {
      loadDisplay();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) refresh();
      });
      return;
    }
    final pairingToken = takePairingToken();
    if (kIsWeb && preset.isEmpty) token.text = pairingToken ?? "";
    if (kIsWeb && preset.isEmpty && Uri.base.scheme == 'https') {
      telegram = takeTelegram();
    }
    final shared = takeSharedText();
    if (shared != null && utf8.encode(shared).length <= 16384)
      incoming = shared;
    loadDisplay();
  }

  Future<void> loadDisplay() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      preferences = prefs;
      final saved = prefs.getString('sessionFilter');
      setState(() {
        progressPin = switch (prefs.get('pinInProgress')) {
          true || 'all' => 'all',
          false || 'off' => 'off',
          _ => 'jobs',
        };
        concise = prefs.getBool('concise') ?? false;
        chatKeys = readChatKeys(prefs.getString('chatKeys'));
        enterSends = prefs.getBool('enterSends') ?? kIsWeb;
        if (['all', 'active', 'unread'].contains(saved)) filter = saved!;
      });
      if (connected) refresh();
    } catch (_) {
      // Private browsing may disable local preference storage.
    }
  }

  bool connected = false, refreshing = false, sending = false;
  String workspaceName = 'default';
  List get workspaces =>
      machines.where((m) => m['name'] == machine).firstOrNull?['workspaces'] ??
      ['default'];

  Map<(bool, String, String), List> get groups {
    final result = <(bool, String, String), List>{};
    for (final s in sessions) {
      final key = s['globalPinned'] == 1
          ? (false, '', '')
          : (
              !archived &&
                  progressPin != 'off' &&
                  (s['attachedJob'] != null ||
                      progressPin == 'all' && s['active'] == 1),
              s['machine'] as String,
              (s['workspace'] ?? 'default') as String,
            );
      (result[key] ??= []).add(s);
    }
    for (final list in result.values) {
      final leaders = {for (final row in list) row['thread']};
      final children = <String, List>{};
      list.removeWhere((row) {
        final leader = row['metadata']?['groupLeaderId'];
        if (!leaders.contains(leader) ||
            row['pinned'] == 1 ||
            row['globalPinned'] == 1)
          return false;
        (children[leader] ??= []).add({...row, 'nested': true});
        return true;
      });
      for (var i = list.length - 1; i >= 0; i--) {
        final members = children[list[i]['thread']];
        if (members != null) list.insertAll(i + 1, members);
      }
    }
    return result;
  }

  String? parent;
  String? error, machine, agent, selected, retryKey;
  List<String>? retryBody;
  List approvals = [], machines = [], sessions = [], messages = [];
  bool archived = false, reload = false;
  String search = '', filter = 'all', model = '', effort = '';
  bool fast = false, peerWrites = false;
  String? fastThread;
  bool denyTools = false;
  bool planMode = false;
  bool get canPlan => agent == 'codex' && currentMachine?['codexPlan'] == true;
  bool get approvalModes =>
      (currentMachine?['toolApprovalAgents'] as List?)?.contains(agent) == true;
  String? worktree;
  Map? get currentMachine =>
      machines.where((m) => m['name'] == machine).firstOrNull;
  List? get modelCatalog =>
      agent == 'codex' ? (currentMachine?['codexModels']) : null;

  void cycleModel() {
    final choices = modelCatalog;
    if (choices == null ||
        choices.isEmpty ||
        sending ||
        scratch ||
        !prompt.value.composing.isCollapsed)
      return;
    setState(() {
      model = choices[(choices.indexOf(model) + 1) % choices.length];
      if (!effortLevels.contains(effort)) effort = "";
      fast = false;
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('已切换到 $model')));
  }

  final modelLevels = <(String, String, String), List<String>>{};

  Future<void> configure() async {
    final catalog = modelCatalog;
    var choices = catalog;
    var loadingModels = false;
    final kind = agent;
    final label = switch (kind) {
      'pi' => 'Pi',
      'opencode' => 'OpenCode',
      'kimi' => 'Kimi',
      'grok' => 'Grok',
      'antigravity' => 'Antigravity',
      'dsh' => 'DSH',
      'copilot' => 'Copilot',
      _ => 'Claude',
    };
    final scope = workspaceName;
    final catalogKey = kind == "opencode" ? "opencode:$scope" : kind;
    final agy = kind == 'antigravity';
    final route = agy ? 'agy' : kind;
    final aliasCatalog = const [
      'antigravity',
      'kimi',
      'opencode',
      'grok',
      'dsh',
      'copilot',
    ].contains(kind);
    final catalogMachine =
        (kind == 'pi' ||
                kind == 'claude' ||
                (aliasCatalog &&
                    currentMachine?['${kind}Models'] == 1 &&
                    (agy ||
                        kind == 'kimi' ||
                        kind == 'dsh' ||
                        worktree == null))) &&
            currentMachine?['project'] == 1 &&
            currentMachine?['online'] == 1
        ? machine
        : null;
    var sendOnEnter = enterSends;
    var bindings = chatKeys;
    var selection = 0;
    var planning = planMode;
    var delegate = peerWrites;
    var deny = denyTools;
    var quick = fast && catalog != null;
    var separate = worktree != null;
    var name = model;
    var level = effortLevels.contains(effort) ? effort : '';
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('模型设置'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected == null && currentMachine?['worktrees'] == 1)
                  CheckboxListTile(
                    title: const Text('隔离 Git 工作树'),
                    subtitle: const Text('从 HEAD 新建分支，不复制未提交修改。归档后保留目录。'),
                    value: separate,
                    onChanged: (checked) => update(() => separate = checked!),
                  ),
                if (catalogMachine != null &&
                    (choices == null || choices!.isEmpty))
                  TextButton(
                    onPressed: loadingModels
                        ? null
                        : () async {
                            update(() => loadingModels = true);
                            final path =
                                selected == null || agy || kind == 'claude'
                                ? 'machines/${Uri.encodeComponent(catalogMachine)}'
                                : 'sessions/${Uri.encodeComponent(selected!)}';
                            final levels = <String, List<String>>{};
                            try {
                              final response = await client
                                  .get(
                                    endpoint('fleet')
                                        .resolve('/api/$path/$route-models')
                                        .replace(
                                          queryParameters:
                                              aliasCatalog &&
                                                  !agy &&
                                                  selected == null
                                              ? {'cwd': scope}
                                              : null,
                                        ),
                                    headers: headers,
                                  )
                                  .timeout(const Duration(seconds: 15));
                              if (response.statusCode == 200) {
                                final data = jsonDecode(
                                  utf8.decode(response.bodyBytes),
                                );
                                for (final item in data['availableModels']) {
                                  final id = kind == 'claude'
                                      ? item['value'] as String
                                      : aliasCatalog
                                      ? item['modelId'] as String
                                      : "${item['provider']}/${item['modelId']}";
                                  final supported =
                                      item[kind == 'claude'
                                              ? 'effortLevels'
                                              : 'supportedReasoningEfforts']
                                          as List?;
                                  levels[id] = [
                                    '',
                                    ...(supported?.whereType<String>() ??
                                        ['low', 'medium', 'high']),
                                  ];
                                }
                                if (kind == 'opencode' && levels.isNotEmpty) {
                                  final variants = await client
                                      .get(
                                        endpoint('fleet')
                                            .resolve(
                                              '/api/machines/${Uri.encodeComponent(catalogMachine)}/opencode-model-variants',
                                            )
                                            .replace(
                                              queryParameters: {'cwd': scope},
                                            ),
                                        headers: headers,
                                      )
                                      .timeout(const Duration(seconds: 15));
                                  if (variants.statusCode == 200) {
                                    final options =
                                        jsonDecode(
                                              utf8.decode(variants.bodyBytes),
                                            )['variants']
                                            as Map;
                                    for (final id in levels.keys.toList()) {
                                      final advertised = options[id];
                                      if (advertised is List) {
                                        final supported = [
                                          'low',
                                          'medium',
                                          'high',
                                        ].where(advertised.contains);
                                        levels[id] = ['', ...supported];
                                      }
                                    }
                                  }
                                }
                              }
                            } catch (_) {
                              // Manual model entry remains available when the runner cannot list models.
                            }
                            if (context.mounted)
                              update(() {
                                choices = levels.keys.toList();
                                modelLevels.removeWhere(
                                  (key, _) =>
                                      key.$1 == catalogMachine &&
                                      key.$2 == catalogKey,
                                );
                                for (final entry in levels.entries) {
                                  modelLevels[(
                                        catalogMachine,
                                        catalogKey!,
                                        entry.key,
                                      )] =
                                      entry.value;
                                }
                                if (!levelsFor(name).contains(level))
                                  level = '';
                                selection++;
                                loadingModels = false;
                              });
                          },
                    child: Text(
                      loadingModels
                          ? '正在查询 $label 模型…'
                          : choices == null
                          ? '查询 $label 可用模型'
                          : '未获取到 $label 模型，点击重试或手动填写',
                    ),
                  ),
                if (choices != null && choices!.isNotEmpty)
                  DropdownButton<String>(
                    isExpanded: true,
                    hint: const Text('从执行机选择模型'),
                    items: [
                      for (final id in choices!.toSet())
                        DropdownMenuItem<String>(value: id, child: Text(id)),
                    ],
                    onChanged: (id) => update(() {
                      name = id!;
                      if (!levelsFor(name).contains(level)) level = '';
                      selection++;
                    }),
                  ),
                TextFormField(
                  key: ValueKey(selection),
                  initialValue: name,
                  maxLength: 100,
                  decoration: const InputDecoration(
                    labelText: '模型 ID（留空使用默认值）',
                  ),
                  onChanged: (value) => update(() {
                    name = value.trim();
                    if (!levelsFor(name).contains(level)) level = '';
                  }),
                ),
                if (catalog != null &&
                    (selected == null || selected != fastThread))
                  CheckboxListTile(
                    title: const Text('快速模式（仅本轮）'),
                    subtitle: const Text('可能额外计费，取决于模型和账户权限'),
                    value: quick,
                    onChanged: (checked) => update(() => quick = checked!),
                  ),
                if (agent != null && !['codex', 'claude', 'pi'].contains(agent))
                  const Text('ACP 仅接受已声明的推理强度。若不支持，该轮会在发送前失败。'),
                DropdownButtonFormField<String>(
                  key: ValueKey((name, selection)),
                  initialValue: levelsFor(name).contains(level) ? level : '',
                  decoration: const InputDecoration(labelText: '推理强度'),
                  items: [
                    for (final key in levelsFor(name))
                      DropdownMenuItem(
                        value: key,
                        child: Text(key.isEmpty ? '默认' : key),
                      ),
                  ],
                  onChanged: (value) => level = value ?? '',
                ),
                if (canPlan || planning)
                  CheckboxListTile(
                    title: const Text('计划模式（仅本轮）'),
                    subtitle: const Text('Codex 先制定计划，关闭会话协作写入。'),
                    value: planning,
                    onChanged: (value) => update(() {
                      planning = value!;
                      if (planning) delegate = false;
                    }),
                  ),
                if (approvalModes)
                  CheckboxListTile(
                    title: const Text('本轮拒绝工具审批请求'),
                    subtitle: const Text('只拒绝发给 Hub 的工具请求，无法阻止无需审批的操作。'),
                    value: deny,
                    onChanged: (value) => update(() {
                      deny = value!;
                      if (deny) delegate = false;
                    }),
                  ),
                CheckboxListTile(
                  title: const Text('允许会话协作写入（仅本轮）'),
                  subtitle: const Text(
                    '可向同组发送消息或新建同机子会话，合计最多 4 次，可能产生费用。需执行机开启协作。',
                  ),
                  value: delegate,
                  onChanged: deny || planning
                      ? null
                      : (value) => update(() => delegate = value!),
                ),
                CheckboxListTile(
                  title: const Text('Enter 发送消息'),
                  subtitle: const Text('Shift+Enter 换行，Ctrl/Cmd+Enter 发送'),
                  value: sendOnEnter,
                  onChanged: (value) => update(() => sendOnEnter = value!),
                ),
                ListTile(
                  title: const Text('键盘快捷键'),
                  leading: const Icon(Icons.keyboard),
                  onTap: () async {
                    final changed = await editChatKeys(context, bindings);
                    if (context.mounted && changed != null)
                      update(() => bindings = changed);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (save == true && mounted)
      setState(() {
        enterSends = sendOnEnter;
        chatKeys = bindings;
        preferences?.setString('chatKeys', jsonEncode(bindings));
        preferences?.setBool('enterSends', enterSends);
        planMode = planning;
        peerWrites = delegate;
        denyTools = deny;
        fast = quick;
        if (selected == null) worktree = separate ? 'session' : null;
        model = name;
        effort = level;
      });
  }

  int offset = 0;
  final pages = <int>[];
  DateTime? scheduled;

  Uri get snapshot => endpoint('fleet').replace(
    queryParameters: {
      'q': search,
      'progress': progressPin,
      'compact': 'true',
      if (scratch) 'notes': 'true',
      if (filter != 'all') filter: 'true',
      'offset': '$offset',
      'archived': '$archived',
      if (selected != null) 'thread': selected!,
      if (pages.isNotEmpty) 'before': pages.last.toString(),
    },
  );

  bool scratch = false;
  List notes = [];
  String? noteKey, noteBody;
  int maxInlineBytes = 1048576, maxUploadBytes = 1048576;
  bool draftUploads = false;
  int get fileLimit =>
      selected == null && !draftUploads ? maxInlineBytes : maxUploadBytes;
  final files = <Map<String, String>>[];
  final fileDrafts = <String?, List<Map<String, String>>>{};

  final referenceTitles = <String, String>{};

  RegExp mentionPattern(String token) =>
      RegExp('(?<!\\S)${RegExp.escape(token)}(?!\\S)');

  Widget mentionChips() => ValueListenableBuilder(
    valueListenable: prompt,
    builder: (context, value, _) {
      final tokens = value.text
          .split(RegExp(r'\s+'))
          .toSet()
          .where(referenceTitles.containsKey);
      if (tokens.isEmpty) return const SizedBox.shrink();
      return SizedBox(
        height: 48,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            for (final token in tokens)
              InputChip(
                label: Text(referenceTitles[token]!),
                tooltip: token,
                onPressed: sending
                    ? null
                    : () {
                        final match = mentionPattern(token)
                            .firstMatch(prompt.text);
                        if (match != null) {
                          prompt.selection = TextSelection(
                            baseOffset: match.start,
                            extentOffset: match.end,
                          );
                        }
                      },
                onDeleted: sending
                    ? null
                    : () {
                        final text = prompt.text.replaceAll(
                          mentionPattern(token),
                          '',
                        );
                        prompt.value = TextEditingValue(
                          text: text,
                          selection: TextSelection.collapsed(
                            offset: text.length,
                          ),
                        );
                      },
              ),
          ],
        ),
      );
    },
  );

  Future<void> mention([String trigger = '@', bool openSession = false]) async {
    final reference = trigger == '@';
    final builtin = trigger == '/' && agent == 'codex';
    if (sending ||
        scratch && !openSession ||
        !connected ||
        !prompt.value.composing.isCollapsed)
      return;
    final before = prompt.value;
    final cursor = before.selection.isValid
        ? before.selection.start
        : before.text.length;
    final end = before.selection.isValid ? before.selection.end : cursor;
    final start = cursor > 0 && before.text[cursor - 1] == trigger
        ? cursor - 1
        : cursor;
    final target = machine;
    final session = selected;
    final references = {
      if (reference)
        for (final row in sessions) row['thread']: row,
    };
    var nextPage = 0;
    var loading = false, failed = false, inactive = true;
    final scope = readPrefix;
    final canList =
        !openSession &&
        (worktree == null || session != null) &&
        (!reference || ['codex', 'copilot'].contains(agent)) &&
        machines.any(
          (m) => m['name'] == target && m['project'] == 1 && m['online'] == 1,
        );
    if (!reference && !canList && !builtin) return;
    final descriptions = <String, String>{};
    Future<List<String>> files() async {
      if (builtin) return [...commands, ...localOnly];
      if (target == null || !canList) return [];
      final response = await client
          .post(
            endpoint('machines/${Uri.encodeComponent(target)}/project'),
            headers: headers,
            body: jsonEncode({
              'action': reference ? 'references' : 'suggestions',
              if (worktree != null) 'worktree': worktree,
              if (!reference) 'agent': agent,
              'workspace': workspaceName,
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) throw const FormatException();
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (data['success'] != true) throw const FormatException();
      if (!reference && data['descriptions'] is Map) {
        descriptions.addAll(Map<String, String>.from(data['descriptions']));
      }
      return (data['output'] as String)
          .split('\x00')
          .where((s) => s.isNotEmpty && !s.contains(RegExp(r'[\x00-\x1f]')))
          .toList();
    }

    final paths = files();
    var search = '';
    var index = 0;
    var matches = <(String, String)>[];
    final scroll = ScrollController();
    const extent = 76.0;
    final value = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(
            openSession
                ? '搜索会话'
                : reference
                ? '引用会话或文件'
                : trigger == '/'
                ? builtin
                      ? 'Codex 命令'
                      : '项目命令'
                : '项目技能',
          ),
          content: SizedBox(
            width: 420,
            height: 350,
            child: Column(
              children: [
                Builder(
                  builder: (context) {
                    void move(int direction) {
                      if (matches.isEmpty) return;
                      update(
                        () => index = (index + direction) % matches.length,
                      );
                      if (scroll.hasClients) {
                        final pos = scroll.position;
                        final start = index * extent;
                        final end = start + extent - pos.viewportDimension;
                        if (start < pos.pixels || end > pos.pixels) {
                          scroll.jumpTo(
                            (start < pos.pixels ? start : end).clamp(
                              0.0,
                              pos.maxScrollExtent,
                            ),
                          );
                        }
                      }
                    }

                    void choose() {
                      if (index < matches.length)
                        Navigator.pop(context, matches[index].$2);
                    }

                    Future<void> loadMore() async {
                      if (!connected || scope != readPrefix) return;
                      final term = search;
                      update(() {
                        loading = true;
                        failed = false;
                      });
                      try {
                        final response = await client
                            .get(
                              endpoint('fleet').replace(
                                queryParameters: {
                                  'q': term,
                                  'compact': 'true',
                                  'offset': '$nextPage',
                                  'archived': '$archived',
                                },
                              ),
                              headers: headers,
                            )
                            .timeout(const Duration(seconds: 8));
                        if (response.statusCode != 200)
                          throw const FormatException();
                        final rows =
                            jsonDecode(
                                  utf8.decode(response.bodyBytes),
                                )['sessions']
                                as List;
                        if (!context.mounted ||
                            term != search ||
                            !connected ||
                            scope != readPrefix)
                          return;
                        update(() {
                          for (final row in rows) {
                            references[row['thread']] = row;
                          }
                          nextPage = rows.length == 40 ? nextPage + 40 : -1;
                          index = 0;
                          if (scroll.hasClients) scroll.jumpTo(0);
                        });
                      } catch (_) {
                        if (context.mounted && term == search)
                          update(() => failed = true);
                      } finally {
                        if (context.mounted) update(() => loading = false);
                      }
                    }

                    return CallbackShortcuts(
                      bindings: {
                        const SingleActivator(
                          LogicalKeyboardKey.arrowDown,
                        ): () =>
                            move(1),
                        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                            move(-1),
                        const SingleActivator(LogicalKeyboardKey.tab): () {
                          if (matches.isEmpty) {
                            FocusScope.of(context).nextFocus();
                          } else {
                            choose();
                          }
                        },
                      },
                      child: TextField(
                        autofocus: true,
                        onSubmitted: (_) => choose(),
                        decoration: InputDecoration(
                          hintText: openSession
                              ? '按标题、机器或编号筛选'
                              : reference
                              ? '筛选会话或项目文件'
                              : '按名称筛选',
                          suffixIcon: !reference || nextPage < 0
                              ? null
                              : IconButton(
                                  tooltip: failed
                                      ? '读取失败，重试'
                                      : nextPage == 0
                                      ? '跨页搜索会话'
                                      : '加载更多会话',
                                  icon: Icon(
                                    failed
                                        ? Icons.refresh
                                        : nextPage == 0
                                        ? Icons.search
                                        : Icons.expand_more,
                                  ),
                                  onPressed: loading ? null : loadMore,
                                ),
                        ),
                        onChanged: (text) => update(() {
                          search = text.toLowerCase();
                          nextPage = 0;
                          failed = false;
                          index = 0;
                          if (scroll.hasClients) scroll.jumpTo(0);
                        }),
                      ),
                    );
                  },
                ),
                Expanded(
                  child: FutureBuilder<List<String>>(
                    future: paths,
                    builder: (context, result) {
                      matches =
                          [
                                for (final active in [
                                  true,
                                  if (inactive) false,
                                ])
                                  for (final row in references.values)
                                    if (row['thread'] != session &&
                                        (row['active'] == 1) == active)
                                      (
                                        "${row['title']} · ${row['machine']}",
                                        "@${row['thread']}",
                                      ),
                                for (final path in result.data ?? <String>[])
                                  if (reference)
                                    (path, '@${jsonEncode(path)}')
                                  else if (path.startsWith(trigger))
                                    (path, path),
                              ]
                              .where(
                                (entry) =>
                                    entry.$1.toLowerCase().contains(search) ||
                                    entry.$2.toLowerCase().contains(search) ||
                                    (descriptions[entry.$2]
                                            ?.toLowerCase()
                                            .contains(search) ??
                                        false),
                              )
                              .toList();
                      return Column(
                        children: [
                          if (reference &&
                              references.values.any(
                                (row) =>
                                    row['active'] != 1 &&
                                    row['thread'] != session,
                              ))
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: () => update(() {
                                  inactive = !inactive;
                                  index = 0;
                                  if (scroll.hasClients) scroll.jumpTo(0);
                                }),
                                icon: Icon(
                                  inactive
                                      ? Icons.expand_less
                                      : Icons.expand_more,
                                ),
                                label: Text(inactive ? '收起非活跃会话' : '展开非活跃会话'),
                              ),
                            ),
                          if (loading ||
                              result.connectionState != ConnectionState.done)
                            const LinearProgressIndicator(),
                          if (result.hasError) const Text('无法读取项目列表。'),
                          if (matches.isEmpty &&
                              result.connectionState == ConnectionState.done)
                            const Text('没有匹配项'),
                          Expanded(
                            child: ListView.builder(
                              itemExtent: extent,
                              controller: scroll,
                              itemCount: matches.length,
                              itemBuilder: (context, i) {
                                final entry = matches[i];
                                return ListTile(
                                  selected: i == index,
                                  title: Text(
                                    entry.$1,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle:
                                      descriptions[entry.$2] == null &&
                                          (!reference ||
                                              entry.$2.startsWith('@"'))
                                      ? null
                                      : Text(
                                          descriptions[entry.$2] ?? entry.$2,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                  onTap: () => Navigator.pop(context, entry.$2),
                                );
                              },
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    );
    scroll.dispose();
    if (value == null ||
        !mounted ||
        !connected ||
        selected != session ||
        scope != readPrefix ||
        machine != target ||
        before.text != prompt.text)
      return;
    if (openSession) {
      final row = references[value.substring(1)];
      if (row != null && !sending) {
        navigate(() => select(row));
        closeDrawer();
      }
      return;
    }
    if (reference && references.containsKey(value.substring(1))) {
      referenceTitles[value] = references[value.substring(1)]['title'];
    }
    prompt.value = TextEditingValue(
      text: before.text.replaceRange(start, end, '$value '),
      selection: TextSelection.collapsed(offset: start + value.length + 1),
    );
  }

  Future<List<XFile>> readSharedFile((String, String, int) share) async {
    final (id, ext, count) = share;
    final batch = await const MethodChannel('funfleet/shared-file')
        .invokeListMethod<Uint8List>('read', id)
        .timeout(const Duration(seconds: 10));
    if (batch == null || batch.length != count) throw const FormatException();
    var remaining = 1048576;
    return batch.indexed.map((entry) {
      final (i, data) = entry;
      remaining -= data.length;
      if (data.isEmpty ||
          remaining < 0 ||
          ext == 'png' &&
              !listEquals(data.take(8).toList(), const [
                137,
                80,
                78,
                71,
                13,
                10,
                26,
                10,
              ]) ||
          ext == 'jpg' &&
              !listEquals(data.take(3).toList(), const [255, 216, 255]))
        throw const FormatException();
      final name = count == 1 ? 'shared.$ext' : 'shared-${i + 1}.$ext';
      return XFile.fromData(data, path: name, name: name);
    }).toList();
  }

  Future<void> attach({(String, String, int)? share}) async {
    if (sending || scheduled != null) return;
    setState(() => sending = true);
    final session = selected;
    final scope = readPrefix;
    try {
      final picked = share == null
          ? await openFiles()
          : await readSharedFile(share);
      if (share != null && incomingFile != share) return;
      if (!mounted || !connected || selected != session || scope != readPrefix)
        return;
      final pending = [...files];
      if (picked.length + pending.length > 8) throw const FormatException();
      var bytes = pending.fold<int>(
        0,
        (total, f) => total + attachmentSize(f['data']!),
      );
      for (final file in picked) {
        if (await file.length() > fileLimit - bytes)
          throw const FormatException();
        final data = await file.readAsBytes();
        bytes += data.length;
        if (bytes > fileLimit) throw const FormatException();
        final name = file.name.toLowerCase();
        final mime = name.endsWith('.png')
            ? 'image/png'
            : name.endsWith('.jpg') || name.endsWith('.jpeg')
            ? 'image/jpeg'
            : 'text/plain';
        if (data.isEmpty && (scratch || mime != 'text/plain'))
          throw const FormatException();
        if (mime == 'text/plain') {
          if (data.contains(0)) throw const FormatException();
          utf8.decode(data);
        }
        pending.add({
          'name': file.name,
          'mime': mime,
          'data': base64Encode(data),
        });
      }
      if (!mounted || !connected || selected != session || scope != readPrefix)
        return;
      if (share != null && incomingFile != share) return;
      files
        ..clear()
        ..addAll(pending);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '请选择 UTF-8 文本、PNG 或 JPEG，最多 8 个，合计不超过 $fileLimit 字节。',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  final drafts = <String?, String>{};

  String? speech;
  void dictate() {
    if (speech != null) {
      stopDictation();
      return;
    }
    if (sending || scratch || !canDictate) return;
    setState(() => speech = '');
    startDictation((text, error, done) {
      if (!mounted || speech == null) return;
      setState(() => speech = done ? null : text);
      if (!done) return;
      if (error.isNotEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error)));
        return;
      }
      insertDictation(text);
    });
  }

  void insertDictation(String text) {
    final cursor = prompt.selection.isValid
        ? prompt.selection.end
        : prompt.text.length;
    final draft = prompt.text.replaceRange(cursor, cursor, text);
    if (utf8.encode(draft).length > 16384) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('加入听写将超过消息长度上限，请缩短草稿。')));
      return;
    }
    prompt.value = TextEditingValue(
      text: draft,
      selection: TextSelection.collapsed(offset: cursor + text.length),
    );
  }

  List transcriptionProviders = const [];
  bool get canTranscribe => owner && transcriptionProviders.isNotEmpty;

  bool recording = false, requestingMic = false;
  Future<void> transcribeAudio({bool microphone = false}) async {
    if (!canTranscribe || sending || scratch || speech != null) return;
    final thread = selected;
    final scope = readPrefix;
    final uri = endpoint('fleet').resolve('/api/voice/transcription');
    bool current() =>
        mounted &&
        connected &&
        canTranscribe &&
        scope == readPrefix &&
        selected == thread &&
        !scratch &&
        endpoint('fleet').origin == uri.origin;
    setState(() => sending = true);
    try {
      final List<XFile> picked;
      if (microphone) {
        setState(() => requestingMic = true);
        try {
          final audio = await recordAudio(() {
            if (mounted)
              setState(() {
                requestingMic = false;
                recording = true;
              });
          });
          if (audio == null || !current()) return;
          final filename = kIsWeb ? 'recording.webm' : 'recording.wav';
          picked = [XFile.fromData(audio, name: filename, path: filename)];
        } catch (_) {
          if (current())
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(const SnackBar(content: Text('录音失败，请检查麦克风权限和设备。')));
          return;
        } finally {
          if (mounted) setState(() => recording = requestingMic = false);
        }
      } else {
        picked = await openFiles();
      }
      if (!current() || picked.isEmpty) return;
      const types = {
        'wav': 'wav',
        'mp3': 'mpeg',
        'm4a': 'mp4',
        'ogg': 'ogg',
        'flac': 'flac',
        'webm': 'webm',
      };
      final ext = picked.single.name.split('.').last.toLowerCase();
      final type = types[ext];
      final length = await picked.single.length();
      if (type == null || length == 0 || length > 25 * 1024 * 1024)
        throw const FormatException();
      if (!current()) return;
      final choices = transcriptionProviders;
      final provider = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('转写音频到草稿？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '将把 ${picked.single.name} 上传至 ${uri.host} 并交给所选转写服务，可能产生费用。转写结果不会自动发送。',
              ),
              for (final item in choices)
                TextButton(
                  onPressed: () => Navigator.pop(context, item['id'] as String),
                  child: Text("上传并转写 · ${item['label']}"),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
          ],
        ),
      );
      if (provider == null || !current()) return;
      final bytes = await picked.single.readAsBytes();
      if (!current() || bytes.length != length) return;
      final request = http.MultipartRequest('POST', uri)
        ..followRedirects = false
        ..headers.addAll(authHeaders)
        ..fields.addAll({'provider': provider, 'mode': 'standard'})
        ..files.add(
          http.MultipartFile.fromBytes(
            'file',
            bytes,
            filename: 'audio.$ext',
            contentType: MediaType('audio', type),
          ),
        );
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 125));
      if (!current()) return;
      if (response.statusCode != 200) throw const FormatException();
      final text =
          jsonDecode(utf8.decode(response.bodyBytes))['text'] as String;
      if (text.trim().isEmpty) throw const FormatException();
      insertDictation(text);
    } catch (_) {
      if (current())
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              '转写失败。请选择单个 WAV、MP3、M4A、OGG、FLAC 或 WebM 音频，不超过 25 MiB，并检查 Hub 服务。',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  void cancelSpeech() {
    if (recording || requestingMic) stopRecording(true);
    if (speech == null) return;
    speech = null;
    cancelDictation();
  }

  void toggleNotes() {
    cancelSpeech();
    if (selected == null || sending) return;
    navigate(() {
      scratch = !scratch;
      notes = [];
    });
  }

  Future<void> saveNote({Map? item, bool remove = false}) async {
    if (selected == null || sending) return;
    final session = selected;
    final scope = readPrefix;
    final base = endpoint('fleet')
        .resolve('/api/sessions/$session/scratchlist/');
    bool current() =>
        mounted &&
        connected &&
        selected == session &&
        readPrefix == scope &&
        scratch;
    var text = prompt.text;
    if (item != null) {
      var value = item['text'] as String;
      final result = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(remove ? '删除这条草稿？' : '编辑草稿'),
          content: remove
              ? null
              : TextFormField(
                  initialValue: value,
                  maxLines: 5,
                  onChanged: (s) => value = s,
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, value),
              child: Text(remove ? '删除' : '保存'),
            ),
          ],
        ),
      );
      if (!current() || result == null) return;
      text = result;
    }
    final pending = item == null ? [...files] : <Map<String, String>>[];
    if (!remove &&
        text.trim().isEmpty &&
        pending.isEmpty &&
        (item?['attachments'] as List? ?? []).isEmpty)
      return;
    final uri = endpoint('fleet').resolve(
      '/api/sessions/$selected/scratchlist${item == null ? "" : "/${item['entryId']}"}',
    );
    if (pending.fold<int>(
          0,
          (total, file) => total + attachmentSize(file['data']!),
        ) >
        1048576) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('草稿附件合计不能超过 1 MiB。')));
      return;
    }
    final fingerprint = jsonEncode([text, pending]);
    if (noteBody != fingerprint) {
      noteBody = fingerprint;
      noteKey = const Uuid().v4();
    }
    setState(() => sending = true);
    final uploaded = <Map>[];
    final cleanup = <Map>[];
    try {
      for (final file in pending) {
        if (!current()) return;
        final response = await client
            .post(
              base.resolve('upload'),
              headers: headers,
              body: jsonEncode({
                'filename': file['name'],
                'mimeType': file['mime'],
                'content': file['data'],
              }),
            )
            .timeout(const Duration(seconds: 8));
        if (response.statusCode != 200) throw const FormatException();
        final attachment =
            jsonDecode(utf8.decode(response.bodyBytes))['attachment'] as Map;
        uploaded.add(attachment);
        cleanup.add(attachment);
      }
      if (!current()) return;
      final res =
          await (remove
                  ? client.delete(uri, headers: headers)
                  : item != null
                  ? client.put(
                      uri,
                      headers: headers,
                      body: jsonEncode({'text': text}),
                    )
                  : client.post(
                      uri,
                      headers: headers,
                      body: jsonEncode({
                        'text': text,
                        'entryId': noteKey,
                        if (uploaded.isNotEmpty) 'attachments': uploaded,
                      }),
                    ))
              .timeout(const Duration(seconds: 8));
      if (!current()) return;
      if (res.statusCode != 200 && res.statusCode != 201)
        throw const FormatException();
      if (remove) {
        cleanup.addAll((item?['attachments'] as List? ?? []).cast<Map>());
      }
      if (item == null) {
        if (uploaded.isNotEmpty) {
          final saved =
              jsonDecode(utf8.decode(res.bodyBytes))['entry']['attachments']
                  as List;
          cleanup.removeWhere(
            (file) => saved.any((a) => a['id'] == file['id']),
          );
        }
        files.clear();
        if (prompt.text == text) prompt.clear();
      }
      noteBody = noteKey = null;
      await refresh();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('草稿操作失败。每条最多一万字，每个会话最多 200 条。')),
        );
    } finally {
      for (final file in cleanup) {
        if (!current()) break;
        final id = file['id'];
        if (id is! String || !RegExp(r'^[0-9a-f-]{36}$').hasMatch(id)) continue;
        try {
          final response = await client
              .delete(base.resolve('attachments/$id'), headers: headers)
              .timeout(const Duration(seconds: 8));
          if (response.statusCode != 200 && response.statusCode != 409)
            throw const FormatException();
        } catch (_) {
          if (current())
            ScaffoldMessenger.of(context)
                .showSnackBar(const SnackBar(content: Text('部分附件未能清理。')));
          break;
        }
      }
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> loadNote(Map note) async {
    if (sending || selected == null || !connected) return;
    final session = selected;
    final scope = readPrefix;
    final list = note['attachments'] as List? ?? [];
    final pending = [...files];
    var bytes = pending.fold<int>(
      0,
      (n, f) => n + base64Decode(f['data']!).length,
    );
    final base = endpoint('fleet')
        .resolve('/api/sessions/$session/scratchlist/attachments/');
    bool current() =>
        mounted &&
        connected &&
        selected == session &&
        scope == readPrefix &&
        scratch;
    setState(() => sending = true);
    try {
      if (list.length + pending.length > 8 ||
          (list.isNotEmpty && scheduled != null))
        throw const FormatException();
      for (final file in list) {
        if (!current()) return;
        final id = file['id'] as String;
        if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(id))
          throw const FormatException();
        bytes += file['size'] as int;
        if (bytes > maxInlineBytes) throw const FormatException();
        final res = await client
            .get(base.resolve(id), headers: headers)
            .timeout(const Duration(seconds: 8));
        if (res.statusCode != 200 ||
            res.bodyBytes.length != file['size'] ||
            res.headers['content-type'] != file['mimeType'])
          throw const FormatException();
        pending.add({
          'name': file['filename'],
          'mime': file['mimeType'],
          'data': base64Encode(res.bodyBytes),
        });
      }
      if (!current()) return;
      files
        ..clear()
        ..addAll(pending);
      if (note['text'] != '')
        prompt.text = prompt.text.isEmpty
            ? note['text']
            : "${prompt.text}\n${note['text']}";
      setState(() => sending = false);
      toggleNotes();
    } catch (_) {
      if (current())
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法加入草稿，请检查连接、定时设置和附件大小。')),
        );
    } finally {
      if (mounted && sending) setState(() => sending = false);
    }
  }

  Widget scratchList() => ListView(
    children: [
      Text(
        '草稿清单 · ${notes.length}/200',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      const Text('保存在当前会话，添加时不会发送给 Agent。'),
      for (final note in notes)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (note['text'] != '') SelectableText(note['text']),
                for (final file in note['attachments'] ?? [])
                  Text("附件 · ${file['filename']}"),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: sending ? null : () => loadNote(note),
                      child: const Text('加入输入框'),
                    ),
                    TextButton(
                      onPressed: sending ? null : () => saveNote(item: note),
                      child: const Text('编辑'),
                    ),
                    TextButton(
                      onPressed: sending
                          ? null
                          : () => saveNote(item: note, remove: true),
                      child: const Text('删除'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
    ],
  );

  bool desktopView = false;
  bool terminalControlled = false;
  bool writesEnabled = false, showWrites = false;
  bool get canViewWrites =>
      owner &&
      writesEnabled &&
      selected != null &&
      agent == 'codex' &&
      !scratch &&
      !archived &&
      !desktopView &&
      worktree == null &&
      !terminalControlled &&
      currentMachine?['writeIsolation'] == 1;
  bool get canSend =>
      speech == null &&
      !sending &&
      connected &&
      error == null &&
      (scratch ||
          (!terminalControlled &&
              !desktopView &&
              workspaces.contains(workspaceName) &&
              agents.contains(agent) &&
              (selected == null || !archived)));

  final composerFocus = FocusNode();

  void startSession({String? target}) {
    if (sending) return;
    final alreadyEditing = selected == null && !scratch && parent == null;
    navigate(() {
      if (!alreadyEditing || (target != null && target != machine)) {
        select();
      }
      if (target != null) machine = target;
      // Do not move a draft to another machine on a heartbeat change.
      if (target != null || !alreadyEditing) {
        if (!agents.contains(agent)) agent = agents.firstOrNull;
      }
      archived = false;
      search = '';
      offset = 0;
      filter = 'all';
    });
    closeDrawer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && selected == null && !scratch) composerFocus.requestFocus();
    });
  }

  void changeAgent(String? value) {
    setState(() {
      peerWrites = planMode = denyTools = fast = false;
      agent = value;
      model = effort = '';
    });
  }

  String? get unavailable {
    if (currentMachine?['online'] != 1) return '执行机离线，请选择在线机器或等待 Runner 连接。';
    if (!agents.contains(agent)) return '当前执行机不提供所选 Agent，请重新选择。';
    if (!workspaces.contains(workspaceName)) return '项目目录已不可用，请选择已登记的目录。';
    return null;
  }

  Widget sessionSetup() {
    final enabled = !sending;
    final allowed = parent == null && enabled;
    final options = machines.where((m) => m['online'] == 1).toList();
    Widget picker(
      List values,
      String? value,
      String hint,
      ValueChanged<String?>? onChanged,
    ) => DropdownButton<String>(
      isExpanded: true,
      isDense: true,
      style: const TextStyle(
        color: ink,
        fontSize: 14,
        fontWeight: FontWeight.w500,
      ),
      hint: Text(hint),
      value: values.contains(value) ? value : null,
      items: [
        for (final entry in values.toSet())
          DropdownMenuItem<String>(
            value: entry,
            child: Text(entry, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: values.isEmpty ? null : onChanged,
    );
    return SingleChildScrollView(
      key: const ValueKey('session-setup'),
      padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '发送第一条消息后，会话会出现在列表中。',
            style: TextStyle(color: muted, fontSize: 13),
          ),
          const SizedBox(height: 16),
          SetupField(
            '执行机',
            const Icon(Icons.computer_outlined, size: 18, color: muted),
            picker(
              [for (final m in options) m['name']],
              machine,
              '选择在线机器',
              allowed
                  ? (name) {
                      if (name != machine) startSession(target: name);
                    }
                  : null,
            ),
          ),
          const Divider(height: 22),
          SetupField(
            '项目目录',
            const Icon(Icons.folder_outlined, size: 18, color: muted),
            picker(
              currentMachine == null ? [] : workspaces,
              workspaceName,
              '选择项目目录',
              allowed
                  ? (name) => setState(() {
                      if (workspaceName != name) {
                        workspaceName = name!;
                        worktree = null;
                        model = effort = '';
                      }
                    })
                  : null,
            ),
          ),
          const Divider(height: 22),
          if (agents.isNotEmpty && agents.length <= 4) ...[
            const Text(
              'Agent',
              style: TextStyle(
                fontSize: 13,
                color: muted,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 12,
              children: [
                for (final name in agents.toSet())
                  TextButton(
                    onPressed: enabled ? () => changeAgent(name) : null,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          name == agent
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          size: 17,
                          color: name == agent ? ink : muted,
                        ),
                        const SizedBox(width: 6),
                        AgentBadge(name),
                        const SizedBox(width: 5),
                        Text(name),
                      ],
                    ),
                  ),
              ],
            ),
          ] else
            SetupField(
              'Agent',
              agent == null
                  ? const Icon(Icons.smart_toy_outlined, size: 18, color: muted)
                  : AgentBadge(agent!),
              picker(agents, agent, '选择 Agent', enabled ? changeAgent : null),
            ),
          const Divider(height: 22),
          SetupField(
            '模型',
            const Icon(Icons.layers_outlined, size: 18, color: muted),
            InkWell(
              onTap: enabled && agent != null ? configure : null,
              child: SizedBox(
                height: 38,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        model.isEmpty ? '执行机默认模型' : model,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.keyboard_arrow_down,
                      size: 20,
                      color: muted,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          const Divider(),
          const SizedBox(height: 16),
          const Text(
            '推理强度',
            style: TextStyle(
              fontSize: 13,
              color: muted,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final level in effortLevels)
                ChoiceChip(
                  label: Text(switch (level) {
                    '' => '自动',
                    'low' => '低',
                    'medium' => '中',
                    'high' => '高',
                    'xhigh' => '极高',
                    _ => level,
                  }),
                  selected: effort == level,
                  showCheckmark: false,
                  selectedColor: ink,
                  labelStyle: TextStyle(
                    fontFamilyFallback: fleetFonts,
                    fontSize: 13,
                    color: effort == level ? Colors.white : ink,
                  ),
                  side: BorderSide(color: effort == level ? ink : line),
                  onSelected: enabled && agent != null
                      ? (_) => setState(() => effort = level)
                      : null,
                ),
            ],
          ),
          if (currentMachine?['worktrees'] == 1 && parent == null)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('使用独立工作树'),
              subtitle: const Text('从 HEAD 新建分支，保留原目录'),
              value: worktree != null,
              onChanged: enabled
                  ? (v) => setState(() => worktree = v ? 'session' : null)
                  : null,
            ),
          if (canPlan)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('计划模式'),
              value: planMode,
              onChanged: enabled
                  ? (v) => setState(() {
                      planMode = v;
                      if (v) peerWrites = false;
                    })
                  : null,
            ),
          if (modelCatalog != null)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('快速模式'),
              subtitle: const Text('仅本轮，可能额外计费'),
              value: fast,
              onChanged: enabled ? (v) => setState(() => fast = v) : null,
            ),
          const SizedBox(height: 10),
          const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('更多设置'),
            subtitle: Text(
              enterSends
                  ? 'Enter 发送 · Shift + Enter 换行'
                  : 'Ctrl / ⌘ + Enter 发送',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: enabled ? configure : null,
          ),
        ],
      ),
    );
  }

  void submit() {
    if (!canSend || !prompt.value.composing.isCollapsed) return;
    if (!scratch && prompt.text.trim().isEmpty && files.isEmpty) {
      composerFocus.requestFocus();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('输入消息或添加附件后发送。')));
      return;
    }
    if (scratch) {
      saveNote();
    } else {
      send();
    }
  }

  void select([Map? item]) {
    cancelSpeech();
    if (connected) {
      drafts[selected] = prompt.text;
      if (files.isNotEmpty) fileDrafts[selected] = [...files];
    }
    scratch = false;
    showWrites = false;
    notes = [];
    noteKey = noteBody = null;

    peerWrites = false;
    planMode = false;
    denyTools = false;
    fast = false;
    model = effort = '';
    parent = null;
    selected = item?['thread'];
    desktopView = item?['metadata']?['desktopView'] == true;
    terminalControlled = item?['agentState']?['controlledByUser'] == true;
    worktree = item?['worktree'];
    workspaceName = item?['workspace'] ?? 'default';
    prompt.text = drafts.remove(selected) ?? '';
    files
      ..clear()
      ..addAll(fileDrafts.remove(selected) ?? []);
    receipt = null;
    messages = [];
    pages.clear();
    scheduled = null;
    if (item != null) {
      machine = item['machine'];
      agent = item['agent'];
    }
  }

  void navigate(VoidCallback change) {
    setState(change);
    refresh();
  }

  Future<void> update(
    String path,
    Map data, {
    bool remove = false,
    bool pin = false,
    bool sessionSetting = false,
  }) async {
    final modeChange =
        path.endsWith('/permission-mode') ||
        path.endsWith('/service-tier') ||
        path.endsWith('/copilot-agent-mode') ||
        path.endsWith('/collaboration-mode');
    setState(() => sending = true);
    try {
      final uri =
          pin || sessionSetting || modeChange || path == '$selected/switch'
          ? endpoint('fleet').resolve('/api/sessions/$path')
          : endpoint('sessions/$path');
      final res =
          await (remove
                  ? client.delete(uri, headers: headers)
                  : pin
                  ? client.put(uri, headers: headers, body: jsonEncode(data))
                  : client.post(uri, headers: headers, body: jsonEncode(data)))
              .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      if (res.statusCode != 200) throw const FormatException();
      if ((remove || data.containsKey('archived')) && path == selected)
        select();
      await refresh();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              sessionSetting
                  ? '无法保存会话默认值，请检查模型 ID 并确认会话空闲。'
                  : modeChange
                  ? '未切换模式，请确认 Runner 在线且会话空闲。'
                  : '操作失败，请刷新状态。归档前请先结束排队和运行中的任务。',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> editQueued(Map m) async {
    var prompt = m['prompt'] as String;
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('编辑排队消息'),
        content: TextFormField(
          initialValue: prompt,
          minLines: 2,
          maxLines: 6,
          onChanged: (s) => prompt = s,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, prompt.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (mounted && connected && result != null && result.isNotEmpty)
      await update("${m['id']}/queue", {'prompt': result});
  }

  static const historySources = {
    'codex': 'Codex',
    'opencode': 'OpenCode',
    'pi': 'Pi',
    'claude': 'Claude',
  };

  Future<void> importHistory() async {
    final source = agent!;
    final name = historySources[source]!;
    final hub = endpoint('fleet');
    final scope = readPrefix;
    final query = {'machineId': machine!, 'cwd': workspaceName};
    bool current() =>
        mounted &&
        connected &&
        scope == readPrefix &&
        hub == endpoint('fleet') &&
        machine == query['machineId'] &&
        workspaceName == query['cwd'] &&
        selected == null &&
        agent == source;
    setState(() => sending = true);
    try {
      final endpoint = hub.resolve('/api/$source/');
      final response = await client
          .get(
            endpoint.resolve('sessions').replace(queryParameters: query),
            headers: headers,
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) throw const FormatException();
      final rows =
          jsonDecode(utf8.decode(response.bodyBytes))['sessions'] as List;
      if (!mounted || !current()) return;
      final id = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text('导入 $name 历史'),
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                rows.isEmpty
                    ? '当前工作区没有可导入的会话。'
                    : source == 'codex'
                    ? '选择后将把文字记录同步到当前 Hub 空间。新导入的会话将在当前列表显示。'
                    : '选择后将把文字记录同步到当前 Hub 空间。新导入的会话默认归档。',
              ),
            ),
            for (final row in rows)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, row['id']),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "${row['hapiSessionId'] == null ? '导入' : '同步'} · ${row['title'] == '' ? row['id'] : row['title']}",
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (row['lastUserMessage'] case final String last
                        when last.isNotEmpty && last != row['title'])
                      Text(
                        last,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    if (row['messageCount'] is int || row['model'] is String)
                      Text(
                        [
                          if (row['messageCount'] is int)
                            "${row['messageCount']} 条消息",
                          if (row['model'] is String) row['model'],
                          if (row['thinkingLevel'] is String)
                            row['thinkingLevel'],
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                  ],
                ),
              ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
          ],
        ),
      );
      if (id == null || !current()) return;
      final imported = await client
          .post(
            endpoint.resolve(
              source == 'codex' ? 'sync-session' : 'import-sessions',
            ),
            headers: headers,
            body: jsonEncode({
              ...query,
              'sessionIds': [id],
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (imported.statusCode != 200) throw const FormatException();
      final result = jsonDecode(utf8.decode(imported.bodyBytes));
      if (result['success'] != true) throw const FormatException();
      final thread = result['results'].single['hapiSessionId'] as String;
      if (!current()) return;
      final snapshot = await client
          .get(
            hub.replace(queryParameters: {'exact': thread, 'compact': 'true'}),
            headers: headers,
          )
          .timeout(const Duration(seconds: 8));
      final item =
          (jsonDecode(utf8.decode(snapshot.bodyBytes))['sessions'] as List)
              .singleWhere((s) => s['thread'] == thread);
      if (!current()) return;
      navigate(() {
        archived = item['archived'] == 1;
        offset = 0;
        search = '';
        filter = 'all';
        select(item);
      });
    } catch (_) {
      if (mounted && current())
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('未确认导入。请检查 Runner 是否已开启 $name 历史共享，再刷新会话列表。')),
        );
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  String? branchKey, branchBody;
  Future<void> branch(Map message, {String? intent}) async {
    final native = intent != null;
    final rewind = intent == 'rewind';
    final before = rewind || intent == 'message';
    final source = selected;
    if (source == null || sending || machine == null) return;
    var instruction = '';
    final availableTargets = {
      for (final m in machines)
        if (m['online'] == 1)
          m['name']: <String>[
            for (final id in ['codex', 'claude', 'pi'])
              if (m['agents'].contains(id)) id,
          ],
    };
    final localTargets = availableTargets[machine] ?? const <String>[];
    var target = native
        ? "codex"
        : localTargets.contains(agent)
        ? agent!
        : localTargets.firstOrNull;
    var include = true;
    var copyScratch = false;
    bool? sendAttachments;
    var separate = worktree != null;
    final destinations = <(String, String), bool>{
      for (final m in machines)
        if (m['online'] == 1)
          for (final dir in m['workspaces'] ?? ['default'])
            (m['name'] as String, dir as String): m['worktrees'] == 1,
    };
    final here = (machine!, workspaceName);
    var destination = here;
    destinations.putIfAbsent(here, () => false);
    final cut = {if (before) 'messageId': message['id']};
    Map? boundary;
    var excluded = 0;
    var count = 0;
    if (native) {
      setState(() => sending = true);
      try {
        final response = await client
            .post(
              endpoint('fleet').resolve('/api/sessions/$source/fork-preview'),
              headers: headers,
              body: jsonEncode({'intent': intent, ...cut}),
            )
            .timeout(const Duration(seconds: 8));
        if (response.statusCode != 200) throw const FormatException();
        final preview = jsonDecode(utf8.decode(response.bodyBytes));
        boundary = preview['boundary'] as Map;
        count = preview['counts']['kept'] as int;
        excluded = preview['counts']['excluded'] as int;
        if (rewind && boundary['mode'] != 'rewind' ||
            preview['mode'] != (before ? intent : 'latestCompleted') ||
            (before
                ? excluded <= 0 || boundary['messageId'] != message['id']
                : excluded != 0))
          throw const FormatException();
      } catch (_) {
        if (mounted)
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('无法预览原生分支，请刷新会话。')));
        return;
      } finally {
        if (mounted) setState(() => sending = false);
      }
      if (!mounted || !connected || source != selected) return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => native
          ? AlertDialog(
              title: Text(rewind ? '回退到这条消息之前？' : '创建 Codex 原生分支？'),
              content: Text(
                rewind
                    ? '将原对话存入归档，当前会话保留前 $count 条消息，移除本条及之后的 $excluded 条消息。工作区文件不会回退。'
                    : before
                    ? '仅复制这条消息之前的 $count 条消息，排除本条及之后的 $excluded 条消息。原会话保留，两个会话共用当前工作目录。'
                    : '复制最新完成的对话（共 $count 条消息），保留原会话。两个会话共用当前工作目录，不会自动发送新消息。',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(rewind ? '归档并回退' : '创建并打开'),
                ),
              ],
            )
          : StatefulBuilder(
              builder: (context, update) => AlertDialog(
                title: const Text('从这条消息创建分支'),
                content: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('把此前的对话文本作为参考交给新会话，保留原会话。文件不会回退。默认拒绝含附件的历史。'),
                      if (destinations.length > 1)
                        DropdownButton<(String, String)>(
                          value: destination,
                          isExpanded: true,
                          items: [
                            for (final pair in destinations.keys)
                              DropdownMenuItem(
                                value: pair,
                                child: Text(
                                  '目标 · ${pair.$1} / ${pair.$2}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (value) => update(() {
                            destination = value!;
                            final agents =
                                availableTargets[destination.$1] ??
                                const <String>[];
                            if (!agents.contains(target))
                              target = agents.firstOrNull;
                            copyScratch = false;
                            sendAttachments = null;
                            if (destinations[destination] != true)
                              separate = false;
                            else if (worktree != null)
                              separate = true;
                          }),
                        ),
                      if (destination != here)
                        const Text(
                          '将向目标机器发送选定的对话文本，可能包含敏感信息。请确认目标可信。项目文件不会随之复制。',
                        ),
                      if (destination != here)
                        CheckboxListTile(
                          value: copyScratch,
                          onChanged: (value) =>
                              update(() => copyScratch = value == true),
                          title: const Text('复制草稿清单和草稿附件'),
                          subtitle: const Text('只复制到 Hub 新会话，不随指令发送给执行机。'),
                        ),
                      if (destination != here)
                        CheckboxListTile(
                          value: sendAttachments == false,
                          onChanged: (value) => update(
                            () =>
                                sendAttachments = value == true ? false : null,
                          ),
                          title: const Text('跳过历史消息附件'),
                          subtitle: const Text('不附加文件或文件名。对话文字仍可能包含附件内容。'),
                        ),
                      if (destination != here)
                        CheckboxListTile(
                          value: sendAttachments == true,
                          onChanged: (value) => update(
                            () => sendAttachments = value == true ? true : null,
                          ),
                          title: const Text('向目标 Agent 发送历史消息附件'),
                          subtitle: const Text(
                            '将选定范围内的附件交给目标机器和模型，最多 8 个，共 1 MiB。请先核对敏感内容。',
                          ),
                        ),
                      DropdownButton<String>(
                        value: target,
                        hint: const Text("目标机器没有在线的可用 Agent"),
                        isExpanded: true,
                        items: [
                          for (final id
                              in availableTargets[destination.$1] ??
                                  const <String>[])
                            DropdownMenuItem(value: id, child: Text(id)),
                        ],
                        onChanged: (value) => update(() {
                          target = value!;
                          sendAttachments = null;
                        }),
                      ),
                      CheckboxListTile(
                        title: const Text('包含这条消息及回复'),
                        value: include,
                        onChanged: (value) => update(() {
                          include = value!;
                          sendAttachments = null;
                        }),
                      ),
                      if (destinations[destination] == true)
                        CheckboxListTile(
                          title: const Text('从 HEAD 创建独立工作树'),
                          value: separate,
                          onChanged: (value) => update(() => separate = value!),
                        ),
                      if (destination == here && worktree != null && !separate)
                        const Text('新会话将沿用原工作树，能看到未提交的修改。两个会话共享文件，任务依次执行。'),
                      TextField(
                        maxLines: 3,
                        maxLength: 4096,
                        decoration: const InputDecoration(labelText: '新分支指令'),
                        onChanged: (text) => instruction = text.trim(),
                      ),
                    ],
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: target == null
                        ? null
                        : () {
                            if (instruction.isNotEmpty)
                              Navigator.pop(context, true);
                          },
                    child: const Text('创建并发送'),
                  ),
                ],
              ),
            ),
    );
    if (confirm != true || !mounted || !connected || source != selected) return;
    final body = {
      if (destination != here) ...{
        'targetMachine': destination.$1,
        'targetWorkspace': destination.$2,
        if (copyScratch) 'copyScratch': true,
        if (sendAttachments == true) 'sendAttachments': true,
        if (sendAttachments == false) 'omitAttachments': true,
      },
      'messageId': message['id'],
      'boundary': include ? 'after' : 'before',
      'agent': target,
      'workspace': separate ? 'worktree' : 'current',
      'instruction': instruction,
    };
    final signature = jsonEncode([source, body]);
    if (!native && branchBody != signature) {
      branchKey = const Uuid().v4();
      branchBody = signature;
    }
    setState(() => sending = true);
    try {
      final action = rewind
          ? 'rewind'
          : native
          ? 'fork'
          : 'branch';
      final response = await client
          .post(
            endpoint('fleet').resolve('/api/sessions/$source/$action'),
            headers: headers,
            body: jsonEncode(
              native
                  ? {
                      if (!before) 'latestCompleted': true,
                      ...cut,
                      'boundary': boundary,
                    }
                  : {...body, 'requestId': branchKey},
            ),
          )
          .timeout(Duration(seconds: native ? 16 : 8));
      if (!mounted || !connected || source != selected) return;
      if (native && response.statusCode == 409) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              rewind ? '回退未执行，请刷新后重新预览。' : '无法复制当前会话，请刷新并检查执行机及最新消息。',
            ),
          ),
        );
        return;
      }
      if (!native && [400, 404, 409, 413].contains(response.statusCode)) {
        final reason = jsonDecode(utf8.decode(response.bodyBytes))['error'];
        final message = switch (reason) {
          'Source machine offline' => '源机器离线，请在机器上线后重试。',
          'Source checkout requires a separate worktree' => '请选择独立工作树。',
          'Source has pending or running tasks' => '原会话还有任务，请等任务结束再创建分支。',
          'Reference contains attachments' =>
            '所选历史含附件。跨工作区交接时可选择跳过附件，或选择更早的消息。',
          'Reference contains an inline image' => '所选历史包含附件或图片，请选择更早的消息。',
          'Branch reference exceeds 256 KiB' => '参考内容超过 256 KiB，请选择更早的消息。',
          'Target machine, workspace or agent unavailable' =>
            '请检查目标机器、工作区和 Agent 是否可用。',
          _ => '分支请求被拒绝，请刷新后核对选项。',
        };
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
        return;
      }
      if (response.statusCode != 200) throw const FormatException();
      if (rewind) {
        if (jsonDecode(response.body)['success'] != true)
          throw const FormatException();
        await refresh();
        if (mounted && selected == source)
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('已回退，原对话已归档。')));
        return;
      }
      final id = jsonDecode(response.body)['sessionId'] as String;
      select({
        'thread': id,
        'machine': destination.$1,
        'workspace': destination.$2,
        'agent': target,
        'worktree': separate ? 'branch' : null,
      });
      branchBody = branchKey = null;
      archived = false;
      offset = 0;
      filter = 'all';
      search = '';
      await refresh();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              rewind
                  ? '未确认回退结果，请先刷新会话和归档列表。'
                  : native
                  ? '未确认原生分支结果，请先刷新会话列表，避免重复创建。'
                  : '未确认分支结果。请检查会话是否空闲、历史大小与目标 Agent，原样重试可避免重复。',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> steer(Map message) async {
    var text = '';
    final input = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('追加到当前轮次'),
        content: TextField(
          maxLength: 1000,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(labelText: '补充指令'),
          onChanged: (s) => text = s.trim(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (text.isNotEmpty) Navigator.pop(context, text);
            },
            child: const Text('追加'),
          ),
        ],
      ),
    );
    if (input != null && mounted && connected)
      await update("${message['id']}/steer", {
        'id': const Uuid().v4(),
        'text': input,
      });
  }

  Future<void> review(Map request) async {
    if (request['question'] == 1) {
      final answer = await showDialog<String>(
        context: context,
        builder: (_) => QuestionDialog(request),
      );
      if (mounted && connected && answer != null)
        await update("${request['task']}/decision", {
          'key': request['key'],
          'allow': answer.isNotEmpty,
          if (answer.isNotEmpty) 'answer': answer,
        });
      return;
    }
    final details = request['details'] as String;
    var warning = '';
    try {
      final call = jsonDecode(details);
      if (call is Map && call['targetUnspecified'] == true) {
        warning = 'Agent 没有提供待读取的文件路径。无法确认目标时请拒绝。\n\n';
      }
    } on FormatException {
      // Older runners can provide a plain text approval description.
    }
    final allow = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text("${request['machine']} · ${request['agent']} 请求执行工具"),
        content: SingleChildScrollView(
          child: SelectableText("会话 ${request['thread']}\n\n$warning$details"),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('拒绝'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('仅允许本次'),
          ),
        ],
      ),
    );
    if (mounted && allow != null)
      await update("${request['task']}/decision", {
        'key': request['key'],
        'allow': allow,
      });
  }

  final outputTail = GlobalKey();
  Map? receipt;
  String? readPrefix;
  final acknowledging = <String>{};

  Future<void> replayReads() async {
    final prefs = preferences;
    final prefix = readPrefix;
    if (prefs == null || prefix == null) return;
    for (final key
        in prefs.getKeys().where((k) => k.startsWith(prefix)).take(8)) {
      if (!mounted || !connected || prefix != readPrefix) return;
      final id = key.substring(prefix.length);
      final entry = prefs.getStringList(key);
      if (entry == null || (entry.length != 2 && entry.length != 3)) continue;
      final version = int.tryParse(entry.first);
      final revision = int.tryParse(entry[1]);
      if (version != null && revision != null) {
        await markRead(id, version, revision, automatic: true, replay: entry);
      }
    }
  }

  Future<bool> markRead(
    String id,
    int version,
    int? revision, {
    bool automatic = false,
    bool batch = false,
    List<String>? replay,
  }) async {
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) return false;
    final prefix = readPrefix;
    final key = '$prefix$id';
    final prefs = prefix == null ? null : preferences;
    if (automatic && !acknowledging.add(key)) return false;
    final uri = endpoint('fleet').resolve('/api/sessions/$id/read-state');
    final auth = headers;
    try {
      final operation = replay ?? ['$version', '$revision', const Uuid().v4()];
      if (automatic && replay == null && prefs != null) {
        try {
          await prefs.setStringList(key, operation);
        } catch (_) {}
      }
      if (!mounted || !connected || prefix != readPrefix) return false;
      final response = await client
          .put(
            uri,
            headers: auth,
            body: jsonEncode({
              'type': revision == null ? 'unread' : 'read',
              'expectedVersion': version,
              if (revision != null) 'readRevision': revision,
            }),
          )
          .timeout(const Duration(seconds: 8));
      if (automatic &&
          prefs != null &&
          [200, 400, 403, 404, 409].contains(response.statusCode) &&
          listEquals(prefs.getStringList(key), operation)) {
        try {
          await prefs.remove(key);
        } catch (_) {}
      }
      if (response.statusCode != 200) throw const FormatException();
      if (!batch &&
          replay == null &&
          mounted &&
          connected &&
          prefix == readPrefix)
        await refresh();
      return true;
    } catch (_) {
      if (!batch && !automatic && mounted && prefix == readPrefix)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已读状态更新失败，请刷新后重试')));
      return false;
    } finally {
      if (automatic) acknowledging.remove(key);
    }
  }

  Future<void> markPageRead() async {
    final scope = readPrefix;
    final observed = [
      for (final s in sessions)
        if (s['unread'] == 1 && s['readState'] != null)
          (
            s['thread'] as String,
            s['readState']['version'] as int,
            s['contentRevision'] as int,
          ),
    ];
    if (sending || observed.isEmpty || scope == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('将本页 ${observed.length} 个会话标为已读？'),
        content: const Text('只标记打开此对话框时的未读内容，之后的新消息仍保留未读。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('标为已读'),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        !connected ||
        sending ||
        readPrefix != scope)
      return;
    setState(() => sending = true);
    try {
      final results = await Future.wait([
        for (final (id, version, revision) in observed)
          markRead(id, version, revision, batch: true),
      ]);
      if (!mounted || !connected || readPrefix != scope) return;
      await refresh();
      if (mounted && readPrefix == scope && results.contains(false)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${results.where((ok) => !ok).length} 个会话更新失败，请刷新后重试',
            ),
          ),
        );
      }
    } finally {
      if (mounted && readPrefix == scope) setState(() => sending = false);
    }
  }

  void acknowledgeVisible(Duration _) {
    if (!mounted ||
        !connected ||
        selected == null ||
        scratch ||
        pages.isNotEmpty ||
        error != null ||
        receipt == null ||
        receipt!['manualUnread'] == true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        ModalRoute.of(context)?.isCurrent != true ||
        scaffold.currentState?.isDrawerOpen == true)
      return;
    final revision = receipt!['readThroughRevision'] as int;
    if (revision <= receipt!['readRevision']) return;
    final marker = outputTail.currentContext;
    if (marker == null) return;
    final scroll = Scrollable.of(marker);
    if (scroll.position.extentBefore > 1) return;
    final viewport = scroll.context.findRenderObject() as RenderBox;
    final box = marker.findRenderObject() as RenderBox;
    final y = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    if (!y.isFinite || y < 0 || y > viewport.size.height) return;
    markRead(selected!, receipt!['version'], revision, automatic: true);
  }

  Future<void> jobs(Map item) async {
    final path = "/api/sessions/${item['thread']}/jobs";
    final uri = endpoint('fleet').resolve(path);
    setState(() => sending = true);
    try {
      final response = await client
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) throw const FormatException();
      final entries =
          jsonDecode(utf8.decode(response.bodyBytes))['jobs'] as List;
      if (!mounted || !connected) return;
      final clear = await showDialog<Map>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('会话后台任务'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (entries.isEmpty) const Text('暂无后台任务'),
                  for (final job in entries)
                    ListTile(
                      title: Text(job['label']),
                      subtitle: Text(
                        [
                          job['stale'] == true
                              ? '心跳超时'
                              : switch (job['status']) {
                                  'completed' => '已完成',
                                  'failed' => '失败',
                                  _ => '运行中',
                                },
                          if (job['done'] != null) "已完成 ${job['done']}",
                          if (job['total'] != null) "共 ${job['total']}",
                          if (job['remaining'] != null)
                            "剩余 ${job['remaining']}",
                          if (job['detail'] != null) job['detail'],
                        ].join(' · '),
                      ),
                      trailing: job['stale'] == true
                          ? TextButton(
                              onPressed: () => Navigator.pop(context, job),
                              child: const Text('清除记录'),
                            )
                          : null,
                    ),
                  if (entries.any((job) => job['stale'] == true))
                    const Text('清除超时记录不会停止执行机上的进程。'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
      if (clear == null || !mounted || !connected) return;
      final result = await client
          .post(
            uri.resolve(
              "$path/${Uri.encodeComponent(clear['key'])}/clear-stale",
            ),
            headers: headers,
            body: jsonEncode({
              for (final field in ['startedAt', 'heartbeatAt', 'runId'])
                field: clear[field],
            }),
          )
          .timeout(const Duration(seconds: 8));
      if (result.statusCode != 200) throw const FormatException();
      if (mounted && connected) await refresh();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('后台任务可能已更新，请重新查看。')));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> exportSession(String id) async {
    final url = endpoint('fleet')
        .resolve('/api/sessions/${Uri.encodeComponent(id)}/export');
    final auth = headers;
    final scope = readPrefix;
    bool current() =>
        mounted &&
        connected &&
        scope == readPrefix &&
        auth['Authorization'] == headers['Authorization'];
    var force = false;
    try {
      while (current()) {
        final response = await client
            .get(force ? url.replace(query: 'force=true') : url, headers: auth)
            .timeout(const Duration(seconds: 60));
        if (!current()) return;
        if (response.statusCode == 413) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('会话超出 Hub 导出大小限制。')));
          return;
        }
        if (response.statusCode != 200) throw const FormatException();
        final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
        if (data['type'] == 'warning' && !force) {
          force =
              await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('导出大型会话？'),
                  content: Text("共 ${data['count']} 条消息，导出可能占用较多内存。"),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('继续导出'),
                    ),
                  ],
                ),
              ) ??
              false;
          if (!force) return;
          continue;
        }
        if (data['schemaVersion'] != 2 ||
            data['session']?['id'] != id ||
            data['messages'] is! List ||
            data['scratchlist'] is! List)
          throw const FormatException();
        final name =
            'funfleet-${id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}.json';
        final path = kIsWeb
            ? name
            : (await getSaveLocation(suggestedName: name))?.path;
        if (path == null || !current()) return;
        await XFile.fromData(
          response.bodyBytes,
          mimeType: 'application/json',
          name: name,
        ).saveTo(path);
        return;
      }
    } catch (_) {
      if (current())
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('会话导出失败，请检查 Hub 版本和保存位置。')),
        );
    }
  }

  Future<void> action(Map item, String op) async {
    if (op == 'reopen') {
      final scope = readPrefix;
      final auth = headers;
      final uri = endpoint(
        'fleet',
      ).resolve('/api/sessions/${Uri.encodeComponent(item['thread'])}/reopen');
      bool current() =>
          mounted &&
          connected &&
          scope == readPrefix &&
          headers['Authorization'] == auth['Authorization'] &&
          archived;
      setState(() => sending = true);
      try {
        final response = await client
            .post(uri, headers: auth, body: '{}')
            .timeout(const Duration(seconds: 8));
        if (!current()) return;
        if (response.statusCode != 200 ||
            jsonDecode(response.body)['sessionId'] != item['thread'])
          throw const FormatException();
        select(item);
        archived = false;
        filter = 'all';
        search = '';
        offset = 0;
        closeDrawer();
        await refresh();
      } catch (_) {
        if (current())
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('无法确认恢复结果，请刷新列表并检查原执行机是否在线。')),
          );
      } finally {
        if (mounted) setState(() => sending = false);
      }
      return;
    }
    if (op == 'git') {
      await sessionGit(item['thread']);
      return;
    }
    if (op == 'export') {
      await exportSession(item['thread']);
      return;
    }
    if (op == 'screen') {
      final scope = readPrefix;
      Uri terminalUri(int slot) => endpoint(
        "sessions/${item['thread']}/${slot == 1 ? 'screen' : 'screens/$slot'}",
      );
      Completer<void>? wake;
      var quickReads = 0;
      Stream<(TextSpan, String?, String?)> frames(Uri uri) async* {
        while (mounted && connected && scope == readPrefix) {
          try {
            final response = await client
                .get(uri, headers: headers)
                .timeout(const Duration(seconds: 5));
            if (!mounted || !connected || scope != readPrefix) return;
            if (response.statusCode == 404) {
              yield (
                const TextSpan(
                  text: '终端未共享或已停止。请在执行机使用 funfleet terminal 和 --share-tmux 主动共享。',
                ),
                null,
                null,
              );
              return;
            }
            if (response.statusCode != 200) throw const FormatException();
            final frame = jsonDecode(utf8.decode(response.bodyBytes));
            final size = switch (frame) {
              {'cols': int cols, 'rows': int rows} => '$cols × $rows',
              _ => null,
            };
            final text = frame['text'] as String;
            final runs = frame['runs'];
            Color? rgb(int? value) =>
                value == null ? null : Color(0xff000000 | value);
            final span = runs is List && runs.length <= 1024
                ? TextSpan(
                    children: [
                      for (final run in runs)
                        TextSpan(
                          text: run['text'] as String,
                          style: TextStyle(
                            color: rgb(run['fg']),
                            backgroundColor: rgb(run['bg']),
                            fontStyle: run['italic'] == true
                                ? FontStyle.italic
                                : null,
                            decoration: TextDecoration.combine([
                              if (run['underline'] == true)
                                TextDecoration.underline,
                              if (run['strike'] == true)
                                TextDecoration.lineThrough,
                            ]),
                            fontWeight: run['bold'] == true
                                ? FontWeight.bold
                                : null,
                          ),
                        ),
                    ],
                  )
                : TextSpan(text: text);
            yield (
              span.toPlainText() == text ? span : TextSpan(text: text),
              size,
              frame['readOnly'] == false ? frame['challenge'] as String? : null,
            );
          } catch (_) {
            yield (const TextSpan(text: '终端连接已断开'), null, null);
            return;
          }
          if (quickReads > 0) {
            quickReads--;
            await Future<void>.delayed(const Duration(milliseconds: 100));
          } else {
            final idle = wake = Completer<void>();
            await idle.future.timeout(
              const Duration(seconds: 1),
              onTimeout: () {},
            );
            if (identical(wake, idle)) wake = null;
          }
        }
      }

      var slot = 1;
      var stream = frames(terminalUri(slot));
      await showDialog<void>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) {
            final uri = terminalUri(slot);
            return AlertDialog(
              title: Row(
                children: [
                  Expanded(
                    child: Text(
                      "共享终端 · ${item['machine']}",
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  DropdownButton<int>(
                    value: slot,
                    items: [
                      for (var number = 1; number <= 4; number++)
                        DropdownMenuItem(
                          value: number,
                          child: Text('终端 $number'),
                        ),
                    ],
                    onChanged: (next) {
                      if (next == null || next == slot) return;
                      update(() {
                        slot = next;
                        stream = frames(terminalUri(slot));
                      });
                    },
                  ),
                ],
              ),
              content: SizedBox(
                width: 800,
                height: 480,
                child: StreamBuilder<(TextSpan, String?, String?)>(
                  key: ValueKey(slot),
                  stream: stream,
                  builder: (context, snapshot) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (snapshot.data?.$2 case final size?) Text(size),
                      Expanded(
                        child: Container(
                          width: double.infinity,
                          decoration: BoxDecoration(
                            color: panel,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          padding: const EdgeInsets.all(12),
                          child: SingleChildScrollView(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: SelectableText.rich(
                                snapshot.data?.$1 ??
                                    const TextSpan(text: '正在连接…'),
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 13,
                                  height: 1.45,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (snapshot.data?.$3 case final challenge?)
                        Flexible(
                          child: SingleChildScrollView(
                            child: TerminalInput(
                              challenge: challenge,
                              send: (code, nonce, input) async {
                                if (!mounted ||
                                    !connected ||
                                    scope != readPrefix ||
                                    !context.mounted ||
                                    snapshot.data?.$3 != nonce)
                                  return false;
                                try {
                                  final request =
                                      http.Request(
                                          'POST',
                                          uri.replace(
                                            path: '${uri.path}/input',
                                          ),
                                        )
                                        ..followRedirects = false
                                        ..headers.addAll(headers)
                                        ..body = jsonEncode({
                                          'code': code,
                                          'challenge': nonce,
                                          'input': input,
                                        });
                                  final response = await client
                                      .send(request)
                                      .then(http.Response.fromStream)
                                      .timeout(const Duration(seconds: 5));
                                  final queued =
                                      response.statusCode == 200 &&
                                      jsonDecode(response.body)['queued'] ==
                                          true;
                                  if (queued &&
                                      context.mounted &&
                                      terminalUri(slot) == uri) {
                                    quickReads = 3;
                                    if (wake?.isCompleted == false)
                                      wake!.complete();
                                  }
                                  return queued;
                                } catch (_) {
                                  return false;
                                }
                              },
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('关闭'),
                ),
              ],
            );
          },
        ),
      );
      return;
    }
    if (op == 'jobs') return jobs(item);
    if (op == 'child') {
      setState(() {
        select();
        parent = item['thread'];
        machine = item['machine'];
        workspaceName = item['workspace'];
        agent = item['agent'];
      });
      closeDrawer();
      return;
    }
    if (op == 'dissolve') {
      final path = "sessions/${item['thread']}/dissolve";
      setState(() => sending = true);
      try {
        final response = await client
            .get(endpoint(path), headers: headers)
            .timeout(const Duration(seconds: 8));
        if (response.statusCode != 200) throw const FormatException();
        final impact = jsonDecode(response.body) as Map;
        final rows = impact['sessions'] as List;
        final count = rows.expand((row) => row['tasks'] as List).length;
        if (!mounted || !connected) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('解散会话组？'),
            content: Text(
              '将归档「${item["title"]}」组内的 ${rows.length} 个会话，并停止 $count 个排队或运行中的任务。执行机可能延迟停止，历史记录会保留。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('解散并归档'),
              ),
            ],
          ),
        );
        if (confirmed == true && mounted && connected) {
          final result = await client
              .post(endpoint(path), headers: headers, body: jsonEncode(impact))
              .timeout(const Duration(seconds: 8));
          if (result.statusCode != 200) throw const FormatException();
          if (mounted && connected) {
            if (rows.any((row) => row['id'] == selected)) select();
            await refresh();
          }
        }
      } catch (_) {
        if (mounted)
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('无法确认解散结果，请刷新后检查组内任务。')));
      } finally {
        if (mounted) setState(() => sending = false);
      }
      return;
    }
    if (op == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('永久删除已归档会话？'),
          content: Text('将从 Hub 删除「${item["title"]}」的全部消息。执行机上的原生记录会保留。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('永久删除'),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted)
        await update(item['thread'], {}, remove: true);
      return;
    }
    if (op.startsWith('pin:')) {
      return update('${item['thread']}/pin', {
        'mode': op.substring(4),
      }, pin: true);
    }
    if (op == 'pr') {
      final refs = item['metadata']['externalRefs'] as List;
      final previous =
          refs.where((v) => v['role'] == 'primary').firstOrNull?['url']
              as String?;
      final uri = endpoint('fleet').resolve(
        '/api/sessions/${Uri.encodeComponent(item['thread'])}/external-refs/primary',
      );
      final auth = headers;
      final scope = readPrefix;
      bool current() =>
          mounted &&
          connected &&
          scope == readPrefix &&
          headers['Authorization'] == auth['Authorization'];
      final value = await editLabel(
        'GitHub PR 链接或 owner/repo#编号（留空解除）',
        previous ?? '',
        512,
      );
      if (value == null || value == (previous ?? '') || !current()) return;
      var error = '保存失败，请检查 PR 格式和 Hub 关联设置。';
      try {
        final response = await client
            .put(
              uri,
              headers: auth,
              body: jsonEncode({
                'expected': previous,
                'input': value.isEmpty ? null : value,
              }),
            )
            .timeout(const Duration(seconds: 15));
        if (!current()) return;
        if (response.statusCode == 200) {
          await refresh();
          return;
        }
        if (response.statusCode == 409) {
          error = 'PR 关联已变化，请刷新后重试。';
        }
      } catch (_) {}
      if (current())
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    if (op == 'summary') {
      return patchLabel(
        '/api/sessions/${Uri.encodeComponent(item['thread'])}/summary',
        'text',
        '会话摘要',
        item['metadata']?['summary']?['text'] ?? '',
        255,
      );
    }
    if (op == 'default-model' || op == 'default-effort') {
      final scope = readPrefix;
      final token = headers['Authorization'];
      final defaults = item['sessionDefaults'];
      final codex = item['agent'] == 'codex';
      final reasoningField =
          codex || item['agent'] == 'opencode' || item['agent'] == 'dsh';
      final piLevels = item['agent'] == 'pi'
          ? modelLevels[(
                  item['machine'] as String,
                  'pi',
                  defaults['model'] as String? ?? '',
                )] ??
                const ['', 'off', 'minimal', 'low', 'medium', 'high']
          : null;
      final isModel = op == 'default-model';
      final value = isModel
          ? await editLabel('会话默认模型 ID（留空清除）', defaults['model'] ?? '', 100)
          : await showDialog<String>(
              context: context,
              builder: (context) => SimpleDialog(
                title: const Text('会话默认推理强度'),
                children: [
                  for (final level
                      in piLevels ??
                          ['', 'low', 'medium', 'high', if (codex) 'xhigh'])
                    ListTile(
                      title: Text(level.isEmpty ? '跟随 Agent 默认值' : level),
                      trailing: (defaults['effort'] ?? '') == level
                          ? const Icon(Icons.check)
                          : null,
                      onTap: () => Navigator.pop(context, level),
                    ),
                ],
              ),
            );
      if (value == null ||
          !mounted ||
          !connected ||
          scope != readPrefix ||
          token != headers['Authorization'])
        return;
      final route = isModel
          ? 'model'
          : reasoningField
          ? 'model-reasoning-effort'
          : 'effort';
      final field = isModel
          ? 'model'
          : reasoningField
          ? 'modelReasoningEffort'
          : 'effort';
      return update("${Uri.encodeComponent(item['thread'])}/$route", {
        field: value.isEmpty ? null : value,
      }, sessionSetting: true);
    }
    if (op == 'copilot-agent-mode') {
      return update(
        "${Uri.encodeComponent(item['thread'])}/copilot-agent-mode",
        {'mode': item['copilotAgentMode'] == 'plan' ? 'interactive' : 'plan'},
      );
    }
    if (op == 'codex-mode') {
      return update(
        "${Uri.encodeComponent(item['thread'])}/collaboration-mode",
        {'mode': item['collaborationMode'] == 'plan' ? 'default' : 'plan'},
      );
    }
    if (op == 'permission-mode') {
      return update("${Uri.encodeComponent(item['thread'])}/permission-mode", {
        'mode': item['permissionMode'] == 'plan' ? 'default' : 'plan',
      });
    }
    if (op == 'translate') {
      final enabled = item['metadata']?['translateInput'] ?? translateDefault;
      if (!enabled) {
        final agreed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('启用英文翻译？'),
            content: const Text('此会话后续普通文字会发送至 Hub 配置的翻译服务，可能产生费用。失败时使用原文。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('启用'),
              ),
            ],
          ),
        );
        if (agreed != true || !mounted || !connected) return;
      }
      return update(item['thread'], {'translateInput': !enabled});
    }
    if (op == 'titleLocked' || op == 'keepTitleLocked') {
      return update(item['thread'], {
        'titleLocked':
            op == 'keepTitleLocked' || item['metadata']?['titleLocked'] != true,
      });
    }
    if (op == 'unread' && item['readState'] != null) {
      await markRead(
        item['thread'],
        item['readState']['version'],
        item['unread'] == 1 ? item['contentRevision'] : null,
      );
      return;
    }
    if (op != 'title' && op != 'suggest') {
      return update(item['thread'], {op: item[op] != 1});
    }
    final session = readPrefix;
    String title = item['title'];
    if (op == 'suggest') {
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('生成标题建议？'),
          content: const Text(
            '将最近已完成的对话文本（最多 16000 字符）发给 Hub 配置的标题模型，可能包含敏感信息并产生费用。保存前可修改建议。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('生成'),
            ),
          ],
        ),
      );
      if (approved != true || !mounted || !connected || session != readPrefix)
        return;
      try {
        final uri = endpoint('fleet').resolve(
          "/api/sessions/${Uri.encodeComponent(item['thread'])}/title-suggestion",
        );
        final response = await client
            .post(uri, headers: headers)
            .timeout(const Duration(seconds: 12));
        if (!mounted || !connected || session != readPrefix) return;
        if (response.statusCode != 200) {
          final message = switch (response.statusCode) {
            422 => '还没有可用于生成标题的已完成对话。',
            429 => '正在生成标题或请求过于频繁，请稍后再试。',
            _ => '标题服务不可用，请稍后再试。',
          };
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(message)));
          return;
        }
        title = jsonDecode(utf8.decode(response.bodyBytes))['title'] as String;
      } catch (_) {
        if (mounted && connected && session == readPrefix)
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('生成标题失败，请稍后再试。')));
        return;
      }
    }
    final result = await editLabel('重命名会话', title, 120);
    if (mounted &&
        connected &&
        session == readPrefix &&
        result != null &&
        result.isNotEmpty)
      await update(item['thread'], {'title': result});
  }

  Future<String?> editLabel(String heading, String title, int limit) {
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(heading),
        content: TextFormField(
          initialValue: title,
          autofocus: true,
          maxLength: limit,
          onChanged: (value) => title = value,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, title.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  Future<void> acknowledgeBlocker(Map item) async {
    final scope = readPrefix;
    final auth = headers;
    final stamp = item['blocker']['at'];
    final uri = endpoint('fleet').resolve(
      '/api/sessions/${Uri.encodeComponent(item['thread'])}/blocked-ack',
    );
    bool current() =>
        mounted &&
        connected &&
        scope == readPrefix &&
        headers['Authorization'] == auth['Authorization'];
    final reason = await editLabel('填写确认原因（仅隐藏本次提醒，不批准工具调用）', '', 500);
    if (reason == null || reason.isEmpty || !current()) return;
    try {
      final response = await client
          .put(
            uri,
            headers: auth,
            body: jsonEncode({
              'reason': reason,
              'observedAt': stamp,
              'observedKey': 'notify:$stamp',
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) throw const FormatException();
    } catch (_) {
      if (current())
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('未能确认提醒，请检查连接或查看最新状态。')));
    }
    if (current()) await refresh();
  }

  Future<void> restartRunner(String name) async {
    final auth = headers;
    final scope = readPrefix;
    final uri = endpoint('fleet')
        .resolve('/api/machines/${Uri.encodeComponent(name)}/restart-runner');
    bool current() =>
        mounted &&
        connected &&
        scope == readPrefix &&
        headers['Authorization'] == auth['Authorization'];
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('重启 $name 的 Runner？'),
        content: const Text('空闲进程将退出，需由外部进程管理器重新启动。未配置自动拉起时，执行机会离线。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('请求重启'),
          ),
        ],
      ),
    );
    if (confirm != true || !current()) return;
    var message = '无法确认重启请求，请先检查执行机状态。';
    try {
      final response = await client
          .post(uri, headers: auth, body: '{}')
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        message = '已请求重启，请确认执行机重新上线。';
      } else if (response.statusCode == 409) {
        message = '执行机有进行中的任务，暂不能重启。';
      }
    } catch (_) {
      // A lost reply does not imply the restart was rejected.
    }
    if (current())
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> renameMachine(Map item) => patchLabel(
    '/api/machines/${Uri.encodeComponent(item['name'])}',
    'displayName',
    '机器显示名（留空恢复原名）',
    item['displayName'] ?? '',
    64,
  );

  Future<void> patchLabel(
    String path,
    String field,
    String heading,
    String value,
    int limit,
  ) async {
    final auth = headers;
    final scope = readPrefix;
    final uri = endpoint('fleet').resolve(path);
    bool current() =>
        mounted &&
        connected &&
        scope == readPrefix &&
        headers['Authorization'] == auth['Authorization'];
    final label = await editLabel(heading, value, limit);
    if (label == null || !current() || field == 'text' && label.isEmpty) return;
    try {
      final response = await client
          .patch(uri, headers: auth, body: jsonEncode({field: label}))
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) throw const FormatException();
      if (current()) await refresh();
    } catch (_) {
      if (current())
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(field == 'text' ? '会话摘要保存失败。' : '机器显示名保存失败。')),
        );
    }
  }

  Future<void> schedule() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      initialDate: now,
    );
    if (!mounted || date == null) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.now(),
    );
    if (!mounted || time == null) return;
    final when = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );
    if (!when.isAfter(DateTime.now())) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请选择未来时间')));
      return;
    }
    setState(() => scheduled = when);
  }

  static const preset = String.fromEnvironment('HUB_URL');
  final server = TextEditingController();
  String get base => widget.session != null
      ? ''
      : kIsWeb
      ? preset
      : server.text.trim();
  bool get validServer {
    if (kIsWeb) return true;
    final uri = Uri.tryParse(base);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        (uri.path.isEmpty || uri.path == '/');
  }

  Uri endpoint(String path) => Uri.parse(
    base.isEmpty
        ? Uri.base.hasAuthority && Uri.base.scheme.startsWith('http')
              ? Uri.base.origin
              : 'http://127.0.0.1:7310'
        : base,
  ).resolve('/api/v1/$path');
  Map<String, String> get authHeaders => {
    if (widget.session != null)
      'X-FunFleet-Session': widget.session!
    else
      'Authorization': 'Bearer $bearer',
  };
  Map<String, String> get headers => {
    ...authHeaders,
    'Content-Type': 'application/json',
  };

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    linkSubscription?.cancel();
    shareSubscription?.cancel();
    disconnect();
    client.close();
    server.dispose();
    token.dispose();
    composerFocus.dispose();
    prompt.dispose();
    super.dispose();
  }

  bool get allowPasskey =>
      widget.session == null && kIsWeb && preset.isEmpty && passkeysSupported;
  bool viaPasskey = false, popupPasskey = false;
  String? passkeySession;
  String? telegram, telegramId;
  bool viaTelegram = false;
  bool cloudflare = false, owner = false;
  bool titleSuggestionAvailable = false;
  bool translationAvailable = false, translateDefault = false;
  String? bearer, pairedOrigin;
  DateTime? renewAt;
  Future<bool> exchange() async {
    pairedOrigin = null;
    final pairing =
        !viaPasskey &&
        !viaTelegram &&
        !cloudflare &&
        isPairingCode(token.text.trim());
    if (viaPasskey && connected && passkeySession == null) return false;
    if (viaPasskey && !connected) {
      try {
        final result = await passkey(
          client,
          endpoint('fleet'),
          popup: popupPasskey,
        );
        if (!mounted) return false;
        bearer = result['token'] as String;
        passkeySession = result['passkeySession'] as String?;
        renewAt = DateTime.now().add(const Duration(hours: 3, minutes: 58));
        return true;
      } catch (_) {
        viaPasskey = false;
        throw const LoginException('通行密钥操作取消或 Hub 未配置');
      }
    }
    final binding = viaTelegram && telegramId != null;
    final request =
        http.Request(
            'POST',
            endpoint('fleet').resolve(binding ? '/api/bind' : '/api/auth'),
          )
          ..followRedirects = false
          ..headers['Content-Type'] = 'application/json'
          ..body = jsonEncode(
            viaPasskey
                ? {'passkeySession': passkeySession}
                : viaTelegram
                ? {
                    'initData': telegram,
                    if (binding) 'accessToken': token.text.trim(),
                  }
                : cloudflare
                ? {'cloudflareAccess': true}
                : pairing
                ? {'pairingCode': token.text.trim()}
                : {'accessToken': token.text.trim()},
          );
    final response = await client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 8));
    if (!mounted) return false;
    if (viaTelegram && response.statusCode != 200) {
      if (!binding && response.statusCode == 401 && response.body.isNotEmpty) {
        final result = jsonDecode(response.body);
        if (result['error'] == 'not_bound' && result['telegramId'] is int) {
          telegramId = result['telegramId'].toString();
          token.clear();
          throw const LoginException('请核对 Telegram ID 后手动绑定');
        }
      }
      throw LoginException(switch (response.statusCode) {
        503 => 'Hub 尚未启用 Telegram',
        409 => '该 Telegram 身份已绑定其他空间',
        _ => binding ? '绑定失败，请检查令牌或重新打开小程序' : 'Telegram 登录失效，请重新打开小程序',
      });
    }
    if (response.statusCode == 401 || response.statusCode == 403) return false;
    if (response.statusCode != 200) throw const FormatException();
    final result = jsonDecode(response.body)['token'] as String;
    if (result.isEmpty) throw const FormatException();
    if (viaTelegram) {
      token.clear();
      telegramId = null;
    }
    if (pairing) {
      pairedOrigin = request.url.origin;
      token.clear();
    }
    bearer = result;
    renewAt = DateTime.now().add(
      pairing
          ? const Duration(hours: 4)
          : const Duration(hours: 3, minutes: 58),
    );
    return true;
  }

  Future<void> refresh() async {
    if (!validServer) {
      setState(() => error = '请填写可信 Hub 的 HTTPS 地址，不含路径、参数或凭据');
      return;
    }
    if (refreshing) {
      reload = true;
      return;
    }
    final uri = snapshot;
    final revision = pendingEvent;
    setState(() => refreshing = true);
    try {
      final paired =
          pairedOrigin == uri.origin &&
          token.text.isEmpty &&
          !viaTelegram &&
          !viaPasskey &&
          !cloudflare;
      final expired = renewAt == null || !DateTime.now().isBefore(renewAt!);
      if (paired && expired) {
        logout('配对会话已过期，请重新配对');
        return;
      }
      final renew =
          widget.session == null && !paired && (!connected || expired);
      if (renew && !await exchange()) {
        logout('访问令牌无效');
        return;
      }
      Future<http.Response> load() =>
          client.get(uri, headers: headers).timeout(const Duration(seconds: 8));
      var response = await load();
      if (!mounted) return;
      if (response.statusCode == 401 &&
          widget.session == null &&
          !paired &&
          !renew &&
          await exchange()) {
        response = await load();
      }
      if (!mounted) return;
      if (response.statusCode == 401) {
        logout(widget.session == null ? '访问令牌无效' : '登录已失效，请重新登录。');
        return;
      }
      if (response.statusCode != 200) throw const FormatException();
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (uri != snapshot) return;
      maxInlineBytes = inlineLimit(data['maxInlineBytes']);
      draftUploads = data['draftUploads'] == true;
      final uploadLimit = data['maxUploadBytes'];
      maxUploadBytes = uploadLimit is int
          ? uploadLimit.clamp(maxInlineBytes, 50 * 1048576).toInt()
          : maxInlineBytes;
      final scope = data['readScope'];
      readPrefix = scope is String ? 'read:${uri.origin}:$scope:' : null;
      owner = data['owner'] == true;
      writesEnabled = data['writesEnabled'] == true;
      transcriptionProviders =
          data['transcriptionProviders'] as List? ?? const [];
      titleSuggestionAvailable = data['titleSuggestionAvailable'] == true;
      translationAvailable = data['translationAvailable'] == true;
      translateDefault = data['translateInputByDefault'] == true;
      if (selected != null && data.containsKey('worktree')) {
        worktree = data['worktree'];
      }
      fastThread = data['serviceTier'] == 'fast'
          ? uri.queryParameters['thread']
          : null;
      desktopView = data['desktopView'] == true;
      terminalControlled = data['terminalControlled'] == true;
      final pending = data['approvals'] as List? ?? [];
      if (notify && connected) {
        final (requests, finished, blockers) = activityChanges(
          approvals,
          pending,
          sessions,
          data['sessions'],
        );
        if (requests + finished + blockers > 0)
          notifyActivity(requests, finished, blockers);
      }
      approvals = pending;
      notes = data['notes'] ?? [];
      messages = data['messages'];
      receipt = data['page'];
      if (receipt != null)
        WidgetsBinding.instance.addPostFrameCallback(acknowledgeVisible);
      machines = data['machines'];
      sessions = data['sessions'];
      if (!canViewWrites) showWrites = false;
      if (!connected) {
        connected = true;
        machine = null;
        agent = null;
        selected = null;
        final target = telegram == null ? null : takeTelegramThread();
        if (viaTelegram && target != null) unawaited(openExactThread(target));
        listen();
        timer = Timer.periodic(const Duration(seconds: 3), (tick) {
          if ((!background || notify) && (!live || tick.tick % 5 == 0))
            refresh();
        });
      }
      unawaited(replayReads());
      final online = machines.where((m) => m['online'] == 1).toList();
      if (machine == null && online.isNotEmpty) {
        machine = online.first['name'];
      }
      final choices = agents;
      if (agent == null && choices.isNotEmpty) agent = choices.first;

      // Commit only the revision observed before this successful snapshot request.
      if (revision != null) {
        eventId = revision;
        if (pendingEvent == revision) pendingEvent = null;
      }
      error = null;
    } on LoginException catch (e) {
      if (connected) {
        logout(e.message);
      } else {
        error = e.message;
      }
    } catch (_) {
      error = '无法连接 Hub，请检查网络与服务状态';
    } finally {
      if (mounted) {
        setState(() => refreshing = false);
        if (reload) {
          reload = false;
          refresh();
        }
      }
    }
  }

  List get agents =>
      machines
          .where((m) => m['name'] == machine && m['online'] == 1)
          .firstOrNull?['agents'] ??
      [];

  static const commands = [
    '/new',
    '/help',
    '/status',
    '/model',
    '/effort',
    '/reasoning',
    '/fast',
    '/plan',
    '/default',
    '/execute',
    '/permissions',
    '/permission',
  ];
  static const localOnly = [
    '/compat',
    '/diff',
    '/init',
    '/login',
    '/logout',
    '/mcp',

    '/prompts',
    '/quit',
    '/redo',
    '/review',
    '/undo',
  ];

  bool handleCodexCommand() {
    if (agent != 'codex' || !prompt.text.trimLeft().startsWith('/'))
      return false;
    final parts = prompt.text.trim().split(RegExp(r'\s+'));
    final command = parts.first.toLowerCase();
    final arg = parts.skip(1).join(' ');
    if (!commands.contains(command) && !localOnly.contains(command))
      return false;
    String? warning;
    if (command == '/new') {
      if (arg.isNotEmpty || files.isNotEmpty || scheduled != null) {
        warning = '请单独使用 /new，不要带参数、定时或附件。';
      } else {
        prompt.clear();
        startSession();
        return true;
      }
    } else if (localOnly.contains(command)) {
      warning = '$command 需要在本机 Codex 终端运行，或改用自然语言说明任务。';
    } else if (files.isNotEmpty || scheduled != null) {
      warning = '设置命令不能带附件或定时发送。';
    } else if (command == '/model' && arg.isNotEmpty) {
      if (arg == 'auto') {
        model = '';
      } else if (RegExp(r'^[A-Za-z0-9._:][A-Za-z0-9._:-]{0,99}$')
          .hasMatch(arg)) {
        model = arg;
      } else {
        warning = '请输入有效的模型 ID 或 auto。';
      }
      if (warning == null && !effortLevels.contains(effort)) effort = '';
    } else if ((command == '/effort' || command == '/reasoning') &&
        arg.isNotEmpty) {
      if (['auto', 'default', ...effortLevels].contains(arg)) {
        effort = ['auto', 'default'].contains(arg) ? '' : arg;
      } else {
        warning = "推理强度支持 ${effortLevels.skip(1).join('、')} 或 default。";
      }
    } else if (command == '/permissions' || command == '/permission') {
      if (arg == 'read-only' || arg == 'default') {
        peerWrites = false;
      } else if (arg.isNotEmpty) {
        warning = 'FunFleet 仅支持 default 和 read-only，无法提高沙箱权限。';
      }
    } else if (command == '/default' || command == '/execute') {
      if (arg.isEmpty) {
        planMode = false;
      } else {
        warning = '$command 不接受参数';
      }
    } else if (command == '/plan' && arg != 'status') {
      if (!['', 'on', 'off'].contains(arg)) {
        warning = '用法 /plan on、off 或 status';
      } else if (!canPlan && arg != 'off') {
        warning = '当前执行机未启用 Codex 计划模式。';
      } else {
        planMode = arg != 'off';
        if (planMode) peerWrites = false;
      }
    } else if (command == '/fast' && arg != 'status') {
      if (!['', 'on', 'off'].contains(arg)) {
        warning = '用法 /fast on、off 或 status';
      } else if (selected != null && selected == fastThread && arg == 'off') {
        warning = '请点击会话快速模式提示，切换到标准模式。';
      } else if (modelCatalog == null && arg != 'off') {
        warning = '当前执行机未启用 Codex 快速模式。';
      } else {
        fast = arg != 'off';
      }
    } else if ((command == '/help' || command == '/status') && arg.isNotEmpty) {
      warning = '$command 不接受参数';
    }
    if (warning == null) setState(prompt.clear);
    final info = command == '/help'
        ? commands.join(' · ')
        : command == '/permissions' || command == '/permission'
        ? "Codex 文件沙箱只读 · 本轮协作写入${peerWrites ? '已开启' : '已关闭'}"
        : "Codex · ${model.isEmpty ? '自动' : model} · 推理 ${effort.isEmpty ? '默认' : effort} · ${selected != null && selected == fastThread
              ? '会话快速（可能额外计费）'
              : fast
              ? '本轮快速（可能额外计费）'
              : '标准'}${planMode ? ' · 本轮计划模式' : ''}";
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(warning ?? info)));
    return true;
  }

  Future<void> send() async {
    if (handleCodexCommand()) return;
    if (prompt.text.trim().isEmpty && files.isEmpty) return;
    final body = {
      'machine': machine,
      'workspace': workspaceName,
      'agent': agent,
      if (parent != null) 'parentSessionId': parent,
      'prompt': prompt.text.trim().isEmpty ? '请查看附件' : prompt.text.trim(),
      if (fast) 'fast': true,
      if (planMode) 'planMode': true,
      if (peerWrites) 'allowPeerWrites': true,
      if (denyTools) 'denyToolRequests': true,
      if (selected == null && worktree != null) 'worktreeName': worktree,
      if (model.isNotEmpty) 'model': model,
      if (effort.isNotEmpty) 'effort': effort,
      if (selected != null) 'thread': selected,
      if (scheduled != null)
        'scheduled': scheduled!.millisecondsSinceEpoch ~/ 1000,
    };
    // Keep references to the encoded files instead of copying them into a large JSON string.
    final signature = [
      jsonEncode(body),
      for (final file in files) ...[
        file['name']!,
        file['mime']!,
        file['data']!,
      ],
    ];
    if (!listEquals(retryBody, signature)) {
      retryBody = signature;
      retryKey = const Uuid().v4();
    }
    final thread = selected;
    final scope = readPrefix;
    final target = endpoint('sessions');
    final auth = headers;
    final key = retryKey;
    final pending = [...files];
    bool current() =>
        mounted &&
        connected &&
        selected == thread &&
        scope == readPrefix &&
        target == endpoint('sessions') &&
        headers['Authorization'] == auth['Authorization'] &&
        listEquals(files, pending);
    setState(() => sending = true);
    try {
      Future<void> submit(List<Map<String, dynamic>> staged) async {
        if (staged.isNotEmpty) {
          body['uploads'] = staged;
        } else if (pending.isNotEmpty) {
          body['files'] = pending;
        }
        final res = await client
            .post(target, headers: auth, body: jsonEncode({...body, 'id': key}))
            .timeout(const Duration(seconds: 30));
        if (res.statusCode != 200) throw const FormatException();
      }

      final size = pending.fold<int>(
        0,
        (n, f) => n + attachmentSize(f['data']!),
      );
      if (size > maxInlineBytes) {
        if (key == null || size > fileLimit) throw const FormatException();
        await withStagedFiles(
          client,
          target.resolve('/api/sessions/${thread ?? 'draft-$key'}/'),
          auth,
          pending,
          current,
          submit,
        );
      } else {
        await submit([]);
      }
      if (!mounted || !current()) return;
      fast = false;
      peerWrites = false;
      planMode = false;
      denyTools = false;
      selected ??= retryKey;
      parent = null;
      files.clear();
      pages.clear();
      scheduled = null;
      archived = false;
      offset = 0;
      filter = 'all';
      search = '';
      retryBody = null;
      prompt.clear();
      await refresh();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未确认提交，请检查机器状态与输入长度。原样重试不会重复执行。')),
        );
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> pastePairing() async {
    ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } on PlatformException {
      if (mounted) setState(() => error = '无法读取剪贴板，请手动填写地址和令牌');
      return;
    }
    fillPairing(data?.text ?? '');
  }

  void fillPairing(String raw) {
    if (!mounted || connected || refreshing) return;
    final pair = pairingLink(raw);
    if (pair == null) {
      setState(() => error = '配对链接无效，请核对 HTTPS 地址与配对码');
      return;
    }
    setState(() {
      server.text = pair.origin;
      token.text = pair.code;
      cloudflare = viaTelegram = viaPasskey = false;
      error = null;
    });
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('请核对 Hub 地址，确认可信后再连接。')));
  }

  Widget login() => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 384),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Center(child: FleetMark(size: 42)),
            const SizedBox(height: 20),
            const Text(
              'FunFleet',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            const Text(
              '连接 Hub，管理你的开发会话',
              textAlign: TextAlign.center,
              style: TextStyle(color: muted),
            ),
            const SizedBox(height: 30),
            if (!kIsWeb) ...[
              if ([
                TargetPlatform.android,
                TargetPlatform.iOS,
              ].contains(defaultTargetPlatform))
                TextButton.icon(
                  onPressed: refreshing
                      ? null
                      : () async {
                          final text = await scanPairing(context);
                          if (text != null) fillPairing(text);
                        },
                  icon: const Icon(Icons.qr_code_scanner),
                  label: const Text('扫描配对二维码'),
                ),
              TextField(
                controller: server,
                onChanged: (_) {
                  token.clear();
                  bearer = null;
                  pairedOrigin = null;
                  renewAt = null;
                  cloudflare = viaPasskey = viaTelegram = false;
                },
                enabled: !refreshing,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: InputDecoration(
                  suffixIcon: IconButton(
                    onPressed: refreshing ? null : pastePairing,
                    icon: const Icon(Icons.content_paste),
                    tooltip: '粘贴配对链接',
                  ),
                  labelText: 'Hub 地址',
                  hintText: 'https://hub.example.com',
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (incoming != null || incomingFile != null)
              TextButton.icon(
                onPressed: () => setState(() {
                  incoming = null;
                  incomingFile = null;
                }),
                icon: const Icon(Icons.close),
                label: const Text('已收到分享，连接后可预览。点击忽略'),
              ),
            TextField(
              controller: token,
              obscureText: true,
              enabled: !refreshing,
              decoration: InputDecoration(
                labelText: 'Hub 访问令牌',
                errorText: error,
              ),
              onChanged: (_) => cloudflare = false,
              onSubmitted: (_) {
                viaTelegram = viaPasskey = false;
                refresh();
              },
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: refreshing
                  ? null
                  : () {
                      cloudflare = viaTelegram = viaPasskey = false;
                      refresh();
                    },
              child: Text(refreshing ? '连接中…' : '连接 Hub'),
            ),
            if (allowPasskey)
              for (final popup in [false, true])
                TextButton(
                  onPressed: refreshing
                      ? null
                      : () {
                          viaTelegram = cloudflare = false;
                          token.clear();
                          viaPasskey = true;
                          popupPasskey = popup;
                          refresh();
                        },
                  child: Text(popup ? '在弹窗中使用通行密钥登录' : '使用通行密钥登录'),
                ),
            if (telegram != null) ...[
              if (telegramId != null)
                Text(
                  '将允许 Telegram ID $telegramId 访问该空间。仅在 ID 属于你且从可信机器人打开时绑定。',
                ),
              TextButton(
                onPressed: refreshing
                    ? null
                    : () {
                        cloudflare = viaPasskey = false;
                        viaTelegram = true;
                        refresh();
                      },
                child: Text(
                  telegramId == null
                      ? '使用 Telegram 登录'
                      : '确认绑定 Telegram ID $telegramId',
                ),
              ),
            ],
            if (kIsWeb && preset.isEmpty)
              TextButton(
                onPressed: refreshing
                    ? null
                    : () {
                        viaTelegram = viaPasskey = false;
                        cloudflare = true;
                        token.clear();
                        refresh();
                      },
                child: const Text('使用 Cloudflare Access 登录'),
              ),
          ],
        ),
      ),
    ),
  );

  String toolParents(List tools, Map tool) {
    final seen = {tool['id']};
    final names = <String>[];
    var parent = tool['parentId'];
    while (parent != null && seen.add(parent)) {
      final row = tools.where((item) => item['id'] == parent).firstOrNull;
      names.add(row?['title'] ?? parent);
      parent = row?['parentId'];
    }
    return names.reversed.join(' › ');
  }

  Future<void> sessionGit(String id) async {
    final scope = readPrefix;
    bool current() => mounted && connected && scope == readPrefix;
    final folders = <String>[];
    bool? staged;
    String? path;
    setState(() => sending = true);
    try {
      while (current()) {
        final browsing = folders.isNotEmpty;
        final operation = browsing
            ? (path == null ? 'directory' : 'file')
            : staged == null
            ? 'git-status'
            : path == null
            ? 'git-diff-numstat'
            : 'git-diff-file';
        final uri = endpoint('fleet')
            .resolve('/api/sessions/${Uri.encodeComponent(id)}/$operation')
            .replace(
              queryParameters: {
                if (staged != null) 'staged': staged.toString(),
                if (path != null) 'path': path,
                if (browsing && path == null) 'path': folders.last,
              },
            );
        final response = await client
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 15));
        if (!current()) return;
        if (response.statusCode != 200) throw const FormatException();
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        if (data['success'] != true && operation != 'file')
          throw const FormatException();
        String preview() {
          if (data['success'] != true)
            return switch (data['reason']) {
              'too-large' => '文件超过预览上限。',
              'access-denied' => '无法读取，请检查执行机的文件预览权限。',
              _ => '文件已变更或不可读取。',
            };
          try {
            final bytes = base64Decode(data['content']);
            if (!bytes.contains(0))
              return bytes.isEmpty ? '空文件' : utf8.decode(bytes);
          } on FormatException {}
          return '仅支持 UTF-8 文本预览。';
        }

        final output = operation == 'file'
            ? preview()
            : data['stdout'] as String? ?? '';
        final entries = data['entries'] as List? ?? [];
        final choice = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(
              path ??
                  (browsing
                      ? (folders.last.isEmpty ? '会话文件' : folders.last)
                      : staged == null
                      ? 'Git 状态'
                      : staged == true
                      ? '已暂存'
                      : '未暂存'),
            ),
            content: SizedBox(
              width: 760,
              child: operation == 'directory'
                  ? entries.isEmpty
                        ? const Text('无可见文件')
                        : ListView.builder(
                            shrinkWrap: true,
                            itemCount: entries.length,
                            itemBuilder: (context, i) {
                              final dir = entries[i]['type'] == 'directory';
                              final name = entries[i]['name'] as String;
                              final full = folders.last.isEmpty
                                  ? name
                                  : '${folders.last}/$name';
                              return ListTile(
                                leading: Icon(
                                  dir ? Icons.folder : Icons.description,
                                ),
                                title: Text(name),
                                onTap: () => Navigator.pop(
                                  context,
                                  dir ? 'dir:$full' : 'file:$full',
                                ),
                              );
                            },
                          )
                  : operation == 'git-diff-numstat' && output.isNotEmpty
                  ? ListView(
                      shrinkWrap: true,
                      children: [
                        for (final line in const LineSplitter().convert(output))
                          ListTile(
                            title: Text(line),
                            // shortcut: Git quotes special paths and compresses renames. Keep them display-only until parsed.
                            enabled:
                                !line.contains(' => ') && !line.contains('\t"'),
                            onTap: () => Navigator.pop(
                              context,
                              'file:${line.split('\t').last}',
                            ),
                          ),
                      ],
                    )
                  : SingleChildScrollView(
                      child: SelectableText(
                        output.isEmpty ? '无变更' : output,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 13,
                          height: 1.55,
                        ),
                      ),
                    ),
            ),
            actions: [
              if (!browsing && staged == null) ...[
                TextButton(
                  onPressed: () => Navigator.pop(context, 'dir:'),
                  child: const Text('浏览文件'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, 'unstaged'),
                  child: const Text('未暂存'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, 'staged'),
                  child: const Text('已暂存'),
                ),
              ] else
                TextButton(
                  onPressed: () => Navigator.pop(context, 'back'),
                  child: const Text('返回'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ],
          ),
        );
        if (choice == null) return;
        if (choice.startsWith('dir:')) {
          folders.add(choice.substring(4));
        } else if (choice.startsWith('file:')) {
          path = choice.substring(5);
        } else if (path != null) {
          path = null;
        } else if (browsing) {
          folders.removeLast();
        } else {
          staged = choice == 'back' ? null : choice == 'staged';
        }
      }
    } catch (_) {
      if (current())
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('读取 Git 变更失败，请检查机器状态和项目访问权限。')),
        );
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> project(String machine, String action) async {
    final body = {'action': action};
    if (action == 'search' || action == 'show') {
      var input = '';
      final value = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(action == 'search' ? '搜索 HEAD 文本' : '读取 HEAD 中的文件'),
          content: TextField(
            autofocus: true,
            decoration: InputDecoration(
              hintText: action == 'search' ? '关键词' : '相对路径',
            ),
            onChanged: (s) => input = s,
            onSubmitted: (s) => Navigator.pop(context, s),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, input),
              child: const Text('确定'),
            ),
          ],
        ),
      );
      if (!mounted || value == null || value.trim().isEmpty) return;
      body[action == 'search' ? 'query' : 'path'] = value;
    }
    setState(() => sending = true);
    try {
      final response = await client
          .post(
            endpoint('machines/${Uri.encodeComponent(machine)}/project'),
            headers: headers,
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 15));
      if (!mounted || !connected) return;
      if (response.statusCode != 200) throw const FormatException();
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      final output = data['output'] as String;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('$machine · $action${data["success"] ? "" : " 执行失败"}'),
          content: SizedBox(
            width: 760,
            child: SingleChildScrollView(
              child: SelectableText(
                output.isEmpty ? '无结果' : output,
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('项目查询失败，请检查路径或机器状态。')));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<void> hubSettings() async {
    final uri = endpoint('fleet').resolve('/api/hub-settings');
    setState(() => sending = true);
    try {
      final response = await client
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) throw const FormatException();
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      final defaults = data['peerSpawnDefaults'];
      final editable = data['canEdit'] == true;
      var preferSteer = data['followUpDefault'] == 'steer';
      var translate = data['translateInputByDefault'] == true;
      var requestPiSummary = data['piSummaryContract'] == true;
      var requestSummary = data['sessionSummaryContract'] == true;
      var linkPr = data['githubPrAwareness'] == true;
      var showSummary = data['sessionSummaryInChat'] == true;
      var nameOnce = data['agentTitlePolicy'] == 'name_once';
      var choice = defaults['agent'] as String;
      var planDefaults = defaults['permissionMode'] == 'plan';
      final models = Map<String, String>.from(defaults['models']);
      if (!mounted || !connected) return;
      final save = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            title: const Text('Hub 设置'),
            constraints: const BoxConstraints(minWidth: 320, maxWidth: 600),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('适用于所有空间的 spawn-peer 命令。显式指定 Agent 时优先使用命令参数。'),
                  DropdownButton<String>(
                    value: choice,
                    isExpanded: true,
                    items: [
                      for (final name in {
                        choice,
                        for (final machine in machines)
                          ...List<String>.from(machine['agents']),
                      })
                        DropdownMenuItem(value: name, child: Text(name)),
                    ],
                    onChanged: editable
                        ? (value) => update(() {
                            choice = value!;
                            if (!const ['claude', 'opencode'].contains(choice))
                              planDefaults = false;
                          })
                        : null,
                  ),
                  TextFormField(
                    key: ValueKey(choice),
                    enabled: editable,
                    initialValue: models[choice] ?? '',
                    maxLength: 100,
                    decoration: const InputDecoration(
                      labelText: '默认模型 ID（留空清除）',
                    ),
                    onChanged: (text) => models[choice] = text.trim(),
                  ),
                  if (defaults['permissionMode'] != null &&
                      const ['claude', 'opencode'].contains(choice))
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('新协作会话使用计划模式'),
                      subtitle: const Text(
                        '适用于机器模式 spawn-peer 及未指定 Agent 的新建会话。不会放宽工具权限。',
                      ),
                      value: planDefaults,
                      onChanged: editable
                          ? (v) => update(() => planDefaults = v)
                          : null,
                    ),
                  if (data['agentTitlePolicy'] != null)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Agent 仅可命名一次'),
                      subtitle: const Text('关闭时解除自动锁定，保留手动锁定的标题'),
                      value: nameOnce,
                      onChanged: editable
                          ? (value) => update(() => nameOnce = value)
                          : null,
                    ),
                  if (data['followUpDefault'] != null)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('优先转向运行中的会话'),
                      subtitle: const Text('仅用于选择默认投递方式的后续消息。无法转向时排队。'),
                      value: preferSteer,
                      onChanged: editable
                          ? (v) => update(() => preferSteer = v)
                          : null,
                    ),
                  if (data['translationAvailable'] == true || translate)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('默认将输入翻译为英文'),
                      subtitle: const Text(
                        '所有空间未单独设置的会话将把普通文字发给 Hub 配置的翻译服务，可能产生费用。',
                      ),
                      value: translate,
                      onChanged: editable
                          ? (v) => update(() => translate = v)
                          : null,
                    ),
                  if (data['sessionSummaryContract'] != null)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('请求 Claude 生成摘要'),
                      subtitle: const Text('对后续任务追加摘要指令，可能增加用量。其他 Agent 不受影响。'),
                      value: requestSummary,
                      onChanged: editable
                          ? (v) => update(() => requestSummary = v)
                          : null,
                    ),
                  if (data['piSummaryContract'] != null)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('请求 Pi 生成摘要'),
                      subtitle: const Text('对后续 Pi 任务追加摘要指令，可能增加用量。'),
                      value: requestPiSummary,
                      onChanged: editable
                          ? (v) => update(() => requestPiSummary = v)
                          : null,
                    ),
                  if (data['sessionSummaryInChat'] != null)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('在聊天中显示 Agent 摘要'),
                      subtitle: const Text('仅显示回复附带的摘要，不会生成新摘要。'),
                      value: showSummary,
                      onChanged: editable
                          ? (v) => update(() => showSummary = v)
                          : null,
                    ),
                  if (data['githubPrAwareness'] != null)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('允许关联 GitHub PR'),
                      subtitle: const Text(
                        '允许用户关联会话，运行中任务可关联自身会话。仅保存链接，不访问 GitHub。',
                      ),
                      value: linkPr,
                      onChanged: editable
                          ? (v) => update(() => linkPr = v)
                          : null,
                    ),
                  const Text('工具权限沿用 Runner 限制。'),
                  if (uri.scheme == 'https' &&
                      !viaTelegram &&
                      !viaPasskey &&
                      !cloudflare &&
                      token.text.trim().isNotEmpty)
                    TextButton.icon(
                      icon: const Icon(Icons.qr_code),
                      label: const Text('配对移动设备'),
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => PairingCode(uri.origin, () async {
                          if (!connected ||
                              uri.origin != endpoint('fleet').origin)
                            throw const FormatException();
                          final request =
                              http.Request('POST', uri.resolve('/api/pairing'))
                                ..followRedirects = false
                                ..headers['Authorization'] =
                                    'Bearer ${token.text.trim()}';
                          final response = await client
                              .send(request)
                              .then(http.Response.fromStream)
                              .timeout(const Duration(seconds: 8));
                          if (response.statusCode != 200)
                            throw const FormatException();
                          final code =
                              jsonDecode(response.body)['code'] as String;
                          if (!isPairingCode(code))
                            throw const FormatException();
                          return code;
                        }),
                      ),
                    ),
                  if (allowPasskey)
                    TextButton(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => PasskeyDialog(
                          client: client,
                          base: uri,
                          headers: headers,
                        ),
                      ),
                      child: const Text('管理通行密钥'),
                    ),
                  if (editable && owner)
                    TextButton.icon(
                      icon: const Icon(Icons.key),
                      label: const Text('GitHub 凭据'),
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => GithubCredential(
                          client: client,
                          uri: uri.resolve('/api/settings/github-credential'),
                          headers: headers,
                        ),
                      ),
                    ),
                  if (!editable) const Text('仅默认空间所有者可更改设置。'),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
              if (editable)
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('保存'),
                ),
            ],
          ),
        ),
      );
      if (save != true || !mounted || !connected) return;
      final changedModels = {
        for (final entry in models.entries)
          if (entry.value != (defaults['models'][entry.key] ?? ''))
            entry.key: entry.value,
      };
      final policy = nameOnce ? 'name_once' : 'allow_rename';
      final followUp = preferSteer ? 'steer' : 'queue';
      final patch = {
        if (data['agentTitlePolicy'] != null &&
            policy != data['agentTitlePolicy'])
          'agentTitlePolicy': policy,
        if (data['followUpDefault'] != null &&
            followUp != data['followUpDefault'])
          'followUpDefault': followUp,
        if (data['translateInputByDefault'] != null &&
            translate != data['translateInputByDefault'])
          'translateInputByDefault': translate,
        if (data['piSummaryContract'] != null &&
            requestPiSummary != data['piSummaryContract'])
          'piSummaryContract': requestPiSummary,
        if (data['sessionSummaryContract'] != null &&
            requestSummary != data['sessionSummaryContract'])
          'sessionSummaryContract': requestSummary,
        if (data['githubPrAwareness'] != null &&
            linkPr != data['githubPrAwareness'])
          'githubPrAwareness': linkPr,
        if (data['sessionSummaryInChat'] != null &&
            showSummary != data['sessionSummaryInChat'])
          'sessionSummaryInChat': showSummary,
        if (choice != defaults['agent'] ||
            changedModels.isNotEmpty ||
            planDefaults != (defaults['permissionMode'] == 'plan'))
          'peerSpawnDefaults': {
            if (choice != defaults['agent']) 'agent': choice,
            if (planDefaults != (defaults['permissionMode'] == 'plan'))
              'permissionMode': planDefaults ? 'plan' : 'default',
            if (changedModels.isNotEmpty) 'models': changedModels,
          },
      };
      if (patch.isEmpty) return;
      final result = await client
          .put(uri, headers: headers, body: jsonEncode(patch))
          .timeout(const Duration(seconds: 8));
      if (result.statusCode != 200) throw const FormatException();
      if (mounted &&
          connected &&
          (showSummary != (data['sessionSummaryInChat'] == true) ||
              translate != (data['translateInputByDefault'] == true)))
        await refresh();
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已保存 Hub 设置')));
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法读取或保存 Hub 设置，请检查连接和模型 ID。')),
        );
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Future<Map> loadThreadMap(Uri uri) async {
    final response = await client
        .get(uri, headers: headers)
        .timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) throw const FormatException();
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map;
  }

  Future<void> openLoops() async {
    final hub = endpoint('fleet');
    var bucket = '';
    Future<Map> fetch() => loadThreadMap(
      hub
          .resolve('/api/work-graph/open-loops')
          .replace(
            queryParameters: {
              if (bucket.isNotEmpty) 'bucket': bucket,
              'limit': '100',
            },
          ),
    );
    var data = fetch();
    final thread = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('未收尾任务'),
          content: SizedBox(
            width: 440,
            height: 400,
            child: Column(
              children: [
                DropdownButton<String>(
                  value: bucket,
                  isExpanded: true,
                  items: const [
                    DropdownMenuItem(value: '', child: Text('全部未收尾任务')),
                    DropdownMenuItem(
                      value: 'waiting_on_you',
                      child: Text('等你决定'),
                    ),
                    DropdownMenuItem(
                      value: 'half_finished',
                      child: Text('尚未完成'),
                    ),
                  ],
                  onChanged: (v) => update(() {
                    bucket = v!;
                    data = fetch();
                  }),
                ),
                Expanded(
                  child: FutureBuilder<Map>(
                    future: data,
                    builder: (context, state) {
                      if (state.connectionState != ConnectionState.done)
                        return const Center(child: CircularProgressIndicator());
                      if (state.hasError)
                        return const Text('无法读取任务，请检查连接与 Hub 版本。');
                      final rows = state.data!['openLoops'] as List;
                      if (rows.isEmpty) return const Text('暂无符合条件的任务摘要');
                      final total = state.data!['counts']['total'];
                      return ListView(
                        children: [
                          Text('共 $total 项，显示 ${rows.length} 项'),
                          for (final row in rows)
                            ListTile(
                              leading: Icon(
                                row['bucket'] == 'waiting_on_you'
                                    ? Icons.help_outline
                                    : Icons.pending_outlined,
                              ),
                              title: Text(row['summary'] ?? row['status']),
                              subtitle: Text(
                                [
                                  if (row['project'] != null) row['project'],
                                  row['status'],
                                  '${row["ageDays"]} 天前',
                                  if (row['action'] != null) row['action'],
                                ].join(' · '),
                              ),
                              onTap: () =>
                                  Navigator.pop(context, row['sessionId']),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
    if (thread == null || !mounted || !connected || hub != endpoint('fleet'))
      return;
    await openExactThread(thread);
  }

  Future<void> openExactThread(String thread) async {
    final hub = endpoint('fleet');
    final scope = readPrefix;
    final before = selected;
    try {
      final result = await loadThreadMap(
        hub.replace(queryParameters: {'exact': thread, 'compact': 'true'}),
      );
      if (!mounted ||
          !connected ||
          hub != endpoint('fleet') ||
          sending ||
          scope != readPrefix ||
          before != selected)
        return;
      final item = (result['sessions'] as List).singleWhere(
        (s) => s['thread'] == thread,
      );
      navigate(() {
        archived = item['archived'] == 1;
        offset = 0;
        search = '';
        select(item);
      });
      closeDrawer();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法打开会话，请检查连接或确认会话仍存在。')));
    }
  }

  Future<bool> configureKimiQuota(String machine) async {
    final auth = headers;
    final scope = readPrefix;
    final uri = endpoint('fleet').resolve(
      '/api/machines/${Uri.encodeComponent(machine)}/usage-query/settings',
    );
    bool current() =>
        mounted &&
        connected &&
        owner &&
        readPrefix == scope &&
        headers['Authorization'] == auth['Authorization'];
    try {
      final response = await client
          .get(uri.replace(queryParameters: {'agent': 'kimi'}), headers: auth)
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) throw const FormatException();
      final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
      final enabled = data['enabled'] as bool;
      if (!current()) return false;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('$machine · Kimi Coding'),
          content: Text(
            enabled
                ? '配额查询已开启。停用后不再查询这台机器的 Kimi 配额，已发出的请求可能仍会完成。'
                : '配额查询已停用。开启后，查询账户配额时执行机会使用已配置的密钥向 Kimi 请求用量。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(enabled ? '停用 Kimi 配额查询' : '开启 Kimi 配额查询'),
            ),
          ],
        ),
      );
      if (confirmed != true || !current()) return false;
      final result = await client
          .put(
            uri,
            headers: auth,
            body: jsonEncode({
              'agent': 'kimi',
              'templateId': data['templateId'],
              'template': data['template'],
              'enabled': !enabled,
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (result.statusCode != 200 ||
          jsonDecode(result.body)['enabled'] != !enabled)
        throw const FormatException();
      if (!current()) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(enabled ? '已停用 Kimi 配额查询' : '已开启 Kimi 配额查询')),
      );
      return true;
    } catch (_) {
      if (current())
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法确认 Kimi 配额设置，请检查执行机状态。')),
        );
      return false;
    }
  }

  Future<void> showPrStatus(String id, String expected) async {
    final uri = endpoint('fleet').resolve(
      '/api/sessions/${Uri.encodeComponent(id)}/external-refs/primary/status',
    );
    final scope = readPrefix;
    final auth = headers;
    Future<String> load() async {
      final result = await client
          .post(uri, headers: auth, body: jsonEncode({'expected': expected}))
          .timeout(const Duration(seconds: 20));
      if (!mounted ||
          !connected ||
          scope != readPrefix ||
          headers['Authorization'] != auth['Authorization'])
        return '连接已变化';
      if (result.statusCode == 412) return '请先在 Hub 设置中保存 GitHub 凭据。';
      if (result.statusCode == 409) return '关联或凭据已更改，请刷新后重试。';
      if (result.statusCode != 200) return '无法读取，请检查关联设置、凭据和仓库权限。';
      final data = jsonDecode(result.body);
      final state = switch (data['state']) {
        'open' => '开放中',
        'draft' => '草稿',
        'merged' => '已合并',
        'closed' => '已关闭',
        _ => '状态未知',
      };
      final checks = data['checks'];
      if (checks == null) return '$state\n无法读取检查结果。';
      return "$state\n已读取 ${checks['sampled']}/${checks['total']} 项检查，失败 ${checks['failed']} 项，未完成 ${checks['pending']} 项。";
    }

    final status = load();
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('GitHub PR 状态'),
        content: FutureBuilder<String>(
          future: status,
          builder: (context, snapshot) =>
              Text(snapshot.data ?? (snapshot.hasError ? '查询失败' : '查询中…')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> showUsage() async {
    Future<Map> load(String path) async {
      final response = await client
          .get(endpoint('fleet').resolve('/api/$path'), headers: headers)
          .timeout(const Duration(seconds: 15));
      if (response.statusCode == 403)
        throw const FormatException('仅默认空间所有者可查看');
      if (response.statusCode == 400 && path.startsWith('usage/summary'))
        throw const FormatException('时区不可用');
      if (response.statusCode != 200) throw const FormatException('读取统计失败');
      return jsonDecode(utf8.decode(response.bodyBytes)) as Map;
    }

    await showWorkspaceUsage(
      context,
      load: load,
      editLabel: editLabel,
      configureKimiQuota: configureKimiQuota,
      connected: () => connected,
      quotaMachines: () => owner ? machines : const [],
    );
  }

  bool machinesVisible = false;
  bool filtersVisible = false;
  final collapsedGroups = <(bool, String, String)>{};

  Widget sidebar() => Material(
    color: Colors.white,
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
          child: Row(
            children: [
              IconButton(
                tooltip: '机器',
                isSelected: machinesVisible,
                icon: const Icon(Icons.dns_outlined),
                onPressed: () =>
                    setState(() => machinesVisible = !machinesVisible),
              ),
              IconButton(
                tooltip: '筛选会话',
                isSelected: filtersVisible || archived || filter != 'all',
                icon: const Icon(Icons.filter_list_rounded),
                onPressed: () =>
                    setState(() => filtersVisible = !filtersVisible),
              ),
              const Spacer(),
              IconButton(
                tooltip: '新会话',
                onPressed: sending ? null : () => startSession(),
                icon: const Icon(Icons.add),
              ),
              IconButton(
                tooltip: 'Hub 设置',
                onPressed: sending ? null : hubSettings,
                icon: const Icon(Icons.settings_outlined, size: 21),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          child: TextFormField(
            key: ValueKey(search),
            initialValue: search,
            style: const TextStyle(fontSize: 14),
            decoration: const InputDecoration(
              isDense: true,
              fillColor: panel,
              contentPadding: EdgeInsets.symmetric(vertical: 10),
              enabledBorder: OutlineInputBorder(
                borderSide: BorderSide.none,
                borderRadius: BorderRadius.all(Radius.circular(20)),
              ),
              focusedBorder: OutlineInputBorder(
                borderSide: BorderSide(color: muted),
                borderRadius: BorderRadius.all(Radius.circular(20)),
              ),
              hintText: '搜索会话内容',
              prefixIconConstraints: BoxConstraints.tightFor(
                width: 36,
                height: 36,
              ),
              prefixIcon: Icon(Icons.search, size: 19),
            ),
            onFieldSubmitted: (value) => navigate(() {
              search = value.trim();
              offset = 0;
            }),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            children: [
              if (machinesVisible) ...[
                if (machines.isEmpty)
                  const ListTile(title: Text('等待 Runner 接入')),
                for (final m in machines)
                  ListTile(
                    selected: machine == m['name'],
                    selectedTileColor: selectedSurface,
                    selectedColor: ink,
                    leading: Icon(
                      Icons.computer,
                      color: m['online'] == 1 ? positive : Colors.grey,
                    ),
                    title: Text(
                      m['displayName'] == null
                          ? m['name']
                          : "${m['displayName']} · ${m['name']}",
                    ),
                    trailing: m['online'] == 1
                        ? PopupMenuButton<String>(
                            enabled: !sending,
                            tooltip: m['project'] == 1 ? '查看 Git 项目' : '机器操作',
                            icon: Icon(
                              m['project'] == 1
                                  ? Icons.folder_open
                                  : Icons.more_vert,
                            ),
                            onSelected: (action) => action == 'rename'
                                ? renameMachine(m)
                                : action == 'restart'
                                ? restartRunner(m['name'])
                                : project(m['name'], action),
                            itemBuilder: (_) => [
                              const PopupMenuItem(
                                value: 'rename',
                                child: Text('修改机器显示名'),
                              ),
                              if (m['supervisedRestart'] == true)
                                const PopupMenuItem(
                                  value: 'restart',
                                  child: Text('重启 Runner'),
                                ),
                              if (m['project'] == 1) ...const [
                                PopupMenuItem(
                                  value: 'status',
                                  child: Text('Git 状态'),
                                ),
                                PopupMenuItem(
                                  value: 'diff',
                                  child: Text('与 HEAD 的差异'),
                                ),
                                PopupMenuItem(
                                  value: 'files',
                                  child: Text('文件列表'),
                                ),
                                PopupMenuItem(
                                  value: 'show',
                                  child: Text('查看文件'),
                                ),
                                PopupMenuItem(
                                  value: 'search',
                                  child: Text('搜索内容'),
                                ),
                              ],
                            ],
                          )
                        : null,
                    subtitle: Text(
                      m['online'] == 1 ? m['agents'].join(' · ') : '离线',
                    ),
                    onTap: sending
                        ? null
                        : () {
                            startSession(target: m['name']);
                          },
                  ),
                const Divider(height: 16),
              ],
              if (filtersVisible) ...[
                SwitchListTile(
                  title: const Text('已归档'),
                  value: archived,
                  onChanged: sending
                      ? null
                      : (value) => navigate(() {
                          archived = value;
                          offset = 0;
                          select();
                        }),
                ),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButton<String>(
                        value: filter,
                        isExpanded: true,
                        items: const [
                          DropdownMenuItem(value: 'all', child: Text('全部会话')),
                          DropdownMenuItem(value: 'unread', child: Text('仅未读')),
                          DropdownMenuItem(
                            value: 'active',
                            child: Text('运行中和排队中'),
                          ),
                        ],
                        onChanged: (value) => navigate(() {
                          filter = value!;
                          preferences?.setString('sessionFilter', filter);
                          offset = 0;
                        }),
                      ),
                    ),
                    if (readPrefix != null &&
                        sessions.any(
                          (s) => s['unread'] == 1 && s['readState'] != null,
                        ))
                      IconButton(
                        tooltip: '本页全部标为已读',
                        icon: const Icon(Icons.done_all),
                        onPressed: sending ? null : markPageRead,
                      ),
                    PopupMenuButton<String>(
                      tooltip: '置顶进行中的会话',
                      icon: const Icon(Icons.vertical_align_top),
                      initialValue: progressPin,
                      onSelected: (value) => navigate(() {
                        progressPin = value;
                        preferences?.setString('pinInProgress', value);
                        offset = 0;
                      }),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'off', child: Text('关闭自动置顶')),
                        PopupMenuItem(value: 'jobs', child: Text('置顶后台任务')),
                        PopupMenuItem(
                          value: 'all',
                          child: Text('置顶后台任务、执行中和排队中'),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
              if (offset > 0)
                TextButton(
                  onPressed: () => navigate(() => offset -= 40),
                  child: const Text('上一页'),
                ),
              if (sessions.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Text(
                    search.isNotEmpty
                        ? '没有匹配的会话'
                        : archived
                        ? '暂无归档会话'
                        : '暂无会话',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: muted, fontSize: 13),
                  ),
                ),
              for (final group in groups.entries) ...[
                InkWell(
                  onTap: () => setState(() {
                    if (!collapsedGroups.remove(group.key))
                      collapsedGroups.add(group.key);
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 6,
                      horizontal: 12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          collapsedGroups.contains(group.key)
                              ? Icons.chevron_right
                              : Icons.expand_more,
                          size: 16,
                          color: muted,
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          group.key.$2.isEmpty
                              ? Icons.push_pin_outlined
                              : Icons.folder_outlined,
                          size: 16,
                          color: muted,
                        ),
                        const SizedBox(width: 6),
                        if (group.key.$1)
                          const Text(
                            '进行中 · ',
                            style: TextStyle(color: positive),
                          ),
                        Expanded(
                          child: Text(
                            group.key.$2.isEmpty
                                ? '全局置顶'
                                : "${group.key.$2} / ${group.key.$3}",
                            style: const TextStyle(
                              fontSize: 12,
                              color: muted,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Text(
                          '${group.value.length}',
                          style: const TextStyle(color: muted, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
                if (!collapsedGroups.contains(group.key))
                  for (final s in group.value)
                    Draggable<String>(
                      data: s['thread'],
                      maxSimultaneousDrags:
                          sending ||
                              scratch ||
                              selected == s['thread'] ||
                              MediaQuery.sizeOf(context).width < 760
                          ? 0
                          : 1,
                      feedback: Material(
                        child: Chip(label: Text("@${s['thread']}")),
                      ),
                      child: ListTile(
                        contentPadding: EdgeInsets.only(
                          left: s['nested'] == true ? 28 : 10,
                          right: 8,
                        ),
                        leading: AgentBadge(s['agent']),
                        titleAlignment: ListTileTitleAlignment.top,
                        titleTextStyle: TextStyle(
                          fontFamilyFallback: fleetFonts,
                          color: ink,
                          fontSize: 14,
                          fontWeight: s['unread'] == 1
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                        subtitleTextStyle: const TextStyle(
                          fontFamilyFallback: fleetFonts,
                          color: muted,
                          fontSize: 12,
                        ),
                        selected: selected == s['thread'],
                        selectedTileColor: selectedSurface,
                        selectedColor: ink,
                        title: Text(
                          "${s['unread'] == 1 ? '● ' : ''}${s['pinned'] == 1 || s['globalPinned'] == 1 ? '★ ' : ''}${s['title']}",
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              "${s['worktree'] != null ? '⑂ ' : ''}${s['machine']} · ${s['agent']} · ${stateLabel(s['state'])}${(s['permissionMode'] ?? s['collaborationMode'] ?? s['copilotAgentMode']) == 'plan' ? ' · 计划模式' : ''}",
                            ),
                            if (s['blocker'] != null)
                              TextButton.icon(
                                icon: const Icon(Icons.warning_amber),
                                onPressed: sending
                                    ? null
                                    : () => acknowledgeBlocker(s),
                                label: Text(
                                  "待确认 · ${s['blocker']['note'] ?? s['blocker']['status']}",
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            if (s['metadata']?['summary']?['text'] != null &&
                                s['metadata']['summary']['text'] != s['title'])
                              Text(
                                s['metadata']['summary']['text'],
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            for (final ref
                                in s['metadata']?['externalRefs'] ?? const [])
                              if (ref['kind'] == 'github_pr' &&
                                  ref['role'] == 'primary')
                                TextButton(
                                  onPressed: () => showDialog<void>(
                                    context: context,
                                    builder: (context) => AlertDialog(
                                      title: Text(
                                        ref['source'] == 'agent'
                                            ? 'Agent 关联的 GitHub PR'
                                            : 'GitHub PR',
                                      ),
                                      content: SelectableText(ref['url']),
                                      actions: [
                                        if (owner)
                                          TextButton(
                                            onPressed: () {
                                              Navigator.pop(context);
                                              showPrStatus(
                                                s['thread'],
                                                ref['url'],
                                              );
                                            },
                                            child: const Text(
                                              '使用 Hub 凭据查询 GitHub 状态',
                                            ),
                                          ),
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.pop(context),
                                          child: const Text('关闭'),
                                        ),
                                      ],
                                    ),
                                  ),
                                  child: Text(
                                    "${ref['repo']}#${ref['number']}",
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            if (s['attachedJob'] != null)
                              JobMeter(s['attachedJob']),
                          ],
                        ),
                        trailing: PopupMenuButton<String>(
                          enabled: !sending,
                          onSelected: (op) => action(s, op),
                          tooltip: '会话操作',
                          icon: const Icon(Icons.more_horiz, size: 18),
                          itemBuilder: (_) => [
                            if (!archived)
                              const PopupMenuItem(
                                value: 'child',
                                child: Text('新建子会话'),
                              ),
                            if ((s['members'] ?? 0) > 0)
                              const PopupMenuItem(
                                value: 'dissolve',
                                child: Text('解散会话组'),
                              ),
                            if (archived)
                              const PopupMenuItem(
                                value: 'delete',
                                child: Text('永久删除'),
                              ),
                            PopupMenuItem(
                              value: 'unread',
                              child: Text(s['unread'] == 1 ? '标为已读' : '标为未读'),
                            ),
                            if (!archived &&
                                machines.any(
                                  (m) =>
                                      m['name'] == s['machine'] &&
                                      m['project'] == 1 &&
                                      m['online'] == 1,
                                ))
                              const PopupMenuItem(
                                value: 'git',
                                child: Text('会话 Git 变更'),
                              ),
                            const PopupMenuItem(
                              value: 'jobs',
                              child: Text('后台任务'),
                            ),
                            if (!archived)
                              const PopupMenuItem(
                                value: 'screen',
                                child: Text('共享终端'),
                              ),
                            if (!archived &&
                                s['agent'] == 'copilot' &&
                                s['copilotAgentMode'] != null)
                              PopupMenuItem(
                                value: 'copilot-agent-mode',
                                enabled:
                                    s['active'] != 1 && s['state'] == 'done',
                                child: Text(
                                  s['copilotAgentMode'] == 'plan'
                                      ? '恢复 Copilot 交互模式'
                                      : '切换至 Copilot 计划模式',
                                ),
                              ),
                            if (!archived &&
                                s['agent'] == 'codex' &&
                                s['collaborationMode'] != null)
                              PopupMenuItem(
                                value: 'codex-mode',
                                enabled:
                                    s['active'] != 1 && s['state'] == 'done',
                                child: Text(
                                  s['collaborationMode'] == 'plan'
                                      ? '恢复 Codex 默认模式'
                                      : '后续对话使用 Codex 计划模式',
                                ),
                              ),
                            if (!archived &&
                                const [
                                  'opencode',
                                  'claude',
                                ].contains(s['agent']) &&
                                s['permissionMode'] != null)
                              PopupMenuItem(
                                value: 'permission-mode',
                                enabled: s['state'] != 'running',
                                child: Text(
                                  s['agent'] == 'claude'
                                      ? (s['permissionMode'] == 'plan'
                                            ? '恢复 Claude 默认模式'
                                            : '切换至 Claude 计划模式')
                                      : s['permissionMode'] == 'plan'
                                      ? '恢复 OpenCode 构建模式'
                                      : '切换至 OpenCode 计划模式',
                                ),
                              ),
                            if (!archived && s['sessionDefaults'] != null) ...[
                              const PopupMenuItem(
                                value: 'default-model',
                                child: Text('会话默认模型'),
                              ),
                              const PopupMenuItem(
                                value: 'default-effort',
                                child: Text('会话默认推理强度'),
                              ),
                            ],
                            if (translationAvailable && !archived)
                              PopupMenuItem(
                                value: 'translate',
                                child: Text(
                                  (s['metadata']?['translateInput'] ??
                                          translateDefault)
                                      ? '关闭本会话英文翻译'
                                      : '开启本会话英文翻译',
                                ),
                              ),
                            if (s['metadata']?['titleLockSource'] ==
                                'name_once')
                              const PopupMenuItem(
                                value: 'keepTitleLocked',
                                child: Text('改为手动锁定标题'),
                              ),
                            if (s['metadata']?['titleLocked'] != null)
                              PopupMenuItem(
                                value: 'titleLocked',
                                child: Text(
                                  s['metadata']['titleLocked'] == true
                                      ? '允许 Agent 改名'
                                      : '锁定标题',
                                ),
                              ),
                            const PopupMenuItem(
                              value: 'title',
                              child: Text('重命名'),
                            ),
                            if (titleSuggestionAvailable)
                              const PopupMenuItem(
                                value: 'suggest',
                                child: Text('生成标题建议'),
                              ),
                            if (s['metadata']?['externalRefs'] is List)
                              const PopupMenuItem(
                                value: 'pr',
                                child: Text('编辑 GitHub PR 关联'),
                              ),
                            if (s['metadata']?.containsKey('summary') == true)
                              const PopupMenuItem(
                                value: 'summary',
                                child: Text('编辑摘要'),
                              ),
                            if (!archived &&
                                (kIsWeb ||
                                    [
                                      TargetPlatform.linux,
                                      TargetPlatform.windows,
                                      TargetPlatform.macOS,
                                    ].contains(defaultTargetPlatform)))
                              const PopupMenuItem(
                                value: 'export',
                                child: Text('导出会话和草稿（JSON）'),
                              ),
                            if (s['globalPinned'] != null) ...[
                              if (s['globalPinned'] != 1)
                                const PopupMenuItem(
                                  value: 'pin:global',
                                  child: Text('全局置顶'),
                                ),
                              if (s['pinned'] != 1)
                                const PopupMenuItem(
                                  value: 'pin:project',
                                  child: Text('项目内置顶'),
                                ),
                              if (s['pinned'] == 1 || s['globalPinned'] == 1)
                                const PopupMenuItem(
                                  value: 'pin:none',
                                  child: Text('取消置顶'),
                                ),
                            ] else
                              PopupMenuItem(
                                value: 'pinned',
                                child: Text(s['pinned'] == 1 ? '取消置顶' : '置顶'),
                              ),
                            if (archived &&
                                s['metadata']?['desktopView'] != true &&
                                (s['resumable'] == 1 ||
                                    s['state'] == 'waiting'))
                              const PopupMenuItem(
                                value: 'reopen',
                                child: Text('恢复并打开会话'),
                              ),
                            PopupMenuItem(
                              value: 'archived',
                              child: Text(archived ? '恢复' : '归档'),
                            ),
                          ],
                        ),
                        onTap: sending
                            ? null
                            : () {
                                navigate(() => select(s));
                                closeDrawer();
                              },
                      ),
                    ),
              ],
              if (filtersVisible) ...[
                const Divider(height: 24),
                if (canPush && endpoint('fleet').origin == Uri.base.origin)
                  ListTile(
                    title: const Text('管理浏览器推送'),
                    leading: const Icon(
                      Icons.notifications_none_outlined,
                      size: 19,
                    ),
                    trailing: const Icon(Icons.chevron_right, size: 18),
                    onTap: managingPush ? null : managePush,
                  ),
                if (canNotify)
                  SwitchListTile(
                    title: const Text('网页后台通知'),
                    subtitle: const Text('页面打开时提醒，仅显示数量'),
                    value: notify,
                    onChanged: (value) async {
                      final session = readPrefix;
                      final enabled = value && await enableNotifications();
                      if (!mounted || !connected || readPrefix != session)
                        return;
                      if (!enabled) clearNotifications();
                      setState(() => notify = enabled);
                      if (value && !enabled) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('请检查通知权限，或关闭旧标签页后重新打开')),
                        );
                      }
                    },
                  ),
              ],
              if (sessions.length == 40)
                TextButton(
                  onPressed: () => navigate(() => offset += 40),
                  child: const Text('下一页'),
                ),
            ],
          ),
        ),
        const Divider(),
        Row(
          children: [
            const SizedBox(width: 14),
            const FleetMark(size: 23),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'FunFleet',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            if (owner)
              IconButton(
                tooltip: '用量与存储',
                icon: const Icon(Icons.bar_chart, size: 19),
                onPressed: showUsage,
              ),
            IconButton(
              tooltip: '未收尾任务',
              onPressed: sending ? null : openLoops,
              icon: const Icon(Icons.pending_actions, size: 19),
            ),
          ],
        ),
      ],
    ),
  );
  final scaffold = GlobalKey<ScaffoldState>();
  void closeDrawer() => scaffold.currentState?.closeDrawer();

  String stateLabel(String? state) => switch (state) {
    'done' => '已完成',
    'failed' => '失败',
    'queued' => '排队中',
    'running' => '执行中',
    'waiting' => '等待中',
    'cancelled' || 'canceled' => '已取消',
    _ => state ?? '',
  };

  Widget turnActions(Map m) => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Semantics(
        container: true,
        child: Text(
          stateLabel(m['state']),
          style: const TextStyle(color: muted, fontSize: 12),
        ),
      ),
      if (['codex', 'claude', 'pi'].contains(agent) && m['state'] == 'done')
        TextButton(
          onPressed: sending ? null : () => branch(m),
          style: TextButton.styleFrom(
            foregroundColor: muted,
            textStyle: const TextStyle(
              fontFamilyFallback: fleetFonts,
              fontSize: 12,
            ),
          ),
          child: const Text('创建分支'),
        ),
      if (m['canForkBefore'] == true)
        TextButton(
          onPressed: sending ? null : () => branch(m, intent: 'message'),
          child: const Text('在此条前分支'),
        ),
      if (m['canRewind'] == true)
        TextButton(
          onPressed: sending ? null : () => branch(m, intent: 'rewind'),
          child: const Text('回退到此条前'),
        ),
      if (m['canForkLatest'] == true)
        TextButton(
          onPressed: sending ? null : () => branch(m, intent: 'current'),
          child: const Text('原生分支'),
        ),
      if (m['planMode'] == true) const Text(' · 计划模式'),
      if (m['fast'] == 1) const Text(' · 快速模式'),
      if (m['model'] != null) Text(" · ${m['model']}"),
      if (m['effort'] != null) Text(" · ${m['effort']}"),
      if (m['scheduled'] != null)
        Text(
          ' · ${DateTime.fromMillisecondsSinceEpoch(m["scheduled"] * 1000)}',
        ),
      if (m['state'] == 'queued') ...[
        TextButton(
          onPressed: sending ? null : () => editQueued(m),
          child: const Text('编辑'),
        ),
        TextButton(
          onPressed: sending
              ? null
              : () => update("${m['id']}/queue", {'first': m['priority'] == 0}),
          child: Text(m['priority'] == 0 ? '优先执行' : '恢复顺序'),
        ),
      ],
      if (m['state'] == 'running' && m['steerable'] == 1)
        TextButton(
          onPressed: sending ? null : () => steer(m),
          child: const Text('补充指令'),
        ),
      if (m['state'] == 'queued' || m['state'] == 'running')
        TextButton(
          onPressed: sending ? null : () => update("${m['id']}/cancel", {}),
          child: const Text('停止'),
        ),
    ],
  );

  Widget workspace() {
    // Scaffold consumes the keyboard inset before building the field.
    final compact =
        MediaQuery.sizeOf(context).height -
            MediaQuery.viewInsetsOf(context).bottom <
        500;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (selected != null && fastThread == selected)
          TextButton.icon(
            onPressed: sending
                ? null
                : () {
                    fast = false;
                    update("${Uri.encodeComponent(selected!)}/service-tier", {
                      'serviceTier': 'standard',
                    });
                  },
            icon: const Icon(Icons.bolt),
            label: const Text('会话快速模式可能额外计费，切换到标准模式'),
          ),
        if (incomingFile case final share?)
          ListTile(
            title: Text('收到分享文件（${share.$3} 个 ${share.$2}）'),
            subtitle: const Text('点击读取并加入本地附件，最多 1 MiB，不会自动发送。'),
            trailing: IconButton(
              tooltip: '忽略文件',
              icon: const Icon(Icons.close),
              onPressed: sending
                  ? null
                  : () => setState(() => incomingFile = null),
            ),
            onTap:
                sending ||
                    scheduled != null ||
                    desktopView ||
                    terminalControlled
                ? null
                : () async {
                    await attach(share: share);
                    if (mounted && incomingFile == share)
                      setState(() => incomingFile = null);
                  },
          ),
        if (incoming != null)
          ListTile(
            title: const Text('收到分享，确认后加入输入框'),
            subtitle: Text(
              incoming!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: IconButton(
              tooltip: '忽略分享',
              icon: const Icon(Icons.close),
              onPressed: () => setState(() => incoming = null),
            ),
            onTap: sending
                ? null
                : () => setState(() {
                    prompt.text = prompt.text.isEmpty
                        ? incoming!
                        : "${prompt.text}\n$incoming";
                    incoming = null;
                  }),
          ),
        if (selected == null &&
            historySources.containsKey(agent) &&
            machines.any(
              (m) =>
                  m['name'] == machine && m['online'] == 1 && m['project'] == 1,
            ) &&
            parent == null &&
            worktree == null)
          TextButton.icon(
            onPressed: sending ? null : importHistory,
            icon: const Icon(Icons.history),
            label: Text('导入 ${historySources[agent]} 历史'),
          ),
        if (desktopView && selected != null)
          const Text('Codex 桌面只读记录 · 仅同步已完成的文字对话'),
        if (terminalControlled && selected != null)
          OutlinedButton.icon(
            icon: const Icon(Icons.terminal),
            label: const Text('本地终端控制中 · 切换到远程'),
            onPressed: sending ? null : () => update('$selected/switch', {}),
          ),
        if (approvals.isNotEmpty)
          OutlinedButton.icon(
            icon: const Icon(Icons.lock_outline),
            label: Text(
              "${approvals.first['question'] == 1 ? '待回答' : '待审批'} ${approvals.length} · ${approvals.first['machine']}",
            ),
            onPressed: sending ? null : () => review(approvals.first),
          ),
        if (error != null)
          Text(error!, style: const TextStyle(color: Colors.red)),
        Expanded(
          child: scratch
              ? scratchList()
              : selected == null
              ? sessionSetup()
              : Align(
                  alignment: Alignment.topCenter,
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(top: 10),
                    key: ValueKey('$selected-${pages.length}'),
                    reverse: true,
                    children: [
                      if (pages.isNotEmpty)
                        TextButton(
                          onPressed: () => navigate(() => pages.removeLast()),
                          child: const Text('较新消息'),
                        ),
                      for (final m in messages)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 24),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (m['sentFrom'] == 'hapi-system')
                                SelectableText(
                                  "后台任务通知 · ${m['prompt']}",
                                  style: Theme.of(context).textTheme.bodySmall,
                                )
                              else
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: Container(
                                    margin: const EdgeInsets.only(
                                      top: 10,
                                      bottom: 12,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                      vertical: 12,
                                    ),
                                    decoration: const BoxDecoration(
                                      color: Color(0xfff2f4f6),
                                      borderRadius: BorderRadius.all(
                                        Radius.circular(16),
                                      ),
                                    ),
                                    child: SelectableText(
                                      m['prompt'],
                                      style: const TextStyle(
                                        fontSize: 15,
                                        height: 1.55,
                                        color: ink,
                                      ),
                                    ),
                                  ),
                                ),
                              if (m['translatedPrompt'] != null)
                                SelectableText(
                                  "英文译文 · ${m['translatedPrompt']}",
                                ),
                              for (final name in m['files'] ?? [])
                                Text('📎 $name'),
                              if (m['state'] != 'done') turnActions(m),
                              for (final item in m['steering'] ?? [])
                                Text(
                                  "补充指令（${switch (item['state']) {
                                    'accepted' => '已接收',
                                    'rejected' => '已拒绝',
                                    _ => m['state'] == 'running' ? '等待接收' : '未确认',
                                  }}）· ${item['text']}",
                                ),
                              if (!concise)
                                for (final tool in m['tools'] ?? [])
                                  ExpansionTile(
                                    leading: Icon(
                                      tool['parentId'] == null
                                          ? Icons.build_outlined
                                          : Icons.subdirectory_arrow_right,
                                    ),
                                    title: Text(
                                      tool['title'],
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: Text(switch (tool['status']) {
                                      'completed' => '已完成',
                                      'failed' => '失败或已取消',
                                      _ when m['state'] != 'running' =>
                                        '未返回执行结果',
                                      'pending' => '等待执行',
                                      _ => '执行中',
                                    }),
                                    children: [
                                      SelectableText("调用 ID · ${tool['id']}"),
                                      if (tool['parentId'] != null) ...[
                                        SelectableText(
                                          "上级调用 · ${tool['parentId']}",
                                        ),
                                        Text(
                                          "调用链 · ${toolParents(m['tools'], tool)}",
                                        ),
                                      ],
                                      if (tool['durationMs'] != null)
                                        Text("耗时 ${tool['durationMs']} 毫秒"),
                                      if (tool['exitCode'] != null)
                                        Text("退出码 ${tool['exitCode']}"),
                                      if (tool['command'] != null)
                                        SelectableText(
                                          "命令\n${tool['command']}",
                                        ),
                                      if (tool['output'] != null)
                                        SelectableText("输出\n${tool['output']}"),
                                    ],
                                  ),
                              for (final link in m["displayLinks"] ?? const [])
                                AgentLink(link),
                              if (!concise ||
                                  (m['state'] != 'running' &&
                                      m['state'] != 'queued')) ...[
                                const SizedBox(height: 6),
                                if ((m['chatOutput'] ?? m['output']) != '')
                                  Answer(m['chatOutput'] ?? m['output'])
                                else if (m['chatSummary'] == null)
                                  const Text('暂无输出'),
                                if (m['chatSummary'] != null)
                                  SelectableText(
                                    "Agent 摘要 · ${m['chatSummary']}",
                                  ),
                                if (receipt != null &&
                                    receipt!['readThroughRevision'] > 0 &&
                                    m['contentRevision'] ==
                                        receipt!['readThroughRevision'])
                                  SizedBox(key: outputTail, height: 1),
                                if (m['usage'] != null)
                                  turnUsage(
                                    context,
                                    agent,
                                    m['usage'],
                                    m['elapsedSeconds'],
                                    m['model'],
                                  ),
                              ],
                              if (m['state'] == 'done') turnActions(m),
                            ],
                          ),
                        ),
                      if (messages.length == 40)
                        TextButton(
                          onPressed: () =>
                              navigate(() => pages.add(messages.last['seq'])),
                          child: const Text('更早消息'),
                        ),
                    ],
                  ),
                ),
        ),
        if (!scratch && unavailable != null && error == null)
          Text(
            unavailable!,
            style: TextStyle(
              color: Theme.of(context).colorScheme.error,
              fontSize: 13,
            ),
          ),
        if (recording || requestingMic)
          Wrap(
            children: [
              Text(recording ? '录音中，最多 60 秒。离开页面会丢弃录音。' : '等待麦克风授权…'),
              if (recording)
                TextButton(
                  onPressed: () => stopRecording(false),
                  child: const Text('停止并选择转写服务'),
                ),
              TextButton(
                onPressed: () => stopRecording(true),
                child: const Text('取消录音'),
              ),
            ],
          ),
        if (speech != null)
          Text(
            speech!.isEmpty ? '正在本机听写，点击麦克风结束…' : speech!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        if (planMode && !scratch) const Text('本轮计划模式 · 关闭协作写入'),
        if (denyTools && !scratch) const Text('本轮拒绝工具审批请求'),
        if (!scratch) mentionChips(),
        if (files.isNotEmpty)
          AttachmentStrip(
            files,
            enabled: !sending,
            onChanged: (next) {
              if (sending || !next.every(files.contains)) return;
              setState(
                () => files
                  ..clear()
                  ..addAll(next),
              );
            },
          ),
        if (scheduled != null)
          Align(
            alignment: Alignment.centerLeft,
            child: InputChip(
              label: Text(scheduled.toString().substring(0, 16)),
              onDeleted: sending
                  ? null
                  : () => setState(() => scheduled = null),
            ),
          ),
        Row(
          children: [
            if (!scratch && agent == 'codex') ...[
              const Icon(Icons.lock_outline, size: 14, color: muted),
              const SizedBox(width: 5),
            ],
            Expanded(
              child: Text(
                scratch
                    ? '草稿'
                    : agent == 'codex'
                    ? (selected == null
                          ? '文件只读 · 可新建会话和发送消息'
                          : '普通消息只读项目文件 · 可继续对话')
                    : '${agent ?? "未选择 Agent"} · ${machine ?? "未选择机器"}',
                style: const TextStyle(color: muted, fontSize: 12),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (canViewWrites)
              TextButton.icon(
                icon: const Icon(Icons.difference_outlined),
                label: Text(agents.contains('codex') ? '单次写入' : '写入记录'),
                onPressed:
                    sending || recording || requestingMic || speech != null
                    ? null
                    : () => setState(() => showWrites = true),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            color: panel,
            borderRadius: BorderRadius.circular(20),
          ),
          padding: const EdgeInsets.all(6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CallbackShortcuts(
                bindings: {
                  ...chatBindings(composer: true),
                  if (enterSends && !scratch)
                    const SingleActivator(
                      LogicalKeyboardKey.enter,
                      includeRepeats: false,
                    ): submit,
                  if (!scratch &&
                      !sending &&
                      messages.any((m) => m['state'] == 'running'))
                    const SingleActivator(
                      LogicalKeyboardKey.escape,
                      includeRepeats: false,
                    ): () {
                      if (!prompt.value.composing.isCollapsed) return;
                      final turn = messages.firstWhere(
                        (m) => m['state'] == 'running',
                      );
                      update("${turn['id']}/cancel", {});
                    },
                  const SingleActivator(
                    LogicalKeyboardKey.enter,
                    control: true,
                    includeRepeats: false,
                  ): submit,
                  const SingleActivator(
                    LogicalKeyboardKey.enter,
                    meta: true,
                    includeRepeats: false,
                  ): submit,
                },
                child: DragTarget<String>(
                  onWillAcceptWithDetails: (details) =>
                      !sending &&
                      !scratch &&
                      selected != details.data &&
                      sessions.any((row) => row['thread'] == details.data),
                  onAcceptWithDetails: (details) {
                    final row = sessions
                        .where((s) => s['thread'] == details.data)
                        .firstOrNull;
                    if (row == null ||
                        sending ||
                        scratch ||
                        selected == details.data)
                      return;
                    referenceTitles['@${details.data}'] = row['title'];
                    final text = prompt.text;
                    final prefix = text.isEmpty || text.endsWith(' ')
                        ? ''
                        : ' ';
                    final next = '$text$prefix@${details.data} ';
                    prompt.value = TextEditingValue(
                      text: next,
                      selection: TextSelection.collapsed(offset: next.length),
                    );
                  },
                  builder: (context, candidates, rejected) => TextField(
                    controller: prompt,
                    focusNode: composerFocus,
                    onChanged: (text) {
                      final cursor = prompt.selection.extentOffset;
                      if (cursor > 0 &&
                          cursor <= text.length &&
                          (text[cursor - 1] == '@' ||
                              (text[cursor - 1] == r'$' &&
                                  agent != null &&
                                  agent != 'claude') ||
                              (cursor == 1 &&
                                  text[0] == '/' &&
                                  [
                                    'codex',
                                    'claude',
                                    'copilot',
                                    'opencode',
                                    'grok',
                                  ].contains(agent))) &&
                          (cursor == 1 || text[cursor - 2].trim().isEmpty))
                        mention(text[cursor - 1]);
                    },
                    enabled: !sending,
                    minLines: 1,
                    maxLines: compact ? 2 : 5,
                    decoration: InputDecoration(
                      filled: candidates.isNotEmpty,
                      fillColor: selectedSurface,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: const EdgeInsets.fromLTRB(12, 14, 6, 10),
                      hintText: scratch ? '输入草稿…' : '输入消息…',
                      suffixIcon: scratch
                          ? null
                          : IconButton(
                              tooltip: '引用会话或文件',
                              icon: const Icon(Icons.alternate_email),
                              onPressed: sending ? null : mention,
                            ),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: '添加附件',
                            onPressed: sending || scheduled != null
                                ? null
                                : attach,
                            icon: const Icon(Icons.attach_file, size: 20),
                          ),
                          IconButton(
                            tooltip: '模型设置 $model $effort',
                            onPressed: sending ? null : configure,
                            icon: const Icon(Icons.settings_outlined, size: 20),
                          ),
                          if (!scratch && !desktopView)
                            IconButton(
                              tooltip: '定时发送',
                              onPressed: sending || files.isNotEmpty
                                  ? null
                                  : schedule,
                              icon: const Icon(Icons.schedule, size: 20),
                            ),
                          if (canTranscribe && canRecord && !scratch)
                            IconButton(
                              tooltip: '录音转写，上传前需确认',
                              icon: const Icon(Icons.mic_external_on),
                              onPressed: sending || speech != null
                                  ? null
                                  : () => transcribeAudio(microphone: true),
                            ),
                          if (canTranscribe && !scratch)
                            IconButton(
                              tooltip: '转写音频文件',
                              icon: const Icon(Icons.audio_file),
                              onPressed: sending || speech != null
                                  ? null
                                  : transcribeAudio,
                            ),
                          if (canDictate && !scratch)
                            IconButton(
                              tooltip: speech == null ? '本机听写' : '停止听写',
                              onPressed: sending && speech == null
                                  ? null
                                  : dictate,
                              icon: Icon(
                                speech == null ? Icons.mic_none : Icons.mic,
                                color: speech == null ? null : Colors.red,
                              ),
                            ),
                          if (selected != null && !scratch)
                            TextButton(
                              onPressed: sending ? null : configure,
                              child: Text(
                                [
                                  agent,
                                  if (model.isNotEmpty) model,
                                  if (effort.isNotEmpty) effort,
                                ].whereType<String>().join(' · '),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS)
                    ListenableBuilder(
                      listenable: composerFocus,
                      builder: (context, child) => composerFocus.hasFocus
                          ? child!
                          : const SizedBox.shrink(),
                      child: TextButton(
                        onPressed: () => composerFocus.unfocus(),
                        child: const Text('收起键盘'),
                      ),
                    ),
                  IconButton.filled(
                    tooltip: scratch ? '添加草稿' : '发送',
                    icon: Icon(
                      scratch ? Icons.add : Icons.arrow_upward_rounded,
                      size: 21,
                    ),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black,
                      foregroundColor: Colors.white,
                      fixedSize: const Size.square(36),
                    ),
                    onPressed: canSend ? submit : null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => layout(constraints.maxWidth >= 760),
    );
  }

  void toggleApproval() {
    setState(() {
      denyTools = !denyTools;
      if (denyTools) peerWrites = false;
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(denyTools ? '本轮自动拒绝工具审批请求' : '本轮工具请求逐次审批')),
      );
  }

  List<String> get effortLevels => levelsFor(model);

  List<String> levelsFor(String id) {
    if (agent == 'opencode' && machine != null && worktree == null)
      return modelLevels[(machine!, 'opencode:$workspaceName', id)] ??
          ['', 'low', 'medium', 'high'];
    if (agent == 'claude' && machine != null)
      return modelLevels[(machine!, 'claude', id)] ??
          ['', 'low', 'medium', 'high'];
    if (agent == 'pi' && machine != null)
      return modelLevels[(machine!, 'pi', id)] ??
          ['', 'off', 'minimal', 'low', 'medium', 'high'];
    if (agent == 'codex') {
      final catalog = currentMachine?['codexCatalog'] as List?;
      final entry = catalog
          ?.where((m) => id.isEmpty ? m['isDefault'] == true : m['id'] == id)
          .firstOrNull;
      final advertised = entry?['supportedReasoningEfforts'] as List?;
      if (advertised != null && advertised.isNotEmpty)
        return ['', ...advertised.whereType<String>().toSet()];
    }
    return ['', 'low', 'medium', 'high', if (agent == 'codex') 'xhigh'];
  }

  void changeEffort(int direction) {
    final levels = effortLevels;
    final index = levels.indexOf(effort);
    setState(
      () => effort =
          levels[direction == 0
              ? (index + 1) % levels.length
              : (index + direction).clamp(0, levels.length - 1)],
    );
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text("推理强度 · ${effort.isEmpty ? '默认' : effort}")),
      );
  }

  Map<ShortcutActivator, VoidCallback> chatBindings({required bool composer}) {
    final actions = <String, VoidCallback>{
      'send': submit,
      'scratchlist': toggleNotes,
      'sessionSearch': () => mention('@', true),
      'nextUnreadSession': nextAttention,
      if (!scratch) ...{
        if (canPlan || planMode)
          'planMode': () => setState(() {
            planMode = !planMode;
            if (planMode) peerWrites = false;
          }),
        if (approvalModes) 'permission': toggleApproval,
        if (modelCatalog?.isNotEmpty == true) 'model': cycleModel,
        if (canDictate) 'dictation': dictate,
        'effort': () => changeEffort(0),
        'effortDecrease': () => changeEffort(-1),
        'effortIncrease': () => changeEffort(1),
      },
    };
    return {
      for (final action in actions.entries)
        if (composerKey(chatKeys[action.key]!) == composer)
          ...bindChatKey(chatKeys[action.key]!, () {
            if (!sending && prompt.value.composing.isCollapsed) action.value();
          }),
    };
  }

  String? lastQuestion;
  Future<void> nextAttention() async {
    if (sending || !prompt.value.composing.isCollapsed) return;
    final questions = approvals.where((a) => a['question'] == 1).toList();
    final local = questions.where((a) => a['thread'] == selected).toList();
    if (questions.isNotEmpty) {
      final request = local.isEmpty
          ? questions.first
          : local[(local.indexWhere((a) => a['key'] == lastQuestion) + 1) %
                local.length];
      lastQuestion = request['key'];
      review(request);
      return;
    }
    final origin = selected;
    final scope = readPrefix;
    final folder = archived;
    final uri = endpoint('fleet').replace(
      queryParameters: {
        'next_after': origin ?? '',
        'progress': progressPin,
        'compact': 'true',
        'archived': '$folder',
      },
    );
    bool current() =>
        mounted &&
        connected &&
        selected == origin &&
        readPrefix == scope &&
        archived == folder;
    setState(() => sending = true);
    try {
      final response = await client
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 8));
      if (!current()) return;
      if (response.statusCode != 200) throw const FormatException();
      final rows =
          jsonDecode(utf8.decode(response.bodyBytes))['sessions'] as List;
      if (rows.isEmpty || !prompt.value.composing.isCollapsed) return;
      final target = rows.single;
      if (target['thread'] != origin) {
        navigate(() => select(target));
        closeDrawer();
      }
    } catch (_) {
      if (current())
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法读取下一个会话')));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  Widget layout(bool wide) {
    if (!connected && widget.session != null) {
      return Scaffold(
        body: Center(
          child: error == null || refreshing
              ? const CircularProgressIndicator()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(error!),
                    TextButton(onPressed: refresh, child: const Text('重试')),
                    TextButton(onPressed: logout, child: const Text('退出登录')),
                  ],
                ),
        ),
      );
    }
    if (!connected) return Scaffold(body: login());
    if (showWrites && canViewWrites) {
      return WriteReview(
        key: ValueKey((readPrefix, selected)),
        client: client,
        endpoint: endpoint('fleet').resolve('/api/v2/writes'),
        headers: headers,
        thread: selected!,
        machine: currentMachine!,
        workspace: workspaceName,
        model: model,
        connected: error == null,
        onClose: () => setState(() => showWrites = false),
      );
    }
    return CallbackShortcuts(
      bindings: chatBindings(composer: false),
      child: Focus(
        autofocus: true,
        skipTraversal: true,
        child: connectedScaffold(wide),
      ),
    );
  }

  Widget connectedScaffold(bool wide) {
    final thread = sessions
        .where((row) => row['thread'] == selected)
        .firstOrNull;
    final title = scratch
        ? '草稿清单'
        : selected == null
        ? (parent == null ? '新建会话' : '创建子会话')
        : thread?['title'] ?? '会话';
    final actions = <(String, IconData, VoidCallback?)>[
      if (selected != null) ...[
        (
          concise ? '显示执行过程' : '精简视图',
          concise ? Icons.unfold_more : Icons.unfold_less,
          () => setState(() {
            concise = !concise;
            preferences?.setBool('concise', concise);
          }),
        ),
        (
          scratch ? '返回会话' : '草稿清单',
          scratch ? Icons.chat_outlined : Icons.note_alt_outlined,
          sending ? null : toggleNotes,
        ),
      ],
      ('刷新', Icons.refresh, refreshing ? null : refresh),
      ('退出', Icons.logout, refreshing || sending ? null : logout),
    ];
    return Scaffold(
      key: scaffold,
      drawer: wide ? null : Drawer(child: SafeArea(child: sidebar())),
      body: SafeArea(
        child: Row(
          children: [
            if (wide) ...[
              SizedBox(width: 300, child: sidebar()),
              const VerticalDivider(width: 1),
            ],
            Expanded(
              child: Column(
                children: [
                  SizedBox(
                    height: 60,
                    child: Padding(
                      padding: EdgeInsets.only(left: wide ? 20 : 0, right: 6),
                      child: Row(
                        children: [
                          if (!wide) const DrawerButton(),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Semantics(
                                  container: true,
                                  header: true,
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (selected != null) ...[
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      if (agent != null) ...[
                                        AgentBadge(agent!),
                                        const SizedBox(width: 5),
                                      ],
                                      Expanded(
                                        child: Text(
                                          [
                                            agent,
                                            machine,
                                            workspaceName,
                                          ].whereType<String>().join(' · '),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: muted,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (!wide)
                            IconButton(
                              tooltip: '新会话',
                              icon: const Icon(Icons.add),
                              onPressed: sending ? null : () => startSession(),
                            ),
                          if (widget.workspace != null)
                            IconButton(
                              tooltip: '团队工作区',
                              icon: const Icon(Icons.groups_outlined, size: 21),
                              onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => widget.workspace!,
                                ),
                              ),
                            ),
                          if (wide)
                            for (final action in actions)
                              IconButton(
                                tooltip: action.$1,
                                icon: Icon(action.$2, size: 20),
                                onPressed: action.$3,
                              )
                          else
                            PopupMenuButton<int>(
                              tooltip: '更多操作',
                              icon: const Icon(Icons.more_horiz),
                              onSelected: (i) => actions[i].$3?.call(),
                              itemBuilder: (_) => [
                                for (final (i, action) in actions.indexed)
                                  PopupMenuItem(
                                    value: i,
                                    enabled: action.$3 != null,
                                    child: Row(
                                      children: [
                                        Icon(action.$2, size: 19),
                                        const SizedBox(width: 12),
                                        Text(action.$1),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                  const Divider(),
                  Expanded(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: selected == null ? 680 : 960,
                        ),
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            wide ? 24 : 12,
                            0,
                            wide ? 24 : 12,
                            wide ? 24 : 10,
                          ),
                          child: workspace(),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

(int, int, int) activityChanges(
  List oldRequests,
  List requests,
  List previous,
  List current,
) {
  final known = {for (final r in oldRequests) (r['task'], r['key'])};
  final seen = {for (final s in previous) s['thread']: s};

  return (
    requests.where((r) => !known.contains((r['task'], r['key']))).length,
    current
        .where((s) => s['active'] == 0 && seen[s['thread']]?['active'] == 1)
        .length,
    current.where((s) {
      final before = seen[s['thread']];
      final stamp = s['blocker']?['at'];
      return before != null &&
          stamp != null &&
          stamp != before['blocker']?['at'];
    }).length,
  );
}

class LoginException implements Exception {
  const LoginException(this.message);
  final String message;
}
