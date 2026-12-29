import 'dart:convert';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import '../models/delivery_models.dart';

enum RouteSortMode {
  nearestFirst,
  shortestTotal,
  deadlineFirst,
}

class OptimizedRouteResult {
  OptimizedRouteResult({
    required this.orderedStops,
    required this.roadPolyline,
    required this.totalDistanceKm,
    required this.totalDurationMinutes,
    required this.usedRealRoads,
    this.sortMode = RouteSortMode.shortestTotal,
  });

  final List<DeliveryStop> orderedStops;
  final List<LatLng> roadPolyline;
  final double totalDistanceKm;
  final int totalDurationMinutes;
  final bool usedRealRoads;
  final RouteSortMode sortMode;
}

/// Real-road route optimizer using free OSRM public routing + offline Nearest-Neighbor / 2-Opt / Deadline solver.
/// Respects stop priorities (first / normal / last), locked prefix stops, and optional Depot return.
class RouteOptimizer {
  static RouteSortMode parseSortMode(String? raw) =>
      RouteSortMode.values.firstWhere(
        (m) => m.name == raw,
        orElse: () => RouteSortMode.nearestFirst,
      );

  static String sortModeLabel(RouteSortMode mode) => switch (mode) {
        RouteSortMode.nearestFirst => 'ใกล้ตัวเราที่สุดก่อน',
        RouteSortMode.shortestTotal => 'รวมระยะทางทั้งรอบสั้นสุด',
        RouteSortMode.deadlineFirst => 'เน้นส่งทันเวลาจำกัดก่อน',
      };

  static double haversineKm(LatLng a, LatLng b) {
    const r = 6371.0;
    final dLat = _deg2rad(b.latitude - a.latitude);
    final dLng = _deg2rad(b.longitude - a.longitude);
    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_deg2rad(a.latitude)) *
            math.cos(_deg2rad(b.latitude)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return r * 2 * math.atan2(math.sqrt(h), math.sqrt(1 - h));
  }

  static double _deg2rad(double deg) => deg * math.pi / 180.0;

  /// Returns the closest pinned stop to [origin], or null if none have coordinates.
  static DeliveryStop? findNearestStop(
    LatLng origin,
    Iterable<DeliveryStop> stops,
  ) {
    DeliveryStop? best;
    var bestKm = double.infinity;
    for (final s in stops) {
      final pt = s.point;
      if (pt == null) continue;
      final d = haversineKm(origin, pt);
      if (d < bestKm) {
        bestKm = d;
        best = s;
      }
    }
    return best;
  }

  /// Offline solver respecting First/Normal/Last priorities and [mode].
  static List<DeliveryStop> optimizeOffline({
    required LatLng origin,
    required List<DeliveryStop> stops,
    LatLng? depot,
    RouteSortMode mode = RouteSortMode.shortestTotal,
    DateTime? now,
  }) {
    final firstStops =
        stops.where((s) => s.priority == StopPriority.first).toList();
    final normalStops =
        stops.where((s) => s.priority == StopPriority.normal).toList();
    final lastStops =
        stops.where((s) => s.priority == StopPriority.last).toList();

    List<DeliveryStop> solve(
      LatLng start,
      List<DeliveryStop> segment,
      LatLng? endPoint,
    ) {
      return switch (mode) {
        RouteSortMode.nearestFirst => _solveNearestOnly(start, segment),
        RouteSortMode.shortestTotal => _solveSegment(start, segment, endPoint),
        RouteSortMode.deadlineFirst =>
          _solveDeadlineFirst(start, segment, now ?? DateTime.now()),
      };
    }

    final orderedFirst = solve(origin, firstStops, null);
    final midOrigin =
        orderedFirst.isNotEmpty ? orderedFirst.last.point! : origin;
    final endTarget = lastStops.isNotEmpty ? lastStops.first.point : depot;
    final orderedNormal = solve(midOrigin, normalStops, endTarget);
    final lastOrigin =
        orderedNormal.isNotEmpty ? orderedNormal.last.point! : midOrigin;
    final orderedLast = solve(lastOrigin, lastStops, depot);

    return [...orderedFirst, ...orderedNormal, ...orderedLast];
  }

