import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'common.dart';
import 'rooms.dart' show externalPolicies, roomProject;

const _platforms = {
  'wechat': '微信小程序',
  'dingtalk': '钉钉',
  'telegram': 'Telegram',
};
const _deliveryStates = {
  'unknown': '回执待核对',
  'failed': '投递失败',
  'copied': '外部副本可能仍可见',
  'retry': '等待重试',
};
String _platform(Json item) => _platforms[item['provider']] ?? '已停用平台';
String _account(Json link) =>
    '${_platform(link)} · ${link['app']} · ${link['account']}';
bool _ready(Json app) => app['enabled'] == true && app['paused'] != true;

Map<String, String> notificationModes(Json app, Json room, Json link) {
  final push =
      _ready(app) &&
      link['active'] == true &&
      app['capabilities']?['push'] == true;
  return {
    'off': '关闭通知',
    if (push && const ['notice', 'full'].contains(room['external']))
      'notice': '仅通用提醒',
    if (push && room['external'] == 'full' && app['provider'] != 'wechat')
      'full': '允许发送正文',
  };
}

List<Json> unsubscribedRooms(Json app, Json link, List<Json> rooms) {
  final subscribed = {
    for (final row in rows(link['subscriptions'])) row['room_id'],
  };
  return [
    for (final room in rooms)
      if (!subscribed.contains(idOf(room)) &&
          notificationModes(app, room, link).length > 1)
        room,
  ];
}

Map<String, String> channelRoomNames(List<Json> rooms) {
  final labels = <String>{}, clashes = <String>{};
  for (final room in rooms) {
    if (!labels.add(person(room))) clashes.add(person(room));
  }
  return {
    for (final room in rooms)
      idOf(room): [
        if (clashes.contains(person(room)))
          '${labelOf(room)} · ${idOf(room)}'
        else
          person(room),
        if (room['kind'] == 'direct')
          '单聊'
        else if (room['kind'] == 'group')
          roomProject(room),
      ].join(' · '),
  };
}

String _subscription(Json item) => [
  externalPolicies[item['mode']] ?? '关闭',
  if (item['thread'] != null) '话题 ${item['thread']}',
].join(' · ');

Json channelPreference(Json link, Json room, Json values) {
  final String thread = values['mode'] == 'off' ? '' : values['thread'] ?? '';
  if (thread.isNotEmpty) {
    if (!RegExp(r'^[1-9][0-9]{0,18}$').hasMatch(thread) ||
        (thread.length == 19 && thread.compareTo('9223372036854775807') > 0)) {
      throw const FormatException('请填写有效的正整数话题 ID 或留空。');
    }
    if (rows(link['subscriptions']).any(
      (row) => row['room_id'] != idOf(room) && row['thread'] == thread,
    )) {
      throw const FormatException('此话题已绑定其他会话，请先解除原绑定或选择新话题。');
    }
  }
  return {
    'connection_id': idOf(link),
    'room_id': idOf(room),
    'mode': values['mode'],
    if (thread != '') 'thread': thread,
  };
}

// The Hub binds the previous route to the preview. Read the subscription
// after that preview to guard against edits in another tab before it began.
bool matchesSubscription(
  Json link,
  Json room,
  Json? existing,
  Json request,
  Json preview,
  Json state,
) {
  if (preview['account'] != link['account'] ||
      preview['room_name'] != labelOf(room) ||
      preview['mode'] != request['mode'] ||
      preview['thread'] != request['thread']) {
    return false;
  }
  final current = rows(state['connections'])
      .where((c) => idOf(c) == idOf(link))
      .firstOrNull;
  if (current == null ||
      current['app'] != link['app'] ||
      current['account'] != link['account'] ||
      (request['mode'] != 'off' && current['active'] != true)) {
    return false;
  }
  final subscription = rows(current['subscriptions'])
      .where((s) => s['room_id'] == idOf(room))
      .firstOrNull;
  if (existing == null) return subscription == null;
  return subscription != null &&
      subscription['mode'] == existing['mode'] &&
      subscription['thread'] == existing['thread'];
}

Json deliveryDecision(Json item, Json values) {
  if (values['decision'] == 'retry' && values['checked'] != true) {
    throw const FormatException('补投前须确认平台尚未收到原消息。');
  }
  return {'id': idOf(item), 'decision': values['decision']};
}

