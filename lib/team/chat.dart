import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'api.dart';
import 'common.dart';
import 'discussion.dart';
import 'files.dart';
import 'history.dart';
import 'memory.dart';
import 'message_browser.dart';
import 'message_selection.dart';
import 'proposals.dart';
import 'rooms.dart';
import 'tasks.dart';

class Chat extends StatefulWidget {
  const Chat(this.api, this.initial, {super.key});
  final TeamApi api;
  final Json initial;
  @override
  State<Chat> createState() => _ChatState();
}

class _ChatState extends State<Chat> with WidgetsBindingObserver {
  TeamApi get api => widget.api;
  late Json room = widget.initial;
  late final history = RoomHistory(room['generation']);
  MessageReview? review;
  final reviewDialogs = DialogScope();
  final mentionDialogs = DialogScope();
  String get path => roomPath(room);
  final composer = TextEditingController(), scroll = ScrollController();
  bool loading = false,
      again = false,
      busy = false,
      marking = false,
      active = true;
  String? error, sendError, reply;
  String topic = '';
  final mentions = <String>{};
  final files = <Json>[];
  final skills = <String>{};
  Json? limits;
  List<Json> discussions = [];
  Json? pending;
  bool pendingAudienceChanged = false;
  bool reviewAudience = false;
  int readTo = 0;
  int? replySeq;
  bool revoked = false;
  bool get valid => mounted && !revoked && !api.closed;
  List<Json> get members => rows(room['members']);
  bool get canDiscuss =>
      room['allow_model'] == true &&
      room['can_discuss'] != false &&
      api.features['discussion'] == true;
  bool get canExecute =>
      room['allow_model'] == true &&
      room['can_execute'] != false &&
      room['project_id'] is String &&
      room['internal'] == true &&
      !api.guest;
  bool get blockedRetry =>
      pending != null &&
      (pendingAudienceChanged ||
          !canDiscuss &&
              mentions.any(
                (id) => !members.any((m) => m['kind'] == 'user' && idOf(m) == id),
              ));
  bool get locked => busy || pending != null;
  String nameFor(String id) {
    final member = members.where((m) => idOf(m) == id).firstOrNull;
    return member == null ? '已离开的成员' : labelOf(member);
  }

  @override
  void initState() {
    super.initState();
    api.addListener(refresh);
    WidgetsBinding.instance.addObserver(this);
    scroll.addListener(mark);
    refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    active = state == AppLifecycleState.resumed;
    if (active) refresh();
  }

  @override
  void dispose() {
    api.removeListener(refresh);
    WidgetsBinding.instance.removeObserver(this);
    composer.dispose();
    scroll.dispose();
    history.clear();
    super.dispose();
  }

  void revoke() {
    if (!valid) return;
    setState(() => revoked = true);
    history.clear();
    review = null;
    reviewDialogs.close();
    mentionDialogs.close();
    composer.clear();
    files.clear();
    mentions.clear();
    skills.clear();
    limits = null;
    discussions = [];
    pending = null;
    Navigator.of(context).popUntil((route) => route.isFirst);
    api.refresh();
  }

  void checkReview({bool invalid = false}) {
    if (review == null || (!invalid && review!.current(history))) return;
    review = null;
    reviewDialogs.close();
    notice(context, '会话或来源消息已变化，请重新核对。');
  }

