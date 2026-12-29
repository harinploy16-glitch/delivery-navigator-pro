import 'package:latlong2/latlong.dart';

enum StopStatus { pending, delivered, failed, deferred }

enum StopPriority { normal, first, last }

enum PaymentMethod { none, cash, transfer }

enum ClientFeeType { perStop, flatRound }

enum DeliveryTimeConstraintType { none, before, after, window }

enum TimeUrgency { normal, soon, urgent, overdue, waiting }

class TimeLimitStatus {
  const TimeLimitStatus({
    required this.urgency,
    required this.minutesRemaining,
    required this.label,
    required this.shortLabel,
  });

  final TimeUrgency urgency;

  /// Minutes until the relevant boundary (deadline for before/window, start for after/waiting).
  /// Negative values indicate minutes overdue past the deadline.
  final int minutesRemaining;
  final String label;
  final String shortLabel;
}

class DeliveryClient {
  DeliveryClient({
    required this.id,
    required this.name,
    required this.colorValue,
    this.feeType = ClientFeeType.perStop,
    this.feeRate = 0,
  });

  final String id;
  String name;
  int colorValue;
  ClientFeeType feeType;
  double feeRate;

  double calculateFee(int deliveredCount) {
    if (feeRate <= 0 || deliveredCount <= 0) return 0;
    return switch (feeType) {
      ClientFeeType.perStop => feeRate * deliveredCount,
      ClientFeeType.flatRound => feeRate,
    };
  }

  String get feeLabel {
    if (feeRate <= 0) return 'ยังไม่ตั้งค่ารอบ';
    final amount = feeRate.round();
    return switch (feeType) {
      ClientFeeType.perStop => '฿$amount/จุด',
      ClientFeeType.flatRound => 'เหมา ฿$amount/รอบ',
    };
  }

  static const List<int> presetColorValues = [
    0xFF0284C7, // Sky Blue
    0xFFEA580C, // Deep Orange
    0xFF7C3AED, // Violet
    0xFFDB2777, // Pink
    0xFF059669, // Emerald
    0xFFD97706, // Amber
    0xFFDC2626, // Red
    0xFF4F46E5, // Indigo
  ];

  static List<DeliveryClient> defaultClients() => [
        DeliveryClient(
          id: 'client_1',
          name: 'ลูกค้าเจ้าที่ 1',
          colorValue: presetColorValues[0],
        ),
        DeliveryClient(
          id: 'client_2',
          name: 'ลูกค้าเจ้าที่ 2',
          colorValue: presetColorValues[1],
        ),
      ];

  DeliveryClient copyWith({
    String? id,
    String? name,
    int? colorValue,
    ClientFeeType? feeType,
    double? feeRate,
  }) {
    return DeliveryClient(
      id: id ?? this.id,
      name: name ?? this.name,
      colorValue: colorValue ?? this.colorValue,
      feeType: feeType ?? this.feeType,
      feeRate: feeRate ?? this.feeRate,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'colorValue': colorValue,
        'feeType': feeType.name,
        'feeRate': feeRate,
      };

  factory DeliveryClient.fromJson(Map<String, dynamic> json) => DeliveryClient(
        id: json['id'] as String,
        name: json['name'] as String? ?? 'ลูกค้า',
        colorValue:
            (json['colorValue'] as num?)?.toInt() ?? presetColorValues[0],
        feeType: ClientFeeType.values.firstWhere(
          (t) => t.name == json['feeType'],
          orElse: () => ClientFeeType.perStop,
        ),
        feeRate: (json['feeRate'] as num?)?.toDouble() ?? 0,
      );
}

class DeliveryStop {
  DeliveryStop({
    required this.id,
    required this.address,
    this.clientId = '',
    this.customerName = '',
    this.phone = '',
    this.codAmount = 0,
    this.paymentMethod = PaymentMethod.none,
    this.parcelCount = 1,
    this.lockedOrder = false,
    this.hasCustomerInfo = false,
    this.note = '',
    this.lat,
    this.lng,
    this.status = StopStatus.pending,
    this.priority = StopPriority.normal,
    this.timeConstraintType = DeliveryTimeConstraintType.none,
    this.timeWindowStart = '',
    this.timeWindowEnd = '',
    this.photoPath = '',
    this.completedAt,
    this.etaMinutes,
    this.legDistanceKm,
    this.webOrderId = '',
    this.webOrderCode = '',
  });