Future<void> pairChannel(BuildContext context, TeamApi api) async {
  final preview = await editTeam(
    context,
    api,
    '绑定渠道',
    const [
      Field(
        'code',
        '一次性配对码',
        secret: true,
        required: true,
        hint: '在原设备发起配对，输入显示的 16 位代码。',
      ),
    ],
    (v) => api.post('/channels/pair/preview', v),
    note: '仅输入你本人设备上生成的代码。预览会使用该码，取消后需重新发起。',
    action: '核对身份',
    refresh: false,
  );
  if (preview == null || !context.mounted) return;
  final result = await confirmTeam(
    context,
    api,
    '批准这台设备配对？',
    [
      '团队账号 · ${person(api.me)}',
      '平台账号 · ${_account(preview)}',
      '有效期至 ${dateOf(preview['expires_at'])}',
      '请与原设备逐项核对。配对不会自动开通群通知。',
    ].join('\n\n'),
    () => api.post('/channels/pair/approve', {'id': idOf(preview)}),
    action: '批准配对',
    danger: false,
  );
  if (result?['approved'] == true && context.mounted)
    notice(context, '请返回原设备核对团队身份并完成配对。');
}

Future<void> _chooseRoom(BuildContext context, TeamApi api, Json item) async {
  final preview = await editTeam(
    context,
    api,
    '选择要发往的会话',
    [
      Field(
        'room_id',
        '目标会话',
        required: true,
        choices: channelRoomNames(rows(item['rooms'])),
      ),
    ],
    (v) => api.post('/channels/pending/preview', {'id': idOf(item), ...v}),
    note:
        '${item['app']} · ${dateOf(item['expires_at'])} 前有效\n\n${item['text']}',
    action: '预览消息',
    refresh: false,
  );
  if (preview == null || !context.mounted) return;
  final sent = await confirmTeam(
    context,
    api,
    '确认发往「${preview['room_name']}」？',
    '会话 ID · ${preview['room_id']}\n发言人 · ${person(api.me)}\n\n${preview['text']}',
    () => api.post('/channels/pending/confirm', {'id': idOf(preview)}),
    action: '发送消息',
    danger: false,
  );
  if (sent != null && context.mounted) notice(context, '已发送到选定会话。');
}

Future<void> _preference(
  BuildContext context,
  TeamApi api,
  Json link,
  Json app,
  List<Json> rooms, {
  Json? existing,
}) async {
  String? roomId = existing?['room_id'];
  if (roomId == null) {
    final optionsList = unsubscribedRooms(app, link, rooms);
    if (optionsList.isEmpty) {
      notice(
        context,
        rows(link['subscriptions']).isEmpty
            ? '暂无允许外发通知的会话。'
            : '暂无可新增通知的会话。请从已有订阅旁的「更改」调整范围。',
      );
      return;
    }
    final choice = await editTeam(
      context,
      api,
      '选择通知会话',
      [
        Field(
          'room_id',
          '会话',
          choices: channelRoomNames(optionsList),
          required: true,
        ),
      ],
      (v) async => v,
      note: _account(link),
      action: '下一步',
      refresh: false,
    );
    if (!context.mounted || choice == null) return;
    roomId = choice['room_id'];
  }
  final room = rooms.where((r) => idOf(r) == roomId).firstOrNull;
  if (room == null) {
    notice(context, '该会话已不可见，请刷新。');
    return;
  }
  final modes = notificationModes(app, room, link);
  if (existing == null) modes.remove('off');
  final preview = await editTeam(
    context,
    api,
    '设置外部通知',
    [
      Field(
        'mode',
        '通知范围',
        required: true,
        choices: modes,
        initial: modes.containsKey(existing?['mode'])
            ? existing!['mode']
            : existing == null
            ? ''
            : 'off',
      ),
      if (app['provider'] == 'telegram' &&
          app['capabilities']?['topics'] == true)
        Field(
          'thread',
          'Telegram 话题 ID（可选）',
          initial: existing?['thread'] ?? '',
          when: (v) => v['mode'] != 'off',
          hint: '同一话题仅可用于一个会话。填写正整数。',
        ),
    ],
    (v) async {
      try {
        final request = channelPreference(link, room, v);
        final result = await api.post('/channels/preview', request);
        final state = await api.get('/channels');
        if (!matchesSubscription(link, room, existing, request, result, state)) {
          api.refresh();
          throw const FormatException('会话、设备或原订阅已变化。请取消并核对最新通知设置。');
        }
        return result;
      } on TeamError catch (e) {
        if (app['provider'] == 'telegram' && e.status == 409)
          throw const FormatException('请先在 Bot 私聊中发送 /start，并检查话题是否已被占用。');
        rethrow;
      }
    },
    note: [
      '${labelOf(room)} · ${idOf(room)} → ${_account(link)}',
      if (existing != null) '当前订阅 · ${_subscription(existing)}',
      '会话外发上限 · ${externalPolicies[room['external']] ?? '关闭'}',
      if (app['provider'] == 'wechat') '微信仅支持提醒。还需在小程序内授权有效模板，提醒次数受平台限制。',
      if (app['provider'] == 'telegram') '请先在 Bot 私聊中发送 /start。',
    ].join('\n\n'),
    action: '预览通知',
    refresh: false,
  );
  if (preview == null || !context.mounted) return;
  final result = await confirmTeam(
    context,
    api,
    '确认通知范围',
    [
      '来源 · ${preview['room_name']} · ${idOf(room)}',
      '目标 · ${_platform(link)} · ${link['app']} · ${preview['account']}',
      if (existing != null) '当前订阅 · ${_subscription(existing)}',
      '新设置 · ${_subscription(preview)}',
      '投递示例\n${preview['sample']}',
      '有效期至 ${dateOf(preview['expires_at'])}',
    ].join('\n\n'),
    () async {
      try {
        return await api.post('/channels/confirm', {'id': idOf(preview)});
      } on TeamError catch (e) {
        if (e.status != 409 && e.status != 410) rethrow;
        api.refresh();
        throw const FormatException('通知预览已失效，请取消并重新预览。');
      }
    },
    action: '确认变更',
    danger: preview['mode'] == 'full',
  );
  if (result != null && context.mounted) notice(context, '通知设置已更新。');
}

