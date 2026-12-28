import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/attachments.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('inline attachments respect Hub limits and legacy defaults', () {
    expect(inlineLimit(null), 1048576);
    expect(inlineLimit(-1), 1048576);
    expect(inlineLimit(5242880), 5242880);
    expect(inlineLimit(52428800), 8388608);
  });
  testWidgets('new attachments scroll into view on narrow screens', (
    tester,
  ) async {
    final files = [
      {'name': 'one.png'},
    ];
    Widget strip() => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 240,
          child: AttachmentStrip(files, enabled: true, onChanged: (_) {}),
        ),
      ),
    );
    await tester.pumpWidget(strip());
    files.addAll([
      {'name': 'two.png'},
      {'name': 'three.png'},
      {'name': 'new.jpg'},
    ]);
    await tester.pumpWidget(strip());
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('new.jpg')).right, lessThanOrEqualTo(240));
    expect(tester.getRect(find.text('one.png')).right, lessThan(0));
  });
  testWidgets(
    'duplicate names retain their own content through reorder and removal',
    (tester) async {
      final first = {'name': 'same.txt', 'data': 'YQ=='};
      final second = {'name': 'same.txt', 'data': 'Yg=='};
      var files = [first, second];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, update) => AttachmentStrip(
                files,
                enabled: true,
                onChanged: (next) => update(() => files = next),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('后移 same.txt'));
      await tester.pumpAndSettle();
      expect(files, [second, first]);
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(InputChip).first),
      );
      await tester.pump(const Duration(milliseconds: 650));
      await gesture.moveTo(tester.getCenter(find.byType(InputChip).last));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(files, [first, second]);
      tester.widget<InputChip>(find.byType(InputChip).first).onDeleted!();
      await tester.pumpAndSettle();
      expect(files, [second]);
    },
  );
}
