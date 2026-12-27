import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:delivery_navigator/models/delivery_models.dart';
import 'package:delivery_navigator/services/intent_bridge.dart';
import 'package:delivery_navigator/services/link_parser.dart';
import 'package:delivery_navigator/services/route_optimizer.dart';
import 'package:delivery_navigator/services/web_sync_service.dart';
import 'package:delivery_navigator/theme/app_theme.dart';

void main() {
  group('DeliveryStop & DeliveryRound', () {
    test('serializes and restores all fields accurately', () {
      final now = DateTime(2026, 12, 6, 10, 30);
      final stop = DeliveryStop(
        id: '001',
        customerName: 'คุณสมชาย',
        address: 'ลาดพร้าว 101',
        phone: '0891234567',
        codAmount: 450,
        paymentMethod: PaymentMethod.transfer,
        parcelCount: 3,
        lockedOrder: true,
        hasCustomerInfo: true,
        note: 'ฝากป้อมยาม',
        lat: 13.7812,
        lng: 100.6291,
        status: StopStatus.delivered,
        priority: StopPriority.first,
        completedAt: now,
      );

      final restored = DeliveryStop.fromJson(stop.toJson());
      expect(restored.id, '001');
      expect(restored.customerName, 'คุณสมชาย');
      expect(restored.phone, '0891234567');
      expect(restored.codAmount, 450);
      expect(restored.paymentMethod, PaymentMethod.transfer);
      expect(restored.parcelCount, 3);
      expect(restored.lockedOrder, isTrue);
      expect(restored.hasCustomerInfo, isTrue);
      expect(restored.priority, StopPriority.first);
      expect(restored.status, StopStatus.delivered);
      expect(restored.point?.latitude, 13.7812);
      expect(restored.completedAt, now);

      // Even if reverse-geocoded street name overwrites customerName/address,
      // hasCustomerInfo stays false until paired or edited.
      final geocodedPin = DeliveryStop(
        id: '002',
        customerName: 'ถนนสุขุมวิท คลองเตย',
        address: 'ถนนสุขุมวิท คลองเตย',
        lat: 13.7300,
        lng: 100.5600,
      );
      expect(geocodedPin.hasCustomerInfo, isFalse);
      final restoredPin = DeliveryStop.fromJson(geocodedPin.toJson());
      expect(restoredPin.hasCustomerInfo, isFalse);
    });

    test('computes DeliveryRound cash/transfer COD and net cash after expenses', () {
      final round = DeliveryRound(
        id: 'rd1',
        finishedAt: DateTime(2026, 12, 6),
        totalDistanceKm: 12.5,
        fuelCost: 80,
        extraExpense: 20,
        stops: [
          DeliveryStop(
            id: '1',
            address: 'A',
            codAmount: 300,
            paymentMethod: PaymentMethod.cash,
            status: StopStatus.delivered,
          ),
          DeliveryStop(
            id: '2',
            address: 'B',
            codAmount: 500,
            status: StopStatus.failed,
          ),
          DeliveryStop(
            id: '3',
            address: 'C',
            codAmount: 250,
            paymentMethod: PaymentMethod.transfer,
            status: StopStatus.delivered,
          ),
        ],
      );

      expect(round.deliveredCount, 2);
      expect(round.failedCount, 1);
      expect(round.cashCollected, 300);
      expect(round.transferCollected, 250);
      expect(round.codCollected, 550);
      expect(round.totalExpenses, 100);
      expect(round.netCashOnHand, 200);
    });

    test('serializes DeliveryClient and separates per-client COD/cash/transfer and custom fees in DeliveryRound', () {
      final client = DeliveryClient(
        id: 'cl_1',
        name: 'ปี่เก๋',
        colorValue: DeliveryClient.presetColorValues[0],
        feeType: ClientFeeType.perStop,
        feeRate: 25,
      );
      final restoredClient = DeliveryClient.fromJson(client.toJson());
      expect(restoredClient.id, 'cl_1');
      expect(restoredClient.name, 'ปี่เก๋');
      expect(restoredClient.colorValue, DeliveryClient.presetColorValues[0]);
      expect(restoredClient.feeType, ClientFeeType.perStop);
      expect(restoredClient.feeRate, 25);
      expect(restoredClient.calculateFee(4), 100);
      expect(restoredClient.calculateFee(0), 0);

      final flatClient = DeliveryClient(
        id: 'cl_2',
        name: 'ปี่ส้ม',
        colorValue: DeliveryClient.presetColorValues[1],
        feeType: ClientFeeType.flatRound,
        feeRate: 150,
      );
      expect(flatClient.calculateFee(1), 150);
      expect(flatClient.calculateFee(10), 150);
      expect(flatClient.calculateFee(0), 0);

      final round = DeliveryRound(
        id: 'rd_multi',
        finishedAt: DateTime(2026, 12, 26, 12, 0),
        totalDistanceKm: 18.4,
        fuelCost: 60,
        extraExpense: 20,
        clientFees: {'cl_1': 50, 'cl_2': 150},
        clientNames: {'cl_1': 'ปี่เก๋', 'cl_2': 'ปี่ส้ม'},
        stops: [
          DeliveryStop(
            id: 's1',
            clientId: 'cl_1',
            address: 'A',
            codAmount: 200,
            paymentMethod: PaymentMethod.cash,
            status: StopStatus.delivered,
          ),
          DeliveryStop(
            id: 's2',
            clientId: 'cl_1',
            address: 'B',
            codAmount: 150,
            paymentMethod: PaymentMethod.transfer,
            status: StopStatus.delivered,
          ),
          DeliveryStop(
            id: 's3',
            clientId: 'cl_2',
            address: 'C',
            codAmount: 400,
            paymentMethod: PaymentMethod.cash,
            status: StopStatus.delivered,
          ),
          DeliveryStop(
            id: 's4',
            clientId: 'cl_2',
            address: 'D',
            codAmount: 300,
            status: StopStatus.failed,
          ),
        ],
      );

      final restoredRound = DeliveryRound.fromJson(round.toJson());
      expect(restoredRound.clientIdsInRound, ['cl_1', 'cl_2']);
      expect(restoredRound.hasClient('cl_1'), isTrue);
      expect(restoredRound.hasClient('cl_2'), isTrue);
      expect(restoredRound.deliveredCountForClient('cl_1'), 2);
      expect(restoredRound.cashCollectedForClient('cl_1'), 200);
      expect(restoredRound.transferCollectedForClient('cl_1'), 150);
      expect(restoredRound.codCollectedForClient('cl_1'), 350);
      expect(restoredRound.feeForClient('cl_1'), 50);
      expect(restoredRound.netToRemitForClient('cl_1'), 300);
      expect(restoredRound.deliveredCountForClient('cl_2'), 1);
      expect(restoredRound.failedCountForClient('cl_2'), 1);
      expect(restoredRound.codCollectedForClient('cl_2'), 400);
      expect(restoredRound.feeForClient('cl_2'), 150);
      expect(restoredRound.netToRemitForClient('cl_2'), 250);
      expect(restoredRound.totalRoundFee, 200);
      expect(restoredRound.totalNetToRemit, 550);
      expect(restoredRound.riderNetIncome, 120);
      expect(restoredRound.resolveClientName('cl_1'), 'ปี่เก๋');
      expect(restoredRound.resolveClientName('cl_2'), 'ปี่ส้ม');
      expect(restoredRound.resolveClientName(''), 'ไม่ระบุเจ้า');
    });
  });

  group('LinkParser', () {
    test('extracts coords, Thai phone, and COD from chat message', () {
      const msg =
          'คุณบี 089-123-4567 https://www.google.com/maps/place/Central/@13.8161,100.5612,17z/data=!3d13.8165!4d100.5618 เก็บปลายทาง 1,250 บาท';
      final parsed = LinkParser.parseOffline(msg);

      expect(parsed.point?.latitude, closeTo(13.8165, 0.0001));
      expect(parsed.point?.longitude, closeTo(100.5618, 0.0001));
      expect(parsed.phone, '0891234567');
      expect(parsed.codAmount, 1250);
    });

    test('unwraps Facebook redirect and parses geo URI', () {
      const fb =
          'https://l.facebook.com/l.php?u=https%3A%2F%2Fmaps.google.com%2F%3Fq%3D13.7563%2C100.5018';
      final p1 = LinkParser.parseOffline(fb);
      expect(p1.point?.latitude, closeTo(13.7563, 0.0001));
      expect(p1.point?.longitude, closeTo(100.5018, 0.0001));

      const geo = 'geo:0,0?q=18.7883,98.9853(ร้านกาแฟเชียงใหม่)';
      final p2 = LinkParser.parseOffline(geo);
      expect(p2.point?.latitude, closeTo(18.7883, 0.0001));
      expect(p2.point?.longitude, closeTo(98.9853, 0.0001));
      expect(p2.name, 'ร้านกาแฟเชียงใหม่');
    });

    test('normalizes +66 Thai phone numbers', () {
      expect(LinkParser.extractPhone('โทร +66 81-234-5678'), '0812345678');
    });

    test('splits single-paste Thai order with bare price, phone, name and address', () {
      const msg = 'คุณสมชาย\n123/45 หมู่ 2 ซ.ลาดพร้าว 101 10240\n089-555-6677\n350';
      final parsed = LinkParser.parseOffline(msg);

      expect(parsed.name, 'คุณสมชาย');
      expect(parsed.phone, '0895556677');
      expect(parsed.codAmount, 350);
      expect(parsed.address, contains('123/45'));
    });

    test('does not mistake postal code or paid orders for COD', () {
      const paid = 'พี่แอน 0812345678 บ้านเลขที่ 88/9 เขตบางกะปิ 10240 โอนแล้ว';
      final p1 = LinkParser.parseOffline(paid);
      expect(p1.codAmount, 0);
      expect(p1.phone, '0812345678');

      const withPrice = 'คุณเมย์ หมู่บ้านพฤกษา 55/12 โทร 062-333-4444 ราคา 490.-';
      final p2 = LinkParser.parseOffline(withPrice);
      expect(p2.name, 'คุณเมย์');
      expect(p2.phone, '0623334444');
      expect(p2.codAmount, 490);
    });

    test('parses numbered multi-order Messenger batch with blank lines and times', () {
      const batch = '''
13.ส่งร้านส้มตำหน้าวัด
เจ็ดยอด

รับกุ้งขาว2ถุงค่ะ
0647924827
200
14.กุ้งขาว 2 ถุง
รพ.เชียงรายเจ้า
ตึกที่ข้างกาแฟพันธุ์ไทยลคขอก่อน16.00
0632644477
200
''';
      final orders = LinkParser.parseBatchOrders(batch);

      expect(orders.length, 2);
      expect(orders[0].orderNumber, 13);
      expect(orders[0].title, startsWith('13. '));
      expect(orders[0].phone, '0647924827');
      expect(orders[0].codAmount, 200);
      expect(orders[0].note, contains('รับกุ้งขาว2ถุงค่ะ'));

      expect(orders[1].orderNumber, 14);
      expect(orders[1].title, startsWith('14. '));
      expect(orders[1].phone, '0632644477');
      expect(orders[1].codAmount, 200);
      expect(orders[1].timeConstraintType, DeliveryTimeConstraintType.before);
      expect(orders[1].timeWindowEnd, '16:00');
      expect(orders[1].timeLimitLabel, 'ก่อน 16:00');
    });

    test('extracts Thai delivery time limits (before, window, after, colloquial) without misparsing coords', () {
      expect(
        LinkParser.extractTimeConstraint('ส่งก่อน 15.30 น. ด้วยครับ'),
        (DeliveryTimeConstraintType.before, '', '15:30'),
      );
      expect(
        LinkParser.extractTimeConstraint('รับช่วง 11.00-12.30 น.'),
        (DeliveryTimeConstraintType.window, '11:00', '12:30'),
      );
      expect(
        LinkParser.extractTimeConstraint('ส่งหลัง 17:00 นะคะ'),
        (DeliveryTimeConstraintType.after, '17:00', ''),
      );
      expect(
        LinkParser.extractTimeConstraint('ขอก่อนเที่ยงครับ'),
        (DeliveryTimeConstraintType.before, '', '12:00'),
      );
      expect(
        LinkParser.extractTimeConstraint('ส่งก่อนบ่าย 4 ครึ่ง'),
        (DeliveryTimeConstraintType.before, '', '16:30'),
      );
      // Must NOT confuse GPS coordinates with a time constraint
      expect(
        LinkParser.extractTimeConstraint('13.7563, 100.5018 คุณเอ 0891234567'),
        (DeliveryTimeConstraintType.none, '', ''),
      );
    });

    test('evaluates DeliveryStop time-limit countdown minutes, urgency, ETA risk, and JSON round-trip', () {
      final stop = DeliveryStop(
        id: 't1',
        address: 'รพ.เชียงราย',
        timeConstraintType: DeliveryTimeConstraintType.before,
        timeWindowEnd: '16:00',
        etaMinutes: 25,
      );

      final restored = DeliveryStop.fromJson(stop.toJson());
      expect(restored.hasTimeLimit, isTrue);
      expect(restored.timeConstraintType, DeliveryTimeConstraintType.before);
      expect(restored.timeWindowEnd, '16:00');
      expect(restored.timeLimitLabel, 'ก่อน 16:00');

      // 15 minutes left -> urgent & ETA (25m) > 15m -> risky
      final urgent = restored.evaluateTimeLimit(DateTime(2026, 12, 26, 15, 45));
      expect(urgent?.urgency, TimeUrgency.urgent);
      expect(urgent?.minutesRemaining, 15);
      expect(urgent?.label, contains('เหลือ 15 นาที'));
      expect(restored.isEtaRisky(DateTime(2026, 12, 26, 15, 45)), isTrue);

      // 45 minutes left -> soon & ETA (25m) <= 45m -> safe
      final soon = restored.evaluateTimeLimit(DateTime(2026, 12, 26, 15, 15));
      expect(soon?.urgency, TimeUrgency.soon);
      expect(soon?.minutesRemaining, 45);
      expect(restored.isEtaRisky(DateTime(2026, 12, 26, 15, 15)), isFalse);

      // 12 minutes overdue
      final overdue = restored.evaluateTimeLimit(DateTime(2026, 12, 26, 16, 12));
      expect(overdue?.urgency, TimeUrgency.overdue);
      expect(overdue?.minutesRemaining, -12);
      expect(overdue?.label, contains('เลยกำหนด 12 นาที'));

      // Window waiting before start
      final windowStop = DeliveryStop(
        id: 't2',
        address: 'ออฟฟิศ',
        timeConstraintType: DeliveryTimeConstraintType.window,
        timeWindowStart: '13:00',
        timeWindowEnd: '15:00',
      );
      final waiting =
          windowStop.evaluateTimeLimit(DateTime(2026, 12, 26, 12, 30));
      expect(waiting?.urgency, TimeUrgency.waiting);
      expect(waiting?.minutesRemaining, 30);
      expect(waiting?.label, contains('เปิดส่งอีก 30 นาที'));

      // After time constraint
      final afterStop = DeliveryStop(
        id: 't3',
        address: 'บ้านลูกค้า',
        timeConstraintType: DeliveryTimeConstraintType.after,
        timeWindowStart: '17:00',
      );
      final waitAfter =
          afterStop.evaluateTimeLimit(DateTime(2026, 12, 26, 16, 35));
      expect(waitAfter?.urgency, TimeUrgency.waiting);
      expect(waitAfter?.minutesRemaining, 25);
      final readyAfter =
          afterStop.evaluateTimeLimit(DateTime(2026, 12, 26, 17, 10));
      expect(readyAfter?.urgency, TimeUrgency.normal);
      expect(readyAfter?.label, contains('ถึงเวลาส่งแล้ว'));
    });

    test('parses varied batch formats (13), #14:, จุดที่ 15 -) and unnumbered multi-line blocks', () {
      const varied = '''
13) ร้านกาแฟดอยช้าง 0811112222 150
#14: บ้านสีฟ้า 0823334444 เก็บปลายทาง 300 บาท
จุดที่ 15 - ตึกสีส้ม 0834445555
''';
      final numbered = LinkParser.parseBatchOrders(varied);
      expect(numbered.length, 3);
      expect(numbered[0].orderNumber, 13);
      expect(numbered[0].codAmount, 150);
      expect(numbered[1].orderNumber, 14);
      expect(numbered[1].codAmount, 300);
      expect(numbered[2].orderNumber, 15);
      expect(numbered[2].phone, '0834445555');

      const unnumbered = '''
คุณเอ
0812223333
200
คุณบี
0894445555
350
''';
      final grouped = LinkParser.parseBatchOrders(unnumbered);
      expect(grouped.length, 2);
      expect(grouped[0].phone, '0812223333');
      expect(grouped[0].codAmount, 200);
      expect(grouped[1].phone, '0894445555');
      expect(grouped[1].codAmount, 350);
    });
  });

  group('RouteOptimizer', () {
    test('orders stops respecting first/last priority without requiring depot', () {
      const origin = LatLng(13.7500, 100.5000);
      final stops = [
        DeliveryStop(id: 'far', address: 'Far', lat: 13.8000, lng: 100.5000),
        DeliveryStop(
          id: 'last',
          address: 'Last',
          lat: 13.7510,
          lng: 100.5000,
          priority: StopPriority.last,
        ),
        DeliveryStop(id: 'near', address: 'Near', lat: 13.7600, lng: 100.5000),
        DeliveryStop(
          id: 'asap',
          address: 'ASAP',
          lat: 13.7900,
          lng: 100.5000,
          priority: StopPriority.first,
        ),
      ];

      final ordered = RouteOptimizer.optimizeOffline(
        origin: origin,
        stops: stops,
      );

      expect(ordered.first.id, 'asap');
      expect(ordered.last.id, 'last');
      expect(ordered.length, 4);
    });

    test('preserves contiguous lockedOrder prefix at front during optimization', () async {
      const origin = LatLng(13.7500, 100.5000);
      final stops = [
        DeliveryStop(
          id: 'locked_far',
          address: 'Locked',
          lat: 13.9000,
          lng: 100.7000,
          lockedOrder: true,
        ),
        DeliveryStop(
          id: 'tail_far',
          address: 'TailFar',
          lat: 13.8500,
          lng: 100.6500,
        ),
        DeliveryStop(
          id: 'tail_near',
          address: 'TailNear',
          lat: 13.8900,
          lng: 100.6900,
        ),
      ];

      final result = await RouteOptimizer.optimizeWithRealRoads(
        origin: origin,
        activeStops: stops,
      );

      expect(result.orderedStops.first.id, 'locked_far');
      expect(result.orderedStops[1].id, 'tail_near');
      expect(result.orderedStops[2].id, 'tail_far');
    });

    test('nearestFirst guarantees closest stop to origin is placed first and findNearestStop matches it', () {
      const origin = LatLng(13.7500, 100.5000);
      final stops = [
        DeliveryStop(id: 'far', address: 'Far', lat: 13.8500, lng: 100.5000),
        DeliveryStop(id: 'closest', address: 'Closest', lat: 13.7520, lng: 100.5010),
        DeliveryStop(id: 'mid', address: 'Mid', lat: 13.7900, lng: 100.5000),
      ];

      expect(RouteOptimizer.findNearestStop(origin, stops)?.id, 'closest');

      final ordered = RouteOptimizer.optimizeOffline(
        origin: origin,
        stops: stops,
        mode: RouteSortMode.nearestFirst,
      );
      expect(ordered.map((s) => s.id).toList(), ['closest', 'mid', 'far']);
    });

    test('deadlineFirst prioritizes earliest deadline before untimed stops and defers future after-stops', () {
      const origin = LatLng(13.7500, 100.5000);
      final ref = DateTime(2026, 12, 26, 11, 0);
      final stops = [
        DeliveryStop(
          id: 'near_untimed',
          address: 'Near Untimed',
          lat: 13.7510,
          lng: 100.5000,
        ),
        DeliveryStop(
          id: 'late_deadline',
          address: 'Before 15:00',
          lat: 13.7600,
          lng: 100.5000,
          timeConstraintType: DeliveryTimeConstraintType.before,
          timeWindowEnd: '15:00',
        ),
        DeliveryStop(
          id: 'urgent_deadline',
          address: 'Before 12:00',
          lat: 13.7800,
          lng: 100.5000,
          timeConstraintType: DeliveryTimeConstraintType.before,
          timeWindowEnd: '12:00',
        ),
        DeliveryStop(
          id: 'future_after',
          address: 'After 17:00',
          lat: 13.7505,
          lng: 100.5000,
          timeConstraintType: DeliveryTimeConstraintType.after,
          timeWindowStart: '17:00',
        ),
      ];

      final ordered = RouteOptimizer.optimizeOffline(
        origin: origin,
        stops: stops,
        mode: RouteSortMode.deadlineFirst,
        now: ref,
      );

      expect(
        ordered.map((s) => s.id).toList(),
        ['urgent_deadline', 'late_deadline', 'near_untimed', 'future_after'],
      );
    });
  });

  group('Settlement Tracking, SavedCustomer & Outdoor Mode', () {
    test('tracks per-client settlement status and pending remittance in DeliveryRound', () {
      final round = DeliveryRound(
        id: 'rd_settle',
        finishedAt: DateTime(2026, 12, 26, 15, 0),
        totalDistanceKm: 10,
        clientFees: {'c1': 50, 'c2': 100},
        clientSettled: {'c1': true},
        stops: [
          DeliveryStop(
            id: 's1',
            clientId: 'c1',
            address: 'A',
            codAmount: 300,
            status: StopStatus.delivered,
          ),
          DeliveryStop(
            id: 's2',
            clientId: 'c2',
            address: 'B',
            codAmount: 500,
            status: StopStatus.delivered,
          ),
        ],
      );

      final restored = DeliveryRound.fromJson(round.toJson());
      expect(restored.isClientSettled('c1'), isTrue);
      expect(restored.isClientSettled('c2'), isFalse);
      expect(restored.isAllSettled, isFalse);
      expect(restored.pendingRemitForClient('c1'), 0);
      expect(restored.pendingRemitForClient('c2'), 400);
      expect(restored.totalPendingRemit, 400);

      restored.clientSettled['c2'] = true;
      expect(restored.isAllSettled, isTrue);
      expect(restored.totalPendingRemit, 0);
    });

    test('normalizes Thai phone numbers and serializes SavedCustomer cleanly', () {
      expect(SavedCustomer.normalizePhone('+66 89-123-4567'), '0891234567');
      final customer = SavedCustomer(
        id: 'cust_1',
        phone: SavedCustomer.normalizePhone('089-123-4567'),
        name: 'คุณบี',
        address: 'ซอยลาดพร้าว 101',
        lat: 13.7812,
        lng: 100.6291,
        note: 'ฝากป้อมยาม',
        clientId: 'c1',
        timeConstraintType: DeliveryTimeConstraintType.before,
        timeWindowEnd: '12:00',
        deliveredCount: 4,
      );

      final restored = SavedCustomer.fromJson(customer.toJson());
      expect(restored.phone, '0891234567');
      expect(restored.name, 'คุณบี');
      expect(restored.deliveredCount, 4);
      expect(restored.hasTimeLimit, isTrue);
      expect(restored.timeLimitLabel, 'ก่อน 12:00');
      expect(restored.point.latitude, closeTo(13.7812, 0.0001));
    });

    test('builds Thai arrival voice announcement and high-contrast sunlight theme', () {
      final stop = DeliveryStop(
        id: 'v1',
        customerName: 'คุณสมชาย',
        address: 'ซอย 5',
        codAmount: 250,
        parcelCount: 2,
        note: 'ฝากป้อมยาม',
        timeConstraintType: DeliveryTimeConstraintType.before,
        timeWindowEnd: '12:00',
      );
      final speech = IntentBridge.buildThaiArrivalSpeech(
        stop,
        distanceMeters: 75,
        clientName: 'ปี่เก๋',
      );
      expect(speech, contains('อีก 75 เมตร'));
      expect(speech, contains('คุณสมชาย'));
      expect(speech, contains('ปี่เก๋'));
      expect(speech, contains('2 ชิ้น'));
      expect(speech, contains('250 บาท'));
      expect(speech, contains('ก่อน 12:00'));
      expect(speech, contains('ฝากป้อมยาม'));

      final sunTheme = AppTheme.sunlight();
      expect(sunTheme.scaffoldBackgroundColor.toARGB32(), 0xFFFFFFFF);
    });

    test('expands Thai place abbreviations and generates fallback queries cleanly', () {
      expect(
        LinkParser.normalizeThaiPlaceQuery('รพ.เชียงรายประชานุเคราะห์'),
        'โรงพยาบาล เชียงรายประชานุเคราะห์',
      );
      expect(
        LinkParser.normalizeThaiPlaceQuery('ม.แม่ฟ้าหลวง ต.ท่าสุด อ.เมือง จ.เชียงราย'),
        'มหาวิทยาลัย แม่ฟ้าหลวง ตำบล ท่าสุด อำเภอ เมือง จังหวัด เชียงราย',
      );
      expect(
        LinkParser.normalizeThaiPlaceQuery('123/4 ม.5 ซ.ลาดพร้าว 101'),
        '123/4 หมู่ 5 ซอย ลาดพร้าว 101',
      );

      final fallbacks = LinkParser.buildFallbackSearchQueries(
        'ส่งหน้าวัดเจ็ดยอด 12/3 เชียงราย 0891234567',
      );
      expect(fallbacks.length, greaterThanOrEqualTo(2));
      expect(fallbacks.any((q) => !q.contains('0891234567') && !q.contains('12/3')), isTrue);
    });

    test('searchPlaces supports direct coords, local SavedCustomer hits, and deduplicated deviceGeocoder hits', () async {
      // 1. Direct coordinates pasted into search box
      final coordHits = await LinkParser.searchPlaces('19.9105, 99.8406');
      expect(coordHits.length, 1);
      expect(coordHits.first.source, 'พิกัด');
      expect(coordHits.first.point.latitude, closeTo(19.9105, 0.0001));

      // 2. Local SavedCustomer + injected Google deviceGeocoder deduplication & bias sorting
      final customers = [
        SavedCustomer(
          id: 'c1',
          phone: '0891112222',
          name: 'ร้านส้มตำวัดเจ็ดยอด',
          address: 'เชียงราย',
          lat: 19.9080,
          lng: 99.8320,
        ),
      ];
      final hits = await LinkParser.searchPlaces(
        'วัดเจ็ดยอด',
        biasPoint: const LatLng(19.9100, 99.8300), // Chiang Rai
        savedCustomers: customers,
        deviceGeocoder: (q) async => [
          // Far away province (Chiang Mai)
          PlaceSearchHit(
            title: 'วัดเจ็ดยอด เชียงใหม่',
            subtitle: 'เชียงใหม่',
            point: const LatLng(18.8085, 98.9718),
            source: 'Google',
          ),
          // Near Chiang Rai (within 70m of saved customer -> deduped)
          PlaceSearchHit(
            title: 'วัดเจ็ดยอด เชียงราย (dup)',
            subtitle: 'เชียงราย',
            point: const LatLng(19.9081, 99.8321),
            source: 'Google',
          ),
          // Near Chiang Rai (distinct point)
          PlaceSearchHit(
            title: 'วัดเจ็ดยอด พระอารามหลวง',
            subtitle: 'อ.เมือง เชียงราย',
            point: const LatLng(19.9045, 99.8345),
            source: 'Google',
          ),
        ],
      );

      expect(hits.first.source, 'ลูกค้าประจำ');
      expect(hits.first.matchedCustomer?.id, 'c1');
      // Nearby Chiang Rai hit must rank before far Chiang Mai hit
      final crIdx = hits.indexWhere((h) => h.title == 'วัดเจ็ดยอด พระอารามหลวง');
      final cmIdx = hits.indexWhere((h) => h.title == 'วัดเจ็ดยอด เชียงใหม่');
      expect(crIdx, greaterThan(0));
      if (cmIdx != -1) {
        expect(crIdx, lessThan(cmIdx));
      }
      // Duplicate within 70m of saved customer must be deduplicated
      expect(
        hits.any((h) => h.title == 'วัดเจ็ดยอด เชียงราย (dup)'),
        isFalse,
      );
    });
  });

  group('Two-Way Web Food Order Sync', () {
    test('persists webOrderId and webOrderCode in DeliveryStop JSON', () {
      final stop = DeliveryStop(
        id: 'web_ord1',
        clientId: 'client_1',
        address: 'ซอยสันโค้งหลวง 5',
        customerName: 'คุณก้อย',
        webOrderId: 'ord1',
        webOrderCode: 'FD-1024',
      );
      expect(stop.isWebOrder, isTrue);
      final restored = DeliveryStop.fromJson(stop.toJson());
      expect(restored.webOrderId, 'ord1');
      expect(restored.webOrderCode, 'FD-1024');
      expect(restored.isWebOrder, isTrue);

      final manualStop = DeliveryStop(id: 'm1', address: 'ปกติ');
      expect(manualStop.isWebOrder, isFalse);
    });

    test('normalizes URL and fetches + parses multi-shop web orders', () async {
      expect(
        WebSyncService.normalizeBaseUrl('delivery-food-web.run.app///'),
        'https://delivery-food-web.run.app',
      );

      String? capturedKey;
      final mockClient = MockClient((req) async {
        capturedKey = req.headers['X-Rider-Sync-Key'];
        expect(req.url.path, '/api/rider/sync');
        return http.Response(
          jsonEncode({
            'ok': true,
            'workspaceLabel': 'ทีมไรเดอร์เชียงราย',
            'syncedAt': '2026-12-27T02:00:00Z',
            'shops': [
              {
                'id': 's1',
                'clientId': 'client_1',
                'name': 'ปี่เก๋',
                'colorHex': '#7C3AED',
                'isOpen': true,
              },
            ],
            'orders': [
              {
                'id': 'ord_99',
                'orderCode': 'FD-9901',
                'shopId': 's1',
                'shopName': 'ปี่เก๋',
                'clientId': 'client_1',
                'customerName': 'คุณนัท',
                'phone': '0812345678',
                'address': 'หน้า ม.แม่ฟ้าหลวง',
                'lat': 20.045,
                'lng': 99.895,
                'items': [
                  {'name': 'กะเพราหมูสับไข่ดาว', 'qty': 2},
                  {'name': 'ชาเย็น', 'qty': 1},
                ],
                'totalAmount': 165,
                'paymentType': 'cod',
                'paymentMethod': 'none',
                'codAmount': 165,
                'parcelCount': 3,
                'timeConstraintType': 'before',
                'timeWindowStart': '',
                'timeWindowEnd': '12:30',
                'note': 'ไม่ใส่พริก',
                'status': 'pending',
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final payload = await WebSyncService.fetchOrders(
        baseUrl: 'https://example.run.app/',
        syncKey: 'RDR-TEST-KEY-1234',
        client: mockClient,
      );

      expect(capturedKey, 'RDR-TEST-KEY-1234');
      expect(payload.workspaceLabel, 'ทีมไรเดอร์เชียงราย');
      expect(payload.shops.length, 1);
      expect(payload.shops.first.name, 'ปี่เก๋');
      expect(payload.shops.first.colorValue, 0xFF7C3AED);
      expect(payload.orders.length, 1);

      final ord = payload.orders.first;
      expect(ord.id, 'ord_99');
      expect(ord.isActiveForRider, isTrue);
      expect(ord.codAmount, 165);
      expect(ord.timeConstraintType, DeliveryTimeConstraintType.before);
      expect(ord.timeWindowEnd, '12:30');
      expect(ord.fullNote, '#FD-9901 • กะเพราหมูสับไข่ดาวx2, ชาเย็นx1 • ไม่ใส่พริก');
    });

    test('pushes delivered status and paymentMethod back to web server', () async {
      Map<String, dynamic>? sentBody;
      String? sentPath;
      final mockClient = MockClient((req) async {
        expect(req.method, 'PATCH');
        sentPath = req.url.path;
        sentBody = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode({'ok': true}), 200);
      });

      final ok = await WebSyncService.pushOrderStatus(
        baseUrl: 'https://example.run.app',
        syncKey: 'RDR-TEST-KEY-1234',
        orderId: 'ord_99',
        status: 'delivered',
        paymentMethod: PaymentMethod.transfer,
        client: mockClient,
      );

      expect(ok, isTrue);
      expect(sentPath, '/api/rider/orders/ord_99/status');
      expect(sentBody?['status'], 'delivered');
      expect(sentBody?['paymentMethod'], 'transfer');
    });

    test('parses zone pool payload, handles atomic claim (200 & 409 conflict), and releaseOrder', () async {
      final mockClient = MockClient((req) async {
        if (req.url.path == '/api/rider/sync') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'workspaceLabel': 'พี่บอย',
              'dispatchMode': 'zone_pool',
              'syncedAt': '2026-12-27T03:15:00Z',
              'rider': {
                'id': 'u1_123',
                'name': 'พี่บอย',
                'zoneIds': ['z_bandu'],
                'zoneNames': ['บ้านดู่'],
                'allowAllZones': true,
              },
              'zones': [
                {
                  'id': 'z_bandu',
                  'name': 'บ้านดู่',
                  'colorHex': '#EA580C',
                  'centerLat': 19.985,
                  'centerLng': 99.858,
                  'radiusKm': 6,
                },
              ],
              'shops': [],
              'orders': [],
              'poolOrders': [
                {
                  'id': 'pool_1',
                  'orderCode': 'FD-5501',
                  'shopId': 's1',
                  'shopName': 'ร้านปี่เก๋',
                  'clientId': 'client_1',
                  'customerName': 'คุณเอ',
                  'phone': '0891112222',
                  'address': 'หน้า ม.แม่ฟ้าหลวง',
                  'lat': 20.045,
                  'lng': 99.895,
                  'items': [
                    {'name': 'กะเพราหมูกรอบ', 'qty': 1},
                  ],
                  'totalAmount': 65,
                  'paymentType': 'cod',
                  'paymentMethod': 'none',
                  'codAmount': 65,
                  'parcelCount': 1,
                  'timeConstraintType': 'none',
                  'timeWindowStart': '',
                  'timeWindowEnd': '',
                  'note': '',
                  'status': 'pending',
                  'zoneId': 'z_bandu',
                  'zoneName': 'บ้านดู่',
                  'zoneColorHex': '#EA580C',
                  'inMyZone': true,
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.url.path == '/api/rider/orders/pool_1/claim') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'order': {
                'id': 'pool_1',
                'orderCode': 'FD-5501',
                'shopName': 'ร้านปี่เก๋',
                'customerName': 'คุณเอ',
                'status': 'accepted',
                'assignedRiderId': 'u1_123',
                'assignedRiderName': 'พี่บอย',
                'zoneName': 'บ้านดู่',
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.url.path == '/api/rider/orders/pool_taken/claim') {
          return http.Response(
            jsonEncode({'error': 'ออเดอร์นี้ถูก "พี่ต้น" รับไปแล้วครับ'}),
            409,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (req.url.path == '/api/rider/orders/pool_1/release') {
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        return http.Response('Not found', 404);
      });

      final payload = await WebSyncService.fetchOrders(
        baseUrl: 'https://delivery-food-order.cloud.run',
        syncKey: 'RN-BOY1-TESTKEY',
        client: mockClient,
      );
      expect(payload.dispatchMode, 'zone_pool');
      expect(payload.rider?.name, 'พี่บอย');
      expect(payload.rider?.zoneNames, ['บ้านดู่']);
      expect(payload.zones.length, 1);
      expect(payload.poolOrders.length, 1);
      expect(payload.poolOrders.first.inMyZone, isTrue);
      expect(payload.poolOrders.first.zoneName, 'บ้านดู่');
      expect(payload.poolOrders.first.fullNote, contains('[โซนบ้านดู่]'));

      final claimed = await WebSyncService.claimOrder(
        baseUrl: 'https://delivery-food-order.cloud.run',
        syncKey: 'RN-BOY1-TESTKEY',
        orderId: 'pool_1',
        client: mockClient,
      );
      expect(claimed.assignedRiderName, 'พี่บอย');
      expect(claimed.status, 'accepted');

      await expectLater(
        WebSyncService.claimOrder(
          baseUrl: 'https://delivery-food-order.cloud.run',
          syncKey: 'RN-BOY1-TESTKEY',
          orderId: 'pool_taken',
          client: mockClient,
        ),
        throwsA(
          isA<WebSyncException>()
              .having((e) => e.isConflict, 'isConflict', isTrue)
              .having((e) => e.message, 'message', contains('พี่ต้น')),
        ),
      );

      final released = await WebSyncService.releaseOrder(
        baseUrl: 'https://delivery-food-order.cloud.run',
        syncKey: 'RN-BOY1-TESTKEY',
        orderId: 'pool_1',
        client: mockClient,
      );
      expect(released, isTrue);
    });
  });
}
