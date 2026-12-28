import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/pairing.dart';

import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:funfleet_client/pairing_scan.dart';

import 'package:funfleet_client/pairing_code.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('native links accept only a single short-lived pairing credential', () {
    final code = 'ffpair1.12345678-1234-1234-1234-123456789abc.${'x' * 43}';
    final link = companionLink('https://hub.example', code);
    expect(link, startsWith('funfleet://bind?'));
    expect(pairingLink(link), (origin: 'https://hub.example', code: code));
    for (final bad in [
      link.replaceFirst(code, 'permanent'),
      link.replaceFirst('bind', 'login'),
      '$link&token=extra',
      '$link#code=$code',
      '$link&code=$code',
    ]) {
      expect(pairingLink(bad), isNull);
    }
  });
  testWidgets(
    'pairing QR needs explicit reveal and round-trips an opaque secret',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PairingCode(
              'https://hub.example:444',
              () async => 'ffpair1.test+:space',
            ),
          ),
        ),
      );
      expect(find.byType(QrImageView), findsNothing);
      await tester.tap(find.text('显示二维码'));
      await tester.pumpAndSettle();
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.textContaining('test+:space'), findsNothing);
      await tester.pump(const Duration(minutes: 5));
      expect(find.byType(QrImageView), findsNothing);
      expect(
        pairingLink(companionLink('https://hub.example:444', 'test+:space')),
        (origin: 'https://hub.example:444', code: 'test+:space'),
      );
    },
  );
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
