import 'package:funfleet_client/context_usage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('model estimates reserve headroom and omit unsupported windows', () {
    expect(estimatedWindow('codex', null), 248400);
    expect(estimatedWindow('pi', null), 190000);
    expect(estimatedWindow('claude', 'opus'), 990000);
    expect(estimatedWindow('claude', 'claude-sonnet-4'), 190000);
    expect(estimatedWindow('claude', 'foreign'), isNull);
    expect(estimatedWindow('cursor', 'abc [fast, context=200K]'), 190000);
    expect(estimatedWindow('cursor', 'abc [context=0]'), isNull);
    expect(estimatedWindow('unknown', null), isNull);
  });
  test('warning thresholds use unrounded fractions', () {
    expect(contextColor(.69999), isNull);
    expect(contextColor(.7), Colors.amber);
    expect(contextColor(.89999), Colors.amber);
    expect(contextColor(.9), Colors.red);
  });
}
