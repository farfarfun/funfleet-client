import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'pairing.dart';

String? scannedLink(List<Barcode> codes) {
  if (codes.length != 1 || codes.single.format != BarcodeFormat.qrCode)
    return null;
  final text = codes.single.rawValue;
  return text != null && pairingLink(text) != null ? text : null;
}

Future<String?> scanPairing(BuildContext context) {
  var finished = false;
  return Navigator.of(context).push<String>(
    MaterialPageRoute(
      builder: (context) => Scaffold(
        appBar: AppBar(title: const Text('扫描 Hub 配对二维码')),
        body: MobileScanner(
          errorBuilder: (_, _) =>
              const Center(child: Text('相机不可用，请返回粘贴配对链接或手动填写。')),
          onDetect: (capture) {
            if (finished ||
                !context.mounted ||
                ModalRoute.of(context)?.isCurrent != true)
              return;
            final text = scannedLink(capture.barcodes);
            if (text == null) return;
            finished = true;
            Navigator.pop(context, text);
          },
        ),
      ),
    ),
  );
}
