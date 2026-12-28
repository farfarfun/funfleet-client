import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/question.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'multi-select waits for confirmation and sends options in display order',
    (tester) async {
      String? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showDialog<String>(
                    context: context,
                    builder: (_) => QuestionDialog({
                      'thread': 'thread',
                      'machine': 'alpha',
                      'agent': 'claude',
                      'details': jsonEncode({
                        'question': 'Materials',
                        'multiSelect': true,
                        'options': [
                          {'label': 'Oak', 'description': 'Wood'},
                          {'label': 'Slate', 'description': 'Stone'},
                        ],
                      }),
                    }),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.tap(find.text('Slate'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wood'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      await tester.enterText(find.byType(TextField), ' Glass ');
      await tester.pumpAndSettle();
      await tester.tap(find.text('提交回答'));
      await tester.pumpAndSettle();
      expect(result, 'Oak, Slate, Glass');
    },
  );
}
