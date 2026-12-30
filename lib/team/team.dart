import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../identity/casdoor.dart';
import '../personal_style.dart';
import 'api.dart';
import 'catalog.dart';
import 'channels.dart';
import 'common.dart';
import 'projects.dart';
import 'rooms.dart';
import 'tasks.dart';

/// The native clients and old Hubs keep their existing personal console.
class TeamEntry extends StatefulWidget {
  const TeamEntry({
    super.key,
    required this.personal,
    this.console,
    this.origin,
    this.redirect,
  });
  final Widget personal;
  final Widget Function(
    String session,
    void Function(String?) onLogout,
    Widget workspace,
  )?
  console;
  final Uri? origin;
  final Future<bool> Function(Uri)? redirect;

  @override
  State<TeamEntry> createState() => _TeamEntryState();
}

class _TeamEntryState extends State<TeamEntry> with WidgetsBindingObserver {
  late final entry = widget.origin ?? Uri.base;
  late final origin = Uri.parse(entry.origin);
  late TeamApi api;
  bool personal = false, loading = true, checking = false, again = false;
  bool offline = false, casdoor = false, binding = false;

  Future<void> signOut(String? reason) async {
    final current = api;
    if (reason == null) {
      try {
        await signOutConsole(current);
      } catch (_) {
        reason = '未能确认服务器退出，请检查网络后刷新。';
      }
    }
    if (!current.closed) reset(reason);
  }

  String? failure, loginNote;
  Timer? poll, reconnect, invalidate;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    loginNote = switch (entry.queryParameters['error']) {
      null => null,
      'AUTH_REQUIRED' => '登录已取消或认证已失效，请重试。',
      'UNAVAILABLE' => '认证服务暂不可用，请稍后再试。',
      'FORBIDDEN' => '此账号未获准加入，请核对邀请或联系管理员。',
      _ => '登录未完成，请重试。',
    };
    api = create(null);
    boot();
  }

  TeamApi create(String? space) =>
      TeamApi(origin, http.Client(), space: space, onExpired: expired);

  void clear() {
    poll?.cancel();
    reconnect?.cancel();
    invalidate?.cancel();
    checking = again = offline = false;
    api.dispose();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    clear();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && api.me.isNotEmpty) check();
  }

  void expired() => reset('登录已失效，请重新登录。');

  void reset([String? reason]) {
    if (!mounted) return;
    clear();
    setState(() {
      api = create(null);
      loginNote = reason;
      failure = null;
      loading = false;
    });
  }

  Future<void> boot([String? space]) async {
    if (!loading) {
      clear();
      setState(() {
        api = create(space);
        if (space != null) loginNote = null;
        loading = true;
        failure = null;
      });
    }
    final current = api;
    try {
      try {
        current.features = await current.get('/capabilities');
      } on TeamError catch (e) {
        if (e.status != 404) rethrow;
      }
      if (current.closed) return;
      final mode = current.features['login'];
      if (mode == 'casdoor') {
        casdoor = true;
        binding = current.features['bindingRequired'] == true;
        if (widget.console == null) throw const TeamError(503);
        if (entry.queryParameters['error'] == 'FORBIDDEN') {
          loginNote = '这个 Casdoor 账号尚未绑定，请使用已绑定的账号。';
        }
      } else if (mode != null || casdoor) {
        throw const TeamError(503);
      } else if (current.features['team'] != true) {
        if (entry.queryParameters['team'] == '1' || space != null) {
          throw const TeamError(503);
        }
        setState(() => personal = true);
        return;
      }
      if (Uri.parse(current.features['origin'] as String).origin !=
          origin.origin) {
        throw const TeamError(403);
      }
      final me = await current.identity();
      if (current.closed) return;
      if (me['id'] is! String ||
          me['session'] is! String ||
          (space != null && me['space'] != space)) {
        throw const TeamError(403);
      }
      current.me = me;
      poll = Timer.periodic(const Duration(seconds: 15), (_) => check());
      listen(current);
    } catch (e) {
      if (current.closed) return;
      if (e is! TeamError ||
          e.status != 401 ||
          (!casdoor && current.features['team'] != true)) {
        failure = explain(e);
      }
    } finally {
      if (!current.closed) setState(() => loading = false);
    }
  }

  Future<void> listen(TeamApi current) async {
    try {
      await current.events(() {
        if (invalidate?.isActive == true || current.closed) return;
        invalidate = Timer(const Duration(milliseconds: 180), check);
      });
    } catch (_) {
      // Periodic snapshots keep revocation checks running while SSE recovers.
    }
    if (!current.closed) {
      reconnect = Timer(const Duration(seconds: 4), () => listen(current));
    }
  }

  Future<void> check() async {
    // A background tab can resume before its expiry timer has fired.
    if (api.expired) {
      expired();
      return;
    }
    if (checking) {
      again = true;
      return;
    }
    final current = api;
    checking = true;
    try {
      final me = await current.identity();
      if (current.closed) return;
      if ([
        'id',
        'session',
        'space',
        'role',
        'console',
      ].any((k) => me[k] != current.me[k])) {
        await boot();
        return;
      }
      setState(() {
        current.me = me;
        offline = false;
      });
      current.refresh();
    } catch (e) {
      if (current.closed) return;
      if (e is TeamError && e.denied) {
        expired();
      } else if (!offline) {
        setState(() => offline = true);
      }
    } finally {
      if (!current.closed) {
        checking = false;
        if (again) {
          again = false;
          check();
        }
      }
    }
  }

  ThemeData theme(Brightness brightness) {
    final colors = ColorScheme.fromSeed(
      seedColor: const Color(0xff2358db),
      brightness: brightness,
    );
    return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surfaceContainerLow,
      appBarTheme: AppBarTheme(
        backgroundColor: colors.surface,
        scrolledUnderElevation: 0,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surface,
        border: const OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (personal) return widget.personal;
    Widget workspace() =>
        _Home(api, reset, boot, offline, check, loginNote, widget.redirect);
    if (casdoor && !loading && failure == null && api.me.isEmpty) {
      return MaterialApp(
        key: ValueKey(('login', api)),
        title: 'FunFleet',
        debugShowCheckedModeBanner: false,
        theme: personalTheme(),
        home: CasdoorLogin(
          api,
          binding,
          loginNote,
          widget.redirect,
          joining: !binding && entry.queryParameters['join'] == '1',
        ),
      );
    }
    if (casdoor && !loading && failure == null && api.me['console'] == true) {
      return widget.console!(api.me['session'] as String, signOut, workspace());
    }
    return MaterialApp(
      key: ObjectKey(api),
      title: 'FunFleet',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: loading
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : failure != null
          ? Scaffold(body: Blank(failure!, retry: () => boot()))
          : api.me.isEmpty
          ? _Login(api, loginNote, widget.redirect)
          : workspace(),
    );
  }
}