  Future<void> refresh({bool older = false}) async {
    if (!valid) return;
    if (loading) {
      again = true;
      return;
    }
    loading = true;
    try {
      final next = await api.get(path);
      if (!valid) return;
      history.verify(next);
      if (room['internal'] == true && next['internal'] != true) {
        revoke();
        return;
      }
      final guestChanged = guestAccessChanged(room, next);
      final audienceChanged = guestChanged || next['version'] != room['version'];
      final changed =
          audienceChanged ||
          next['can_discuss'] != room['can_discuss'] ||
          next['can_execute'] != room['can_execute'] ||
          next['internal'] != room['internal'];
      if (history.cursor == null || changed) {
        history.snapshot(await api.get('$path/messages?limit=50'));
      } else if (older && history.more) {
        final before = history.latest.last['seq'];
        history.snapshot(
          await api.get('$path/messages?before=$before&limit=50'),
          older: true,
        );
      } else if (history.cursor != next['seq']) {
        try {
          while (valid) {
            final page = await api.get(
              '$path/events?after=${history.cursor}&generation=${history.generation}&limit=50',
            );
            if (!valid) return;
            if (!history.advance(page)) {
              history.snapshot(await api.get('$path/messages?limit=50'));
              break;
            }
            checkReview();
            if (page['more'] != true) break;
          }
        } on TeamError catch (e) {
          if (e.status != 410) rethrow;
          history.snapshot(await api.get('$path/messages?limit=50'));
        }
      }
      if (!valid) return;
      checkReview(invalid: changed);
      if (changed) mentionDialogs.close();
      setState(() {
        room = next;
        if (guestChanged && pending != null) pendingAudienceChanged = true;
        if (changed && pending == null) {
          if (audienceChanged &&
              (composer.text.trim().isNotEmpty || files.isNotEmpty)) {
            reviewAudience = true;
          }
          mentions.clear();
          skills.clear();
          limits = null;
          reply = null;
          sendError = null;
          discussions = [];
        }
        if (history.byId[reply]?['withdrawn'] == true) reply = null;
        error = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (valid) mark();
      });
      if (room['allow_model'] == true || discussions.isNotEmpty) {
        final response = await api.get('$path/discussions');
        if (valid) setState(() => discussions = rows(response['discussions']));
      }
    } catch (e) {
      if (!valid) return;
      if (e is TeamError && e.denied) {
        revoke();
        return;
      }
      checkReview(invalid: true);
      setState(() {
        error = explain(e);
        discussions = [];
      });
    } finally {
      loading = false;
      if (again && valid) {
        again = false;
        refresh();
      }
    }
  }

  Future<void> mark() async {
    if (!valid ||
        marking ||
        !active ||
        !scroll.hasClients ||
        scroll.position.pixels > 12 ||
        ModalRoute.of(context)?.isCurrent != true)
      return;
    final target = history.cursor;
    if (target == null ||
        target <= readTo ||
        target <= (room['last_read_seq'] as int))
      return;
    marking = true;
    try {
      final response = await api.send(
        '$path/receipt',
        method: 'PUT',
        body: {'generation': history.generation, 'seq': target},
      );
      if (!valid) return;
      readTo = response['last_read_seq'];
      api.refresh();
    } catch (e) {
      if (valid && e is TeamError && e.denied) revoke();
    } finally {
      marking = false;
    }
  }

  Future<void> send() async {
    if (busy || blockedRetry ||
        (pending == null && composer.text.trim().isEmpty && files.isEmpty))
      return;
    // Retrying an uncertain write must keep its original key and audience.
    // A rejected draft can be sent to a new audience only after review.
    final before = room;
    if (pending == null && reviewAudience) {
      final confirmed = await editTeam(
        context,
        api,
        '核对会话后发送',
        const [],
        (_) async => {},
        note: [
          '${labelOf(before)} · v${before['version']}',
          '外部渠道 · ${externalPolicy(before)}',
          modelPolicy(before),
          '当前可见成员',
          for (final m in members)
            '${person(m)}${m['kind'] == 'agent' ? ' · AI' : m['guest'] == true ? ' · 访客' : ''}',
          if (files.isNotEmpty) '附件 · ${files.map((f) => f['name']).join('、')}',
          '确认后将向当前会话发送草稿。',
        ].join('\n'),
        action: '确认发送',
        refresh: false,
        scope: mentionDialogs,
      );
      if (!valid ||
          confirmed == null ||
          before['version'] != room['version'] ||
          guestAccessChanged(before, room)) return;
    }
    if (pending == null) pendingAudienceChanged = false;
    final body = pending ??= {
      'client_msg_id': const Uuid().v4(),
      'generation': history.generation,
      'room_version': before['version'],
      'text': composer.text,
      'mentions': mentions.toList(),
      'topic': topic,
      if (reply != null) 'reply_to': reply,
      'attachments': files.map(idOf).toList(),
      'skills': skills.toList(),
      if (limits != null) 'limits': limits,
    };
    setState(() {
      busy = true;
      reviewAudience = false;
      sendError = null;
    });
    try {
      final message = await api.post('$path/messages', body);
      if (!valid) return;
      setState(() {
        history.merge(message);
        composer.clear();
        files.clear();
        mentions.clear();
        skills.clear();
        limits = null;
        pending = null;
        reply = null;
      });
      if (scroll.hasClients) scroll.jumpTo(0);
      api.refresh();
    } catch (e) {
      if (!valid) return;
      setState(() {
        if (e is TeamError && !e.uncertain) pending = null;
        if (e is TeamError && e.status == 409) {
          reviewAudience = true;
          mentions.clear();
          skills.clear();
          limits = null;
          reply = null;
        } else {
          sendError = explain(e);
        }
      });
      refresh();
    } finally {
      if (valid) setState(() => busy = false);
    }
  }