  final String id;
  String clientId;
  String address;
  String customerName;
  String phone;
  double codAmount;
  PaymentMethod paymentMethod;
  int parcelCount;
  bool lockedOrder;
  bool hasCustomerInfo;
  String note;
  double? lat;
  double? lng;
  StopStatus status;
  StopPriority priority;
  DeliveryTimeConstraintType timeConstraintType;
  String timeWindowStart; // "HH:mm"
  String timeWindowEnd; // "HH:mm"
  String photoPath;
  DateTime? completedAt;
  int? etaMinutes;
  double? legDistanceKm;
  String webOrderId;
  String webOrderCode;

  bool get isWebOrder => webOrderId.trim().isNotEmpty;

  LatLng? get point => lat == null || lng == null ? null : LatLng(lat!, lng!);

  String get displayTitle {
    if (customerName.trim().isNotEmpty) return customerName.trim();
    if (address.trim().isNotEmpty) return address.trim();
    if (point != null) {
      return 'พิกัด ${lat!.toStringAsFixed(4)}, ${lng!.toStringAsFixed(4)}';
    }
    return 'จุดส่งใหม่';
  }

  bool get hasTimeLimit => switch (timeConstraintType) {
        DeliveryTimeConstraintType.none => false,
        DeliveryTimeConstraintType.before => timeWindowEnd.trim().isNotEmpty,
        DeliveryTimeConstraintType.after => timeWindowStart.trim().isNotEmpty,
        DeliveryTimeConstraintType.window =>
          timeWindowStart.trim().isNotEmpty || timeWindowEnd.trim().isNotEmpty,
      };

  String get timeLimitLabel {
    if (!hasTimeLimit) return '';
    return switch (timeConstraintType) {
      DeliveryTimeConstraintType.none => '',
      DeliveryTimeConstraintType.before => 'ก่อน ${timeWindowEnd.trim()}',
      DeliveryTimeConstraintType.after => 'หลัง ${timeWindowStart.trim()}',
      DeliveryTimeConstraintType.window =>
        timeWindowStart.trim().isNotEmpty && timeWindowEnd.trim().isNotEmpty
            ? '${timeWindowStart.trim()}-${timeWindowEnd.trim()}'
            : (timeWindowEnd.trim().isNotEmpty
                ? 'ก่อน ${timeWindowEnd.trim()}'
                : 'หลัง ${timeWindowStart.trim()}'),
    };
  }

  static DateTime? parseTimeToday(String hhmm, DateTime now) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(hhmm.trim());
    if (m == null) return null;
    final h = int.tryParse(m.group(1)!);
    final min = int.tryParse(m.group(2)!);
    if (h == null || min == null || h < 0 || h > 23 || min < 0 || min > 59) {
      return null;
    }
    return DateTime(now.year, now.month, now.day, h, min);
  }

  static String formatMinutesThai(int absMinutes, {bool compact = false}) {
    if (absMinutes <= 0) return compact ? '0 น.' : '0 นาที';
    final h = absMinutes ~/ 60;
    final m = absMinutes % 60;
    if (h == 0) {
      return compact ? '$m น.' : '$m นาที';
    }
    if (m == 0) {
      return '$h ชม.';
    }
    return compact ? '$h ชม. $m น.' : '$h ชม. $m นาที';
  }

