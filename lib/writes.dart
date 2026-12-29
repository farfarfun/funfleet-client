import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

class WriteReview extends StatefulWidget {
  const WriteReview({
    super.key,
    required this.client,
    required this.endpoint,
    required this.headers,
    required this.thread,
    required this.machine,
    required this.workspace,
    required this.model,
    required this.connected,
    required this.onClose,
  });

  final http.Client client;
  final Uri endpoint;
  final Map<String, String> headers;
  final String thread, workspace, model;
  final Map machine;
  final bool connected;
  final VoidCallback onClose;

  @override
  State<WriteReview> createState() => _WriteReviewState();
}

class _WriteReviewState extends State<WriteReview> {
  final path = TextEditingController(), prompt = TextEditingController();
  late final model = TextEditingController(text: widget.model);
  List<Map> tasks = [];
  String? selected, error;
  Map? change;
  ({String id, Map scope, bool dirty})? pending;
  final preparedDirty = <String, bool>{};
  bool busy = false, syncing = false, confirmDiscard = false, loaded = false;

  bool get online =>
      widget.machine['online'] == 1 &&
      widget.machine['project'] == 1 &&
      (widget.machine['agents'] as List).contains('codex') &&
      (widget.machine['workspaces'] ?? ['default']).contains(widget.workspace);

  bool get ready => widget.connected && loaded && error == null && !busy;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void didUpdateWidget(WriteReview oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Each successful fleet snapshot replaces the machine map, including after SSE reconnects.
    if (widget.connected &&
        (!oldWidget.connected ||
            (error == null && !identical(oldWidget.machine, widget.machine)))) {
      refresh(background: true);
    }
  }

  @override
  void dispose() {
    path.dispose();
    prompt.dispose();
    model.dispose();
    super.dispose();
  }

