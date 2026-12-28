import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

void main() => runApp(const Fleet());

class Fleet extends StatelessWidget {
  const Fleet({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'FunFleet',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff2358db)),
      scaffoldBackgroundColor: const Color(0xfff4f6fa),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
        filled: true,
        fillColor: Colors.white,
      ),
    ),
    home: const Console(),
  );
}

class Console extends StatefulWidget {
  const Console({super.key});
  @override
  State<Console> createState() => _ConsoleState();
}

class _ConsoleState extends State<Console> {
  final token = TextEditingController(), prompt = TextEditingController();
  final client = http.Client();
  Timer? timer;
  bool connected = false, refreshing = false, sending = false;
  String? error, machine, agent, selected, retryKey, retryBody;
  List machines = [], sessions = [];
  final base = const String.fromEnvironment('HUB_URL');
  Uri endpoint(String path) =>
      Uri.parse(base.isEmpty ? Uri.base.origin : base).resolve('/api/v1/$path');
  Map<String, String> get headers => {
    'Authorization': 'Bearer ${token.text.trim()}',
    'Content-Type': 'application/json',
  };

  @override
  void dispose() {
    timer?.cancel();
    client.close();
    token.dispose();
    prompt.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    if (refreshing) return;
    setState(() => refreshing = true);
    try {
      final response = await client
          .get(endpoint('fleet'), headers: headers)
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      if (response.statusCode == 401) {
        timer?.cancel();
        timer = null;
        connected = false;
        error = '访问令牌无效';
        return;
      }
      if (response.statusCode != 200) throw const FormatException();
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      machines = data['machines'];
      sessions = data['sessions'];
      if (!connected) {
        connected = true;
        machine = null;
        agent = null;
        selected = null;
        timer = Timer.periodic(const Duration(seconds: 3), (_) => refresh());
      }
      final online = machines.where((m) => m['online'] == 1).toList();
      if (machine == null && online.isNotEmpty) {
        machine = online.first['name'];
      }
      final choices = agents;
      if (agent == null && choices.isNotEmpty) agent = choices.first;
      selected ??= sessions.firstOrNull?['id'];
      error = null;
    } catch (_) {
      error = '无法连接 Hub，请检查网络与服务状态';
    } finally {
      if (mounted) setState(() => refreshing = false);
    }
  }

  List get agents =>
      machines
          .where((m) => m['name'] == machine && m['online'] == 1)
          .firstOrNull?['agents'] ??
      [];