  /// Evaluates live remaining minutes and urgency against [now].
  TimeLimitStatus? evaluateTimeLimit([DateTime? now]) {
    if (!hasTimeLimit) return null;
    final ref = now ?? DateTime.now();
    final startDt = parseTimeToday(timeWindowStart, ref);
    final endDt = parseTimeToday(timeWindowEnd, ref);

    int diffMinutes(DateTime target) {
      final sec = target.difference(ref).inSeconds;
      if (sec >= 0) return (sec / 60.0).ceil();
      return -((-sec) / 60.0).ceil();
    }

    if (timeConstraintType == DeliveryTimeConstraintType.after) {
      if (startDt == null) return null;
      final mins = diffMinutes(startDt);
      if (mins > 0) {
        return TimeLimitStatus(
          urgency: TimeUrgency.waiting,
          minutesRemaining: mins,
          label: 'ส่งได้อีก ${formatMinutesThai(mins)} ($timeLimitLabel)',
          shortLabel: 'รอ ${formatMinutesThai(mins, compact: true)}',
        );
      }
      return TimeLimitStatus(
        urgency: TimeUrgency.normal,
        minutesRemaining: 0,
        label: 'ถึงเวลาส่งแล้ว ($timeLimitLabel)',
        shortLabel: 'ส่งได้แล้ว',
      );
    }

    // Window: check if before opening time first
    if (timeConstraintType == DeliveryTimeConstraintType.window &&
        startDt != null &&
        ref.isBefore(startDt)) {
      final minsToStart = diffMinutes(startDt);
      return TimeLimitStatus(
        urgency: TimeUrgency.waiting,
        minutesRemaining: minsToStart,
        label: 'เปิดส่งอีก ${formatMinutesThai(minsToStart)} ($timeLimitLabel)',
        shortLabel: 'รอ ${formatMinutesThai(minsToStart, compact: true)}',
      );
    }

    // Deadline check (before or window with end time)
    if (endDt != null) {
      final mins = diffMinutes(endDt);
      if (mins < 0) {
        final lateMins = -mins;
        return TimeLimitStatus(
          urgency: TimeUrgency.overdue,
          minutesRemaining: mins,
          label: 'เลยกำหนด ${formatMinutesThai(lateMins)} ($timeLimitLabel)',
          shortLabel: 'เลย ${formatMinutesThai(lateMins, compact: true)}',
        );
      }
      if (mins == 0) {
        return TimeLimitStatus(
          urgency: TimeUrgency.urgent,
          minutesRemaining: 0,
          label: 'ครบกำหนดแล้ว! ($timeLimitLabel)',
          shortLabel: 'ครบกำหนด!',
        );
      }
      if (mins <= 20) {
        return TimeLimitStatus(
          urgency: TimeUrgency.urgent,
          minutesRemaining: mins,
          label: 'ด่วน! เหลือ ${formatMinutesThai(mins)} ($timeLimitLabel)',
          shortLabel: 'เหลือ ${formatMinutesThai(mins, compact: true)}',
        );
      }
      if (mins <= 60) {
        return TimeLimitStatus(
          urgency: TimeUrgency.soon,
          minutesRemaining: mins,
          label: 'เหลือ ${formatMinutesThai(mins)} ($timeLimitLabel)',
          shortLabel: 'เหลือ ${formatMinutesThai(mins, compact: true)}',
        );
      }
      return TimeLimitStatus(
        urgency: TimeUrgency.normal,
        minutesRemaining: mins,
        label: 'เหลือ ${formatMinutesThai(mins)} ($timeLimitLabel)',
        shortLabel: 'เหลือ ${formatMinutesThai(mins, compact: true)}',
      );
    }

    return null;
  }

  /// True when route ETA exceeds remaining minutes to the deadline.
  bool isEtaRisky([DateTime? now]) {
    if (status != StopStatus.pending && status != StopStatus.deferred) {
      return false;
    }
    if (etaMinutes == null) return false;
    final st = evaluateTimeLimit(now);
    if (st == null) return false;
    if (st.urgency == TimeUrgency.waiting) return false;
    if (timeConstraintType == DeliveryTimeConstraintType.after) return false;
    return st.minutesRemaining < etaMinutes!;
  }