  /// Strict Nearest-Neighbor starting from [start] without 2-Opt reversal.
  /// Guarantees the nearest stop to the rider is always placed first.
  static List<DeliveryStop> _solveNearestOnly(
    LatLng start,
    List<DeliveryStop> segment,
  ) {
    if (segment.length <= 1) return List<DeliveryStop>.from(segment);
    final remaining = List<DeliveryStop>.from(segment);
    final ordered = <DeliveryStop>[];
    var cursor = start;
    while (remaining.isNotEmpty) {
      remaining.sort((a, b) =>
          haversineKm(cursor, a.point!).compareTo(haversineKm(cursor, b.point!)));
      final next = remaining.removeAt(0);
      ordered.add(next);
      cursor = next.point!;
    }
    return ordered;
  }

  /// Prioritizes stops with active delivery deadlines (earliest deadline first,
  /// breaking ties by nearest distance), followed by untimed stops via Nearest
  /// Neighbor, and finally future-waiting ("after" / unopened window) stops.
  static List<DeliveryStop> _solveDeadlineFirst(
    LatLng start,
    List<DeliveryStop> segment,
    DateTime ref,
  ) {
    if (segment.length <= 1) return List<DeliveryStop>.from(segment);

    final deadlineStops = <(DateTime, DeliveryStop)>[];
    final regularStops = <DeliveryStop>[];
    final waitingStops = <(DateTime, DeliveryStop)>[];

    for (final s in segment) {
      if (!s.hasTimeLimit) {
        regularStops.add(s);
        continue;
      }
      final startDt = DeliveryStop.parseTimeToday(s.timeWindowStart, ref);
      final endDt = DeliveryStop.parseTimeToday(s.timeWindowEnd, ref);

      if (s.timeConstraintType == DeliveryTimeConstraintType.after) {
        if (startDt != null && startDt.difference(ref).inMinutes > 15) {
          waitingStops.add((startDt, s));
        } else {
          regularStops.add(s);
        }
        continue;
      }

      if (s.timeConstraintType == DeliveryTimeConstraintType.window &&
          startDt != null &&
          startDt.difference(ref).inMinutes > 20) {
        waitingStops.add((startDt, s));
        continue;
      }

      if (endDt != null) {
        deadlineStops.add((endDt, s));
      } else {
        regularStops.add(s);
      }
    }

    final ordered = <DeliveryStop>[];
    var cursor = start;

    // 1. Pick deadline stops grouped by earliest deadline (within 10-min bucket, nearest wins)
    final remainingDeadlines = List<(DateTime, DeliveryStop)>.from(deadlineStops);
    while (remainingDeadlines.isNotEmpty) {
      remainingDeadlines.sort((a, b) {
        final timeDiff = a.$1.difference(b.$1).inMinutes;
        if (timeDiff.abs() > 10) return timeDiff.compareTo(0);
        return haversineKm(cursor, a.$2.point!)
            .compareTo(haversineKm(cursor, b.$2.point!));
      });
      final picked = remainingDeadlines.removeAt(0).$2;
      ordered.add(picked);
      cursor = picked.point!;
    }

    // 2. Untimed / ready stops by strict nearest neighbor from cursor
    if (regularStops.isNotEmpty) {
      final regOrdered = _solveNearestOnly(cursor, regularStops);
      ordered.addAll(regOrdered);
      cursor = regOrdered.last.point!;
    }

    // 3. Future waiting stops sorted by earliest opening time, tie-broken by distance
    final remainingWaiting = List<(DateTime, DeliveryStop)>.from(waitingStops);
    while (remainingWaiting.isNotEmpty) {
      remainingWaiting.sort((a, b) {
        final timeDiff = a.$1.difference(b.$1).inMinutes;
        if (timeDiff.abs() > 10) return timeDiff.compareTo(0);
        return haversineKm(cursor, a.$2.point!)
            .compareTo(haversineKm(cursor, b.$2.point!));
      });
      final picked = remainingWaiting.removeAt(0).$2;
      ordered.add(picked);
      cursor = picked.point!;
    }

    return ordered;
  }

