import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'pairing.dart';

String companionLink(String origin, String code) => Uri(
  scheme: isPairingCode(code) ? 'funfleet' : 'hapicompanion',
  host: 'bind',
  queryParameters: {'hub': origin, 'code': code},
).toString();

class PairingCode extends StatefulWidget {
  const PairingCode(this.origin, this.issue, {super.key});
  final String origin;
  final Future<String> Function() issue;

  @override
  State<PairingCode> createState() => _PairingCodeState();
}

class _PairingCodeState extends State<PairingCode> {
  Timer? expiry;
  @override
  void dispose() {
    expiry?.cancel();
    super.dispose();
  }

  String? code;
  bool busy = false, failed = false;
  Future<void> reveal() async {
    setState(() {
      expiry?.cancel();
      code = null;
      busy = true;
      failed = false;
    });
    try {
      final result = await widget.issue();
      if (!mounted) return;
      setState(() => code = result);
      expiry = Timer(
        const Duration(minutes: 5),
        () => setState(() => code = null),
      );
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('配对移动设备'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.origin),
            const Text('一次性配对码 5 分钟有效，新码会替换旧码。扫码登录可访问当前空间 4 小时，请勿截图或分享。'),
            if (failed) const Text("配对码生成失败，请检查 Hub 版本和连接。"),
            if (code != null)
              SizedBox.square(
                dimension: 244,
                child: QrImageView(
                  data: companionLink(widget.origin, code!),

                  backgroundColor: Colors.white,
                  padding: const EdgeInsets.all(16),
                  semanticsLabel: '设备配对二维码',
                  errorStateBuilder: (_, _) => const Text('无法生成二维码，请手动填写配对信息。'),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),

        FilledButton(
          onPressed: busy ? null : reveal,
          child: Text(code == null ? '显示二维码' : '重新生成'),
        ),
      ],
    );
  }
}