  DeliveryStop copyWith({
    String? id,
    String? clientId,
    String? address,
    String? customerName,
    String? phone,
    double? codAmount,
    PaymentMethod? paymentMethod,
    int? parcelCount,
    bool? lockedOrder,
    bool? hasCustomerInfo,
    String? note,
    double? lat,
    double? lng,
    StopStatus? status,
    StopPriority? priority,
    DeliveryTimeConstraintType? timeConstraintType,
    String? timeWindowStart,
    String? timeWindowEnd,
    String? photoPath,
    DateTime? completedAt,
    int? etaMinutes,
    double? legDistanceKm,
    String? webOrderId,
    String? webOrderCode,
  }) {
    return DeliveryStop(
      id: id ?? this.id,
      clientId: clientId ?? this.clientId,
      address: address ?? this.address,
      customerName: customerName ?? this.customerName,
      phone: phone ?? this.phone,
      codAmount: codAmount ?? this.codAmount,
      paymentMethod: paymentMethod ?? this.paymentMethod,
      parcelCount: parcelCount ?? this.parcelCount,
      lockedOrder: lockedOrder ?? this.lockedOrder,
      hasCustomerInfo: hasCustomerInfo ?? this.hasCustomerInfo,
      note: note ?? this.note,
      lat: lat ?? this.lat,
      lng: lng ?? this.lng,
      status: status ?? this.status,
      priority: priority ?? this.priority,
      timeConstraintType: timeConstraintType ?? this.timeConstraintType,
      timeWindowStart: timeWindowStart ?? this.timeWindowStart,
      timeWindowEnd: timeWindowEnd ?? this.timeWindowEnd,
      photoPath: photoPath ?? this.photoPath,
      completedAt: completedAt ?? this.completedAt,
      etaMinutes: etaMinutes ?? this.etaMinutes,
      legDistanceKm: legDistanceKm ?? this.legDistanceKm,
      webOrderId: webOrderId ?? this.webOrderId,
      webOrderCode: webOrderCode ?? this.webOrderCode,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'clientId': clientId,
        'address': address,
        'customerName': customerName,
        'phone': phone,
        'codAmount': codAmount,
        'paymentMethod': paymentMethod.name,
        'parcelCount': parcelCount,
        'lockedOrder': lockedOrder,
        'hasCustomerInfo': hasCustomerInfo,
        'note': note,
        'lat': lat,
        'lng': lng,
        'status': status.name,
        'priority': priority.name,
        'timeConstraintType': timeConstraintType.name,
        'timeWindowStart': timeWindowStart,
        'timeWindowEnd': timeWindowEnd,
        'photoPath': photoPath,
        'completedAt': completedAt?.toIso8601String(),
        'etaMinutes': etaMinutes,
        'legDistanceKm': legDistanceKm,
        'webOrderId': webOrderId,
        'webOrderCode': webOrderCode,
      };

  factory DeliveryStop.fromJson(Map<String, dynamic> json) => DeliveryStop(
        id: json['id'] as String,
        clientId: json['clientId'] as String? ?? '',
        address: json['address'] as String? ?? '',
        customerName: json['customerName'] as String? ?? '',
        phone: json['phone'] as String? ?? '',
        codAmount: (json['codAmount'] as num?)?.toDouble() ?? 0,
        paymentMethod: PaymentMethod.values.firstWhere(
          (m) => m.name == json['paymentMethod'],
          orElse: () => PaymentMethod.none,
        ),
        parcelCount: (json['parcelCount'] as num?)?.toInt() ?? 1,
        lockedOrder: json['lockedOrder'] == true,
        hasCustomerInfo: json['hasCustomerInfo'] as bool? ??
            ((json['phone'] as String? ?? '').isNotEmpty ||
                ((json['codAmount'] as num?)?.toDouble() ?? 0) > 0),
        note: json['note'] as String? ?? '',
        lat: (json['lat'] as num?)?.toDouble(),
        lng: (json['lng'] as num?)?.toDouble(),
        status: StopStatus.values.firstWhere(
          (s) => s.name == json['status'],
          orElse: () => StopStatus.pending,
        ),
        priority: StopPriority.values.firstWhere(
          (p) => p.name == json['priority'],
          orElse: () => StopPriority.normal,
        ),
        timeConstraintType: DeliveryTimeConstraintType.values.firstWhere(
          (t) => t.name == json['timeConstraintType'],
          orElse: () => DeliveryTimeConstraintType.none,
        ),
        timeWindowStart: json['timeWindowStart'] as String? ?? '',
        timeWindowEnd: json['timeWindowEnd'] as String? ?? '',
        photoPath: json['photoPath'] as String? ?? '',
        completedAt: json['completedAt'] != null
            ? DateTime.tryParse(json['completedAt'] as String)
            : null,
        etaMinutes: (json['etaMinutes'] as num?)?.toInt(),
        legDistanceKm: (json['legDistanceKm'] as num?)?.toDouble(),
        webOrderId: json['webOrderId'] as String? ?? '',
        webOrderCode: json['webOrderCode'] as String? ?? '',
      );
}

class DeliveryRound {
  DeliveryRound({
    required this.id,
    required this.finishedAt,
    required this.stops,
    required this.totalDistanceKm,
    this.fuelCost = 0,
    this.extraExpense = 0,
    this.roundFee = 0,
    Map<String, double>? clientFees,
    Map<String, bool>? clientSettled,
    this.clientId = '',
    this.clientName = '',
    this.clientNames = const {},
  })  : clientFees =
            clientFees != null ? Map<String, double>.from(clientFees) : {},
        clientSettled =
            clientSettled != null ? Map<String, bool>.from(clientSettled) : {};

