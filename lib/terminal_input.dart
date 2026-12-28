import 'package:material_ui/material_ui.dart';

class TerminalInput extends StatefulWidget {
  const TerminalInput({required this.challenge, required this.send, super.key});
  final String challenge;
  final Future<bool> Function(String, String, Map<String, Object>) send;

  @override
  State<TerminalInput> createState() => _TerminalInputState();
}

class _TerminalInputState extends State<TerminalInput> {
  final code = TextEditingController();
  final text = TextEditingController();
  bool busy = false;
  String? submitted, status;

  @override
  void dispose() {
    code.dispose();
    text.dispose();
    super.dispose();
  }

  Future<void> submit(String? key) async {
    final challenge = widget.challenge;
    if (busy || submitted == challenge) return;
    if (code.text.trim().isEmpty || key == null && text.text.isEmpty) {
      setState(() => status = '请填写临时码和要发送的内容');
      return;
    }
    setState(() => busy = true);
    final ok = await widget.send(code.text.trim(), challenge, switch (key) {
      null => {'text': text.text},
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
        if (key == null) text.clear();
      }
      status = ok ? '已排队，请核对终端显示' : '未确认送达，请核对临时码和终端显示后再操作';
    });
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
          enabled: !busy,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: const InputDecoration(labelText: '执行机临时码'),
        ),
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
        if (status != null) Text(status!),
      ],
    );
  }
}
