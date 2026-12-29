import 'package:flutter/services.dart';
import '../models/delivery_models.dart';

/// Bridges Android MainActivity features: shared links/maps intents, text sharing,
/// screen wakelock, and offline Thai Text-to-Speech alerts.
class IntentBridge {
  static const _channel = MethodChannel('delivery_navigator/intent');

  static void listen(void Function(String incomingText) onIncoming) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onIncomingLink') {
        final text = (call.arguments as String? ?? '').trim();
        if (text.isNotEmpty) {
          onIncoming(text);
        }
      }
    });

    // Fetch initial intent that launched the app (if any)
    _channel.invokeMethod<String>('getInitialLink').then((text) {
      final cleaned = (text ?? '').trim();
      if (cleaned.isNotEmpty) {
        onIncoming(cleaned);
      }
    }).catchError((_) {});
  }

  static Future<void> shareText(String text) async {
    try {
      await _channel.invokeMethod('shareText', {'text': text});
    } catch (_) {}
  }

  static Future<void> setKeepScreenOn(bool enabled) async {
    try {
      await _channel.invokeMethod('setKeepScreenOn', {'enabled': enabled});
    } catch (_) {}
  }

  static Future<void> speakThai(String text) async {
    final cleaned = text.trim();
    if (cleaned.isEmpty) return;
    try {
      await _channel.invokeMethod('speakThai', {'text': cleaned});
    } catch (_) {}
  }

  static Future<void> stopSpeaking() async {
    try {
      await _channel.invokeMethod('stopSpeaking');
    } catch (_) {}
  }

  /// Builds a concise Thai voice announcement for approaching or previewing a stop.
  static String buildThaiArrivalSpeech(
    DeliveryStop stop, {
    int? distanceMeters,
    String? clientName,
  }) {
    final parts = <String>[];
    if (distanceMeters != null) {
      parts.add('ใกล้ถึงจุดส่ง อีก $distanceMeters เมตร');
    } else {
      parts.add('จุดส่งถัดไป');
    }
    parts.add(stop.displayTitle);
    if (clientName != null && clientName.trim().isNotEmpty) {
      parts.add('ของเจ้า ${clientName.trim()}');
    }
    if (stop.parcelCount > 1) {
      parts.add('จำนวน ${stop.parcelCount} ชิ้น');
    }
    if (stop.codAmount > 0) {
      parts.add('เก็บเงินปลายทาง ${stop.codAmount.round()} บาท');
    } else {
      parts.add('ไม่ต้องเก็บเงิน');
    }
    if (stop.hasTimeLimit) {
      parts.add('เวลาจำกัด ${stop.timeLimitLabel}');
    }
    if (stop.note.trim().isNotEmpty) {
      parts.add('หมายเหตุ ${stop.note.trim()}');
    }
    return parts.join(' ');
  }
}
