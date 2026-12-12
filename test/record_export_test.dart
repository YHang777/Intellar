import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:interior_design_recommendation/models/order.dart';
import 'package:interior_design_recommendation/models/room_design.dart';
import 'package:interior_design_recommendation/services/invoice/record_export.dart';

Order _order(OrderStatus status, PaymentStatus pay) => Order(
      id: 'o1',
      orderNumber: 'ORD-1',
      customerId: 'c1',
      customerName: 'Aina',
      customerEmail: 'aina@example.com',
      customerPhone: '0123456789',
      items: const [
        OrderItem(productId: 'p', name: 'Lamp', image: '', unitPrice: 50, quantity: 1, supplierId: 's1'),
      ],
      status: status,
      paymentStatus: pay,
      paymentMethod: 'fpx',
      subtotal: 50,
      total: 50,
      createdAt: DateTime(2026, 9, 1),
    );

void main() {
  test('order picker labels say what happened to the money', () {
    String label(OrderStatus s, PaymentStatus p) => transactionSpec().label(_order(s, p));
    expect(label(OrderStatus.cancelled, PaymentStatus.paid), contains('Cancelled, refund on its way'));
    expect(label(OrderStatus.cancelled, PaymentStatus.refunded), contains('Cancelled, refunded'));
    expect(label(OrderStatus.cancelled, PaymentStatus.unpaid), contains('Cancelled, nothing charged'));
    expect(label(OrderStatus.pending, PaymentStatus.paid), contains('Pending, paid'));
    expect(label(OrderStatus.pending, PaymentStatus.paid), startsWith('ORD-1  |  '));
  });

  testWidgets('select records, then choose the format on the next step', (tester) async {
    final emitted = <List<String>>[];
    final spec = ExportSpec<String>(
      title: 'quotes',
      fileName: 'Quotes',
      label: (s) => s,
      csv: (l) {
        emitted.add(l);
        return [for (final s in l) ['Quote', s]];
      },
      pdf: (l) async => Uint8List(0),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: RecordSelectionButton<String>(spec: spec, records: const ['A', 'B'])),
    ));
    await tester.tap(find.text('Export quotes'));
    await tester.pumpAndSettle();
    expect(find.text('Next (2)'), findsOneWidget);
    await tester.tap(find.text('A'));
    await tester.pump();
    await tester.tap(find.text('Next (1)'));
    await tester.pumpAndSettle();
    expect(find.text('PDF document'), findsOneWidget);
    expect(find.text('CSV spreadsheet'), findsOneWidget);
    await tester.tap(find.byKey(const Key('export-csv')));
    await tester.pumpAndSettle();
    expect(emitted, [['B']]);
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
