import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'share.dart' if (dart.library.js_interop) 'share_web.dart';

Future<Map> passkey(
  http.Client client,
  Uri base, {
  Map<String, String>? headers,
  String? name,
  bool popup = false,
}) async {
  if (popup)
    return jsonDecode(
      await popupCredential(headers?['Authorization'] ?? '', name ?? ''),
    ) as Map;
  final register = headers != null;
  final operation = register ? 'register' : 'login';
  Future<Map> post(String path, Map body) async {
    final request =
        http.Request(
            'POST',
            base.resolve('/api/passkey/local/$operation/$path'),
          )
          ..followRedirects = false
          ..headers.addAll({'Content-Type': 'application/json', ...?headers})
          ..body = jsonEncode(body);
    final response = await client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) throw const FormatException();
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  final start = await post('start', {if (name != null) 'name': name});
  final response = await credential(register, jsonEncode(start['options']));
  return post('finish', {
    'transaction': start['transaction'],
    'response': jsonDecode(response),
  });
}

class PasskeyDialog extends StatefulWidget {
  const PasskeyDialog({
    super.key,
    required this.client,
    required this.base,
    required this.headers,
  });
  final http.Client client;
  final Uri base;
  final Map<String, String> headers;
  @override
  State<PasskeyDialog> createState() => _PasskeyDialogState();
}

class _PasskeyDialogState extends State<PasskeyDialog> {
  List keys = [];
  bool busy = false;
  String? error, removeId;
  String name = '';
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({
    bool add = false,
    bool popup = false,
    String? remove,
  }) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = removeId = null;
    });
    final uri = widget.base.resolve('/api/passkeys');
    final client = widget.client;
    final headers = widget.headers;
    try {
      if (add)
        await passkey(
          client,
          uri,
          headers: headers,
          popup: popup,
          name: name.trim().isEmpty ? 'Passkey' : name.trim(),
        );
      if (remove != null) {
        final result = await client
            .delete(
              uri.replace(pathSegments: ['api', 'passkeys', remove]),
              headers: headers,
            )
            .timeout(const Duration(seconds: 10));
        if (result.statusCode != 200) throw const FormatException();
      }
      final result = await client
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 10));
      if (result.statusCode != 200) throw const FormatException();
      keys = jsonDecode(utf8.decode(result.bodyBytes))['passkeys'];
    } catch (_) {
      error = '操作未完成，请检查 Hub 通行密钥配置或重新验证。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('管理通行密钥'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy) const LinearProgressIndicator(),
          if (error != null) Text(error!),
          for (final key in keys)
            ListTile(
              title: Text(key['name']),
              subtitle: Text(key['valid'] == true ? key['rpId'] : '已失效'),
              trailing: TextButton(
                onPressed: busy
                    ? null
                    : () {
                        if (removeId == key['id']) {
                          load(remove: removeId);
                        } else {
                          setState(() => removeId = key['id']);
                        }
                      },
                child: Text(removeId == key['id'] ? '确认删除' : '删除'),
              ),
            ),
          TextField(
            enabled: !busy,
            maxLength: 32,
            onChanged: (value) => name = value,
            decoration: const InputDecoration(labelText: '新密钥名称'),
          ),
          const Text('只能用于当前 Hub 域名。删除前请确保仍有其他登录方式。'),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      TextButton(
        onPressed: busy ? null : () => load(add: true, popup: true),
        child: const Text('在弹窗中注册'),
      ),
      FilledButton(
        onPressed: busy ? null : () => load(add: true),
        child: const Text('注册通行密钥'),
      ),
    ],
  );
}
