import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/delivery_models.dart';

class WebSyncShop {
  const WebSyncShop({
    required this.id,
    required this.clientId,
    required this.name,
    required this.colorValue,
    this.isOpen = true,
  });

  final String id;
  final String clientId;
  final String name;
  final int colorValue;
  final bool isOpen;

  factory WebSyncShop.fromJson(Map<String, dynamic> json) {
    return WebSyncShop(
      id: (json['id'] as String? ?? '').trim(),
      clientId: (json['clientId'] as String? ?? '').trim(),
      name: (json['name'] as String? ?? 'ร้านอาหาร').trim(),
      colorValue: parseHexColor(
        json['colorHex'] as String?,
        fallback: DeliveryClient.presetColorValues.first,
      ),
      isOpen: json['isOpen'] != false,
    );
  }

  static int parseHexColor(String? hex, {required int fallback}) {
    if (hex == null || hex.trim().isEmpty) return fallback;
    final clean = hex.trim().replaceFirst('#', '');
    if (clean.length == 6) {
      final parsed = int.tryParse('FF$clean', radix: 16);
      if (parsed != null) return parsed;
    } else if (clean.length == 8) {
      final parsed = int.tryParse(clean, radix: 16);
      if (parsed != null) return parsed;
    }
    return fallback;
  }
}

class WebSyncZone {
  const WebSyncZone({
    required this.id,
    required this.name,
    required this.colorValue,
    required this.centerLat,
    required this.centerLng,
    required this.radiusKm,
  });

  final String id;
  final String name;
  final int colorValue;
  final double centerLat;
  final double centerLng;
  final double radiusKm;

  factory WebSyncZone.fromJson(Map<String, dynamic> json) {
    return WebSyncZone(
      id: (json['id'] as String? ?? '').trim(),
      name: (json['name'] as String? ?? 'โซนจัดส่ง').trim(),
      colorValue: WebSyncShop.parseHexColor(
        json['colorHex'] as String?,
        fallback: 0xFF0284C7,
      ),
      centerLat: (json['centerLat'] as num?)?.toDouble() ?? 0,
      centerLng: (json['centerLng'] as num?)?.toDouble() ?? 0,
      radiusKm: (json['radiusKm'] as num?)?.toDouble() ?? 5,
    );
  }
}

class WebSyncRiderProfile {
  const WebSyncRiderProfile({
    required this.id,
    required this.name,
    this.zoneIds = const [],
    this.zoneNames = const [],
    this.allowAllZones = true,
  });

  final String id;
  final String name;
  final List<String> zoneIds;
  final List<String> zoneNames;
  final bool allowAllZones;

  factory WebSyncRiderProfile.fromJson(Map<String, dynamic> json) {
    return WebSyncRiderProfile(
      id: (json['id'] as String? ?? '').trim(),
      name: (json['name'] as String? ?? 'ไรเดอร์').trim(),
      zoneIds: (json['zoneIds'] as List? ?? [])
          .whereType<String>()
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      zoneNames: (json['zoneNames'] as List? ?? [])
          .whereType<String>()
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      allowAllZones: json['allowAllZones'] != false,
    );
  }
}

class WebSyncOrder {
  const WebSyncOrder({
    required this.id,
    required this.orderCode,
    required this.shopId,
    required this.shopName,
    required this.clientId,
    required this.customerName,
    required this.phone,
    required this.address,
    required this.lat,
    required this.lng,
    required this.itemsSummary,
    required this.totalAmount,
    required this.paymentType,
    required this.paymentMethod,
    required this.codAmount,
    required this.parcelCount,
    required this.timeConstraintType,
    required this.timeWindowStart,
    required this.timeWindowEnd,
    required this.note,
    required this.status,
    this.zoneId = '',
    this.zoneName = '',
    this.zoneColorValue = 0xFF64748B,
    this.assignedRiderId = '',
    this.assignedRiderName = '',
    this.inMyZone = true,
  });