class Channels extends StatelessWidget {
  const Channels(this.api, {super.key});
  final TeamApi api;
  Future<void> control(
    BuildContext context,
    Json app, {
    bool revoke = false,
  }) async {
    final pause = revoke || app['paused'] != true;
    final verb = revoke
        ? '撤销应用授权'
        : pause
        ? '暂停应用'
        : '恢复应用';
    await confirmTeam(
      context,
      api,
      '$verb？',
      [
        '${_platform(app)} · ${app['app']}',
        if (revoke)
          '将暂停此应用，撤销本空间对应的全部渠道设备、订阅及待配对请求。账号归属保留，恢复后需原用户重新配对。仅本人可以解绑。已送达的外部副本可能仍可见。'
        else if (pause)
          '此渠道将暂时停止收发，已绑定设备和通知设置仍保留。'
        else
          '将恢复符合当前策略和权限要求的收发。',
      ].join('\n\n'),
      () => api.post('/channels/admin', {
        'app': app['app'],
        'paused': pause,
        if (revoke) 'revoke': true,
      }),
      action: verb,
      danger: pause,
    );
  }

  Future<void> resolve(BuildContext context, Json item) async {
    await editTeam(
      context,
      api,
      '核对投递',
      [
        const Field(
          'decision',
          '核对结论',
          required: true,
          choices: {'sent': '已在平台收到', 'cancel': '停止投递', 'retry': '确认未收到，补投一次'},
        ),
        Field(
          'checked',
          '已核对收件设备和平台回执，原消息未送达',
          initial: false,
          when: (v) => v['decision'] == 'retry',
        ),
      ],
      (v) => api.post('/channels/resolve', deliveryDecision(item, v)),
      note: '${item['app']} · ${idOf(item)}\n无法确定结果时请取消，保持待核对状态。补投可能导致第三方重复显示。',
      action: '提交结论',
      danger: true,
    );
  }