  Future<void> attach() async {
    if (locked) return;
    setState(() => busy = true);
    try {
      final file = await uploadPrivate(api, path);
      if (valid && file != null) setState(() => files.add(file));
    } catch (e) {
      if (valid) notice(context, explain(e));
    } finally {
      if (valid) setState(() => busy = false);
    }
  }

  Future<void> mention() async {
    final before = room;
    final revision = before['version'];
    final choices = {
      for (final m in members)
        if (idOf(m) != api.user && m['kind'] == 'user') idOf(m): person(m),
      if (canDiscuss)
        for (final m in availableRoomAgents(room)) idOf(m): 'AI · ${person(m)}',
    };
    final value = await editTeam(
      context,
      api,
      '提及成员',
      [
        Field(
          'mentions',
          '按成员身份选择',
          initial: mentions.toList(),
          choices: choices,
          multiple: true,
        ),
      ],
      (v) async {
        if ((v['mentions'] as List).length > 16)
          throw const FormatException('每条消息最多提及 16 位成员。');
        if (members
                .where(
                  (m) =>
                      m['kind'] == 'agent' && v['mentions'].contains(idOf(m)),
                )
                .length >
            3)
          throw const FormatException('每轮最多提及三位 AI。');
        return v;
      },
      note: !canDiscuss
          ? '此群暂未开放模型讨论。'
          : hasRoomGuests(room)
          ? '本群有访客。仅列出对访客开放的 AI，最多提及三位。讨论不加载内部人格、职业、技能或记忆。'
          : '明确提及 AI 会发起一次讨论，最多三位。',
      action: '使用',
      refresh: false,
      scope: mentionDialogs,
    );
    if (!valid ||
        value == null ||
        revision != room['version'] ||
        guestAccessChanged(before, room)) return;
    setState(() {
      mentions
        ..clear()
        ..addAll(List<String>.from(value['mentions']));
      skills.clear();
      limits = null;
    });
  }

  Future<void> setTopic() async {
    final value = await editTeam(
      context,
      api,
      '设置发言话题',
      [Field('topic', '话题名称', initial: topic, hint: '留空返回主讨论。')],
      (v) async => v,
      refresh: false,
    );
    if (valid && value != null) setState(() => topic = value['topic']);
  }

  Future<void> find() async {
    final filters = await editTeam(
      context,
      api,
      '搜索本会话',
      const [Field('q', '关键词'), Field('topic', '话题')],
      (v) async => v,
      action: '查找',
      refresh: false,
    );
    if (!valid || filters == null) return;
    await browse(filters);
  }

  void returnToChat() {
    if (!valid) return;
    final chat = ModalRoute.of(context);
    Navigator.of(context).popUntil((route) => route == chat || route.isFirst);
  }

  void replyTo(Json message) {
    if (!valid || locked) return;
    returnToChat();
    setState(() {
      reply = idOf(message);
      replySeq = message['seq'];
      topic = message['topic'];
    });
  }

