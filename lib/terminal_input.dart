import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class TerminalInput extends StatefulWidget {
  const TerminalInput({required this.challenge, required this.send, super.key});
  final String challenge;
  final Future<bool> Function(String, String, Map<String, Object>) send;

  @override
  State<TerminalInput> createState() => _TerminalInputState();
}

class _TerminalInputState extends State<TerminalInput>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) stopTyping('窗口已失焦，停止键盘输入');
  }

  final code = TextEditingController();
  final text = TextEditingController();
  final keyboard = FocusNode();
  bool busy = false, direct = false;
  String buffered = '';

  @override
  void didUpdateWidget(covariant TerminalInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.challenge != oldWidget.challenge &&
        direct &&
        buffered.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) flush();
      });
    }
  }

  void stopTyping(String reason) {
    if (!direct || !mounted) return;
    setState(() {
      direct = false;
      status = buffered.isEmpty ? reason : '$reason，已丢弃未发文字';
      buffered = '';
    });
  }

  void flush() {
    if (!direct ||
        !keyboard.hasFocus ||
        busy ||
        submitted == widget.challenge ||
        buffered.isEmpty)
      return;
    final chunk = buffered;
    buffered = '';
    submit(null, chunk: chunk);
  }

  KeyEventResult forward(FocusNode node, KeyEvent event) {
    if (!direct || !node.hasPrimaryFocus) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.tab) return KeyEventResult.ignored;
    if (event is KeyUpEvent) return KeyEventResult.handled;
    if (key == LogicalKeyboardKey.escape) {
      stopTyping('已停止键盘输入');
      return KeyEventResult.handled;
    }
    final modifiers = HardwareKeyboard.instance;
    if (modifiers.isAltPressed ||
        modifiers.isControlPressed ||
        modifiers.isMetaPressed)
      return KeyEventResult.ignored;
    final special = {
      LogicalKeyboardKey.enter: 'Enter',
      LogicalKeyboardKey.numpadEnter: 'Enter',
      LogicalKeyboardKey.arrowUp: 'Up',
      LogicalKeyboardKey.arrowDown: 'Down',
      LogicalKeyboardKey.arrowLeft: 'Left',
      LogicalKeyboardKey.arrowRight: 'Right',
      LogicalKeyboardKey.backspace: 'BSpace',
    }[key];
    if (special != null) {
      if (event is KeyDownEvent) {
        if (busy || submitted == widget.challenge || buffered.isNotEmpty) {
          setState(() => status = '按键未发送，请核对终端显示后再按一次');
        } else {
          submit(special);
        }
      }
      return KeyEventResult.handled;
    }
    final char = event.character;
    if (char == null ||
        char.isEmpty ||
        char.runes.any((r) => r < 32 || r >= 127 && r <= 159))
      return KeyEventResult.ignored;
    if (utf8.encode(buffered + char).length > 1024) {
      stopTyping('输入超出缓冲上限');
    } else {
      setState(() => buffered += char);
      flush();
    }
    return KeyEventResult.handled;
  }

  String? submitted, status;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    keyboard.dispose();
    code.dispose();
    text.dispose();
    super.dispose();
  }

  Future<void> submit(String? key, {String? chunk}) async {
    final challenge = widget.challenge;
    if (busy || submitted == challenge) return;
    if (code.text.trim().isEmpty ||
        key == null && chunk == null && text.text.isEmpty) {
      setState(() => status = '请填写临时码和要发送的内容');
      return;
    }
    setState(() => busy = true);
    final ok = await widget.send(code.text.trim(), challenge, switch (key) {
      null => {'text': chunk ?? text.text},
      '80x24' => {
        'resize': [80, 24],
      },
      '120x36' => {
        'resize': [120, 36],
      },
      _ => {'key': key},
    });
    if (!mounted) return;
    setState(() {
      busy = false;
      if (ok) {
        submitted = challenge;
        if (key == null && chunk == null) text.clear();
      }
      status = ok ? '已排队，请核对终端显示' : '未确认送达，请核对临时码和终端显示后再操作';
    });
    if (!ok) {
      stopTyping('送达未确认，已停止键盘输入，请核对终端');
    } else {
      flush();
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = !busy && submitted != widget.challenge;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('输入可在执行机运行命令，请勿输入密码。发送文字不会自动回车。'),
        TextField(
          controller: code,
          enabled: !busy && !direct,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(labelText: '执行机临时码'),
        ),
        if (direct)
          Focus(
            focusNode: keyboard,

            onFocusChange: (focused) {
              if (!focused) stopTyping('焦点已移开，停止键盘输入');
            },
            onKeyEvent: forward,
            child: Text(
              '正在转发实体键盘 · 回车执行 · Esc 停止 · 待发 ${buffered.runes.length} 字符',
            ),
          )
        else
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: text,
                  enabled: !busy,
                  enableSuggestions: false,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: '单行文字'),
                ),
              ),
              IconButton(
                onPressed: enabled ? () => submit(null) : null,
                icon: const Icon(Icons.send),
                tooltip: '发送文字',
              ),
              PopupMenuButton<String>(
                enabled: enabled,
                tooltip: '发送按键',
                onSelected: submit,
                itemBuilder: (_) => [
                  for (final key in [
                    'Enter',
                    'Escape',
                    'Tab',
                    'BSpace',
                    'Up',
                    'Down',
                    'Left',
                    'Right',
                    'C-c',
                    '80x24',
                    '120x36',
                    'Disconnect',
                  ])
                    PopupMenuItem(
                      value: key,
                      child: Text(switch (key) {
                        'Enter' => 'Enter · 回车执行',
                        'Disconnect' => '停止共享并关闭专用终端',
                        '80x24' || '120x36' => '调整窗口 · $key',
                        _ => key,
                      }),
                    ),
                ],
              ),
            ],
          ),
        TextButton(
          onPressed: direct
              ? () => stopTyping('已停止键盘输入')
              : !enabled
              ? null
              : () {
                  if (code.text.trim().isEmpty || text.text.isNotEmpty) {
                    setState(() => status = '请先填写临时码并清空单行文字');
                    return;
                  }
                  setState(() {
                    direct = true;
                    keyboard.requestFocus();
                    status = null;
                  });
                },
          child: Text(direct ? '停止键盘输入' : '开启实体键盘输入（回车执行）'),
        ),
        if (status != null) Text(status!),
      ],
    );
  }
}