  @override
  Widget build(BuildContext context) => TeamQuery(
    api,
    () async => {
      ...await api.get('/channels'),
      ...await api.get('/channels/pending'),
      ...await api.get('/conversations'),
    },
    (data) {
      final apps = rows(data['apps']);
      final links = rows(data['connections']);
      final drafts = rows(data['pending']);
      final failures = rows(data['deliveries']);
      final rooms = rows(data['conversations']);
      final names = channelRoomNames(rooms);
      final manager = data['manage'] == true;
      final active = api.features['channels'] == true && apps.any(_ready);
      return TeamList([
        Section(
          '我的渠道',
          [
            if (links.isEmpty)
              const ListTile(
                leading: Icon(Icons.link_off),
                title: Text('尚未绑定渠道'),
              ),
          ],
          note: active
              ? '平台登录、设备绑定和群通知分别授权。新设备默认不外发正文。'
              : '当前没有可用渠道。仍可在团队页面聊天和查看未读。',
          actions: [
            if (active)
              FilledButton.icon(
                onPressed: () => pairChannel(context, api),
                icon: const Icon(Icons.add_link),
                label: const Text('绑定渠道'),
              ),
          ],
        ),
        for (final link in links)
          connection(
            context,
            link,
            apps.where((a) => a['app'] == link['app']).firstOrNull ??
                <String, dynamic>{},
            rooms,
            names,
          ),
        if (drafts.isNotEmpty)
          Section('待选择会话的消息', [
            for (final draft in drafts)
              ListTile(
                title: Text(
                  draft['text'],
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  '${draft['app']} · ${dateOf(draft['expires_at'])} 前有效',
                ),
                trailing: TextButton(
                  onPressed: () => _chooseRoom(context, api, draft),
                  child: const Text('选会话'),
                ),
              ),
          ], note: '渠道未能唯一匹配收件会话。预览确认前不会发送。'),
        if (apps.isNotEmpty)
          Section('平台能力', [
            for (final app in apps)
              ExpansionTile(
                title: Text('${_platform(app)} · ${app['app']}'),
                subtitle: Text(
                  app['paused'] == true
                      ? '已暂停'
                      : app['enabled'] == true
                      ? '已配置'
                      : '不可用',
                ),
                children: [
                  ListTile(
                    title: Text(
                      [
                        for (final entry in const {
                          'push': '主动投递',
                          'reply': '回复',
                          'topics': '话题',
                          'mini_app': '平台内应用',
                          'recall': '撤回',
                        }.entries)
                          if (app['capabilities']?[entry.key] == true)
                            entry.value,
                      ].join(' · '),
                    ),
                    subtitle: Text(
                      '文本上限 ${app['capabilities']?['max_bytes'] ?? '—'} 字节。实际能力以平台授权为准。',
                    ),
                  ),
                  if (manager && app['launch_url'] != null)
                    ListTile(
                      title: const Text('平台内入口'),
                      subtitle: ReadableText(app['launch_url']),
                    ),
                  if (manager)
                    Wrap(
                      spacing: 8,
                      children: [
                        OutlinedButton(
                          onPressed: () => control(context, app),
                          child: Text(app['paused'] == true ? '恢复应用' : '暂停应用'),
                        ),
                        TextButton(
                          onPressed: () => control(context, app, revoke: true),
                          child: const Text('撤销应用授权'),
                        ),
                      ],
                    ),
                ],
              ),
          ], note: '当前 Hub 的配置清单。平台资质、模板及真机表现需另外验证。'),
        if (failures.isNotEmpty)
          Section('投递记录', [
            for (final item in failures)
              ListTile(
                title: Text(
                  '${item['app']} · ${_deliveryStates[item['state']] ?? item['state']}',
                ),
                subtitle: Text(
                  '${names[item['room_id']] ?? '不可见会话'} · 尝试 ${item['attempts']} 次\n${item['reason'] ?? ''}',
                ),
                trailing:
                    manager &&
                        const ['unknown', 'failed'].contains(item['state'])
                    ? TextButton(
                        onPressed: () => resolve(context, item),
                        child: const Text('核对'),
                      )
                    : null,
              ),
          ], note: '最近 100 条异常或重试记录。回执不明时请先核实平台状态。'),
      ]);
    },
  );

  Widget connection(
    BuildContext context,
    Json link,
    Json app,
    List<Json> rooms,
    Map<String, String> names,
  ) {
    final active = link['active'] == true && _ready(app);
    final subscriptions = rows(link['subscriptions']);
    return Section(
      _account(link),
      [
        if (subscriptions.isEmpty) const ListTile(title: Text('尚未开启外部通知')),
        for (final sub in subscriptions)
          ListTile(
            title: Text(names[sub['room_id']] ?? '不可见会话'),
            subtitle: Text(_subscription(sub)),
            trailing: names.containsKey(sub['room_id'])
                ? TextButton(
                    onPressed: () => _preference(
                      context,
                      api,
                      link,
                      app,
                      rooms,
                      existing: sub,
                    ),
                    child: const Text('更改'),
                  )
                : null,
          ),
      ],
      note: active
          ? (app['capabilities']?['push'] == true)
                ? '连接有效，通知范围按会话设置。'
                : '此平台暂不支持主动投递。'
          : '连接暂不可用，请检查设备和授权状态。',
      actions: [
        if (active && app['capabilities']?['push'] == true)
          OutlinedButton(
            onPressed: () => _preference(context, api, link, app, rooms),
            child: const Text('设置通知'),
          ),
        TextButton(
          onPressed: () => confirmTeam(
            context,
            api,
            '解除绑定？',
            '${_account(link)}\n将撤销对应设备登录、通知和待投递内容。已送达的外部副本可能仍可见。',
            () => api.post('/channels/unlink', {'connection_id': idOf(link)}),
            action: '解除绑定',
          ),
          child: const Text('解绑'),
        ),
      ],
    );
  }
}