  static List<DeliveryStop> _solveSegment(
    LatLng start,
    List<DeliveryStop> segment,
    LatLng? endPoint,
  ) {
    if (segment.length <= 1) return List<DeliveryStop>.from(segment);

    // 1. Nearest Neighbor
    final ordered = _solveNearestOnly(start, segment);

    // 2. 2-Opt Local Search
    double segDist(List<DeliveryStop> list) {
      var sum = haversineKm(start, list.first.point!);
      for (var i = 0; i < list.length - 1; i++) {
        sum += haversineKm(list[i].point!, list[i + 1].point!);
      }
      if (endPoint != null) {
        sum += haversineKm(list.last.point!, endPoint);
      }
      return sum;
    }

    var improved = true;
    var iter = 0;
    while (improved && iter < 50) {
      improved = false;
      iter++;
      var bestDist = segDist(ordered);
      for (var i = 0; i < ordered.length - 1; i++) {
        for (var k = i + 1; k < ordered.length; k++) {
          final cand = <DeliveryStop>[
            ...ordered.sublist(0, i),
            ...ordered.sublist(i, k + 1).reversed,
            ...ordered.sublist(k + 1),
          ];
          final d = segDist(cand);
          if (d + 0.001 < bestDist) {
            ordered
              ..clear()
              ..addAll(cand);
            bestDist = d;
            improved = true;
          }
        }
      }
    }
    return ordered;
  }

  /// Full optimization: honors [mode] (nearestFirst, shortestTotal, deadlineFirst),
  /// locked prefix stops, and fetches real road polyline & per-stop ETAs via OSRM Route.
  static Future<OptimizedRouteResult> optimizeWithRealRoads({
    required LatLng origin,
    required List<DeliveryStop> activeStops,
    LatLng? depot,
    bool returnToDepot = false,
    String vehicle = 'motorcycle',
    RouteSortMode mode = RouteSortMode.shortestTotal,
    DateTime? now,
  }) async {
    if (activeStops.isEmpty) {
      return OptimizedRouteResult(
        orderedStops: [],
        roadPolyline: [],
        totalDistanceKm: 0,
        totalDurationMinutes: 0,
        usedRealRoads: false,
        sortMode: mode,
      );
    }

    final effectiveDepot = returnToDepot ? depot : null;

    // Preserve contiguous locked prefix stops at the front of the queue
    final lockedPrefix = <DeliveryStop>[];
    final toOptimize = <DeliveryStop>[];
    var prefixBroken = false;
    for (final stop in activeStops) {
      if (!prefixBroken && stop.lockedOrder) {
        lockedPrefix.add(stop);
      } else {
        prefixBroken = true;
        toOptimize.add(stop);
      }
    }

    final segmentOrigin =
        lockedPrefix.isNotEmpty ? lockedPrefix.last.point! : origin;
    final hasPriority =
        toOptimize.any((s) => s.priority != StopPriority.normal);

    // Step 1: Decide order for unlocked tail according to selected mode
    List<DeliveryStop> tailOrdered = optimizeOffline(
      origin: segmentOrigin,
      stops: toOptimize,
      depot: effectiveDepot,
      mode: mode,
      now: now,
    );

    if (mode == RouteSortMode.shortestTotal &&
        !hasPriority &&
        toOptimize.length >= 2 &&
        toOptimize.length <= 40) {
      final osrmOrdered = await _tryOsrmTripOrder(
        origin: segmentOrigin,
        stops: toOptimize,
        depot: effectiveDepot,
      );
      if (osrmOrdered != null && osrmOrdered.length == toOptimize.length) {
        tailOrdered = osrmOrdered;
      }
    }

    final ordered = [...lockedPrefix, ...tailOrdered];

    // Step 2: Fetch real road polyline & leg distances/durations via OSRM Route
    final routeData = await fetchRoadGeometry(
      origin: origin,
      orderedStops: ordered,
      depot: effectiveDepot,
      vehicle: vehicle,
      sortMode: mode,
    );

    if (routeData != null) {
      return routeData;
    }

    // Fallback: straight-line distances & estimated minutes (avg 24-30 km/h city)
    final polyline = <LatLng>[origin];
    var totalKm = 0.0;
    var cumMin = 0;
    var prev = origin;
    final speedKmPerMin = (vehicle == 'car' ? 24.0 : 30.0) / 60.0;

    for (final stop in ordered) {
      final d = haversineKm(prev, stop.point!);
      totalKm += d;
      cumMin += math.max(2, (d / speedKmPerMin).round());
      stop.legDistanceKm = d;
      stop.etaMinutes = cumMin;
      polyline.add(stop.point!);
      prev = stop.point!;
    }
    if (effectiveDepot != null) {
      final d = haversineKm(prev, effectiveDepot);
      totalKm += d;
      cumMin += math.max(2, (d / speedKmPerMin).round());
      polyline.add(effectiveDepot);
    }

    return OptimizedRouteResult(
      orderedStops: ordered,
      roadPolyline: polyline,
      totalDistanceKm: totalKm,
      totalDurationMinutes: cumMin,
      usedRealRoads: false,
      sortMode: mode,
    );
  }

