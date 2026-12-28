import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

class GithubCredential extends StatefulWidget {
  const GithubCredential({
    super.key,
    required this.client,
    required this.uri,
    required this.headers,
  });
  final http.Client client;
  final Uri uri;
  final Map<String, String> headers;

  @override
  State<GithubCredential> createState() => _GithubCredentialState();
}

class _GithubCredentialState extends State<GithubCredential> {
  final token = TextEditingController();
  Map? status;
  String? error;
  bool busy = false, confirm = false;

  @override
  void initState() {
    super.initState();
    load('GET');
  }

  @override
  void dispose() {
    token.dispose();
    super.dispose();
  }

  Future<void> load(String method) async {
    if (busy) return;
    final client = widget.client;
    final uri = widget.uri;
    final headers = widget.headers;
    final revision = status?['revision'];
    final value = token.text.trim();
    if (method == 'PUT' && value.isEmpty) {
      setState(() => error = '请填写 GitHub 令牌');
      return;
    }
    setState(() {
      busy = true;
      confirm = false;
      error = null;
      token.clear();
    });
    try {
      final target = switch (method) {
        'DELETE' => uri.replace(
          queryParameters: {'expectedRevision': '$revision'},
        ),
        'POST' => uri.replace(path: '${uri.path}/recheck'),
        _ => uri,
      };
      final request = http.Request(method, target)
        ..followRedirects = false
        ..headers.addAll(headers);
      if (method == 'PUT') {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode({
          'token': value,
          'expectedRevision': revision,
        });
      }
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 20));
      if (!mounted) return;
      if (response.statusCode == 200 || response.statusCode == 409) {
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        status = response.statusCode == 409 ? data['status'] : data;
        if (response.statusCode == 409) error = '凭据已变更，已刷新。请核对后重试。';
      } else {
        error = switch (response.statusCode) {
          503 => '请检查 Hub 的 FUNFLEET_GITHUB_KEY',
          422 => 'GitHub 拒绝该令牌，旧凭据未更改',
          400 => '请检查令牌或刷新状态',
          429 => 'GitHub 请求受限，请稍后重试',
          _ => '操作失败，请刷新状态',
        };
      }
    } catch (_) {
      error = '无法确认操作结果，请刷新状态';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = status?['configured'] == true;
    final check = status?['check'];
    final count = check?['visibleRepoCount'];
    final repos = check?['visibleRepos'] as List? ?? const [];
    final more = check?['hasMoreRepos'] == true;
    final issue = check?['visibleReposError'] as String?;
    final delay = RegExp(r'retry in (\d+)s$').firstMatch(issue ?? '')?.group(1);
    final expires = DateTime.tryParse(check?['expiresAt'] ?? '');
    return AlertDialog(
      title: const Text('GitHub 凭据'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (busy) const LinearProgressIndicator(),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (saved) ...[
              Text("${check?['login'] ?? '未确认身份'} · ${status?['hint']}"),
              Text("检查结果 ${check?['result']} · ${check?['checkedAt']}"),
              if (check?['expiresAt'] != null)
                Text("到期时间 ${check['expiresAt']}"),
              if (check?['result'] == 'valid' &&
                  expires != null &&
                  !expires.isAfter(DateTime.now()))
                const Text('上次验证成功，但记录的到期时间已过，请重新检查。'),
              if (check?['result'] == 'expired')
                Text(
                  check?['expiredReason'] == 'confirmed'
                      ? 'GitHub 已确认令牌过期'
                      : '令牌被拒绝，按已记录日期推测已过期',
                ),
              if (check?['result'] == 'invalid')
                const Text('GitHub 拒绝了令牌，请检查是否已撤销'),
              if (status?['broadScopeWarning'] == true)
                const Text('令牌权限过宽，建议改用仅可读指定仓库的令牌。'),
              if (issue != null)
                Text(
                  issue.contains('rate-limited')
                      ? delay == null
                            ? '仓库查询受限，请稍后重试'
                            : '仓库查询受限，请在上次检查 $delay 秒后重试'
                      : '无法读取仓库列表',
                ),
              if (count is int) Text("可见仓库${more ? '至少' : ''} $count 个"),
              for (final name in repos) Text(name),
              if (more || count is int && count > repos.length)
                Text('仅列出前 ${repos.length} 个仓库'),
              Wrap(
                children: [
                  TextButton(
                    onPressed: busy ? null : () => load('POST'),
                    child: const Text('重新检查'),
                  ),
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => confirm
                              ? load('DELETE')
                              : setState(() => confirm = true),
                    child: Text(confirm ? '确认移除' : '移除凭据'),
                  ),
                ],
              ),
            ],
            if (status != null) ...[
              const Text('Hub 会向 GitHub 验证身份和可见仓库，并加密保存令牌。'),
              TextField(
                controller: token,
                enabled: !busy,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'GitHub 令牌'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        TextButton(
          onPressed: busy ? null : () => load('GET'),
          child: const Text('刷新状态'),
        ),
        if (status != null)
          FilledButton(
            onPressed: busy ? null : () => load('PUT'),
            child: Text(saved ? '验证并替换' : '验证并保存'),
          ),
      ],
    );
  }
}
