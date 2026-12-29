import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

typedef Json = Map<String, dynamic>;

List<Json> rows(dynamic data) =>
    data is List ? data.whereType<Json>().toList() : const [];

// Project guests can see that a conversation belongs to a project without
// receiving the project's identifier. Older Hubs return the identifier only.
bool isProjectRoom(Json room) =>
    room['project_bound'] == true || room['project_id'] != null;

bool hasRoomGuests(Json room) => room['has_guests'] is bool
    ? room['has_guests'] as bool
    : rows(room['members']).any(
        (m) => m['kind'] == 'user' && m['guest'] == true,
      );

// The Hub independently chooses a guest profile for everyone in a mixed
// conversation. Membership alone does not make a role available to speak.
Iterable<Json> availableRoomAgents(Json room) {
  final guests = hasRoomGuests(room);
  return rows(room['members']).where(
    (m) => m['kind'] == 'agent' && (!guests || m['guest_ready'] == true),
  );
}

bool guestAccessChanged(Json before, Json after) {
  final guests = hasRoomGuests(before);
  if (guests != hasRoomGuests(after)) return true;
  if (!guests) return false;
  return before['version'] != after['version'] ||
      !setEquals(
        availableRoomAgents(before).map(idOf).toSet(),
        availableRoomAgents(after).map(idOf).toSet(),
      );
}

Future<List<Json>> conversationContacts(TeamApi api) async {
  try {
    return rows((await api.get('/conversations/contacts'))['users']);
  } on TeamError catch (e) {
    if (e.status != 404) rethrow;
    // Older Hubs only offer the space directory to managers.
    if (!api.manager) return const [];
    return rows((await api.get('/members'))['members']);
  }
}

String idOf(Json row) => row['id'] as String;
String segment(String id) {
  if (id.isEmpty || id == '.' || id == '..') throw const FormatException();
  return Uri.encodeComponent(id);
}

String labelOf(Json item) => item['name'] as String? ?? idOf(item);

class TeamError implements Exception {
  const TeamError(this.status, [this.code = '']);
  final int status;
  final String code;

  bool get denied => status == 401 || status == 403 || status == 404;
  bool get uncertain => status == 0 || status >= 500;

  @override
  String toString() => switch (code) {
    'REAUTH_REQUIRED' || 'REAUTHENTICATE' => '请前往「我的账号」选择「重新认证」。',
    'INVITE_INVALID' || 'INVITE_EXPIRED' => '邀请无效、过期或已用完，请申请新邀请。',
    'BUDGET_EXHAUSTED' => '本轮预算已用完。',
    'CURSOR_EXPIRED' => '消息游标已过期，请刷新。',
    _ => switch (status) {
      400 || 422 => '内容不符合要求，请检查填写的资料。',
      401 => '登录已失效，请重新登录。',
      403 => '当前账号没有这项权限，或需要从账号页重新认证。',
      404 => '内容已移除或不再可见。',
      409 => '记录已经变化，请刷新后核对最新版本。',
      410 => '此操作已过期，请重新发起。',
      413 => '文件或正文超过限制。',
      429 => '操作过于频繁，请稍后重试。',
      503 => '服务暂不可用，请稍后再试。',
      _ => '未能确认请求结果，请检查网络并刷新。',
    },
  };
}

String explain(Object error) => error is TeamError
    ? error.toString()
    : error is FormatException && error.message.isNotEmpty
    ? error.message
    : '无法读取资料，请刷新后重试。';

/// An instance belongs to exactly one cookie session and one selected space.
/// Destroying it invalidates in-flight replies, including those from dialogs.
class TeamApi extends ChangeNotifier {
  TeamApi(this.origin, this.client, {this.space, required this.onExpired});

