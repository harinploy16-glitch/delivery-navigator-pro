import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:delivery_navigator/models/delivery_models.dart';
import 'package:delivery_navigator/screens/history_tab.dart';
import 'package:delivery_navigator/services/link_parser.dart';
import 'package:delivery_navigator/widgets/batch_order_sheet.dart';
import 'package:delivery_navigator/widgets/client_manager_sheet.dart';
import 'package:delivery_navigator/widgets/customer_book_sheet.dart';
import 'package:delivery_navigator/widgets/load_sequence_sheet.dart';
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

  testWidgets('ClientManagerSheet adds a new client with custom fee and notifies parent',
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

    await tester.enterText(find.byKey(const Key('client_name_field')), 'ปี่นุ้ย');
    await tester.tap(find.text('เหมา/รอบ'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('client_fee_field')), '250');
    await tester.tap(find.text('เพิ่ม'));
    await tester.pumpAndSettle();

    expect(updated.length, 3);
    expect(updated.last.name, 'ปี่นุ้ย');
    expect(updated.last.feeType, ClientFeeType.flatRound);
    expect(updated.last.feeRate, 250);
    expect(find.text('ปี่นุ้ย'), findsOneWidget);
    expect(find.textContaining('เหมา ฿250/รอบ'), findsOneWidget);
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

    final beforeChip = find.text('ส่งก่อนเวลา');
    await tester.ensureVisible(beforeChip);
    await tester.pumpAndSettle();
    await tester.tap(beforeChip);
    await tester.pumpAndSettle();

    final preset17 = find.text('17:00');
    await tester.ensureVisible(preset17);
    await tester.pumpAndSettle();
    await tester.tap(preset17);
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
    expect(result!.stop!.timeConstraintType, DeliveryTimeConstraintType.before);
    expect(result!.stop!.timeWindowEnd, '17:00');
  });

  testWidgets('HistoryTab filters rounds, deducts custom fees per client, and updates fees',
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
        clientFees: {'c1': 60, 'c2': 100},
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

    Map<String, double>? savedFees;
    double? savedTotal;

    await tester.pumpWidget(
      MaterialApp(
        home: HistoryTab(
          history: history,
          clients: clients,
          onReopenUnfinished: (_) {},
          onUpdateExpenses: (_, __, ___) {},
          onUpdateFees: (_, fees, total) {
            savedFees = fees;
            savedTotal = total;
          },
          onDeleteRound: (_) {},
          onClearAll: () {},
        ),
      ),
    );

    // Combined COD = 1,000, total fee = 160, net to remit = 840
    expect(find.text('฿1,000'), findsWidgets);
    expect(find.text('฿160'), findsWidgets);
    expect(find.text('฿840'), findsWidgets);

    // Tap filter chip for c1 (ปี่เก๋): COD 300 - fee 60 = 240
    await tester.tap(find.text('ปี่เก๋ (1)'));
    await tester.pumpAndSettle();

    expect(find.text('ยอด COD สะสม (ปี่เก๋)'), findsOneWidget);
    expect(find.text('฿300'), findsWidgets);
    expect(find.text('฿60'), findsWidgets);
    expect(find.text('฿240'), findsWidgets);

    // Tap filter chip for c2 (ปี่ส้ม): COD 700 - fee 100 = 600
    await tester.tap(find.text('ปี่ส้ม (1)'));
    await tester.pumpAndSettle();

    expect(find.text('ยอด COD สะสม (ปี่ส้ม)'), findsOneWidget);
    expect(find.text('฿700'), findsWidgets);
    expect(find.text('฿100'), findsWidgets);
    expect(find.text('฿600'), findsWidgets);

    // Expand round and edit custom fees via dialog
    await tester.tap(find.text('รวมทุกเจ้า (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();

    final feeBtn = find.text('ค่ารอบ');
    await tester.ensureVisible(feeBtn);
    await tester.pumpAndSettle();
    await tester.tap(feeBtn);
    await tester.pumpAndSettle();

    // Update first client fee from 60 -> 80
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, '80');
    await tester.pumpAndSettle();
    await tester.tap(find.text('บันทึกค่ารอบ'));
    await tester.pumpAndSettle();

    expect(savedFees, {'c1': 80.0, 'c2': 100.0});
    expect(savedTotal, 180.0);
  });

  testWidgets('HistoryTab toggles per-client settlement status and updates pending total',
      (tester) async {
    final clients = [
      DeliveryClient(id: 'c1', name: 'ปี่เก๋', colorValue: 0xFF0284C7),
      DeliveryClient(id: 'c2', name: 'ปี่ส้ม', colorValue: 0xFFEA580C),
    ];
    final history = [
      DeliveryRound(
        id: 'rd_settle_ui',
        finishedAt: DateTime.now(),
        totalDistanceKm: 8.5,
        clientFees: {'c1': 50, 'c2': 100},
        clientNames: {'c1': 'ปี่เก๋', 'c2': 'ปี่ส้ม'},
        stops: [
          DeliveryStop(
            id: '1',
            clientId: 'c1',
            address: 'A',
            codAmount: 300,
            status: StopStatus.delivered,
          ),
          DeliveryStop(
            id: '2',
            clientId: 'c2',
            address: 'B',
            codAmount: 500,
            status: StopStatus.delivered,
          ),
        ],
      ),
    ];

    String? toggledClient;
    bool? toggledState;

    await tester.pumpWidget(
      MaterialApp(
        home: HistoryTab(
          history: history,
          clients: clients,
          onReopenUnfinished: (_) {},
          onUpdateExpenses: (_, __, ___) {},
          onUpdateFees: (_, __, ___) {},
          onToggleClientSettled: (_, cid, settled) {
            toggledClient = cid;
            toggledState = settled;
          },
          onDeleteRound: (_) {},
          onClearAll: () {},
        ),
      ),
    );

    // Total pending remit = (300 - 50) + (500 - 100) = 650
    expect(find.text('฿650'), findsWidgets);

    // Expand round and tap first "รอโอนคืน" chip (c1)
    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();

    final settleChips = find.text('รอโอนคืน');
    expect(settleChips, findsNWidgets(2));
    await tester.ensureVisible(settleChips.first);
    await tester.pumpAndSettle();
    await tester.tap(settleChips.first);
    await tester.pumpAndSettle();

    expect(toggledClient, 'c1');
    expect(toggledState, isTrue);
    // Remaining pending remit = 400
    expect(find.text('฿400'), findsWidgets);
  });

  testWidgets('LoadSequenceSheet displays stops in reverse delivery order with pack checklist',
      (tester) async {
    final stops = [
      DeliveryStop(id: '1', customerName: 'จุดแรก คุณเอ', address: 'A', parcelCount: 1),
      DeliveryStop(id: '2', customerName: 'จุดกลาง คุณบี', address: 'B', parcelCount: 2),
      DeliveryStop(id: '3', customerName: 'จุดท้าย คุณซี', address: 'C', parcelCount: 1),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LoadSequenceSheet(
            activeStops: stops,
            clients: DeliveryClient.defaultClients(),
          ),
        ),
      ),
    );

    expect(find.text('จัดขึ้นรถแล้ว 0/3 จุด (0/4 ชิ้น)'), findsOneWidget);
    expect(find.text('⬇️ วางล่างสุด / ในสุด'), findsOneWidget);
    expect(find.text('⬆️ วางบนสุด (ส่งก่อน)'), findsOneWidget);

    // First item in reverse list is stop #3 (จุดท้าย คุณซี)
    final topY = tester.getTopLeft(find.text('จุดท้าย คุณซี')).dy;
    final bottomY = tester.getTopLeft(find.text('จุดแรก คุณเอ')).dy;
    expect(topY, lessThan(bottomY));

    // Tick first stop to pack
    await tester.tap(find.text('จุดท้าย คุณซี'));
    await tester.pumpAndSettle();
    expect(find.text('จัดขึ้นรถแล้ว 1/3 จุด (1/4 ชิ้น)'), findsOneWidget);
  });

  testWidgets('StopEditorSheet auto-fills coordinates from SavedCustomer when phone matches',
      (tester) async {
    final savedCustomers = [
      SavedCustomer(
        id: 'cust_1',
        phone: '0891112222',
        name: 'คุณสมหญิง ประจำ',
        address: 'บ้านสีฟ้า',
        lat: 18.7883,
        lng: 98.9853,
        note: 'วางหน้าประตู',
        deliveredCount: 5,
      ),
    ];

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
                    clients: DeliveryClient.defaultClients(),
                    defaultClientId: 'client_1',
                    savedCustomers: savedCustomers,
                  ),
                );
              },
              child: const Text('open_editor'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open_editor'));
    await tester.pumpAndSettle();

    // Paste order text without coordinates but with regular customer's phone
    await tester.enterText(
      find.byType(TextField).first,
      'คุณสมหญิง 089-111-2222 300',
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('พบลูกค้าประจำ: คุณสมหญิง ประจำ'), findsOneWidget);

    final saveBtn = find.text('บันทึกจุดส่ง');
    await tester.ensureVisible(saveBtn);
    await tester.pumpAndSettle();
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(result?.stop, isNotNull);
    expect(result!.stop!.lat, closeTo(18.7883, 0.0001));
    expect(result!.stop!.lng, closeTo(98.9853, 0.0001));
    expect(result!.stop!.note, 'วางหน้าประตู');
  });

  testWidgets('CustomerBookSheet filters saved customers and adds selected to round',
      (tester) async {
    final customers = [
      SavedCustomer(
        id: 'c1',
        phone: '0811112222',
        name: 'ร้านกาแฟดอยช้าง',
        lat: 19.9105,
        lng: 99.8406,
        deliveredCount: 3,
      ),
      SavedCustomer(
        id: 'c2',
        phone: '0823334444',
        name: 'บ้านคุณแป้ง',
        lat: 19.9000,
        lng: 99.8300,
        deliveredCount: 1,
      ),
    ];

    SavedCustomer? added;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () {
                showModalBottomSheet<void>(
                  context: ctx,
                  isScrollControlled: true,
                  builder: (_) => CustomerBookSheet(
                    customers: customers,
                    clients: DeliveryClient.defaultClients(),
                    onAddToRound: (c) => added = c,
                    onDeleteCustomer: (_) {},
                  ),
                );
              },
              child: const Text('open_book'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open_book'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '082333');
    await tester.pumpAndSettle();

    expect(find.text('บ้านคุณแป้ง'), findsOneWidget);
    expect(find.text('ร้านกาแฟดอยช้าง'), findsNothing);

    await tester.tap(find.text('เพิ่มลงรอบนี้'));
    await tester.pumpAndSettle();

    expect(added?.id, 'c2');
  });
}
