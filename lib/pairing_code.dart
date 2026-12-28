import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

String companionLink(String origin, String code) => Uri(
  scheme: 'hapicompanion',
  host: 'bind',
  queryParameters: {'hub': origin, 'code': code},
).toString();

class PairingCode extends StatefulWidget {
  const PairingCode(this.origin, this.token, {super.key});
  final String origin, token;

  @override
  State<PairingCode> createState() => _PairingCodeState();
}

class _PairingCodeState extends State<PairingCode> {
  bool reveal = false;
  @override
  Widget build(BuildContext context) {
    final data = companionLink(widget.origin, widget.token);
    return AlertDialog(
      title: const Text('配对移动设备'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.origin),
            const Text('二维码含长期访问令牌。仅在可信设备上扫描，请勿截图或分享。'),
            if (reveal)
              SizedBox.square(
                dimension: 244,
                child: QrImageView(
                  data: data,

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
        if (!reveal)
          FilledButton(
            onPressed: () => setState(() => reveal = true),
            child: const Text('显示二维码'),
          ),
      ],
    );
  }
}