  final Uri origin;
  final http.Client client;
  final String? space;
  final VoidCallback onExpired;
  Json me = {}, features = {};
  bool _closed = false;
  bool get closed => _closed;
  String get user => idOf(me);
  bool get manager => const ['owner', 'admin'].contains(me['role']);
  bool get guest => me['role'] == 'guest';
  Timer? _refresh, _expiry;
  DateTime? _deadline;
  bool get expired =>
      _deadline != null && !DateTime.now().isBefore(_deadline!);

  Future<Json> identity() async {
    final sent = DateTime.now();
    final profile = await get('/me');
    if (_closed) throw const TeamError(401);
    final expires = profile['expires_at'], server = profile['server_time'];
    if (expires is! int || (server != null && server is! int)) {
      throw const TeamError(401);
    }
    // Count from request start and allow for the Hub's whole-second clock.
    final deadline = server is int
        ? sent.add(Duration(seconds: expires - server - 1))
        : DateTime.fromMillisecondsSinceEpoch(expires * 1000);
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) throw const TeamError(401);
    if (_deadline == null || deadline.isBefore(_deadline!)) {
      _deadline = deadline;
      _expiry?.cancel();
      _expiry = Timer(remaining, onExpired);
    }
    return profile;
  }

  void refresh() {
    if (_closed || _refresh != null) return;
    _refresh = Timer(const Duration(milliseconds: 100), () {
      _refresh = null;
      if (!_closed) notifyListeners();
    });
  }

  http.Request _request(String method, String path, [Json? body]) {
    if (_closed || expired) throw const TeamError(401);
    final url = origin.resolve('/api/v2$path');
    if (url.origin != origin.origin || !url.path.startsWith('/api/v2/')) {
      throw const FormatException();
    }
    final request = http.Request(method, url)
      ..followRedirects = false
      ..headers['Accept'] = 'application/json'
      ..headers['Cache-Control'] = 'no-store';
    final selected = space ?? me['space'];
    if (selected != null) request.headers['X-FunFleet-Space'] = selected;
    if (me['session'] != null)
      request.headers['X-FunFleet-Session'] = me['session'];
    if (method != 'GET') {
      // Browser sets Origin and the HttpOnly cookie, never a v1 bearer.
      request.headers['Content-Type'] = 'application/json';
      if (body != null) request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    return request;
  }

  Future<Json> get(String path) => send(path, method: 'GET');
  Future<Json> post(String path, [Json body = const {}]) =>
      send(path, body: body);

  Future<Json> send(String path, {String method = 'POST', Json? body}) async {
    try {
      final response = await client
          .send(_request(method, path, body))
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 20));
      if (_closed || expired) throw const TeamError(401);
      final status = response.statusCode;
      if (status == 401 && me.isNotEmpty) onExpired();
      Json? data;
      try {
        if (response.bodyBytes.isEmpty) {
          data = {};
        } else {
          final decoded = jsonDecode(utf8.decode(response.bodyBytes));
          if (decoded is Json) data = decoded;
        }
      } on FormatException {
        // The disabled, personal Hub may answer with a plain 404.
      }
      if (status < 200 || status >= 300) {
        throw TeamError(status, data?['error']?.toString() ?? '');
      }
      if (data == null) throw const TeamError(502);
      return data;
    } on TeamError {
      rethrow;
    } catch (_) {
      throw const TeamError(0);
    }
  }

  Future<void> events(VoidCallback invalidate) async {
    final request = _request('GET', '/events')
      ..headers['Accept'] = 'text/event-stream';
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 15));
    if (_closed || expired) return;
    if (response.statusCode == 401) onExpired();
    if (response.statusCode != 200) throw TeamError(response.statusCode);
    invalidate(); // also catch changes made during reconnect
    await for (final line
        in response.stream
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .timeout(const Duration(seconds: 50))) {
      if (_closed || expired) return;
      if (line.startsWith('data:') || line == 'event: refresh') invalidate();
    }
  }

  @override
  void dispose() {
    _closed = true;
    _refresh?.cancel();
    _expiry?.cancel();
    client.close();
    super.dispose();
  }
}
