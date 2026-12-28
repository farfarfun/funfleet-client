import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/pairing.dart';

import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:funfleet_client/pairing_scan.dart';

void main() {
  test('scanner requires one unambiguous QR code', () {
    const raw = 'hapicompanion://bind?hub=https://hub.example&code=fixture';
    const valid = Barcode(format: BarcodeFormat.qrCode, rawValue: raw);
    expect(scannedLink([valid]), raw);
    expect(scannedLink([valid, valid]), isNull);
    expect(scannedLink([const Barcode(rawValue: raw)]), isNull);
    expect(
      scannedLink([
        const Barcode(
          format: BarcodeFormat.qrCode,
          rawValue: 'https://hub.example',
        ),
      ]),
      isNull,
    );
  });
  test('opaque pairing credentials and fragment priority', () {
    const expected = (origin: 'https://hub.example', code: 'opaque+:team');
    for (final link in [
      'hapicompanion://bind?hub=https%3A%2F%2FHub.example%3A443&code=opaque%2B%3Ateam',
      'https://app.example/?hub=https://old.example&token=old#hub=https://Hub.example/&token=opaque%2B%3Ateam',
      'https://app.example/?hub=https://hub.example&token=opaque%2B%3Ateam',
    ]) {
      expect(pairingLink(link), expected);
    }
    for (final bad in [
      'hapicompanion://bind?hub=http://hub.example&code=a',
      'https://app.example/#hub=https://user@hub.example&token=a',
      'https://app.example/#hub=https://hub.example/path&token=a',
      'https://app.example/#hub=https://hub.example&token=a&token=b',
      'https://app.example/#hub=https://hub.example&token=a%0Ab',
    ]) {
      expect(pairingLink(bad), isNull);
    }
  });
}
