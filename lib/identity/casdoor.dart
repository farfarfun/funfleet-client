import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../personal_style.dart';
import '../team/api.dart';

Future<bool> signIn(
  TeamApi api,
  Json body, [
  Future<bool> Function(Uri)? redirect,
]) async {
  final result = await api.post('/auth/oidc/start', body);
  final url = Uri.parse(result['url'] as String);
  final loopback = const ['127.0.0.1', 'localhost', '::1'];
  if (url.userInfo.isNotEmpty ||
      !url.hasAuthority ||
      url.host.isEmpty ||
      (url.scheme != 'https' &&
          !(url.scheme == 'http' &&
              loopback.contains(api.origin.host) &&
              loopback.contains(url.host)))) {
    throw const TeamError(403);
  }
  return redirect == null
      ? launchUrl(url, webOnlyWindowName: '_self')
      : redirect(url);
}

Future<void> signOutConsole(TeamApi api) async {
  await api.post('/auth/logout');
  // Dispose browser-managed editing elements as well as the Flutter routes.
  if (kIsWeb && !api.closed) {
    await launchUrl(api.origin.resolve('/'), webOnlyWindowName: '_self');
  }
}

class CasdoorLogin extends StatefulWidget {
  const CasdoorLogin(
    this.api,
    this.binding,
    this.note,
    this.redirect, {
    this.joining = false,
    super.key,
  });
  final TeamApi api;
  final bool binding, joining;
  final String? note;
  final Future<bool> Function(Uri)? redirect;
  @override
  State<CasdoorLogin> createState() => _CasdoorLoginState();
}

class _CasdoorLoginState extends State<CasdoorLogin> {
  final code = TextEditingController();
  String? error;
  bool busy = false;
  @override
  void dispose() {
    code.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (busy) return;
    if ((widget.binding || widget.joining) && code.text.trim().isEmpty) {
      setState(() => error = widget.binding ? '请输入一次性绑定码。' : '请输入邀请码。');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (!await signIn(widget.api, {
        if (widget.binding) 'bootstrap': code.text.trim(),
        if (widget.joining) 'invite': code.text.trim(),
      }, widget.redirect)) {
        throw const TeamError(503);
      }
      if (mounted) code.clear();
    } catch (e) {
      if (mounted)
        setState(() {
          busy = false;
          error = e is TeamError && e.status == 403 && widget.binding
              ? '绑定码无效或已使用，请刷新后重试。'
              : explain(e);
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final message = error ?? widget.note;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 36),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 336),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: FleetMark(size: 54)),
                  const SizedBox(height: 18),
                  const Text(
                    'FunFleet',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -1,
                      color: ink,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    widget.binding
                        ? '首次登录需要绑定现有的 FunFleet 账号'
                        : widget.joining
                        ? '使用邀请码加入团队'
                        : '登录后继续使用你的工作区',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 14, color: muted),
                  ),
                  const SizedBox(height: 30),
                  if (widget.binding || widget.joining) ...[
                    TextField(
                      controller: code,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      enabled: !busy,
                      decoration: InputDecoration(
                        labelText: widget.binding ? '一次性绑定码' : '邀请码',
                        prefixIcon: const Icon(Icons.key_rounded, size: 20),
                      ),
                      onSubmitted: (_) => submit(),
                    ),
                    const SizedBox(height: 14),
                  ],
                  FilledButton(
                    onPressed: busy ? null : submit,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(44, 48),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(busy ? '正在跳转…' : '使用 Casdoor 登录'),
                        const SizedBox(width: 10),
                        const Icon(Icons.arrow_forward_rounded, size: 18),
                      ],
                    ),
                  ),
                  if (message != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Text(
                        message,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