  Future<Map> request(String route, {Map? body}) async {
    final uri = widget.endpoint.replace(
      path: '${widget.endpoint.path}$route',
      queryParameters: route.isEmpty && body == null
          ? {'thread': widget.thread}
          : null,
    );
    final req = http.Request(body == null ? 'GET' : 'POST', uri)
      ..followRedirects = false
      ..headers.addAll(widget.headers);
    if (body != null) req.body = jsonEncode(body);
    final result = await widget.client
        .send(req)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 15));
    if (result.statusCode != 200) throw result;
    return jsonDecode(utf8.decode(result.bodyBytes)) as Map;
  }

  Future<void> run(
    Future<void> Function() action, {
    bool background = false,
  }) async {
    if (busy || !widget.connected) return;
    setState(() {
      busy = true;
      syncing = background;
      error = null;
    });
    try {
      await action();
    } on http.Response catch (e) {
      error = switch (e.statusCode) {
        400 || 422 => '请检查模型、指令和已跟踪文件的相对路径。',
        401 || 403 => '无权操作，请核对所有者身份和写入开关。',
        404 => '会话、任务或副本不存在。',
        409 => '状态或基线冲突，请核对文件、授权期限和执行机状态。',
        429 => '执行机忙，请稍后刷新。',
        408 || 504 => '请求超时，操作结果未确认。请刷新核对。',
        _ => '请求失败（${e.statusCode}），请刷新核对。',
      };
      if (e.statusCode == 401 || e.statusCode == 403) {
        tasks = [];
        pending = null;
        open(null);
      }
    } on TimeoutException {
      error = '请求超时，操作结果未确认。请刷新核对。';
    } catch (_) {
      error = '无法确认 Hub 返回的写入状态，请检查连接并刷新核对。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void checkScope(Map scope) {
    if (scope['thread'] != widget.thread ||
        scope['machine'] != widget.machine['name'] ||
        scope['workspace'] != widget.workspace ||
        scope['path'] is! String ||
        scope['prompt'] is! String ||
        scope['head'] is! String ||
        scope['digest'] is! String) {
      throw const FormatException();
    }
  }

  void checkTask(Map task) {
    checkScope(task['scope']);
    if (task['id'] is! String ||
        !RegExp(r'^[0-9a-f-]{36}$').hasMatch(task['id']) ||
        task['generation'] is! int ||
        task['state'] is! String ||
        task['expires'] is! int)
      throw const FormatException();
  }

  void open(String? id) {
    selected = id;
    change = null;
    confirmDiscard = false;
  }

  void acceptRequest(Map task) {
    final draft = pending!;
    if (task['id'] != draft.id ||
        !mapEquals(task['scope'] as Map, draft.scope)) {
      throw const FormatException();
    }
    preparedDirty[draft.id] = draft.dirty;
    pending = null;
    open(draft.id);
    path.clear();
    prompt.clear();
  }

  Future<void> refresh({bool background = false}) => run(() async {
    final data = await request('');
    if (!mounted) return;
    final rows = List<Map>.from(data['tasks']);
    for (final task in rows) {
      checkTask(task);
      if (task['id'] == pending?.id) acceptRequest(task);
    }
    tasks = rows;
    loaded = true;
    final current = tasks.where((t) => t['id'] == selected).firstOrNull;
    if (current == null ||
        current['state'] == 'review' && current['decision'] != null ||
        current['state'] != 'review' && current['state'] != 'kept') {
      open(current?['id']);
    }
  }, background: background);

  Future<void> propose() => run(() async {
    if (selected != null || !online) return;
    if (pending == null) {
      final input = {
        'thread': widget.thread,
        'path': path.text.trim(),
        'model': model.text.trim(),
        'prompt': prompt.text.trim(),
      };
      final result = await request('/prepare', body: input);
      if (!mounted || !widget.connected || !online) return;
      final scope = result['scope'] as Map;
      checkScope(scope);
      if (input.entries.any((e) => scope[e.key] != e.value)) {
        throw const FormatException();
      }
      // Keep the same id and scope until Hub confirms creation, even after a timeout.
      pending = (
        id: const Uuid().v4(),
        scope: scope,
        dirty: result['dirty'] as bool,
      );
    }
    final task = await request(
      '',
      body: {'id': pending!.id, 'scope': pending!.scope},
    );
    if (!mounted) return;
    checkTask(task);
    acceptRequest(task);
    tasks.insert(0, task);
  });

  Future<void> update(Map task, String route, [String? action]) =>
      run(() async {
        final result = await request(
          '/${task['id']}/$route',
          body: {
            'generation': task['generation'],
            if (route == 'approve') 'scope': task['scope'],
            if (action != null) 'action': action,
          },
        );
        if (!mounted) return;
        checkTask(result);
        if (result['id'] != task['id'] ||
            result['generation'] != task['generation'] ||
            !mapEquals(result['scope'] as Map, task['scope'] as Map)) {
          throw const FormatException();
        }
        tasks[tasks.indexOf(task)] = result;
        open(selected);
      });

  Future<void> diff(Map task) => run(() async {
    final result = await request('/${task['id']}/diff');
    if (result['path'] != task['scope']['path'] ||
        result['copyId'] != task['id'] ||
        result['diff'] is! String ||
        result['drift'] is! bool)
      throw const FormatException();
    change = result;
    confirmDiscard = false;
  });

  String status(Map task) => switch (task['state']) {
    'requested' => '等待所有者确认',
    'approved' => '已批准，等待领取',
    'claimed' => '执行机已领取',
    'running' => '正在修改副本',
    'stopping' => '停止中，尚未确认进程退出',
    'review' when task['decision'] == 'discard' => '已请求丢弃，等待执行机确认',
    'review' when task['decision'] == 'keep' => '已请求保留，等待执行机确认',
    'review' => '已退出，待审阅副本',
    'kept' => '已保留副本',
    'discarded' => '已丢弃副本',
    'cancelled' => '已撤销，未执行',
    'expired' => '授权已过期',
    'failed' => '执行失败，未自动重试',
    _ => '状态未知，尚未确认进程退出',
  };

  List<Widget> overview() => [
    Text('${widget.machine['name']} / ${widget.workspace} · Codex exec'),
    const Text('仅修改独立副本中的一个文件。文件内容和指令将发给模型，请勿包含敏感信息。'),
    const SizedBox(height: 16),
    if (online && pending == null) ...[
      TextField(
        controller: path,
        readOnly: busy && !syncing,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(
          labelText: '已跟踪文件的相对路径',
          hintText: 'src/main.rs',
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: model,
        readOnly: busy && !syncing,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(labelText: '模型 ID'),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: prompt,
        readOnly: busy && !syncing,
        minLines: 2,
        maxLines: 6,
        decoration: const InputDecoration(labelText: '本次修改指令'),
        onChanged: (_) => setState(() {}),
      ),
      const SizedBox(height: 12),
      FilledButton(
        onPressed:
            ready &&
                prompt.text.trim().isNotEmpty &&
                model.text.trim().isNotEmpty &&
                path.text.trim().isNotEmpty
            ? propose
            : null,
        child: const Text('核对授权范围'),
      ),
    ],
    if (pending case final draft?) ...[
      SelectableText('待核对申请 · ${draft.scope['path']}\n${draft.id}'),
      if (online && ready)
        OutlinedButton(onPressed: propose, child: const Text('用原编号重试申请')),
    ],
    const Divider(height: 32),
    Text('本会话写入记录', style: Theme.of(context).textTheme.titleMedium),
    if (loaded && tasks.isEmpty) const Text('暂无写入记录'),
    for (final task in tasks)
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('${task['scope']['path']} · ${status(task)}'),
        subtitle: Text(
          '#${task['generation']} · ${task['scope']['prompt']}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: busy ? null : () => setState(() => open(task['id'])),
      ),
  ];

  List<Widget> details(Map task) {
    final scope = task['scope'];
    final state = task['state'];
    final decision = task['decision'];
    final dirty = task['dirty'] ?? preparedDirty[task['id']];
    final expires = DateTime.fromMillisecondsSinceEpoch(task['expires'] * 1000);
    return [
      Text(status(task), style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 12),
      SelectableText(
        '${scope['machine']} / ${scope['workspace']} · ${scope['path']}\n'
        '模型 · ${scope['model'] ?? '默认'}\n指令 · ${scope['prompt']}',
      ),
      const SizedBox(height: 12),
      Text(switch (dirty) {
        true || 1 => '基线包含未提交修改，请仔细核对。',
        false || 0 => '基线文件没有未提交修改。',
        _ => '基线可能包含未提交修改，请仔细核对。',
      }),
      SelectableText(
        'HEAD · ${scope['head']}\nSHA-256 · ${scope['digest']}\n'
        '会话 · ${scope['thread']}\n任务 #${task['generation']} · ${task['id']}',
      ),
      if (state == 'requested' || state == 'approved')
        Text('批准与领取截止 · $expires'),
      if (state == 'requested')
        const Text('本次仅授权 Codex exec 向模型发送上述文件与指令并修改副本。普通消息仍为只读。'),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (state == 'requested' && online)
            FilledButton(
              onPressed: ready ? () => update(task, 'approve') : null,
              child: const Text('仅批准这一次'),
            ),
          if (const [
            'requested',
            'approved',
            'claimed',
            'running',
          ].contains(state))
            OutlinedButton(
              onPressed: ready ? () => update(task, 'stop') : null,
              child: Text(
                state == 'requested' || state == 'approved' ? '撤销申请' : '停止写入',
              ),
            ),
          if (state == 'review' && decision == null || state == 'kept')
            OutlinedButton(
              onPressed: ready && online ? () => diff(task) : null,
              child: const Text('查看差异'),
            ),
          if (state == 'review' &&
              (decision == 'keep' || decision == 'discard'))
            OutlinedButton(
              onPressed: ready && online
                  ? () => update(task, 'resolve', decision)
                  : null,
              child: Text(decision == 'keep' ? '重试保留' : '重试丢弃'),
            ),
        ],
      ),
      if (state == 'kept') SelectableText('执行机上的副本编号 · ${task['id']}'),
      if (change case final data?) ...[
        if (data['drift'] == true)
          Text(
            '基线冲突，源文件已变化。不会覆盖源文件。',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        SelectableText('副本 · ${data['copyId']}\n${data['path']}'),
        const Divider(),
        if (data['diff'] == '')
          const Text('副本没有差异')
        else
          SelectableText(
            data['diff'],
            style: const TextStyle(fontFamily: 'monospace'),
          ),
        const Divider(),
        if (state == 'review') ...[
          const Text('保留仅保存独立副本，不合并或推送。丢弃只删除此副本，无法撤销。'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!confirmDiscard) ...[
                FilledButton(
                  onPressed: ready && online
                      ? () => update(task, 'resolve', 'keep')
                      : null,
                  child: const Text('保留副本'),
                ),
                OutlinedButton(
                  onPressed: ready && online
                      ? () => setState(() => confirmDiscard = true)
                      : null,
                  child: const Text('丢弃副本'),
                ),
              ] else ...[
                TextButton(
                  onPressed: () => setState(() => confirmDiscard = false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: ready && online
                      ? () => update(task, 'resolve', 'discard')
                      : null,
                  style: FilledButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.error,
                  ),
                  child: const Text('确认丢弃'),
                ),
              ],
            ],
          ),
        ],
      ],
    ];
  }

  void back() {
    if (selected == null) {
      widget.onClose();
    } else {
      setState(() => open(null));
    }
  }

  @override
  Widget build(BuildContext context) {
    final task = tasks.where((t) => t['id'] == selected).firstOrNull;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: task == null ? '返回会话' : '返回写入记录',
          icon: const Icon(Icons.arrow_back),
          onPressed: busy ? null : back,
        ),
        title: Text(task == null && online ? '单次写入' : '写入记录'),
        actions: [
          IconButton(
            tooltip: '刷新写入状态',
            onPressed: busy || !widget.connected ? null : refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: Column(
              children: [
                if (busy && !syncing) const LinearProgressIndicator(),
                if (!widget.connected || error != null)
                  Text(
                    widget.connected ? error! : 'Hub 已断开，当前状态未确认。',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  )
                else if (!online)
                  const Text('执行机离线或项目不可用，仍可查看记录和请求停止。'),
                Expanded(
                  child: SingleChildScrollView(
                    key: ValueKey(selected),
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: task == null ? overview() : details(task),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