  final String id;
  final DateTime finishedAt;
  final List<DeliveryStop> stops;
  final double totalDistanceKm;
  double fuelCost;
  double extraExpense;
  double roundFee;
  Map<String, double> clientFees;
  Map<String, bool> clientSettled;
  final String clientId;
  final String clientName;
  final Map<String, String> clientNames;

  int get totalCount => stops.length;
  int get deliveredCount =>
      stops.where((s) => s.status == StopStatus.delivered).length;
  int get failedCount =>
      stops.where((s) => s.status == StopStatus.failed).length;
  int get deferredCount =>
      stops.where((s) => s.status == StopStatus.deferred).length;

  double get cashCollected => stops
      .where((s) =>
          s.status == StopStatus.delivered &&
          (s.paymentMethod == PaymentMethod.cash ||
              (s.paymentMethod == PaymentMethod.none && s.codAmount > 0)))
      .fold(0.0, (sum, s) => sum + s.codAmount);

  double get transferCollected => stops
      .where((s) =>
          s.status == StopStatus.delivered &&
          s.paymentMethod == PaymentMethod.transfer)
      .fold(0.0, (sum, s) => sum + s.codAmount);

  double get codCollected => cashCollected + transferCollected;

  double get totalExpenses => fuelCost + extraExpense;

  double get netCashOnHand => cashCollected - totalExpenses;

  double get totalRoundFee {
    if (clientFees.isNotEmpty) {
      return clientFees.values.fold(0.0, (sum, v) => sum + v);
    }
    return roundFee;
  }

  double get totalNetToRemit => codCollected - totalRoundFee;

  double get riderNetIncome => totalRoundFee - totalExpenses;

  /// Ordered list of distinct client IDs present in this round's stops.
  List<String> get clientIdsInRound {
    final seen = <String>{};
    final result = <String>[];
    for (final s in stops) {
      if (seen.add(s.clientId)) {
        result.add(s.clientId);
      }
    }
    return result;
  }

  List<DeliveryStop> stopsForClient(String cid) =>
      stops.where((s) => s.clientId == cid).toList();

  bool hasClient(String cid) => stops.any((s) => s.clientId == cid);

  int deliveredCountForClient(String cid) => stops
      .where((s) => s.clientId == cid && s.status == StopStatus.delivered)
      .length;

  int failedCountForClient(String cid) => stops
      .where((s) => s.clientId == cid && s.status == StopStatus.failed)
      .length;

  int deferredCountForClient(String cid) => stops
      .where((s) => s.clientId == cid && s.status == StopStatus.deferred)
      .length;

  double cashCollectedForClient(String cid) => stops
      .where((s) =>
          s.clientId == cid &&
          s.status == StopStatus.delivered &&
          (s.paymentMethod == PaymentMethod.cash ||
              (s.paymentMethod == PaymentMethod.none && s.codAmount > 0)))
      .fold(0.0, (sum, s) => sum + s.codAmount);

  double transferCollectedForClient(String cid) => stops
      .where((s) =>
          s.clientId == cid &&
          s.status == StopStatus.delivered &&
          s.paymentMethod == PaymentMethod.transfer)
      .fold(0.0, (sum, s) => sum + s.codAmount);

  double codCollectedForClient(String cid) =>
      cashCollectedForClient(cid) + transferCollectedForClient(cid);

