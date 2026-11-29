import 'package:flutter/material.dart';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:interior_design_recommendation/models/room_design.dart';
import 'package:interior_design_recommendation/services/invoice/record_export.dart';

void main() {
  testWidgets('exports selected records or the whole list on request', (tester) async {
    final emitted = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecordSelectionButton<String>(
            title: 'quotes',
            records: const ['A', 'B'],
            label: (s) => s,
            rows: (s) {
              emitted.add(s);
              return [
                ['Quote', s],
              ];
            },
          ),
        ),
      ),
    );
    for (final label in ['B', 'Select all (2)']) {
      await tester.tap(find.text('Export quotes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pump();
      await tester.tap(find.text('Save CSV'));
      await tester.pumpAndSettle();
    }
    expect(emitted, ['B', 'A', 'B']);
  });

  test('a rectangular plan exports a drawing and all four boundary points', () async {
    final plan = RoomDesign(
      id: 'd',
      name: 'Studio',
      roomType: 'studio',
      userId: 'u',
      widthCm: 300,
      heightCm: 400,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    final rows = planRows(plan);
    expect(rows.where((r) => r.isNotEmpty && r.first == 'Outline'), hasLength(4));
    final bytes = await recordBytes('Floor plan', 'pdf', rows, design: plan);
    expect(ascii.decode(bytes.take(5).toList()), '%PDF-');
  });

  test('CSV retains quoted multiline values and protects spreadsheet text', () {
    expect(
      encodeCsv([
        ['chair, "oak"', 'line 1\nline 2'],
        ['=8+1', -3],
      ]),
      '"chair, ""oak""","line 1\nline 2"\r\n"\'=8+1","-3"',
    );
  });
}
