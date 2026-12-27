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

  bool get isActiveForRider =>
      status == 'pending' || status == 'accepted' || status == 'delivering';

  String get fullNote {
    final parts = <String>[];
    if (orderCode.isNotEmpty) parts.add('#$orderCode');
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
    );
  }
}

class WebSyncPayload {
  const WebSyncPayload({
    required this.workspaceLabel,
    required this.syncedAt,
    required this.shops,
    required this.orders,
  });

  final String workspaceLabel;
  final String syncedAt;
  final List<WebSyncShop> shops;
  final List<WebSyncOrder> orders;

  factory WebSyncPayload.fromJson(Map<String, dynamic> json) {
    final shops = (json['shops'] as List? ?? [])
        .whereType<Map>()
        .map((e) => WebSyncShop.fromJson(Map<String, dynamic>.from(e)))
        .where((s) => s.id.isNotEmpty)
        .toList();
    final orders = (json['orders'] as List? ?? [])
        .whereType<Map>()
        .map((e) => WebSyncOrder.fromJson(Map<String, dynamic>.from(e)))
        .where((o) => o.id.isNotEmpty)
        .toList();
    return WebSyncPayload(
      workspaceLabel: (json['workspaceLabel'] as String? ?? '').trim(),
      syncedAt: (json['syncedAt'] as String? ?? '').trim(),
      shops: shops,
      orders: orders,
    );
  }
}

class WebSyncException implements Exception {
  const WebSyncException(this.message);
  final String message;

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
          'กรุณากรอก Rider Sync Key จากหน้า "ร้าน & ไรเดอร์" บนเว็บครับ');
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
              'รหัสซิงค์ไม่ถูกต้อง กรุณาตรวจสอบ Rider Sync Key บนเว็บครับ',
        );
      }
      if (res.statusCode < 200 || res.statusCode >= 300 || body == null) {
        throw WebSyncException(
          body?['error'] as String? ??
              'เชื่อมต่อเว็บไม่สำเร็จ (HTTP ${res.statusCode})',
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