  double feeForClient(String cid) {
    if (clientFees.containsKey(cid)) {
      return clientFees[cid] ?? 0;
    }
    if (clientFees.isEmpty &&
        roundFee > 0 &&
        clientIdsInRound.length == 1 &&
        clientIdsInRound.first == cid) {
      return roundFee;
    }
    return 0;
  }

  double netToRemitForClient(String cid) =>
      codCollectedForClient(cid) - feeForClient(cid);

  bool isClientSettled(String cid) => clientSettled[cid] == true;

  List<String> get unsettledClientIds =>
      clientIdsInRound.where((cid) => !isClientSettled(cid)).toList();

  bool get isAllSettled {
    final cids = clientIdsInRound;
    if (cids.isEmpty) return true;
    return cids.every(isClientSettled);
  }

  double pendingRemitForClient(String cid) =>
      isClientSettled(cid) ? 0.0 : netToRemitForClient(cid);

  double get totalPendingRemit {
    var sum = 0.0;
    for (final cid in clientIdsInRound) {
      if (!isClientSettled(cid)) {
        sum += netToRemitForClient(cid);
      }
    }
    return sum;
  }

  String resolveClientName(String cid, {Map<String, String>? fallbackNames}) {
    if (cid.isEmpty) return 'ไม่ระบุเจ้า';
    final fromSnapshot = clientNames[cid];
    if (fromSnapshot != null && fromSnapshot.isNotEmpty) return fromSnapshot;
    final fromFallback = fallbackNames?[cid];
    if (fromFallback != null && fromFallback.isNotEmpty) return fromFallback;
    if (cid == clientId && clientName.isNotEmpty) return clientName;
    return 'ลูกค้า';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'finishedAt': finishedAt.toIso8601String(),
        'totalDistanceKm': totalDistanceKm,
        'fuelCost': fuelCost,
        'extraExpense': extraExpense,
        'roundFee': roundFee,
        'clientFees': clientFees,
        'clientSettled': clientSettled,
        'clientId': clientId,
        'clientName': clientName,
        'clientNames': clientNames,
        'stops': stops.map((s) => s.toJson()).toList(),
      };