  final String id;
  final String orderCode;
  final String shopId;
  final String shopName;
  final String clientId;
  final String customerName;
  final String phone;
  final String address;
  final double? lat;
  final double? lng;
  final String itemsSummary;
  final double totalAmount;
  final String paymentType;
  final String paymentMethod;
  final double codAmount;
  final int parcelCount;
  final DeliveryTimeConstraintType timeConstraintType;
  final String timeWindowStart;
  final String timeWindowEnd;
  final String note;
  final String status;
  final String zoneId;
  final String zoneName;
  final int zoneColorValue;
  final String assignedRiderId;
  final String assignedRiderName;
  final bool inMyZone;

  bool get isActiveForRider =>
      status == 'pending' || status == 'accepted' || status == 'delivering';

  String get fullNote {
    final parts = <String>[];
    if (orderCode.isNotEmpty) parts.add('#$orderCode');
    if (zoneName.isNotEmpty) parts.add('[โซน$zoneName]');
    if (itemsSummary.isNotEmpty) parts.add(itemsSummary);
    if (note.isNotEmpty) parts.add(note);
    return parts.join(' • ');
  }

  factory WebSyncOrder.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List? ?? []);
    final itemParts = <String>[];
    for (final item in rawItems) {
      if (item is Map) {
        final name = (item['name'] as String? ?? '').trim();
        final qty = (item['qty'] as num?)?.toInt() ?? 1;
        if (name.isNotEmpty) {
          itemParts.add('${name}x$qty');
        }
      }
    }

    final rawTimeType = (json['timeConstraintType'] as String? ?? 'none').trim();
    final timeType = DeliveryTimeConstraintType.values.firstWhere(
      (t) => t.name == rawTimeType,
      orElse: () => DeliveryTimeConstraintType.none,
    );

    return WebSyncOrder(
      id: (json['id'] as String? ?? '').trim(),
      orderCode: (json['orderCode'] as String? ?? '').trim(),
      shopId: (json['shopId'] as String? ?? '').trim(),
      shopName: (json['shopName'] as String? ?? '').trim(),
      clientId: (json['clientId'] as String? ?? '').trim(),
      customerName: (json['customerName'] as String? ?? '').trim(),
      phone: (json['phone'] as String? ?? '').trim(),
      address: (json['address'] as String? ?? '').trim(),
      lat: (json['lat'] as num?)?.toDouble(),
      lng: (json['lng'] as num?)?.toDouble(),
      itemsSummary: itemParts.join(', '),
      totalAmount: (json['totalAmount'] as num?)?.toDouble() ?? 0,
      paymentType: (json['paymentType'] as String? ?? 'cod').trim(),
      paymentMethod: (json['paymentMethod'] as String? ?? 'none').trim(),
      codAmount: (json['codAmount'] as num?)?.toDouble() ?? 0,
      parcelCount: ((json['parcelCount'] as num?)?.toInt() ?? 1).clamp(1, 99),
      timeConstraintType: timeType,
      timeWindowStart: (json['timeWindowStart'] as String? ?? '').trim(),
      timeWindowEnd: (json['timeWindowEnd'] as String? ?? '').trim(),
      note: (json['note'] as String? ?? '').trim(),
      status: (json['status'] as String? ?? 'pending').trim(),
      zoneId: (json['zoneId'] as String? ?? '').trim(),
      zoneName: (json['zoneName'] as String? ?? '').trim(),
      zoneColorValue: WebSyncShop.parseHexColor(
        json['zoneColorHex'] as String?,
        fallback: 0xFF64748B,
      ),
      assignedRiderId: (json['assignedRiderId'] as String? ?? '').trim(),
      assignedRiderName: (json['assignedRiderName'] as String? ?? '').trim(),
      inMyZone: json['inMyZone'] != false,
    );
  }
}

class WebSyncPayload {
  const WebSyncPayload({
    required this.workspaceLabel,
    required this.syncedAt,
    required this.shops,
    required this.orders,
    this.zones = const [],
    this.poolOrders = const [],
    this.rider,
    this.dispatchMode = 'direct',
  });

  final String workspaceLabel;
  final String syncedAt;
  final List<WebSyncShop> shops;
  final List<WebSyncOrder> orders;
  final List<WebSyncZone> zones;
  final List<WebSyncOrder> poolOrders;
  final WebSyncRiderProfile? rider;
  final String dispatchMode;

