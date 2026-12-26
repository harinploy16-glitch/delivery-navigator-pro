import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:delivery_navigator/models/delivery_models.dart';
import 'package:delivery_navigator/screens/history_tab.dart';
import 'package:delivery_navigator/services/link_parser.dart';
import 'package:delivery_navigator/widgets/batch_order_sheet.dart';
import 'package:delivery_navigator/widgets/client_manager_sheet.dart';
import 'package:delivery_navigator/widgets/stop_editor_sheet.dart';

void main() {
  testWidgets('BatchOrderSheet matches order numbers scoped to selected client',
      (tester) async {
    final clients = [
      DeliveryClient(id: 'c1', name: 'ปี่เก๋', colorValue: 0xFF0284C7),
      DeliveryClient(id: 'c2', name: 'ปี่ส้ม', colorValue: 0xFFEA580C),
    ];
    final stops = [
      DeliveryStop(id: 's_a1', clientId: 'c1', address: 'A1'),
      DeliveryStop(id: 's_a2', clientId: 'c1', address: 'A2'),
      DeliveryStop(id: 's_b1', clientId: 'c2', address: 'B1'),
      DeliveryStop(id: 's_b2', clientId: 'c2', address: 'B2'),
    ];

    Map<String, ParsedBatchOrder>? result;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                result =
                    await showModalBottomSheet<Map<String, ParsedBatchOrder>>(
                  context: ctx,
                  isScrollControlled: true,
                  builder: (_) => BatchOrderSheet(
                    stops: stops,
                    clients: clients,
                    initialClientId: 'c2',
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // Paste order #1 and #2 while scoped to client c2
    await tester.enterText(
      find.byType(TextField),
      '1.คุณส้ม 0891112222 150\n2.คุณฟ้า 0893334444 250',
    );
    await tester.pumpAndSettle();

    final submitBtn = find.textContaining('บันทึกข้อมูลลงหมุดทั้งหมด (2 จุด)');
    await tester.ensureVisible(submitBtn);
    await tester.pumpAndSettle();
    await tester.tap(submitBtn);
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.keys.toSet(), {'s_b1', 's_b2'});
    expect(result!['s_b1']!.codAmount, 150);
    expect(result!['s_b2']!.codAmount, 250);
  });

  testWidgets('ClientManagerSheet adds a new client and notifies parent',
      (tester) async {
    var updated = DeliveryClient.defaultClients();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ClientManagerSheet(
            clients: updated,
            stopCountsByClient: const {'client_1': 3, 'client_2': 2},
            onChanged: (list) => updated = list,
          ),
        ),
      ),
    );

    expect(find.text('ลูกค้าเจ้าที่ 1'), findsOneWidget);
    expect(find.text('ลูกค้าเจ้าที่ 2'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'ปี่นุ้ย');
    await tester.tap(find.text('เพิ่ม'));
    await tester.pumpAndSettle();

    expect(updated.length, 3);
    expect(updated.last.name, 'ปี่นุ้ย');
    expect(find.text('ปี่นุ้ย'), findsOneWidget);
  });

  testWidgets('StopEditorSheet assigns selected client and preserves v4.2 fields',
      (tester) async {
    final clients = [
      DeliveryClient(id: 'c1', name: 'ปี่เก๋', colorValue: 0xFF0284C7),
      DeliveryClient(id: 'c2', name: 'ปี่ส้ม', colorValue: 0xFFEA580C),
    ];
    final initial = DeliveryStop(
      id: 'st_1',
      clientId: 'c1',
      customerName: 'คุณเอ',
      address: 'ซอย 1',
      lat: 13.7563,
      lng: 100.5018,
      parcelCount: 3,
      lockedOrder: true,
      paymentMethod: PaymentMethod.transfer,
    );

    StopEditorResult? result;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                result = await showModalBottomSheet<StopEditorResult>(
                  context: ctx,
                  isScrollControlled: true,
                  builder: (_) => StopEditorSheet(
                    initialStop: initial,
                    isEditing: true,
                    clients: clients,
                    defaultClientId: 'c1',
                  ),
                );
              },
              child: const Text('edit'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('ปี่ส้ม'));
    await tester.pumpAndSettle();

    final saveBtn = find.text('บันทึกจุดส่ง');
    await tester.ensureVisible(saveBtn);
    await tester.pumpAndSettle();
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(result?.stop, isNotNull);
    expect(result!.stop!.clientId, 'c2');
    expect(result!.stop!.parcelCount, 3);
    expect(result!.stop!.lockedOrder, isTrue);
    expect(result!.stop!.paymentMethod, PaymentMethod.transfer);
  });

  testWidgets('HistoryTab filters rounds and COD totals by selected client',
      (tester) async {
    final clients = [
      DeliveryClient(id: 'c1', name: 'ปี่เก๋', colorValue: 0xFF0284C7),
      DeliveryClient(id: 'c2', name: 'ปี่ส้ม', colorValue: 0xFFEA580C),
    ];
    final history = [
      DeliveryRound(
        id: 'rd1',
        finishedAt: DateTime(2026, 12, 26, 14, 0),
        totalDistanceKm: 10.2,
        clientNames: {'c1': 'ปี่เก๋', 'c2': 'ปี่ส้ม'},
        stops: [
          DeliveryStop(
            id: '1',
            clientId: 'c1',
            address: 'Stop A',
            codAmount: 300,
            paymentMethod: PaymentMethod.cash,
            status: StopStatus.delivered,
          ),
          DeliveryStop(
            id: '2',
            clientId: 'c2',
            address: 'Stop B',
            codAmount: 700,
            paymentMethod: PaymentMethod.transfer,
            status: StopStatus.delivered,
          ),
        ],
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: HistoryTab(
          history: history,
          clients: clients,
          onReopenUnfinished: (_) {},
          onUpdateExpenses: (_, __, ___) {},
          onDeleteRound: (_) {},
          onClearAll: () {},
        ),
      ),
    );

    // Combined total = 1,000
    expect(find.text('฿1,000'), findsWidgets);

    // Tap filter chip for c1 (ปี่เก๋)
    await tester.tap(find.text('ปี่เก๋ (1)'));
    await tester.pumpAndSettle();

    expect(find.text('ยอด COD สะสม (ปี่เก๋)'), findsOneWidget);
    expect(find.text('฿300'), findsWidgets);

    // Tap filter chip for c2 (ปี่ส้ม)
    await tester.tap(find.text('ปี่ส้ม (1)'));
    await tester.pumpAndSettle();

    expect(find.text('ยอด COD สะสม (ปี่ส้ม)'), findsOneWidget);
    expect(find.text('฿700'), findsWidgets);
  });
}
