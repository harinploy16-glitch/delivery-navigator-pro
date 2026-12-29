import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import '../models/delivery_models.dart';

class ParsedPinResult {
  ParsedPinResult({
    this.point,
    this.name = '',
    this.address = '',
    this.phone = '',
    this.codAmount = 0,
    this.note = '',
    this.sourceUrl = '',
    this.timeConstraintType = DeliveryTimeConstraintType.none,
    this.timeWindowStart = '',
    this.timeWindowEnd = '',
  });

  final LatLng? point;
  final String name;
  final String address;
  final String phone;
  final double codAmount;
  final String note;
  final String sourceUrl;
  final DeliveryTimeConstraintType timeConstraintType;
  final String timeWindowStart;
  final String timeWindowEnd;

  bool get hasTimeLimit => timeConstraintType != DeliveryTimeConstraintType.none;

  String get timeLimitLabel => DeliveryStop(
        id: '',
        address: '',
        timeConstraintType: timeConstraintType,
        timeWindowStart: timeWindowStart,
        timeWindowEnd: timeWindowEnd,
      ).timeLimitLabel;
}

class PlaceSearchHit {
  PlaceSearchHit({
    required this.title,
    required this.subtitle,
    required this.point,
    this.source = 'OSM',
    this.matchedCustomer,
  });

  final String title;
  final String subtitle;
  final LatLng point;
  final String source;
  final SavedCustomer? matchedCustomer;
}

class ParsedBatchOrder {
  ParsedBatchOrder({
    this.orderNumber,
    required this.title,
    required this.address,
    this.note = '',
    this.phone = '',
    this.codAmount = 0,
    this.timeConstraintType = DeliveryTimeConstraintType.none,
    this.timeWindowStart = '',
    this.timeWindowEnd = '',
  });

  final int? orderNumber;
  final String title;
  final String address;
  final String note;
  final String phone;
  final double codAmount;
  final DeliveryTimeConstraintType timeConstraintType;
  final String timeWindowStart;
  final String timeWindowEnd;

  bool get hasTimeLimit => timeConstraintType != DeliveryTimeConstraintType.none;

  String get timeLimitLabel => DeliveryStop(
        id: '',
        address: '',
        timeConstraintType: timeConstraintType,
        timeWindowStart: timeWindowStart,
        timeWindowEnd: timeWindowEnd,
      ).timeLimitLabel;
}

