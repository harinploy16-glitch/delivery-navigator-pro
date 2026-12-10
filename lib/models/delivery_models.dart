import 'package:latlong2/latlong.dart';

enum StopStatus { pending, delivered, failed, deferred }

enum StopPriority { normal, first, last }

enum PaymentMethod { none, cash, transfer }

class DeliveryStop {
  DeliveryStop({
    required this.id,
    required this.address,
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
    this.photoPath = '',
    this.completedAt,
    this.etaMinutes,
    this.legDistanceKm,
  });

  final String id;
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
  String photoPath;
  DateTime? completedAt;
  int? etaMinutes;
  double? legDistanceKm;

  LatLng? get point => lat == null || lng == null ? null : LatLng(lat!, lng!);

  String get displayTitle {
    if (customerName.trim().isNotEmpty) return customerName.trim();
    if (address.trim().isNotEmpty) return address.trim();
    if (point != null) {
      return 'พิกัด ${lat!.toStringAsFixed(4)}, ${lng!.toStringAsFixed(4)}';
    }
    return 'จุดส่งใหม่';
  }

  DeliveryStop copyWith({
    String? id,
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
    String? photoPath,
    DateTime? completedAt,
    int? etaMinutes,
    double? legDistanceKm,
  }) {
    return DeliveryStop(
      id: id ?? this.id,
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
      photoPath: photoPath ?? this.photoPath,
      completedAt: completedAt ?? this.completedAt,
      etaMinutes: etaMinutes ?? this.etaMinutes,
      legDistanceKm: legDistanceKm ?? this.legDistanceKm,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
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
        'photoPath': photoPath,
        'completedAt': completedAt?.toIso8601String(),
        'etaMinutes': etaMinutes,
        'legDistanceKm': legDistanceKm,
      };

  factory DeliveryStop.fromJson(Map<String, dynamic> json) => DeliveryStop(
        id: json['id'] as String,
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
        photoPath: json['photoPath'] as String? ?? '',
        completedAt: json['completedAt'] != null
            ? DateTime.tryParse(json['completedAt'] as String)
            : null,
        etaMinutes: (json['etaMinutes'] as num?)?.toInt(),
        legDistanceKm: (json['legDistanceKm'] as num?)?.toDouble(),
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
  });

  final String id;
  final DateTime finishedAt;
  final List<DeliveryStop> stops;
  final double totalDistanceKm;
  double fuelCost;
  double extraExpense;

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

  Map<String, dynamic> toJson() => {
        'id': id,
        'finishedAt': finishedAt.toIso8601String(),
        'totalDistanceKm': totalDistanceKm,
        'fuelCost': fuelCost,
        'extraExpense': extraExpense,
        'stops': stops.map((s) => s.toJson()).toList(),
      };

  factory DeliveryRound.fromJson(Map<String, dynamic> json) => DeliveryRound(
        id: json['id'] as String,
        finishedAt: DateTime.tryParse(json['finishedAt'] as String? ?? '') ??
            DateTime.now(),
        totalDistanceKm: (json['totalDistanceKm'] as num?)?.toDouble() ?? 0,
        fuelCost: (json['fuelCost'] as num?)?.toDouble() ?? 0,
        extraExpense: (json['extraExpense'] as num?)?.toDouble() ?? 0,
        stops: (json['stops'] as List? ?? [])
            .map((e) => DeliveryStop.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}