  static Future<List<DeliveryStop>?> _tryOsrmTripOrder({
    required LatLng origin,
    required List<DeliveryStop> stops,
    LatLng? depot,
  }) async {
    try {
      final coords = <String>[
        '${origin.longitude},${origin.latitude}',
        ...stops.map((s) => '${s.lng},${s.lat}'),
        if (depot != null) '${depot.longitude},${depot.latitude}',
      ];

      final params = <String, String>{
        'source': 'first',
        'roundtrip': 'false',
        'overview': 'false',
        if (depot != null) 'destination': 'last',
      };

      final uri = Uri.https(
        'router.project-osrm.org',
        '/trip/v1/driving/${coords.join(';')}',
        params,
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return null;

      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (body['code'] != 'Ok') return null;

      final waypoints = body['waypoints'] as List;
      // Map each original stop index (1..stops.length) to its waypoint_index
      final indexed = <(int, DeliveryStop)>[];
      for (var i = 0; i < stops.length; i++) {
        final wp = waypoints[i + 1] as Map<String, dynamic>;
        final orderPos = (wp['waypoint_index'] as num).toInt();
        indexed.add((orderPos, stops[i]));
      }
      indexed.sort((a, b) => a.$1.compareTo(b.$1));
      return indexed.map((e) => e.$2).toList();
    } catch (_) {
      return null;
    }
  }

  static Future<OptimizedRouteResult?> fetchRoadGeometry({
    required LatLng origin,
    required List<DeliveryStop> orderedStops,
    LatLng? depot,
    String vehicle = 'motorcycle',
    RouteSortMode sortMode = RouteSortMode.shortestTotal,
  }) async {
    if (orderedStops.isEmpty || orderedStops.length > 60) return null;
    try {
      final coords = <String>[
        '${origin.longitude},${origin.latitude}',
        ...orderedStops.map((s) => '${s.lng},${s.lat}'),
        if (depot != null) '${depot.longitude},${depot.latitude}',
      ];

      final uri = Uri.https(
        'router.project-osrm.org',
        '/route/v1/driving/${coords.join(';')}',
        {
          'overview': 'full',
          'geometries': 'geojson',
          'steps': 'false',
        },
      );
      final res = await http.get(uri).timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return null;

      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (body['code'] != 'Ok') return null;
      final routes = body['routes'] as List;
      if (routes.isEmpty) return null;

      final route = routes.first as Map<String, dynamic>;
      final totalKm = ((route['distance'] as num).toDouble()) / 1000.0;
      final speedFactor = vehicle == 'motorcycle' ? 0.85 : 1.0;
      final totalMin =
          (((route['duration'] as num).toDouble() * speedFactor) / 60.0)
              .round();

      final legs = route['legs'] as List;
      var cumSeconds = 0.0;
      for (var i = 0; i < orderedStops.length && i < legs.length; i++) {
        final leg = legs[i] as Map<String, dynamic>;
        final legKm = ((leg['distance'] as num).toDouble()) / 1000.0;
        final legSec = (leg['duration'] as num).toDouble() * speedFactor;
        cumSeconds += legSec;
        orderedStops[i].legDistanceKm = legKm;
        orderedStops[i].etaMinutes = math.max(1, (cumSeconds / 60.0).round());
      }

      final geomCoords =
          ((route['geometry'] as Map<String, dynamic>)['coordinates'] as List);
      final polyline = geomCoords.map((pair) {
        final p = pair as List;
        return LatLng((p[1] as num).toDouble(), (p[0] as num).toDouble());
      }).toList();

      return OptimizedRouteResult(
        orderedStops: orderedStops,
        roadPolyline: polyline,
        totalDistanceKm: totalKm,
        totalDurationMinutes: math.max(1, totalMin),
        usedRealRoads: true,
        sortMode: sortMode,
      );
    } catch (_) {
      return null;
    }
  }
}
