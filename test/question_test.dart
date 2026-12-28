import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:funfleet_client/question.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('ACP fixed choices do not offer an invalid text answer', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuestionDialog({
            'agent': 'opencode',
            'thread': 't',
            'machine': 'alpha',
            'details': jsonEncode({
              'question': 'Color',
              'formIndex': 2,
              'formCount': 3,
              'allowFreeText': false,
              'options': [
                {'label': 'Blue'},
              ],
            }),
          }),
        ),
      ),
    );
    expect(find.textContaining('第 2 / 3 题'), findsOneWidget);
    expect(find.text('Blue'), findsOneWidget);
    expect(find.text('取消整份回答'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('提交回答'), findsNothing);
  });
  testWidgets('late answer requires a separate submission', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuestionDialog({
            'thread': 'thread',
            'machine': 'alpha',
            'agent': 'codex',
            'afterTurn': 1,
            'details': jsonEncode({
              'isBlocking': false,
              'question': 'Continue?',
              'header': 'Next step',
              'placeholder': 'Enter a choice',
              'prefill': 'draft',
              'options': [
                {'label': 'Go'},
              ],
            }),
          }),
        ),
      ),
    );
    expect(find.textContaining('可能产生费用'), findsOneWidget);
    expect(find.text('Next step'), findsOneWidget);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'draft');
    expect(field.decoration!.hintText, 'Enter a choice');
    await tester.tap(find.text('Go'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Go',
    );
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
  });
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
