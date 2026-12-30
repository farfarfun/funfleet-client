import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'common.dart';

bool installationOwner(Json me) =>
    me['space'] == 'default' && me['role'] == 'owner';

String? statusRestriction(Json me, Json member) {
  if (idOf(me) == idOf(member)) return '不能更改自己的账号状态';
  if (member['role'] == 'owner') return '无法在此更改所有者状态';
  if (member['role'] == 'admin' && me['role'] != 'owner') {
    return '仅所有者可以更改管理员状态';
  }
  if (!const ['admin', 'owner'].contains(me['role']) ||
      member['can_change_status'] == false) {
    return '当前账号无权更改此成员状态';
  }
  return null;
}

class MemberDirectory extends StatefulWidget {
  const MemberDirectory(this.api, this.members, this.invite, {super.key});
  final TeamApi api;
  final List<Json> members;
  final VoidCallback invite;

  @override
  State<MemberDirectory> createState() => _MemberDirectoryState();
}

class _MemberDirectoryState extends State<MemberDirectory> {
  String search = '', filter = '';
  int limit = 30;
  TeamApi get api => widget.api;

  Future<void> change(Json member) async {
    final disable = member['enabled'] == true;
    await confirmTeam(
      context,
      api,
      disable ? '停用成员？' : '恢复成员？',
      [
        '${labelOf(member)} · ${idOf(member)}',
        if (disable)
          '此账号在所有空间都将停用。会话、渠道授权和未使用的邀请将失效，未发送的附件会被移除，相关任务与讨论会中断。'
        else
          '此账号在所有空间恢复登录资格。已撤销的会话、授权和邀请不会自动恢复。',
        '需要最近五分钟内完成认证。',
      ].join('\n\n'),
      () {
        if (!mounted || api.closed) throw const TeamError(403);
        final latest = widget.members
            .where((m) => idOf(m) == idOf(member))
            .firstOrNull;
        if (latest == null ||
            statusRestriction(api.me, latest) != null ||
            latest['enabled'] != member['enabled'] ||
            latest['role'] != member['role'] ||
            latest['name'] != member['name']) {
          throw const FormatException('成员资料或权限已变化，请关闭窗口后重新核对。');
        }
        return api.post('/members/${segment(idOf(member))}/status', {
          'enabled': !disable,
        });
      },
      action: disable ? '确认停用' : '确认恢复',
      danger: disable,
    );
  }

  Widget row(Json member) {
    final restriction = statusRestriction(api.me, member);
    final enabled = member['enabled'] == true;
    return ListTile(
      key: ValueKey(idOf(member)),
      leading: Icon(enabled ? Icons.person_outline : Icons.person_off_outlined),
      title: Text(labelOf(member)),
      subtitle: ReadableText(
        [
          '${roleName(member)} · ${enabled ? '正常' : '已停用'}',
          idOf(member),
          if (restriction != null) restriction,
        ].join('\n'),
      ),
      trailing: restriction != null
          ? null
          : TextButton(
              onPressed: () => change(member),
              child: Text(enabled ? '停用' : '恢复'),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = widget.members.where((m) {
      if (filter != '' && (m['enabled'] == true) != (filter == 'active')) {
        return false;
      }
      return labelOf(m).toLowerCase().contains(search) ||
          idOf(m).toLowerCase().contains(search);
    }).toList();
    return Section(
      '空间成员',
      [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  labelText: '搜索成员姓名或用户 ID',
                ),
                onChanged: (v) => setState(() {
                  search = v.trim().toLowerCase();
                  limit = 30;
                }),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final entry in const {
                    '': '全部',
                    'active': '正常',
                    'disabled': '已停用',
                  }.entries)
                    ChoiceChip(
                      selected: filter == entry.key,
                      label: Text(entry.value),
                      onSelected: (_) => setState(() {
                        filter = entry.key;
                        limit = 30;
                      }),
                    ),
                ],
              ),
              Text('符合条件 ${visible.length} 人，共 ${widget.members.length} 人'),
            ],
          ),
        ),
        for (final member in visible.take(limit)) row(member),
        if (visible.length > limit)
          TextButton(
            onPressed: () => setState(() => limit += 30),
            child: const Text('显示更多成员'),
          ),
      ],
      actions: [
        FilledButton.icon(
          onPressed: widget.invite,
          icon: const Icon(Icons.person_add_outlined),
          label: const Text('邀请成员'),
        ),
      ],
    );
  }
}

