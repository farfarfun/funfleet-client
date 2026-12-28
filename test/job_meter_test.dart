import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/job_meter.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('job meters distinguish counts, countdowns and lost heartbeat', (
    tester,
  ) async {
    Future<double?> meter(Map fields) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: JobMeter({'label': 'upload', ...fields})),
        ),
      );
      return tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value;
    }

    expect(await meter({'total': 8, 'remaining': 2}), 0.75);
    expect(await meter({'total': 8, 'done': 10}), 1);
    expect(await meter({}), isNull);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: JobMeter({'label': 'upload', 'stale': 1})),
      ),
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('心跳超时'), findsOneWidget);
  });
}