  factory DeliveryRound.fromJson(Map<String, dynamic> json) {
    final rawNames = json['clientNames'];
    final namesMap = <String, String>{};
    if (rawNames is Map) {
      for (final e in rawNames.entries) {
        namesMap[e.key.toString()] = e.value.toString();
      }
    }
    final rawFees = json['clientFees'];
    final feesMap = <String, double>{};
    if (rawFees is Map) {
      for (final e in rawFees.entries) {
        final v = (e.value as num?)?.toDouble();
        if (v != null) feesMap[e.key.toString()] = v;
      }
    }
    final rawSettled = json['clientSettled'];
    final settledMap = <String, bool>{};
    if (rawSettled is Map) {
      for (final e in rawSettled.entries) {
        if (e.value == true) settledMap[e.key.toString()] = true;
      }
    }
    return DeliveryRound(
      id: json['id'] as String,
      finishedAt: DateTime.tryParse(json['finishedAt'] as String? ?? '') ??
          DateTime.now(),
      totalDistanceKm: (json['totalDistanceKm'] as num?)?.toDouble() ?? 0,
      fuelCost: (json['fuelCost'] as num?)?.toDouble() ?? 0,
      extraExpense: (json['extraExpense'] as num?)?.toDouble() ?? 0,
      roundFee: (json['roundFee'] as num?)?.toDouble() ?? 0,
      clientFees: feesMap,
      clientSettled: settledMap,
      clientId: json['clientId'] as String? ?? '',
      clientName: json['clientName'] as String? ?? '',
      clientNames: namesMap,
      stops: (json['stops'] as List? ?? [])
          .map(
              (e) => DeliveryStop.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
    );
  }
}

/// Regular customer address book entry for automatic phone-to-pin matching.
class SavedCustomer {
  SavedCustomer({
    required this.id,
    required this.phone,
    required this.name,
    this.address = '',
    required this.lat,
    required this.lng,
    this.note = '',
    this.clientId = '',
    this.timeConstraintType = DeliveryTimeConstraintType.none,
    this.timeWindowStart = '',
    this.timeWindowEnd = '',
    this.deliveredCount = 1,
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now();

  final String id;
  final String phone; // normalized digits (e.g. 0891234567)
  final String name;
  final String address;
  final double lat;
  final double lng;
  final String note;
  final String clientId;
  final DeliveryTimeConstraintType timeConstraintType;
  final String timeWindowStart;
  final String timeWindowEnd;
  final int deliveredCount;
  final DateTime updatedAt;

  LatLng get point => LatLng(lat, lng);

  static String normalizePhone(String raw) {
    var digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.startsWith('66') && digits.length >= 10) {
      digits = '0${digits.substring(2)}';
    }
    return digits;
  }

  bool get hasTimeLimit => switch (timeConstraintType) {
        DeliveryTimeConstraintType.none => false,
        DeliveryTimeConstraintType.before => timeWindowEnd.trim().isNotEmpty,
        DeliveryTimeConstraintType.after => timeWindowStart.trim().isNotEmpty,
        DeliveryTimeConstraintType.window =>
          timeWindowStart.trim().isNotEmpty || timeWindowEnd.trim().isNotEmpty,
      };

  String get timeLimitLabel {
    if (!hasTimeLimit) return '';
    return switch (timeConstraintType) {
      DeliveryTimeConstraintType.none => '',
      DeliveryTimeConstraintType.before => 'ก่อน ${timeWindowEnd.trim()}',
      DeliveryTimeConstraintType.after => 'หลัง ${timeWindowStart.trim()}',
      DeliveryTimeConstraintType.window =>
        timeWindowStart.trim().isNotEmpty && timeWindowEnd.trim().isNotEmpty
            ? '${timeWindowStart.trim()}-${timeWindowEnd.trim()}'
            : (timeWindowEnd.trim().isNotEmpty
                ? 'ก่อน ${timeWindowEnd.trim()}'
                : 'หลัง ${timeWindowStart.trim()}'),
    };
  }

  SavedCustomer copyWith({
    String? id,
    String? phone,
    String? name,
    String? address,
    double? lat,
    double? lng,
    String? note,
    String? clientId,
    DeliveryTimeConstraintType? timeConstraintType,
    String? timeWindowStart,
    String? timeWindowEnd,
    int? deliveredCount,
    DateTime? updatedAt,
  }) {
    return SavedCustomer(
      id: id ?? this.id,
      phone: phone ?? this.phone,
      name: name ?? this.name,
      address: address ?? this.address,
      lat: lat ?? this.lat,
      lng: lng ?? this.lng,
      note: note ?? this.note,
      clientId: clientId ?? this.clientId,
      timeConstraintType: timeConstraintType ?? this.timeConstraintType,
      timeWindowStart: timeWindowStart ?? this.timeWindowStart,
      timeWindowEnd: timeWindowEnd ?? this.timeWindowEnd,
      deliveredCount: deliveredCount ?? this.deliveredCount,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'phone': phone,
        'name': name,
        'address': address,
        'lat': lat,
        'lng': lng,
        'note': note,
        'clientId': clientId,
        'timeConstraintType': timeConstraintType.name,
        'timeWindowStart': timeWindowStart,
        'timeWindowEnd': timeWindowEnd,
        'deliveredCount': deliveredCount,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory SavedCustomer.fromJson(Map<String, dynamic> json) => SavedCustomer(
        id: json['id'] as String? ?? 'cust_${DateTime.now().microsecondsSinceEpoch}',
        phone: normalizePhone(json['phone'] as String? ?? ''),
        name: json['name'] as String? ?? 'ลูกค้าประจำ',
        address: json['address'] as String? ?? '',
        lat: (json['lat'] as num).toDouble(),
        lng: (json['lng'] as num).toDouble(),
        note: json['note'] as String? ?? '',
        clientId: json['clientId'] as String? ?? '',
        timeConstraintType: DeliveryTimeConstraintType.values.firstWhere(
          (t) => t.name == json['timeConstraintType'],
          orElse: () => DeliveryTimeConstraintType.none,
        ),
        timeWindowStart: json['timeWindowStart'] as String? ?? '',
        timeWindowEnd: json['timeWindowEnd'] as String? ?? '',
        deliveredCount: (json['deliveredCount'] as num?)?.toInt() ?? 1,
        updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
            DateTime.now(),
      );
}