String healthBytes(dynamic value) {
  if (value is! int || value < 0) return '无法获取';
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  var size = value.toDouble();
  var index = 0;
  while (size >= 1024 && index + 1 < units.length) {
    size /= 1024;
    index++;
  }
  return '${size.toStringAsFixed(index == 0 ? 0 : 1)} ${units[index]}';
}

String healthAge(dynamic seconds) {
  if (seconds is! int || seconds < 0) return '无法获取';
  final time = Duration(seconds: seconds);
  return [
    if (time.inDays > 0) '${time.inDays} 天',
    if (time.inHours > 0) '${time.inHours % 24} 小时',
    if (time.inMinutes > 0) '${time.inMinutes % 60} 分',
    '${seconds % 60} 秒',
  ].join(' ');
}

class SiteHealth extends StatelessWidget {
  const SiteHealth(this.api, {super.key});
  final TeamApi api;

  @override
  Widget build(BuildContext context) {
    if (!installationOwner(api.me)) return const Blank('仅安装所有者可查看。');
    return TeamQuery(api, () => api.get('/audit/health'), (data) {
      String count(String key, [String unit = '']) {
        final n = data[key];
        return n is int && n >= 0 ? '$n$unit' : '无法获取';
      }

      final locks = data['db_lock_count'], wait = data['db_lock_wait_us'];
      final average = locks is int && locks > 0 && wait is int && wait >= 0
          ? '${(wait / locks).toStringAsFixed(1)} 微秒'
          : '无法获取';
      Widget metric(String title, String value) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Wrap(
          spacing: 16,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(title),
            Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
      );
      return TeamList([
        Section(
          'Hub 与存储',
          [
            metric('已运行', healthAge(data['uptime_seconds'])),
            metric('数据库文件', healthBytes(data['database_bytes'])),
            metric('所在磁盘可用空间', healthBytes(data['available_bytes'])),
            metric('成功写入', count('writes')),
            metric('写入错误', count('write_errors')),
            metric('最近一次写入耗时', count('last_write_ms', ' 毫秒')),
            metric('最长写入耗时', count('max_write_ms', ' 毫秒')),
            metric('数据库锁平均等待', average),
            metric('数据库锁最长等待', count('max_db_lock_wait_us', ' 微秒')),
          ],
          note: '从本次 Hub 启动开始统计。锁等待包含团队读写请求，写入耗时从取得锁后计算。查看需要最近五分钟内完成认证。',
          actions: [
            TextButton.icon(
              onPressed: api.refresh,
              icon: const Icon(Icons.refresh),
              label: const Text('刷新状态'),
            ),
          ],
        ),
        Section('执行资源与协作', [
          metric('在线资源', count('active_runners')),
          metric('离线资源', count('offline_runners')),
          metric('排队任务', count('queued_tasks')),
          metric('停止中或结果未知的任务', count('unresolved_tasks')),
          metric('活动讨论', count('active_discussions')),
          metric('近一小时讨论用量（含预留）', count('discussion_tokens_hour', ' tokens')),
        ], note: '仅统计已启用的资源。Hub 本次启动后，最近 60 秒内有轮询或上报的资源视为在线。'),
        Section('渠道投递', [
          metric('待完成', count('pending_deliveries')),
          metric('最长等待时间', healthAge(data['oldest_pending_seconds'])),
          metric('失败', count('failed_deliveries')),
          metric('结果未知', count('unknown_deliveries')),
          metric('近一小时新增', count('deliveries_hour')),
          metric('其中已失败', count('failures_hour')),
        ]),
      ]);
    });
  }
}