/// Parses location links & chat messages from Facebook, Messenger, Google Maps,
/// geo: URIs, and raw coordinates. Follows short redirects (maps.app.goo.gl)
/// and extracts Thai phone numbers + COD amounts automatically.
class LinkParser {
  static final _urlRegex = RegExp(r'https?://[^\s<>"]+', caseSensitive: false);
  static final _geoRegex = RegExp(r'geo:([^\s<>"]+)', caseSensitive: false);
  static final _phoneRegex = RegExp(
    r'(?:\+66|0)[\s.-]?[689]\d[\s.-]?\d{3}[\s.-]?\d{4}|0[2-7][\s.-]?\d{3}[\s.-]?\d{3,4}',
  );
  static final _paidRegex = RegExp(
    r'(?<!ยังไม่)(?<!รอ)(?:โอนแล้ว|จ่ายแล้ว|ชำระแล้ว|ไม่เก็บเงิน|ไม่มีปลายทาง)',
  );
  static final _codPrefixRegex = RegExp(
    r'(?:cod|เก็บปลายทาง|จ่ายปลายทาง|ปลายทาง|ยอดเก็บ|เก็บเงิน|ยอดรวม|รวมทั้งหมด|รวม|ราคา|ยอด|ค่าสินค้า|ทั้งสิ้น)\s*[:=]?\s*([\d,]+(?:\.\d{1,2})?)',
    caseSensitive: false,
  );
  static final _codSuffixRegex = RegExp(
    r'([\d,]+(?:\.\d{1,2})?)\s*(?:บาท|บ\.|บ(?=\s|$)|฿|\.-)',
  );
  static final _codStripRegex = RegExp(
    r'(?:(?:cod|เก็บปลายทาง|จ่ายปลายทาง|ปลายทาง|ยอดเก็บ|เก็บเงิน|ยอดรวม|รวมทั้งหมด|รวม|ราคา|ยอด|ค่าสินค้า|ทั้งสิ้น)\s*[:=]?\s*[\d,]+(?:\.\d{1,2})?\s*(?:บาท|บ\.|บ(?=\s|$)|฿|\.-)?|[\d,]+(?:\.\d{1,2})?\s*(?:บาท|บ\.|บ(?=\s|$)|฿|\.-))',
    caseSensitive: false,
  );
  static final _phoneLabelStripRegex = RegExp(
    r'(?:เบอร์โทร|เบอร์|โทร\.?|tel\.?)\s*[:=]?\s*',
    caseSensitive: false,
  );
  static final _leadingNameRegex = RegExp(
    r'^(?:ชื่อ\s*[:=]?\s*)?((?:คุณ|พี่|น้อง|นาย|นางสาว|น\.ส\.|นาง|เจ๊|เฮีย|ป้า|ลุง|ร้าน)\s*[^\s,0-9]{1,24})',
  );
  static final _addressStartRegex = RegExp(
    r'^(?:\d+/\d+|บ้านเลขที่|เลขที่|หมู่บ้าน|หมู่|ม\.|ซอย|ซ\.|ถนน|ถ\.|ต\.|อ\.|จ\.|แขวง|เขต|อาคาร|ตึก|คอนโด)',
  );
  static final _bang3d4dRegex = RegExp(r'!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)');
  static final _atCoordRegex = RegExp(r'/@(-?\d+\.\d+),(-?\d+\.\d+)');
  static final _queryCoordRegex = RegExp(
    r'[?&](?:q|query|ll|destination|center|daddr|sll)=(-?\d+\.\d+)(?:,|%2C|\+|\s)+(-?\d+\.\d+)',
    caseSensitive: false,
  );
  static final _rawCoordRegex =
      RegExp(r'(-?\d{1,2}\.\d{4,})\s*[,\s]\s*(-?\d{1,3}\.\d{4,})');
  static final _placePathRegex = RegExp(r'/maps/place/([^/@?]+)');
  static final _ogTitleRegex = RegExp(
    r'''<meta\s+[^>]*property=["']og:title["'][^>]*content=["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final _ogTitleAltRegex = RegExp(
    r'''<meta\s+[^>]*content=["']([^"']+)["'][^>]*property=["']og:title["']''',
    caseSensitive: false,
  );
  static final _ogImageCenterRegex =
      RegExp(r'center=(-?\d+\.\d+)(?:%2C|,)(-?\d+\.\d+)', caseSensitive: false);

  static String normalizeThaiDigits(String input) {
    const thai = '๐๑๒๓๔๕๖๗๘๙';
    var out = input;
    for (var i = 0; i < 10; i++) {
      out = out.replaceAll(thai[i], '$i');
    }
    return out;
  }

  static String extractPhone(String text) {
    final norm = normalizeThaiDigits(text);
    final m = _phoneRegex.firstMatch(norm);
    if (m == null) return '';
    var digits = m.group(0)!.replaceAll(RegExp(r'[^\d+]'), '');
    if (digits.startsWith('+66')) {
      digits = '0${digits.substring(3)}';
    }
    return digits;
  }

  static double extractCod(String text) {
    final norm = normalizeThaiDigits(text);
    if (_paidRegex.hasMatch(norm) &&
        !RegExp(r'เก็บปลายทาง|จ่ายปลายทาง|cod', caseSensitive: false)
            .hasMatch(norm)) {
      return 0;
    }

    final m1 = _codPrefixRegex.firstMatch(norm);
    if (m1 != null) {
      final v = double.tryParse(m1.group(1)!.replaceAll(',', '')) ?? 0;
      if (v > 0 && v < 1000000) return v;
    }
    final m2 = _codSuffixRegex.firstMatch(norm);
    if (m2 != null) {
      final v = double.tryParse(m2.group(1)!.replaceAll(',', '')) ?? 0;
      if (v > 0 && v < 1000000) return v;
    }

    // Fallback: bare price number (on its own line or at the very end of text),
    // carefully excluding phone numbers, coordinates, house slashes, address numbers,
    // quantities, and 5-digit Thai postal codes.
    var stripped = norm
        .replaceAll(_urlRegex, ' ')
        .replaceAll(_geoRegex, ' ')
        .replaceAll(_phoneRegex, ' ')
        .replaceAll(_rawCoordRegex, ' ')
        .replaceAll(RegExp(r'\b\d+/\d+\b'), ' ')
        .replaceAll(
          RegExp(
              r'(?:บ้านเลขที่|เลขที่|หมู่|ม\.|ซอย|ซ\.|ชั้น|ห้อง|ตึก|อาคาร|กม\.|แยก)\s*\d+'),
          ' ',
        )
        .replaceAll(
          RegExp(r'\b\d+\s*(?:ชิ้น|กล่อง|ชุด|แพ็ค|ถุง|ขวด|ตัว|อัน|ใบ|ลัง|กระปุก|ซอง)\b'),
          ' ',
        );

    // Check standalone line with a price (e.g. "350" or "1,250")
    final lines = stripped
        .split(RegExp(r'[\n\r]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    for (final line in lines.reversed) {
      final standalone = RegExp(r'^([\d,]+)$').firstMatch(line);
      if (standalone != null) {
        final rawNum = standalone.group(1)!;
        final v = double.tryParse(rawNum.replaceAll(',', '')) ?? 0;
        final isSafe = rawNum.contains(',')
            ? (v >= 20 && v < 100000)
            : (v >= 20 && v <= 9999);
        if (isSafe) return v;
      }
    }

    // Check trailing bare price at the end of the last line (e.g. "... ลาดพร้าว 350")
    if (lines.isNotEmpty) {
      final tail = RegExp(r'(?:^|\s)([\d,]+)$').firstMatch(lines.last);
      if (tail != null) {
        final rawNum = tail.group(1)!;
        final v = double.tryParse(rawNum.replaceAll(',', '')) ?? 0;
        final isSafe = rawNum.contains(',')
            ? (v >= 20 && v < 100000)
            : (v >= 20 && v <= 9999);
        if (isSafe) return v;
      }
    }
    return 0;
  }

  static String _fmtHhMm(int hour, int minute) {
    final h = hour.clamp(0, 23).toString().padLeft(2, '0');
    final m = minute.clamp(0, 59).toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// Extracts delivery time restrictions from Thai chat messages, e.g.:
  /// - "11.00-12.00", "ช่วง 13:00 ถึง 15:30" -> window
  /// - "ลคขอก่อน16.00", "ไม่เกิน 17:30 น.", "ก่อนเที่ยง", "ก่อนบ่าย 4" -> before
  /// - "หลัง 17.00", "ตั้งแต่ 18:00", "หลังเที่ยง" -> after
  static (DeliveryTimeConstraintType, String, String) extractTimeConstraint(
      String text) {
    final norm = normalizeThaiDigits(text)
        .replaceAll(_urlRegex, ' ')
        .replaceAll(_geoRegex, ' ')
        .replaceAll(_rawCoordRegex, ' ');

    // 1. Explicit time range / window: "11.00-12.00" or "13:00 ถึง 15:30"
    final windowRe = RegExp(
      r'(?:ช่วง|เวลา|รับ|ส่ง)?\s*(?<!\d)([01]?\d|2[0-3])[:.]([0-5]\d)(?:\s*น\.?)?\s*(?:-|–|~|ถึง)\s*([01]?\d|2[0-3])[:.]([0-5]\d)(?:\s*น\.?)?(?!\d)',
    );
    final wm = windowRe.firstMatch(norm);
    if (wm != null) {
      final sh = int.parse(wm.group(1)!);
      final sm = int.parse(wm.group(2)!);
      final eh = int.parse(wm.group(3)!);
      final em = int.parse(wm.group(4)!);
      return (
        DeliveryTimeConstraintType.window,
        _fmtHhMm(sh, sm),
        _fmtHhMm(eh, em),
      );
    }

    // 2. Before deadline: "ก่อน 16.00", "ลคขอก่อน16:00", "ไม่เกิน 17.30", "ภายใน 14.00"
    final beforeRe = RegExp(
      r'(?:ก่อนเวลา|ก่อน|ไม่เกิน|ห้ามเกิน|ภายใน)\s*([01]?\d|2[0-3])[:.]([0-5]\d)(?:\s*น\.?)?(?!\d)',
    );
    final bm = beforeRe.firstMatch(norm);
    if (bm != null) {
      return (
        DeliveryTimeConstraintType.before,
        '',
        _fmtHhMm(int.parse(bm.group(1)!), int.parse(bm.group(2)!)),
      );
    }

    // Before Thai colloquial: "ก่อนเที่ยง", "ก่อนบ่าย 4", "ก่อน 5 โมงเย็น", "ก่อน 2 ทุ่ม"
    if (RegExp(r'(?:ก่อน|ไม่เกิน)\s*เที่ยง').hasMatch(norm)) {
      return (DeliveryTimeConstraintType.before, '', '12:00');
    }
    final beforePm = RegExp(
      r'(?:ก่อน|ไม่เกิน)\s*บ่าย\s*([1-5])(?:\s*โมง)?(\s*ครึ่ง)?',
    ).firstMatch(norm);
    if (beforePm != null) {
      final h = 12 + int.parse(beforePm.group(1)!);
      final m = beforePm.group(2) != null ? 30 : 0;
      return (DeliveryTimeConstraintType.before, '', _fmtHhMm(h, m));
    }
    final beforeEvening = RegExp(
      r'(?:ก่อน|ไม่เกิน)\s*([1-6])\s*โมงเย็น(\s*ครึ่ง)?',
    ).firstMatch(norm);
    if (beforeEvening != null) {
      final h = 12 + int.parse(beforeEvening.group(1)!);
      final m = beforeEvening.group(2) != null ? 30 : 0;
      return (DeliveryTimeConstraintType.before, '', _fmtHhMm(h, m));
    }
    final beforeNight = RegExp(
      r'(?:ก่อน|ไม่เกิน)\s*([1-5])\s*ทุ่ม(\s*ครึ่ง)?',
    ).firstMatch(norm);
    if (beforeNight != null) {
      final h = 18 + int.parse(beforeNight.group(1)!);
      final m = beforeNight.group(2) != null ? 30 : 0;
      return (DeliveryTimeConstraintType.before, '', _fmtHhMm(h, m));
    }

    // 3. After time: "หลัง 17.00", "ตั้งแต่ 18:00 น."
    final afterRe = RegExp(
      r'(?:หลังเวลา|หลัง|ตั้งแต่|เริ่มรับ|รับหลัง|ส่งหลัง)\s*([01]?\d|2[0-3])[:.]([0-5]\d)(?:\s*น\.?)?(?!\d)',
    );
    final am = afterRe.firstMatch(norm);
    if (am != null) {
      return (
        DeliveryTimeConstraintType.after,
        _fmtHhMm(int.parse(am.group(1)!), int.parse(am.group(2)!)),
        '',
      );
    }
    if (RegExp(r'(?:หลัง|ตั้งแต่)\s*เที่ยง').hasMatch(norm)) {
      return (DeliveryTimeConstraintType.after, '12:00', '');
    }
    final afterPm = RegExp(
      r'(?:หลัง|ตั้งแต่)\s*บ่าย\s*([1-5])(?:\s*โมง)?(\s*ครึ่ง)?',
    ).firstMatch(norm);
    if (afterPm != null) {
      final h = 12 + int.parse(afterPm.group(1)!);
      final m = afterPm.group(2) != null ? 30 : 0;
      return (DeliveryTimeConstraintType.after, _fmtHhMm(h, m), '');
    }
    final afterEvening = RegExp(
      r'(?:หลัง|ตั้งแต่)\s*([1-6])\s*โมงเย็น(\s*ครึ่ง)?',
    ).firstMatch(norm);
    if (afterEvening != null) {
      final h = 12 + int.parse(afterEvening.group(1)!);
      final m = afterEvening.group(2) != null ? 30 : 0;
      return (DeliveryTimeConstraintType.after, _fmtHhMm(h, m), '');
    }

    return (DeliveryTimeConstraintType.none, '', '');
  }

  static String unwrapFacebookRedirect(String url) {
    try {
      final uri = Uri.parse(url);
      if ((uri.host.toLowerCase().contains('facebook.com')) &&
          uri.path.startsWith('/l.php')) {
        final inner = uri.queryParameters['u'];
        if (inner != null && inner.isNotEmpty) return inner;
      }
    } catch (_) {}
    return url;
  }

  static LatLng? extractCoordsFromUrl(String url) {
    final decoded = _decodeSafe(url);

    // 1. Exact pin marker !3dLAT!4dLNG (most accurate in Google Maps URLs)
    final allBang = _bang3d4dRegex.allMatches(decoded).toList();
    if (allBang.isNotEmpty) {
      final m = allBang.last;
      final pt = _tryLatLng(m.group(1), m.group(2));
      if (pt != null) return pt;
    }

    // 2. Query parameter q= / ll= / destination=
    final qm = _queryCoordRegex.firstMatch(url);
    if (qm != null) {
      final pt = _tryLatLng(qm.group(1), qm.group(2));
      if (pt != null) return pt;
    }

    // 3. /@lat,lng
    final atm = _atCoordRegex.firstMatch(decoded);
    if (atm != null) {
      final pt = _tryLatLng(atm.group(1), atm.group(2));
      if (pt != null) return pt;
    }

    return null;
  }

  static (LatLng?, String) parseGeoUri(String geoStr) {
    LatLng? pt;
    var label = '';
    try {
      final body = geoStr.substring(4); // strip "geo:"
      final parts = body.split('?');
      final coords = parts[0].split(',');
      if (coords.length >= 2) {
        final cand = _tryLatLng(coords[0], coords[1]);
        if (cand != null && !(cand.latitude == 0 && cand.longitude == 0)) {
          pt = cand;
        }
      }
      if (parts.length > 1) {
        final qMatch = RegExp(r'(?:^|&)q=([^&]+)').firstMatch(parts[1]);
        if (qMatch != null) {
          final qVal = _decodeSafe(qMatch.group(1)!).replaceAll('+', ' ');
          final paren = RegExp(r'\((.+)\)').firstMatch(qVal);
          if (paren != null) label = paren.group(1)!.trim();
          final qCoord = RegExp(r'(-?\d+\.\d+)\s*,\s*(-?\d+\.\d+)').firstMatch(qVal);
          if (qCoord != null) {
            final cand = _tryLatLng(qCoord.group(1), qCoord.group(2));
            if (cand != null) pt = cand;
          } else if (label.isEmpty) {
            label = qVal.trim();
          }
        }
      }
    } catch (_) {}
    return (pt, label);
  }

  /// Synchronous offline parse (fast, used for tests and instant preview).
  static ParsedPinResult parseOffline(String rawInput) {
    final text = rawInput.trim();
    final phone = extractPhone(text);
    final cod = extractCod(text);
    final (timeType, timeStart, timeEnd) = extractTimeConstraint(text);
    LatLng? point;
    var placeName = '';
    var sourceUrl = '';

    final geoMatch = _geoRegex.firstMatch(text);
    if (geoMatch != null) {
      sourceUrl = geoMatch.group(0)!;
      final (pt, lbl) = parseGeoUri(sourceUrl);
      point = pt;
      if (lbl.isNotEmpty) placeName = lbl;
    }

    if (point == null) {
      final urlMatch = _urlRegex.firstMatch(text);
      if (urlMatch != null) {
        sourceUrl = unwrapFacebookRedirect(
          urlMatch.group(0)!.replaceAll(RegExp(r'[.,)\]]+$'), ''),
        );
        point = extractCoordsFromUrl(sourceUrl);
        final uName = _extractPlaceNameFromUrl(sourceUrl);
        if (uName.isNotEmpty) placeName = uName;
      }
    }

    if (point == null) {
      final rawMatch = _rawCoordRegex.firstMatch(text);
      if (rawMatch != null) {
        point = _tryLatLng(rawMatch.group(1), rawMatch.group(2));
      }
    }

    final (parsedName, parsedAddress) = _splitNameAndAddress(text, cod);
    final displayName = placeName.isNotEmpty && !_looksLikeCoords(placeName)
        ? placeName
        : (parsedName.isNotEmpty
            ? parsedName
            : (parsedAddress.isNotEmpty ? _truncate(parsedAddress, 48) : ''));

    return ParsedPinResult(
      point: point,
      name: displayName,
      address: parsedAddress.isNotEmpty ? parsedAddress : displayName,
      phone: phone,
      codAmount: cod,
      note: '',
      sourceUrl: sourceUrl,
      timeConstraintType: timeType,
      timeWindowStart: timeStart,
      timeWindowEnd: timeEnd,
    );
  }

  static (String, String) _splitNameAndAddress(String rawText, double cod) {
    final norm = normalizeThaiDigits(rawText);
    var cleaned = norm
        .replaceAll(_urlRegex, '')
        .replaceAll(_geoRegex, '')
        .replaceAll(_phoneRegex, '')
        .replaceAll(_codStripRegex, '')
        .replaceAll(_phoneLabelStripRegex, '');

    // Remove standalone bare price if matched via fallback
    if (cod > 0) {
      final intStr = cod.round().toString();
      final formatted = intStr.replaceAllMapped(
        RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
        (m) => '${m[1]},',
      );
      cleaned = cleaned.replaceAll(
        RegExp('(?:^|\\s)(?:${RegExp.escape(formatted)}|${RegExp.escape(intStr)})(?=\\s|\$)'),
        ' ',
      );
    }

    final lines = cleaned
        .split(RegExp(r'[\n\r]+'))
        .map((l) => l
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim()
            .replaceAll(RegExp(r'^[,:\-|]+|[,:\-|]+$'), '')
            .trim())
        .where((l) => l.isNotEmpty)
        .toList();

    if (lines.isEmpty) return ('', '');

    if (lines.length >= 2) {
      // Check if any line has an explicit Thai honorific / name prefix
      for (var i = 0; i < lines.length; i++) {
        if (_leadingNameRegex.hasMatch(lines[i]) && lines[i].length <= 40) {
          final name = lines[i].replaceFirst(RegExp(r'^ชื่อ\s*[:=]?\s*'), '').trim();
          final rest = [...lines]..removeAt(i);
          return (name, rest.join(' '));
        }
      }
      // Otherwise if line 1 is short & not an address, treat it as customer name
      if (lines.first.length <= 32 && !_addressStartRegex.hasMatch(lines.first)) {
        return (lines.first, lines.skip(1).join(' '));
      }
      return (_truncate(lines.first, 40), lines.join(' '));
    }

    // Single line: check leading Thai honorific (e.g. "คุณสมชาย หมู่บ้าน...")
    final single = lines.first;
    final m = _leadingNameRegex.firstMatch(single);
    if (m != null) {
      final name = m.group(1)!.trim();
      final rest = single.substring(m.end).trim().replaceFirst(RegExp(r'^[,:\-|]+'), '').trim();
      return (name, rest.isNotEmpty ? rest : single);
    }
    return ('', single);
  }

  /// Full async parse: resolves short links (maps.app.goo.gl / goo.gl / l.facebook.com)
  /// and geocodes place name via Nominatim if needed.
  static Future<ParsedPinResult> parseAsync(String rawInput) async {
    final base = parseOffline(rawInput);
    if (base.point != null) return base;

    var point = base.point;
    var placeName = base.name;
    var sourceUrl = base.sourceUrl;

    if (sourceUrl.startsWith('http')) {
      final (finalUrl, html) = await _resolveRedirectAndFetch(sourceUrl);
      point = extractCoordsFromUrl(finalUrl) ?? _extractCoordsFromHtml(html);

      final urlTitle = _extractPlaceNameFromUrl(finalUrl);
      final htmlTitle = _extractOgTitle(html);
      if (urlTitle.isNotEmpty) {
        placeName = urlTitle;
      } else if (htmlTitle.isNotEmpty) {
        placeName = htmlTitle;
      }
    }

    if (point == null && sourceUrl.isNotEmpty && placeName.isNotEmpty) {
      final hits = await searchPlaces(placeName, limit: 1);
      if (hits.isNotEmpty) {
        point = hits.first.point;
      }
    }

    final (parsedName, parsedAddress) =
        _splitNameAndAddress(rawInput.trim(), base.codAmount);
    final finalName = parsedName.isNotEmpty
        ? parsedName
        : (placeName.isNotEmpty && !_looksLikeCoords(placeName)
            ? placeName
            : (parsedAddress.isNotEmpty
                ? _truncate(parsedAddress, 48)
                : (point != null
                    ? 'จุดส่ง (${point.latitude.toStringAsFixed(4)}, ${point.longitude.toStringAsFixed(4)})'
                    : 'จุดส่งใหม่')));

    return ParsedPinResult(
      point: point,
      name: finalName,
      address: parsedAddress.isNotEmpty ? parsedAddress : finalName,
      phone: base.phone,
      codAmount: base.codAmount,
      note: '',
      sourceUrl: sourceUrl,
      timeConstraintType: base.timeConstraintType,
      timeWindowStart: base.timeWindowStart,
      timeWindowEnd: base.timeWindowEnd,
    );
  }

  static Future<(String, String)> _resolveRedirectAndFetch(String startUrl) async {
    var currentUrl = startUrl;
    var html = '';
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 7)
      ..userAgent =
          'Mozilla/5.0 (Linux; Android 15; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
    try {
      for (var hop = 0; hop < 8; hop++) {
        final uri = Uri.parse(currentUrl);
        final req = await client.getUrl(uri);
        req.followRedirects = false;
        req.headers.set('Accept-Language', 'th-TH,th;q=0.9,en;q=0.8');
        final res = await req.close().timeout(const Duration(seconds: 8));
        if (res.statusCode >= 300 && res.statusCode < 400) {
          final loc = res.headers.value(HttpHeaders.locationHeader);
          await res.drain<void>();
          if (loc == null || loc.isEmpty) break;
          final next = uri.resolve(loc).toString();
          currentUrl = unwrapFacebookRedirect(next);
          if (extractCoordsFromUrl(currentUrl) != null) {
            return (currentUrl, '');
          }
        } else {
          if (res.statusCode >= 200 && res.statusCode < 300) {
            final bytes = <int>[];
            await for (final chunk in res) {
              bytes.addAll(chunk);
              if (bytes.length > 140000) break;
            }
            html = utf8.decode(bytes, allowMalformed: true);
          } else {
            await res.drain<void>();
          }
          break;
        }
      }
    } catch (_) {
    } finally {
      client.close(force: true);
    }
    return (currentUrl, html);
  }

  static LatLng? _extractCoordsFromHtml(String html) {
    if (html.isEmpty) return null;
    for (final rx in [_bang3d4dRegex, _ogImageCenterRegex, _atCoordRegex]) {
      final m = rx.firstMatch(html);
      if (m != null) {
        final pt = _tryLatLng(m.group(1), m.group(2));
        if (pt != null) return pt;
      }
    }
    return null;
  }

  static String _extractPlaceNameFromUrl(String url) {
    final m = _placePathRegex.firstMatch(url);
    if (m != null) {
      final raw = _decodeSafe(m.group(1)!).replaceAll('+', ' ').trim();
      if (raw.isNotEmpty && !_looksLikeCoords(raw)) return raw;
    }
    try {
      final uri = Uri.parse(url);
      final q = uri.queryParameters['q'] ?? uri.queryParameters['query'] ?? '';
      if (q.isNotEmpty && !_looksLikeCoords(q)) return q.trim();
    } catch (_) {}
    return '';
  }

  static String _extractOgTitle(String html) {
    if (html.isEmpty) return '';
    final raw = _ogTitleRegex.firstMatch(html)?.group(1) ??
        _ogTitleAltRegex.firstMatch(html)?.group(1) ??
        '';
    final cleaned = raw
        .replaceAll('· Google Maps', '')
        .replaceAll('- Google Maps', '')
        .replaceAll('Google Maps', '')
        .replaceAll('&amp;', '&')
        .replaceAll('&#39;', "'")
        .replaceAll('&quot;', '"')
        .trim();
    return cleaned.isNotEmpty && !_looksLikeCoords(cleaned) ? cleaned : '';
  }

  /// Expands common Thai address/place abbreviations so Nominatim, Photon, and Geocoder
  /// recognize everyday rider shorthand (e.g. รพ. -> โรงพยาบาล, รร. -> โรงเรียน, ซ. -> ซอย).
  static String normalizeThaiPlaceQuery(String raw) {
    var q = normalizeThaiDigits(raw.trim());
    if (q.isEmpty) return '';

    final replacements = <(RegExp, String)>[
      (RegExp(r'รพ\.?\s*สต\.?'), 'โรงพยาบาลส่งเสริมสุขภาพตำบล '),
      (RegExp(r'รพ\.'), 'โรงพยาบาล '),
      (RegExp(r'รร\.'), 'โรงเรียน '),
      (RegExp(r'มบ\.'), 'หมู่บ้าน '),
      (RegExp(r'สน\.'), 'สถานีตำรวจนครบาล '),
      (RegExp(r'สภ\.'), 'สถานีตำรวจภูธร '),
      (RegExp(r'บขส\.?'), 'สถานีขนส่งผู้โดยสาร '),
      (RegExp(r'ม\.\s*(?=[ก-ฮเ-ไ])'), 'มหาวิทยาลัย '),
      (RegExp(r'ม\.\s*(?=\d)'), 'หมู่ '),
      (RegExp(r'ซ\.'), 'ซอย '),
      (RegExp(r'ถ\.'), 'ถนน '),
      (RegExp(r'ต\.'), 'ตำบล '),
      (RegExp(r'อ\.'), 'อำเภอ '),
      (RegExp(r'จ\.'), 'จังหวัด '),
    ];
    for (final (re, rep) in replacements) {
      q = q.replaceAll(re, rep);
    }
    return q.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Generates ordered fallback queries when an exact long Thai phrase finds 0 matches.
  static List<String> buildFallbackSearchQueries(String raw) {
    final original = normalizeThaiDigits(raw.trim());
    if (original.isEmpty) return [];

    final expanded = normalizeThaiPlaceQuery(original);
    final candidates = <String>[];
    void addUnique(String s) {
      final clean = s.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (clean.length >= 2 && !candidates.contains(clean)) {
        candidates.add(clean);
      }
    }

    addUnique(expanded);
    addUnique(original);

    // Strip house numbers, phone numbers, and conversational prefixes ("ส่งที่", "ร้าน", "หน้า", "ข้าง")
    final stripped = expanded
        .replaceAll(_phoneRegex, ' ')
        .replaceAll(RegExp(r'\b\d+/\d+\b'), ' ')
        .replaceAll(
          RegExp(r'(?:^|\s)(?:ส่งที่|ส่ง|บ้านเลขที่|เลขที่|หน้า|ข้าง|ตรงข้าม|ใกล้|แถว|บริเวณ)\s*'),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    addUnique(stripped);

    // If multi-word phrase, also try the last 2-3 tokens (often landmark + district/province)
    // and first 2 tokens (often core place name)
    final tokens = stripped.split(' ').where((t) => t.isNotEmpty).toList();
    if (tokens.length >= 3) {
      addUnique(tokens.take(2).join(' '));
      addUnique(tokens.skip(tokens.length - 2).join(' '));
    }

    return candidates;
  }

  static double _approxMeters(LatLng a, LatLng b) {
    const r = 6371000.0;
    final dLat = (b.latitude - a.latitude) * math.pi / 180.0;
    final dLng = (b.longitude - a.longitude) * math.pi / 180.0;
    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(a.latitude * math.pi / 180.0) *
            math.cos(b.latitude * math.pi / 180.0) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return r * 2 * math.atan2(math.sqrt(h), math.sqrt(1 - h));
  }

  /// Multi-source Thai place search (100% free):
  /// 1. Direct coordinates / Google Maps / geo: links
  /// 2. Local SavedCustomer address book
  /// 3. Parallel Android Device Geocoder (Google Play Services) + Photon (fuzzy + bias) + OSM Nominatim (viewbox bias)
  /// 4. Automatic retry with expanded Thai abbreviations & shortened landmark queries
  static Future<List<PlaceSearchHit>> searchPlaces(
    String query, {
    int limit = 8,
    LatLng? biasPoint,
    List<SavedCustomer> savedCustomers = const [],
    Future<List<PlaceSearchHit>> Function(String q)? deviceGeocoder,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return [];

    // 0. If the user pasted raw coordinates, geo: URI, or a map link directly into search
    if (_rawCoordRegex.hasMatch(q) ||
        _urlRegex.hasMatch(q) ||
        _geoRegex.hasMatch(q)) {
      final parsed = await parseAsync(q);
      if (parsed.point != null) {
        return [
          PlaceSearchHit(
            title: parsed.name.isNotEmpty
                ? parsed.name
                : 'พิกัด ${parsed.point!.latitude.toStringAsFixed(5)}, ${parsed.point!.longitude.toStringAsFixed(5)}',
            subtitle: parsed.address.isNotEmpty
                ? parsed.address
                : 'แกะพิกัดจากข้อความ/ลิงก์โดยตรง',
            point: parsed.point!,
            source: 'พิกัด',
          ),
        ];
      }
    }

    // 1. Instant local match from SavedCustomer address book
    final localHits = <PlaceSearchHit>[];
    final lowerQ = q.toLowerCase();
    final digitsQ = q.replaceAll(RegExp(r'\D'), '');
    for (final c in savedCustomers) {
      final hitText = c.name.toLowerCase().contains(lowerQ) ||
          c.address.toLowerCase().contains(lowerQ) ||
          c.note.toLowerCase().contains(lowerQ);
      final hitPhone = digitsQ.length >= 4 && c.phone.contains(digitsQ);
      if (hitText || hitPhone) {
        localHits.add(
          PlaceSearchHit(
            title: c.name,
            subtitle: [
              if (c.phone.isNotEmpty) '📞 ${c.phone}',
              if (c.address.isNotEmpty && c.address != c.name) c.address,
              if (c.note.isNotEmpty) c.note,
            ].join(' • '),
            point: c.point,
            source: 'ลูกค้าประจำ',
            matchedCustomer: c,
          ),
        );
      }
    }

    // 2. Parallel multi-source online search with Thai abbreviation expansion & fallback
    final candidates = buildFallbackSearchQueries(q);
    final onlineHits = <PlaceSearchHit>[];

    Future<List<PlaceSearchHit>> queryAllOnline(String term) async {
      final futures = <Future<List<PlaceSearchHit>>>[
        if (deviceGeocoder != null)
          deviceGeocoder(term).catchError((_) => <PlaceSearchHit>[]),
        _searchPhoton(term, limit: limit, biasPoint: biasPoint),
        _searchNominatim(term, limit: limit, biasPoint: biasPoint),
      ];
      final results = await Future.wait(futures);
      return results.expand((list) => list).toList();
    }

    if (candidates.isNotEmpty) {
      onlineHits.addAll(await queryAllOnline(candidates.first));
      // If first expanded query returned nothing, try up to 2 fallback queries
      if (onlineHits.isEmpty && candidates.length > 1) {
        for (final alt in candidates.skip(1).take(2)) {
          final retry = await queryAllOnline(alt);
          if (retry.isNotEmpty) {
            onlineHits.addAll(retry);
            break;
          }
        }
      }
    }

    // 3. Deduplicate online hits within 70m (keeping Google > Photon > OSM priority)
    int sourceRank(String src) => switch (src) {
          'ลูกค้าประจำ' => 0,
          'พิกัด' => 1,
          'Google' => 2,
          'Photon' => 3,
          _ => 4,
        };

    onlineHits.sort((a, b) {
      if (biasPoint != null) {
        final da = _approxMeters(biasPoint, a.point);
        final db = _approxMeters(biasPoint, b.point);
        // Prefer nearby results (< 40 km) over far-away provinces, then source quality
        final aNear = da < 40000;
        final bNear = db < 40000;
        if (aNear != bNear) return aNear ? -1 : 1;
        final distDiff = da.compareTo(db);
        if ((da - db).abs() > 1500) return distDiff;
      }
      return sourceRank(a.source).compareTo(sourceRank(b.source));
    });

    final merged = <PlaceSearchHit>[...localHits];
    for (final h in onlineHits) {
      final isDup = merged.any((m) => _approxMeters(m.point, h.point) < 70.0);
      if (!isDup) {
        merged.add(h);
      }
      if (merged.length >= limit) break;
    }

    return merged;
  }

  /// Free Komoot Photon search (fuzzy matching + GPS location bias, Thailand bbox).
  static Future<List<PlaceSearchHit>> _searchPhoton(
    String q, {
    int limit = 6,
    LatLng? biasPoint,
  }) async {
    try {
      final params = <String, String>{
        'q': q,
        'limit': '$limit',
        'bbox': '97.3,5.6,105.7,20.5', // Thailand bounding box
        if (biasPoint != null) 'lat': biasPoint.latitude.toStringAsFixed(5),
        if (biasPoint != null) 'lon': biasPoint.longitude.toStringAsFixed(5),
      };
      final uri = Uri.https('photon.komoot.io', '/api/', params);
      final res = await http.get(
        uri,
        headers: {'User-Agent': 'DeliveryNavigatorPro/4.3 (Android)'},
      ).timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return [];

      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final features = data['features'] as List? ?? [];
      final hits = <PlaceSearchHit>[];
      for (final f in features) {
        final fm = f as Map<String, dynamic>;
        final geom = fm['geometry'] as Map<String, dynamic>?;
        final props = fm['properties'] as Map<String, dynamic>? ?? {};
        final coords = geom?['coordinates'] as List?;
        if (coords == null || coords.length < 2) continue;
        final lng = (coords[0] as num).toDouble();
        final lat = (coords[1] as num).toDouble();
        final name = (props['name'] as String? ?? '').trim();
        final street = (props['street'] as String? ?? '').trim();
        final district = (props['district'] as String? ??
                props['locality'] as String? ??
                '')
            .trim();
        final city = (props['city'] as String? ?? '').trim();
        final state = (props['state'] as String? ?? '').trim();
        final title = name.isNotEmpty
            ? name
            : (street.isNotEmpty ? street : (district.isNotEmpty ? district : q));
        final sub = [
          if (street.isNotEmpty && street != title) street,
          if (district.isNotEmpty && district != title) district,
          if (city.isNotEmpty && city != title) city,
          if (state.isNotEmpty && state != city) state,
        ].join(', ');
        hits.add(
          PlaceSearchHit(
            title: title,
            subtitle: sub,
            point: LatLng(lat, lng),
            source: 'Photon',
          ),
        );
      }
      return hits;
    } catch (_) {
      return [];
    }
  }

  /// Free OpenStreetMap Nominatim place search (Thailand prioritized + optional viewbox bias).
  static Future<List<PlaceSearchHit>> _searchNominatim(
    String q, {
    int limit = 6,
    LatLng? biasPoint,
  }) async {
    try {
      final params = <String, String>{
        'format': 'json',
        'limit': '$limit',
        'countrycodes': 'th',
        'accept-language': 'th',
        'q': q,
      };
      if (biasPoint != null) {
        // Soft viewbox (~55 km around rider) prioritizes nearby matches without hard-excluding others
        final left = (biasPoint.longitude - 0.5).toStringAsFixed(4);
        final right = (biasPoint.longitude + 0.5).toStringAsFixed(4);
        final top = (biasPoint.latitude + 0.5).toStringAsFixed(4);
        final bottom = (biasPoint.latitude - 0.5).toStringAsFixed(4);
        params['viewbox'] = '$left,$top,$right,$bottom';
      }
      final uri = Uri.https('nominatim.openstreetmap.org', '/search', params);
      final res = await http.get(
        uri,
        headers: {'User-Agent': 'DeliveryNavigatorPro/4.3 (Android)'},
      ).timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return [];
      final list = jsonDecode(res.body) as List;
      return list.map((e) {
        final m = e as Map<String, dynamic>;
        final display = (m['display_name'] as String? ?? '').trim();
        final parts = display.split(',');
        final title = parts.isNotEmpty ? parts.first.trim() : display;
        final sub = parts.length > 1
            ? parts.skip(1).take(3).map((s) => s.trim()).join(', ')
            : '';
        return PlaceSearchHit(
          title: title,
          subtitle: sub,
          point: LatLng(
            double.parse(m['lat'] as String),
            double.parse(m['lon'] as String),
          ),
          source: 'OSM',
        );
      }).toList();
    } catch (_) {
      return [];
    }
  }

  static LatLng? _tryLatLng(String? latStr, String? lngStr) {
    if (latStr == null || lngStr == null) return null;
    final lat = double.tryParse(latStr.trim());
    final lng = double.tryParse(lngStr.trim());
    if (lat == null || lng == null) return null;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    return LatLng(lat, lng);
  }

  static bool _looksLikeCoords(String s) =>
      RegExp(r'^\s*-?\d{1,2}\.\d+\s*,\s*-?\d{1,3}\.\d+\s*$').hasMatch(s);

  static String _decodeSafe(String s) {
    try {
      return Uri.decodeComponent(s);
    } catch (_) {
      return s;
    }
  }

  static String _truncate(String s, int max) =>
      s.length <= max ? s : '${s.substring(0, max)}…';

  /// Parses multiple customer orders pasted at once (e.g. numbered "13. ...", "14) ...",
  /// "#15 ...", "จุดที่ 16 ...", blank-line separated blocks, or multi-line unnumbered orders).
  static List<ParsedBatchOrder> parseBatchOrders(String rawInput) {
    final norm = normalizeThaiDigits(rawInput.trim());
    if (norm.isEmpty) return [];

    final lines = norm.split(RegExp(r'\r?\n'));
    // Match lines starting with "13.", "13)", "13:", "13 -", "#13", "จุด 13", "จุดที่ 13"
    // while avoiding times like "16.00" or decimal coordinates like "13.75"
    final numberedHeader = RegExp(
      r'^\s*(?:#|จุด(?:ที่)?\s*)?(\d{1,3})\s*(?:\.(?!\d)|[):\-])\s*(.*)$',
    );

    final numberedBlocks = <(int, List<String>)>[];
    int? currentNum;
    List<String>? currentLines;

    for (final line in lines) {
      final m = numberedHeader.firstMatch(line);
      if (m != null) {
        final numVal = int.tryParse(m.group(1)!);
        if (numVal != null && numVal >= 1 && numVal <= 300) {
          if (currentNum != null && currentLines != null) {
            numberedBlocks.add((currentNum, currentLines));
          }
          currentNum = numVal;
          currentLines = [m.group(2)!.trim()];
          continue;
        }
      }
      if (currentLines != null) {
        currentLines.add(line);
      }
    }
    if (currentNum != null && currentLines != null) {
      numberedBlocks.add((currentNum, currentLines));
    }

    if (numberedBlocks.isNotEmpty) {
      return numberedBlocks
          .map((b) => _buildBatchOrder(b.$1, b.$2.join('\n')))
          .where((o) =>
              o.title.isNotEmpty || o.phone.isNotEmpty || o.codAmount > 0)
          .toList();
    }

    // Fallback 1: split by blank lines if multi-block
    final blankSplit = norm
        .split(RegExp(r'\r?\n\s*\r?\n'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (blankSplit.length >= 2) {
      return blankSplit.map((b) => _buildBatchOrder(null, b)).toList();
    }

    // Fallback 2: smart grouping of consecutive lines by phone/COD boundaries
    // so a 3-line customer block (name \n phone \n 200) stays together as 1 order.
    final nonEmpty =
        lines.map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    if (nonEmpty.isEmpty) return [];

    final grouped = <List<String>>[];
    var buf = <String>[];
    var bufHasPhone = false;
    var bufHasBarePrice = false;

    final barePriceRe = RegExp(r'^\s*[\d,]{2,6}\s*(?:บาท|บ\.|฿|\.-)?\s*$');

    for (final line in nonEmpty) {
      final lineHasPhone = _phoneRegex.hasMatch(line);
      final lineIsBarePrice = !lineHasPhone && barePriceRe.hasMatch(line);

      final startsNewOrder = buf.isNotEmpty &&
          ((bufHasPhone && lineHasPhone) ||
              (bufHasBarePrice && !lineHasPhone) ||
              (bufHasPhone && !lineIsBarePrice && !lineHasPhone));

      if (startsNewOrder) {
        grouped.add(buf);
        buf = <String>[];
        bufHasPhone = false;
        bufHasBarePrice = false;
      }

      buf.add(line);
      if (lineHasPhone) bufHasPhone = true;
      if (lineIsBarePrice) bufHasBarePrice = true;
    }
    if (buf.isNotEmpty) grouped.add(buf);

    return grouped
        .map((g) => _buildBatchOrder(null, g.join('\n')))
        .where(
            (o) => o.title.isNotEmpty || o.phone.isNotEmpty || o.codAmount > 0)
        .toList();
  }

  static ParsedBatchOrder _buildBatchOrder(int? orderNum, String blockText) {
    final phone = extractPhone(blockText);
    final cod = extractCod(blockText);
    final (timeType, timeStart, timeEnd) = extractTimeConstraint(blockText);

    // Clean phone, explicit COD tags, URLs, and standalone trailing price line
    var cleaned = blockText
        .replaceAll(_urlRegex, '')
        .replaceAll(_geoRegex, '')
        .replaceAll(_phoneRegex, '')
        .replaceAll(_codStripRegex, '')
        .replaceAll(_phoneLabelStripRegex, '');

    final rawLines = cleaned
        .split(RegExp(r'\r?\n'))
        .map((l) => l.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((l) => l.isNotEmpty)
        .toList();

    // Remove standalone bare price line at the end if matched
    if (cod > 0 && rawLines.isNotEmpty) {
      final intStr = cod.round().toString();
      final formatted = intStr.replaceAllMapped(
        RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
        (m) => '${m[1]},',
      );
      final last = rawLines.last;
      if (last == intStr || last == formatted) {
        rawLines.removeLast();
      } else {
        rawLines[rawLines.length - 1] = last
            .replaceFirst(
              RegExp(
                  '(?:^|\\s)(?:${RegExp.escape(formatted)}|${RegExp.escape(intStr)})\$'),
              '',
            )
            .trim();
        if (rawLines.last.isEmpty) rawLines.removeLast();
      }
    }

    final prefix = orderNum != null ? '$orderNum. ' : '';
    final fullAddress = rawLines.join(' ').trim();
    final firstLine = rawLines.isNotEmpty ? rawLines.first : '';
    final restNote =
        rawLines.length > 1 ? rawLines.skip(1).join(' • ').trim() : '';

    final baseTitle = firstLine.isNotEmpty
        ? _truncate(firstLine, 46)
        : (fullAddress.isNotEmpty ? _truncate(fullAddress, 46) : 'ออเดอร์');

    return ParsedBatchOrder(
      orderNumber: orderNum,
      title: '$prefix$baseTitle',
      address: '$prefix${fullAddress.isNotEmpty ? fullAddress : baseTitle}',
      note: restNote,
      phone: phone,
      codAmount: cod,
      timeConstraintType: timeType,
      timeWindowStart: timeStart,
      timeWindowEnd: timeEnd,
    );
  }
}