class _Login extends StatefulWidget {
  const _Login(this.api, this.note, this.redirect);
  final TeamApi api;
  final String? note;
  final Future<bool> Function(Uri)? redirect;
  @override
  State<_Login> createState() => _LoginState();
}

class _LoginState extends State<_Login> {
  final credential = TextEditingController(), device = TextEditingController();
  bool first = false, busy = false;
  String? error;

  @override
  void dispose() {
    credential.dispose();
    device.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (busy) return;
    if (first && credential.text.trim().isEmpty) {
      setState(() => error = '请输入管理员认领码。');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (!await signIn(widget.api, {
        if (credential.text.trim().isNotEmpty)
          (first ? 'bootstrap' : 'invite'): credential.text.trim(),
        if (device.text.trim().isNotEmpty) 'device': device.text.trim(),
      }, widget.redirect))
        throw const TeamError(503);
    } catch (e) {
      if (mounted)
        setState(() {
          busy = false;
          error = explain(e);
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Section('FunFleet · 团队协作', [
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Mark(Icons.hub_rounded),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        first ? '认领首位管理员' : '登录团队空间',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        first
                            ? '仅供首次部署。完成统一认证后，Hub 将核验认领资格。'
                            : '首次登录可填空间、项目或群邀请码。使用群邀请码后请在消息页确认入群。已有账号可直接登录。',
                      ),
                      const SizedBox(height: 24),
                      TextField(
                        controller: credential,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        enabled: !busy,
                        decoration: InputDecoration(
                          labelText: first ? '管理员认领码' : '邀请码',
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: device,
                        enabled: !busy,
                        decoration: const InputDecoration(
                          labelText: '设备名称（可选）',
                        ),
                        onSubmitted: (_) => submit(),
                      ),
                      if (error != null || widget.note != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              error ?? widget.note!,
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                          ),
                        ),
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        icon: const Icon(Icons.login),
                        onPressed: busy ? null : submit,
                        label: Text(busy ? '正在前往认证…' : '使用 Casdoor 登录'),
                      ),
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                first = !first;
                                credential.clear();
                                error = null;
                              }),
                        child: Text(first ? '返回邀请登录' : '首次部署，认领管理员'),
                      ),
                    ],
                  ),
                ),
              ], note: widget.api.origin.host),
            ),
          ),
        ),
      ),
    );
  }
}