  void offerContinuation(Json item) {
    if (!valid || ModalRoute.of(context)?.isCurrent != true) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('${discussionTopic(item)} 已请求停止。结束后可重新提及 AI 发起讨论。'),
          action: SnackBarAction(
            label: '继续此话题',
            onPressed: () {
              if (!valid || locked) return;
              setState(() {
                if (topic != item['topic']) reply = null;
                topic = item['topic'];
              });
            },
          ),
        ),
      );
  }

  Future<void> browse(Json filters) {
    final selected = filters['topic'] ?? '';
    return openPage(
      context,
      selected == '' ? '搜索结果' : '话题 · $selected',
      MessageBrowser(
        api,
        path,
        history.generation,
        filters,
        onDenied: revoke,
        onReply: locked ? null : replyTo,
        onTopic: locked || selected == ''
            ? null
            : () {
                if (!valid || locked) return;
                returnToChat();
                setState(() {
                  topic = selected;
                  reply = null;
                });
              },
      ),
    );
  }

  Future<void> reference(String id) => openPage(
    context,
    '引用原文',
    TeamQuery(
      api,
      () => api.get('$path/messages/${segment(id)}'),
      (data) => TeamList([
        MessageExcerpt(api, path, data, onReply: locked ? null : replyTo),
      ]),
    ),
  );

  Future<void> messageAction(Json message, String action) async {
    final messages = switch (action) {
      'propose' => history.latest.where(taskSource).toList(),
      'export' => history.latest.where(exportable).toList(),
      _ => [message],
    };
    final guard = MessageReview(messages);
    if (!guard.current(history) ||
        !messages.any(
          (m) => idOf(m) == idOf(message) && m['version'] == message['version'],
        )) {
      notice(context, '来源消息已变化，请重新核对。');
      return;
    }
    review = guard;
    try {
      await actOnMessage(message, action, messages, guard);
    } finally {
      if (review == guard) review = null;
    }
  }

  Future<void> actOnMessage(
    Json message,
    String action,
    List<Json> messages,
    MessageReview guard,
  ) async {
    final id = idOf(message), url = '$path/messages/${segment(id)}';
    switch (action) {
      case 'reply':
        replyTo(message);
      case 'export':
        await exportMessages(
          context,
          api,
          room,
          message,
          messages,
          current: () => valid && review == guard && guard.current(history),
          scope: reviewDialogs,
        );
      case 'edit':
        await editTeam(
          context,
          api,
          '编辑消息',
          [
            Field(
              'text',
              '消息内容',
              required: true,
              initial: message['text'],
              lines: 3,
            ),
          ],
          (v) => api.send(
            url,
            method: 'PATCH',
            body: {...v, 'version': message['version']},
          ),
          scope: reviewDialogs,
        );
      case 'withdraw':
        await confirmTeam(
          context,
          api,
          '撤回消息？',
          '会话内的正文和附件将不可用，外部平台已送达的副本可能无法撤回。',
          () =>
              api.send('$url?version=${message['version']}', method: 'DELETE'),
          action: '撤回',
        );
      case 'propose':
        if (!canExecute) return;
        final task = await proposeTask(
          context,
          api,
          room,
          message,
          messages,
          current: () => valid && canExecute && review == guard,
          onPreview: guard.watch,
          scope: reviewDialogs,
        );
        if (task != null && valid && review == guard) {
          review = null;
          await openTask(context, api, task);
        }
      case 'memory':
        await recordMemory(
          context,
          api,
          room: room,
          source: message,
          dialogs: reviewDialogs,
        );
      case 'discussion':
        if (!canDiscuss) return;
        await startDiscussion(context, api, room, message, scope: reviewDialogs);
    }
  }

  Widget bubble(Json m) {
    final colors = Theme.of(context).colorScheme;
    final own = m['author_id'] == api.user && m['author_kind'] == 'user';
    final hidden = m['withdrawn'] == true;
    final parent = history.byId[m['reply_to']];
    final mine = own ? colors.surfaceContainerLow : colors.surface;
    final menu = <String, String>{
      if (!locked && m['task_id'] == null) 'reply': '回复',
      if (canExportRoom(api, room) && exportable(m)) 'export': '导出所选消息',
      if (taskSource(m) && canExecute) 'propose': '生成任务建议',
      if (own && taskSource(m) && canDiscuss && room['mode'] != 'mention')
        'discussion': '发起${modes[room['mode']]}讨论',
      if (!api.guest &&
          m['task_id'] == null &&
          members.any((m) => m['kind'] == 'agent'))
        'memory': '记录为记忆',
      if (own && m['task_id'] == null) 'edit': '编辑',
      if (taskSource(m) && (own || room['owner_id'] == api.user))
        'withdraw': '撤回',
    };
    return Align(
      alignment: own ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 660),
        margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
        padding: EdgeInsets.fromLTRB(own ? 14 : 2, 4, 10, 12),
        decoration: BoxDecoration(
          color: mine,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Text(
                  '${m['author_kind'] == 'agent' ? 'AI · ' : ''}${m['author_name']}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  '${dateOf(m['created'])} · #${m['seq']}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (!hidden && menu.isNotEmpty)
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.more_horiz, size: 18),
                    tooltip: '消息操作 ${m['seq']}',
                    onSelected: (a) => messageAction(m, a),
                    itemBuilder: (_) => [
                      for (final e in menu.entries)
                        PopupMenuItem(value: e.key, child: Text(e.value)),
                    ],
                  ),
              ],
            ),
            if (hidden)
              const Text('消息已撤回')
            else ...[
              if (m['topic'] != '')
                TextButton(
                  onPressed: () => browse({'topic': m['topic']}),
                  child: Text('# ${m['topic']}'),
                ),
              if (m['discussion_id'] != null && m['author_kind'] == 'user')
                Text(
                  '讨论补充 · ${shortId(m['discussion_id'])}',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              if (m['reply_to'] != null)
                TextButton.icon(
                  onPressed: parent?['withdrawn'] == true
                      ? null
                      : () => reference(m['reply_to']),
                  icon: const Icon(Icons.format_quote),
                  label: Text(
                    parent == null
                        ? '查看引用原文'
                        : parent['withdrawn'] == true
                        ? '引用消息已撤回'
                        : '回复 ${parent['author_name']} · ${parent['text']}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              if ((m['mentions'] as List).isNotEmpty)
                Text(
                  (m['mentions'] as List)
                      .map((id) => '@${nameFor(id)}')
                      .join(' · '),
                  style: TextStyle(color: colors.primary),
                ),
              if (m['task_id'] != null && room['internal'] == true)
                OutlinedButton.icon(
                  onPressed: () => openTask(context, api, m['task_id']),
                  icon: const Icon(Icons.task_alt),
                  label: Text(
                    '任务 · ${taskStates[m['task_state']] ?? '查看详情'} · ${shortId(m['task_id'])}',
                  ),
                )
              else if (m['text'] != '' && m['task_id'] == null)
                ReadableText(
                  m['text'],
                  style: const TextStyle(fontSize: 16, height: 1.5),
                ),
              for (final f in rows(m['attachments']))
                TextButton.icon(
                  onPressed: () =>
                      openPage(context, '私有附件', PrivateFile(api, path, f)),
                  icon: const Icon(Icons.attach_file),
                  label: Text('${f['name']} · ${f['size']} B'),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget tools() {
    final agents = members
        .where((m) => m['kind'] == 'agent' && mentions.contains(idOf(m)))
        .toList();
    return Material(
      borderRadius: BorderRadius.circular(20),
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (blockedRetry && pendingAudienceChanged)
              const Text('群内受众或访客权限已变化。原消息可能已送达，请核对会话后放弃重试。')
            else if (blockedRetry)
              const Text('模型讨论权限已变化。原消息可能已送达，请核对会话后放弃重试。')
            else if (reviewAudience)
              const Text('会话成员、设置或消息状态已变化。草稿已保留，请核对接收范围，按需重新选择提及和引用。')
            else if (sendError != null)
              Text(
                sendError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (pending != null && !busy)
              TextButton(
                onPressed: () async {
                  final confirmed = await confirmTeam(
                    context,
                    api,
                    '放弃重试？',
                    '原消息可能已被接收。请先核对会话，避免重复发送。',
                    () async => {},
                    action: '清空待发消息',
                  );
                  if (confirmed != null && valid)
                    setState(() {
                      pending = null;
                      composer.clear();
                      mentions.clear();
                      files.clear();
                      reply = null;
                      skills.clear();
                      limits = null;
                      sendError = null;
                    });
                },
                child: const Text('放弃重试'),
              ),
            if (mentions.isNotEmpty ||
                files.isNotEmpty ||
                topic != '' ||
                reply != null)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    if (reply != null)
                      InputChip(
                        label: Text(
                          '回复 #${history.byId[reply]?['seq'] ?? replySeq ?? '…'}',
                        ),
                        onDeleted: locked
                            ? null
                            : () => setState(() => reply = null),
                      ),
                    if (topic != '')
                      InputChip(
                        label: Text('# $topic'),
                        onDeleted: locked
                            ? null
                            : () => setState(() => topic = ''),
                      ),
                    for (final id in mentions)
                      InputChip(
                        label: Text('@${nameFor(id)}'),
                        onDeleted: locked
                            ? null
                            : () => setState(() {
                                mentions.remove(id);
                                skills.clear();
                                limits = null;
                              }),
                      ),
                    for (final f in files)
                      InputChip(
                        label: Text(f['name']),
                        onDeleted: locked
                            ? null
                            : () => setState(() => files.remove(f)),
                      ),
                  ],
                ),
              ),
            TextField(
              controller: composer,
              enabled: !locked,
              minLines: 1,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: '发送消息',
                hintText: '输入讨论内容',
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.fromLTRB(10, 8, 10, 10),
              ),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.alternate_email),
                        tooltip: '提及成员',
                        onPressed: locked ? null : mention,
                      ),
                      IconButton(
                        icon: const Icon(Icons.tag),
                        tooltip: '设置话题',
                        onPressed: locked ? null : setTopic,
                      ),
                      IconButton(
                        icon: const Icon(Icons.attach_file),
                        tooltip: '添加图片或文件',
                        onPressed: locked || files.length >= 4 ? null : attach,
                      ),
                      if (agents.isNotEmpty && canDiscuss)
                        TextButton.icon(
                          onPressed: locked
                              ? null
                              : () async {
                                  final before = room;
                                  bool current() =>
                                      valid &&
                                      canDiscuss &&
                                      room['version'] == before['version'] &&
                                      !guestAccessChanged(before, room);
                                  final value = await previewContext(
                                    context,
                                    api,
                                    room,
                                    agents,
                                    composer.text,
                                    skills,
                                    limits,
                                    scope: mentionDialogs,
                                    current: current,
                                  );
                                  if (value != null && current())
                                    setState(() {
                                      skills
                                        ..clear()
                                        ..addAll(
                                          List<String>.from(value['selected']),
                                        );
                                      limits = value['limits'];
                                    });
                                },
                          icon: const Icon(Icons.auto_stories_outlined),
                          label: Text(
                            hasRoomGuests(room)
                                ? '访客讨论预算'
                                : '技能与预算 · ${skills.length}',
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                FilledButton(
                  style: FilledButton.styleFrom(
                    shape: const StadiumBorder(),
                    minimumSize: const Size(42, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  onPressed: busy || blockedRetry ? null : send,
                  child: Text(
                    busy
                        ? '处理中'
                        : pending != null
                        ? '重试发送'
                        : reviewAudience
                        ? '核对后发送'
                        : '发送',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget discussion(Json item) {
    final preview = item['preview'] as String?;
    return Padding(
      key: ValueKey(idOf(item)),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'AI · ${discussionTopic(item)} · ${discussionStatus(item)}',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              if (item['budget'] != null)
                Text(
                  discussionProgress(item),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              if (canInterject(api, room, item))
                TextButton(
                  onPressed: locked
                      ? null
                      : () => interject(context, api, room, item),
                  child: const Text('补充发言'),
                ),
              StopDiscussion(
                api,
                room,
                item,
                onStopped: () => offerContinuation(item),
              ),
            ],
          ),
          if (preview != null && preview.isNotEmpty)
            Text(preview, maxLines: 2, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (revoked) return const SizedBox.shrink();
    final items = history.latest;
    final activeDiscussions = discussions.where(
      (d) => activeStatuses.contains(d['status']),
    );
    return LayoutBuilder(
      builder: (context, box) => Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * 0.42),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Material(
                    color: Theme.of(context).colorScheme.surface,
                    child: Row(
                      children: [
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            '${members.length} 人 · ${modes[room['mode']]}',
                            style: TextStyle(
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                              fontSize: 13,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.search),
                          tooltip: '搜索本会话',
                          onPressed: find,
                        ),
                        IconButton(
                          icon: const Icon(Icons.forum_outlined),
                          tooltip: '讨论记录',
                          onPressed: () => openPage(
                            context,
                            '讨论记录',
                            DiscussionList(api, room),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.tune),
                          tooltip: '会话设置',
                          onPressed: () => openPage(
                            context,
                            '会话设置',
                            RoomSettings(api, room),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (error != null)
                    ListTile(
                      title: Text(error!),
                      trailing: TextButton(
                        onPressed: refresh,
                        child: const Text('重试'),
                      ),
                    ),
                  for (final item in activeDiscussions.where(
                    (d) => d['topic'] == topic,
                  ))
                    discussion(item),
                  for (final item in activeDiscussions.where(
                    (d) => d['topic'] != topic,
                  ))
                    discussion(item),
                ],
              ),
            ),
          ),
          Expanded(
            child: history.cursor == null && error == null
                ? const Center(child: CircularProgressIndicator())
                : items.isEmpty
                ? const Blank(
                    '发送第一条消息。讨论不会自动创建执行任务。',
                    icon: Icons.forum_outlined,
                  )
                : ListView.builder(
                    reverse: true,
                    controller: scroll,
                    itemCount: items.length + (history.more ? 1 : 0),
                    itemBuilder: (_, index) => index == items.length
                        ? TextButton(
                            onPressed: () => refresh(older: true),
                            child: const Text('加载更早消息'),
                          )
                        : KeyedSubtree(
                            key: ValueKey(idOf(items[index])),
                            child: bubble(items[index]),
                          ),
                  ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * 0.46),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: SingleChildScrollView(reverse: true, child: tools()),
            ),
          ),
        ],
      ),
    );
  }
}