  factory WebSyncPayload.fromJson(Map<String, dynamic> json) {
    final shops = (json['shops'] as List? ?? [])
        .whereType<Map>()
        .map((e) => WebSyncShop.fromJson(Map<String, dynamic>.from(e)))
        .where((s) => s.id.isNotEmpty)
        .toList();
    final zones = (json['zones'] as List? ?? [])
        .whereType<Map>()
        .map((e) => WebSyncZone.fromJson(Map<String, dynamic>.from(e)))
        .where((z) => z.id.isNotEmpty)
        .toList();
    final orders = (json['orders'] as List? ?? [])
        .whereType<Map>()
        .map((e) => WebSyncOrder.fromJson(Map<String, dynamic>.from(e)))
        .where((o) => o.id.isNotEmpty)
        .toList();
    final poolOrders = (json['poolOrders'] as List? ?? [])
        .whereType<Map>()
        .map((e) => WebSyncOrder.fromJson(Map<String, dynamic>.from(e)))
        .where((o) => o.id.isNotEmpty)
        .toList();
    final riderRaw = json['rider'];
    final rider = riderRaw is Map
        ? WebSyncRiderProfile.fromJson(Map<String, dynamic>.from(riderRaw))
        : null;

    return WebSyncPayload(
      workspaceLabel: (json['workspaceLabel'] as String? ?? '').trim(),
      syncedAt: (json['syncedAt'] as String? ?? '').trim(),
      shops: shops,
      zones: zones,
      orders: orders,
      poolOrders: poolOrders,
      rider: rider,
      dispatchMode: (json['dispatchMode'] as String? ?? 'direct').trim(),
    );
  }
}

class WebSyncException implements Exception {
  const WebSyncException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;

  bool get isConflict => statusCode == 409;

  @override
  String toString() => message;
}