class _Home extends StatefulWidget {
  const _Home(
    this.api,
    this.reset,
    this.switchSpace,
    this.offline,
    this.check,
    this.loginNote,
    this.redirect,
  );
  final TeamApi api;
  final void Function([String?]) reset;
  final void Function([String?]) switchSpace;
  final bool offline;
  final VoidCallback check;
  final String? loginNote;
  final Future<bool> Function(Uri)? redirect;
  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  int index = 0;
  bool authenticating = false;
  late String? loginNote = widget.loginNote;

  Future<void> reauthenticate() async {
    if (authenticating) return;
    setState(() => authenticating = true);
    final api = widget.api;
    try {
      if (!await signIn(api, {}, widget.redirect)) throw const TeamError(503);
      if (mounted && !api.closed) widget.reset();
    } catch (e) {
      if (!mounted || api.closed) return;
      setState(() => authenticating = false);
      notice(context, explain(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = widget.api;
    final pages = <({String title, IconData icon, Widget page})>[
      (title: '消息', icon: Icons.forum_outlined, page: Inbox(api)),
      (title: '任务', icon: Icons.task_alt, page: Tasks(api)),
      (title: '项目', icon: Icons.folder_outlined, page: Projects(api)),
      if (!api.guest)
        (title: 'AI 与技能', icon: Icons.smart_toy_outlined, page: Catalog(api)),
      (title: '渠道', icon: Icons.hub_outlined, page: Channels(api)),
      (
        title: '账号',
        icon: Icons.account_circle_outlined,
        page: Account(
          api,
          widget.reset,
          authenticating ? null : reauthenticate,
        ),
      ),
    ];
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final spaces = rows(api.me['spaces']);
    final space = spaces
        .where((item) => item['id'] == api.me['space'])
        .firstOrNull;
    final colors = Theme.of(context).colorScheme;
    final menu = ListView(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      children: [
        if (!wide)
          const ListTile(
            leading: Mark(Icons.hub_rounded),
            title: Text('FunFleet'),
          ),
        for (final (i, item) in pages.indexed)
          ListTile(
            selected: i == index,
            selectedTileColor: colors.primaryContainer,
            selectedColor: colors.onPrimaryContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            leading: Icon(item.icon),
            title: Text(item.title),
            onTap: () {
              if (!wide) Navigator.of(context).pop();
              setState(() => index = i);
            },
          ),
      ],
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(
          wide ? 'FunFleet  /  ${pages[index].title}' : pages[index].title,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (!wide && Navigator.canPop(context))
            IconButton(
              tooltip: '返回会话',
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.chat_bubble_outline),
            ),
          if (spaces.length > 1)
            PopupMenuButton<String>(
              tooltip: '切换空间',
              icon: const Icon(Icons.domain_outlined),
              initialValue: api.me['space'],
              onSelected: widget.switchSpace,
              itemBuilder: (_) => [
                for (final s in spaces)
                  PopupMenuItem(value: idOf(s), child: Text(labelOf(s))),
              ],
            ),
          if (wide && space != null)
            LimitedBox(
              maxWidth: 180,
              child: Text(labelOf(space), overflow: TextOverflow.ellipsis),
            ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新团队资料',
            onPressed: widget.check,
          ),
          IconButton(
            icon: const Icon(Icons.account_circle_outlined),
            tooltip: '我的账号',
            onPressed: () => setState(() => index = pages.length - 1),
          ),
          if (wide)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: LimitedBox(
                maxWidth: 156,
                child: Text(labelOf(api.me), overflow: TextOverflow.ellipsis),
              ),
            ),
        ],
      ),
      drawer: wide ? null : Drawer(child: SafeArea(child: menu)),
      body: SafeArea(
        child: Row(
          children: [
            if (wide) ...[
              Material(
                color: colors.surface,
                child: SizedBox(width: 184, child: menu),
              ),
              const VerticalDivider(width: 1),
            ],
            Expanded(
              child: Column(
                children: [
                  if (loginNote != null)
                    ListTile(
                      leading: const Icon(Icons.info_outline),
                      title: Text(loginNote!),
                      subtitle: const Text('仍在使用原会话，认证时间未更新。'),
                      trailing: IconButton(
                        tooltip: '关闭提示',
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() => loginNote = null),
                      ),
                    ),
                  if (widget.offline)
                    Material(
                      color: colors.errorContainer,
                      child: ListTile(
                        leading: const Icon(Icons.cloud_off_outlined),
                        title: const Text('暂时离线，正在重新连接'),
                        trailing: TextButton(
                          onPressed: widget.check,
                          child: const Text('重试'),
                        ),
                      ),
                    ),
                  Expanded(child: pages[index].page),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