  Future<void> send() async {
    if (prompt.text.trim().isEmpty) return;
    final body = {
      'machine': machine,
      'agent': agent,
      'prompt': prompt.text.trim(),
    };
    final signature = jsonEncode(body);
    if (retryBody != signature) {
      retryBody = signature;
      retryKey = const Uuid().v4();
    }
    setState(() => sending = true);
    try {
      final res = await client
          .post(
            endpoint('sessions'),
            headers: headers,
            body: jsonEncode({...body, 'id': retryKey}),
          )
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      if (res.statusCode != 200) throw const FormatException();
      selected = retryKey;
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

  Widget login() => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 390),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Icon(Icons.hub_rounded, size: 50, color: Color(0xff2358db)),
            const SizedBox(height: 20),
            const Text(
              'FunFleet',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 32, fontWeight: FontWeight.bold),
            ),
            const Text('多机 Agent 控制台', textAlign: TextAlign.center),
            const SizedBox(height: 30),
            TextField(
              controller: token,
              obscureText: true,
              enabled: !refreshing,
              decoration: InputDecoration(
                labelText: 'Hub 访问令牌',
                errorText: error,
              ),
              onSubmitted: (_) => refresh(),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: refreshing ? null : refresh,
              child: Text(refreshing ? '连接中…' : '连接 Hub'),
            ),
          ],
        ),
      ),
    ),
  );

  Widget sidebar() => ColoredBox(
    color: const Color(0xff12213a),
    child: Theme(
      data: ThemeData.dark(),
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          const ListTile(
            leading: Icon(Icons.hub_rounded),
            title: Text(
              'FunFleet',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 21),
            ),
          ),
          const Divider(),
          const ListTile(title: Text('机器')),
          if (machines.isEmpty) const ListTile(title: Text('等待 Runner 接入')),
          for (final m in machines)
            ListTile(
              selected: machine == m['name'],
              selectedTileColor: Colors.white12,
              selectedColor: Colors.white,
              leading: Icon(
                Icons.computer,
                color: m['online'] == 1 ? Colors.tealAccent : Colors.grey,
              ),
              title: Text(m['name']),
              subtitle: Text(m['online'] == 1 ? m['agents'].join(' · ') : '离线'),
              onTap: sending
                  ? null
                  : () {
                      setState(() {
                        machine = m['name'];
                        agent = agents.firstOrNull;
                      });
                      closeDrawer();
                    },
            ),
          const Divider(),
          const ListTile(title: Text('最近会话')),
          for (final s in sessions)
            ListTile(
              selected: selected == s['id'],
              selectedTileColor: Colors.white12,
              selectedColor: Colors.white,
              title: Text(
                s['prompt'],
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text("${s['machine']} · ${s['agent']} · ${s['state']}"),
              onTap: () {
                setState(() => selected = s['id']);
                closeDrawer();
              },
            ),
        ],
      ),
    ),
  );
  final scaffold = GlobalKey<ScaffoldState>();
  void closeDrawer() => scaffold.currentState?.closeDrawer();

  Widget workspace() {
    final s = sessions.where((s) => s['id'] == selected).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null)
          Text(error!, style: const TextStyle(color: Colors.red)),
        Expanded(
          child: s == null
              ? const Center(child: Text('选择在线机器和 Agent，发送第一条任务。'))
              : ListView(
                  children: [
                    Text(
                      "${s['machine']}  /  ${s['agent']}  ·  ${s['state']}",
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 18),
                    SelectableText(
                      s['prompt'],
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const Divider(height: 36),
                    SelectableText(s['output'] == '' ? '暂无输出' : s['output']),
                  ],
                ),
        ),
        const Divider(),
        Text(
          '新任务  /  ${machine ?? "未选择机器"}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 8),
        TextField(
          controller: prompt,
          enabled: !sending,
          minLines: 2,
          maxLines: 5,
          decoration: const InputDecoration(hintText: '输入单轮任务…'),
        ),
        Row(
          children: [
            DropdownButton<String>(
              hint: const Text('Agent'),
              value: agents.contains(agent) ? agent : null,
              items: [
                for (final a in agents)
                  DropdownMenuItem<String>(value: a, child: Text(a)),
              ],
              onChanged: sending ? null : (a) => setState(() => agent = a),
            ),
            const Spacer(),
            FilledButton.icon(
              icon: const Icon(Icons.send, size: 17),
              label: const Text('发送'),
              onPressed: !sending && error == null && agents.contains(agent)
                  ? send
                  : null,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    if (!connected) return Scaffold(body: login());
    return Scaffold(
      key: scaffold,
      drawer: wide ? null : Drawer(child: sidebar()),
      appBar: AppBar(
        title: const Text('会话控制台'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: refreshing ? null : refresh,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: '退出',
            onPressed: refreshing || sending
                ? null
                : () {
                    timer?.cancel();
                    timer = null;
                    setState(() {
                      token.clear();
                      prompt.clear();
                      connected = false;
                      sessions = [];
                      machines = [];
                      error = null;
                      retryBody = null;
                    });
                  },
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: SafeArea(
        child: Row(
          children: [
            if (wide) SizedBox(width: 290, child: sidebar()),
            Expanded(
              child: Padding(
                padding: EdgeInsets.all(wide ? 28 : 14),
                child: workspace(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