class WebSyncService {
  static String normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final withScheme =
        trimmed.startsWith('http://') || trimmed.startsWith('https://')
            ? trimmed
            : 'https://$trimmed';
    return withScheme.replaceAll(RegExp(r'/+$'), '');
  }

  static Future<WebSyncPayload> fetchOrders({
    required String baseUrl,
    required String syncKey,
    http.Client? client,
  }) async {
    final cleanUrl = normalizeBaseUrl(baseUrl);
    final cleanKey = syncKey.trim();
    if (cleanUrl.isEmpty) {
      throw const WebSyncException('กรุณาระบุ URL เว็บสั่งอาหารก่อนซิงค์ครับ');
    }
    if (cleanKey.length < 8) {
      throw const WebSyncException(
          'กรุณากรอก Rider Sync Key จากหน้าหลังบ้านร้านค้าก่อนครับ');
    }

    final uri = Uri.parse('$cleanUrl/api/rider/sync');
    final httpClient = client ?? http.Client();
    try {
      final res = await httpClient.get(
        uri,
        headers: {
          'Accept': 'application/json',
          'X-Rider-Sync-Key': cleanKey,
        },
      ).timeout(const Duration(seconds: 12));

      Map<String, dynamic>? body;
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map<String, dynamic>) body = decoded;
      } catch (_) {}

      if (res.statusCode == 401 || res.statusCode == 403) {
        throw WebSyncException(
          body?['error'] as String? ??
              'รหัสซิงค์ไม่ถูกต้อง กรุณาตรวจสอบ Rider Sync Key ในหน้าหลังบ้านครับ',
          statusCode: res.statusCode,
        );
      }
      if (res.statusCode < 200 || res.statusCode >= 300 || body == null) {
        throw WebSyncException(
          body?['error'] as String? ??
              'เชื่อมต่อเว็บไม่สำเร็จ (HTTP ${res.statusCode})',
          statusCode: res.statusCode,
        );
      }
      return WebSyncPayload.fromJson(body);
    } on WebSyncException {
      rethrow;
    } catch (_) {
      throw const WebSyncException(
          'เชื่อมต่อเว็บไม่ได้ กรุณาเช็กอินเทอร์เน็ตหรือ URL เว็บครับ');
    } finally {
      if (client == null) {
        httpClient.close();
      }
    }
  }

  /// Atomically claims an unassigned order from the zone pool for this rider.
  /// Throws [WebSyncException] with `isConflict == true` (HTTP 409) if another rider grabbed it first.
  static Future<WebSyncOrder> claimOrder({
    required String baseUrl,
    required String syncKey,
    required String orderId,
    http.Client? client,
  }) async {
    final cleanUrl = normalizeBaseUrl(baseUrl);
    final cleanKey = syncKey.trim();
    final cleanOrderId = orderId.trim();
    if (cleanUrl.isEmpty || cleanKey.length < 8 || cleanOrderId.isEmpty) {
      throw const WebSyncException('ข้อมูลซิงค์ไม่ครบถ้วน');
    }

    final uri = Uri.parse(
        '$cleanUrl/api/rider/orders/${Uri.encodeComponent(cleanOrderId)}/claim');
    final httpClient = client ?? http.Client();
    try {
      final res = await httpClient.post(
        uri,
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
          'X-Rider-Sync-Key': cleanKey,
        },
      ).timeout(const Duration(seconds: 10));

      Map<String, dynamic>? body;
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map<String, dynamic>) body = decoded;
      } catch (_) {}

      if (res.statusCode < 200 || res.statusCode >= 300 || body == null) {
        throw WebSyncException(
          body?['error'] as String? ?? 'รับงานไม่สำเร็จ (HTTP ${res.statusCode})',
          statusCode: res.statusCode,
        );
      }
      final orderMap = body['order'];
      if (orderMap is Map) {
        return WebSyncOrder.fromJson(Map<String, dynamic>.from(orderMap));
      }
      throw const WebSyncException('ข้อมูลออเดอร์ที่รับไม่สมบูรณ์');
    } on WebSyncException {
      rethrow;
    } catch (_) {
      throw const WebSyncException('เชื่อมต่อเซิร์ฟเวอร์รับงานไม่ได้ครับ');
    } finally {
      if (client == null) {
        httpClient.close();
      }
    }
  }

  /// Releases a claimed order back to the zone pool so another rider can take it.
  static Future<bool> releaseOrder({
    required String baseUrl,
    required String syncKey,
    required String orderId,
    http.Client? client,
  }) async {
    final cleanUrl = normalizeBaseUrl(baseUrl);
    final cleanKey = syncKey.trim();
    final cleanOrderId = orderId.trim();
    if (cleanUrl.isEmpty || cleanKey.length < 8 || cleanOrderId.isEmpty) {
      return false;
    }

    final uri = Uri.parse(
        '$cleanUrl/api/rider/orders/${Uri.encodeComponent(cleanOrderId)}/release');
    final httpClient = client ?? http.Client();
    try {
      final res = await httpClient.post(
        uri,
        headers: {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
          'X-Rider-Sync-Key': cleanKey,
        },
      ).timeout(const Duration(seconds: 10));
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (_) {
      return false;
    } finally {
      if (client == null) {
        httpClient.close();
      }
    }
  }

  static Future<bool> pushOrderStatus({
    required String baseUrl,
    required String syncKey,
    required String orderId,
    required String status,
    PaymentMethod? paymentMethod,
    String? note,
    http.Client? client,
  }) async {
    final cleanUrl = normalizeBaseUrl(baseUrl);
    final cleanKey = syncKey.trim();
    final cleanOrderId = orderId.trim();
    if (cleanUrl.isEmpty || cleanKey.length < 8 || cleanOrderId.isEmpty) {
      return false;
    }

    final uri = Uri.parse(
        '$cleanUrl/api/rider/orders/${Uri.encodeComponent(cleanOrderId)}/status');
    final payload = <String, dynamic>{
      'status': status,
      if (paymentMethod != null) 'paymentMethod': paymentMethod.name,
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
    };

    final httpClient = client ?? http.Client();
    try {
      final res = await httpClient
          .patch(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'X-Rider-Sync-Key': cleanKey,
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (_) {
      return false;
    } finally {
      if (client == null) {
        httpClient.close();
      }
    }
  }
}
