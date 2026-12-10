import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'models/delivery_models.dart';
import 'screens/history_tab.dart';
import 'services/intent_bridge.dart';
import 'services/link_parser.dart';
import 'services/route_optimizer.dart';
import 'services/storage_service.dart';
import 'theme/app_theme.dart';
import 'widgets/batch_order_sheet.dart';
import 'widgets/stop_editor_sheet.dart';

export 'models/delivery_models.dart';

void main() => runApp(const DeliveryNavigatorApp());

class DeliveryNavigatorApp extends StatefulWidget {
  const DeliveryNavigatorApp({super.key});

  @override
  State<DeliveryNavigatorApp> createState() => _DeliveryNavigatorAppState();
}

class _DeliveryNavigatorAppState extends State<DeliveryNavigatorApp> {
  ThemeMode _themeMode = ThemeMode.system;

  void _setThemeMode(ThemeMode mode) => setState(() => _themeMode = mode);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Delivery Navigator',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      home: DeliveryHomePage(
        themeMode: _themeMode,
        onThemeModeChanged: _setThemeMode,
      ),
    );
  }
}

class DeliveryHomePage extends StatefulWidget {
  const DeliveryHomePage({
    super.key,
    required this.themeMode,
    required this.onThemeModeChanged,
  });

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  @override
  State<DeliveryHomePage> createState() => _DeliveryHomePageState();
}

enum _PickTarget { none, newStop, editDraft, depot, moveStop }

class _DeliveryHomePageState extends State<DeliveryHomePage> {
  final MapController _mapController = MapController();
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _depotCtrl = TextEditingController();

  final List<DeliveryStop> _stops = [];
  final List<DeliveryRound> _history = [];
  List<LatLng> _roadPolyline = [];
  List<PlaceSearchHit> _searchHits = [];

  LatLng? _currentLoc;
  LatLng? _depot;
  bool _returnToDepot = false;
  String _vehicle = 'motorcycle';
  int _tab = 0;

  bool _busy = false;
  String _busyText = '';
  bool _usedRealRoads = false;
  double _totalDistKm = 0;
  int _totalDurationMin = 0;

  String _filter = 'all'; // all | pending | delivered | issue
  _PickTarget _pickTarget = _PickTarget.none;
  DeliveryStop? _pendingDraftStop;
  bool _pendingDraftIsEditing = false;
  DeliveryStop? _movingStop;

  StreamSubscription<Position>? _gpsSub;
  double _headingDegrees = 0;
  bool _autoFollowGps = false;
  bool _satelliteMode = false;
  String? _approachingStopId;
  final Set<String> _announcedArrivalIds = {};

  @override
  void initState() {
    super.initState();
    _initApp();
  }

  Future<void> _initApp() async {
    await _restore();
    IntentBridge.listen(_handleIncomingExternalText);
    await _captureCurrentLocation(silent: true);
    _startLiveGpsStream();
  }

  @override
  void dispose() {
    _gpsSub?.cancel();
    _mapController.dispose();
    _searchCtrl.dispose();
    _depotCtrl.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Persistence
  // ---------------------------------------------------------------------------

  Future<void> _restore() async {
    final loaded = await StorageService.load();
    if (loaded == null || !mounted) return;
    widget.onThemeModeChanged(loaded.themeMode);
    setState(() {
      _stops
        ..clear()
        ..addAll(loaded.stops);
      _history
        ..clear()
        ..addAll(loaded.history);
      _vehicle = loaded.vehicle;
      _returnToDepot = loaded.returnToDepot;
      _currentLoc = loaded.start;
      _depot = loaded.depot;
      _depotCtrl.text = loaded.depotAddress;
    });
    _recomputeFallbackSummary();
  }

  Future<void> _persist() async {
    await StorageService.save(
      PersistedAppState(
        stops: _stops,
        history: _history,
        vehicle: _vehicle,
        returnToDepot: _returnToDepot,
        depotAddress: _depotCtrl.text.trim(),
        themeMode: widget.themeMode,
        start: _currentLoc,
        depot: _depot,
      ),
    );
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  String _formatMoney(double v) {
    final whole = v.round().toString();
    return whole.replaceAllMapped(
      RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
      (m) => '${m[1]},',
    );
  }

  // ---------------------------------------------------------------------------
  // Incoming Facebook / Messenger / Clipboard Links
  // ---------------------------------------------------------------------------

  Future<void> _handleIncomingExternalText(String rawText) async {
    if (!mounted) return;
    setState(() {
      _tab = 0;
      _busy = true;
      _busyText = 'กำลังแกะพิกัดและข้อมูลลูกค้า...';
    });

    try {
      final lines = rawText
          .split(RegExp(r'[\n\r]+'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();

      // If multiple separate links/coords pasted at once -> batch add
      final urlMatches = RegExp(r'https?://', caseSensitive: false)
          .allMatches(rawText)
          .length;
      if (lines.length >= 2 && urlMatches >= 2) {
        var added = 0;
        for (final line in lines) {
          if (_stops.length >= 200) break;
          final parsed = await LinkParser.parseAsync(line);
          if (parsed.point != null) {
            _stops.add(
              DeliveryStop(
                id: 'st_${DateTime.now().microsecondsSinceEpoch}_$added',
                customerName: parsed.name,
                address: parsed.address,
                phone: parsed.phone,
                codAmount: parsed.codAmount,
                hasCustomerInfo: parsed.phone.isNotEmpty ||
                    parsed.codAmount > 0 ||
                    parsed.note.isNotEmpty,
                note: parsed.note,
                lat: parsed.point!.latitude,
                lng: parsed.point!.longitude,
              ),
            );
            added++;
          }
        }
        if (mounted) {
          setState(() {
            _busy = false;
            _busyText = '';
          });
        }
        _recomputeFallbackSummary();
        await _persist();
        _fitAllPoints();
        _toast('เพิ่มพิกัดอัตโนมัติ $added จุดแล้ว');
        return;
      }

      // Single pin / chat message -> auto-save immediately if coords found (continuous workflow)
      final parsed = await LinkParser.parseAsync(rawText);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyText = '';
      });

      final draft = DeliveryStop(
        id: 'st_${DateTime.now().microsecondsSinceEpoch}',
        customerName: parsed.name,
        address: parsed.address,
        phone: parsed.phone,
        codAmount: parsed.codAmount,
        hasCustomerInfo: parsed.phone.isNotEmpty ||
            parsed.codAmount > 0 ||
            parsed.note.isNotEmpty,
        note: parsed.note,
        lat: parsed.point?.latitude,
        lng: parsed.point?.longitude,
      );

      if (draft.point != null) {
        if (_stops.length >= 200) {
          _toast('รอบนี้ครบ 200 จุดแล้ว');
          return;
        }
        if (await _maybeMergeDuplicate(draft, maxMeters: 35.0)) {
          return;
        }
        setState(() {
          _stops.add(draft);
          _roadPolyline = [];
        });
        _recomputeFallbackSummary();
        await _persist();
        _moveMap(draft.point!, 15);
        _showQuickAddedSnack(draft, _stops.length);
      } else {
        _toast('ไม่พบพิกัดในข้อความ สามารถแตะเลือกบนแผนที่ได้ครับ');
        await _openStopEditor(initial: draft, isEditing: false);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = '';
        });
      }
      _toast('แกะข้อมูลไม่สำเร็จ กรุณาลองอีกครั้ง');
    }
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      _toast('ไม่พบข้อความในคลิปบอร์ด — เปิดหน้าเพิ่มจุดให้ครับ');
      await _openStopEditor();
      return;
    }
    await _handleIncomingExternalText(text);
  }

  // ---------------------------------------------------------------------------
  // GPS & Map Helpers
  // ---------------------------------------------------------------------------

  void _moveMap(LatLng pt, double zoom) {
    try {
      _mapController.move(pt, zoom);
    } catch (_) {}
  }

  void _fitAllPoints() {
    final pts = <LatLng>[
      if (_currentLoc != null) _currentLoc!,
      if (_depot != null && _returnToDepot) _depot!,
      ..._stops.where((s) => s.point != null).map((s) => s.point!),
    ];
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      _moveMap(pts.first, 15);
      return;
    }
    try {
      final bounds = LatLngBounds.fromPoints(pts);
      _mapController.fitCamera(
        CameraFit.bounds(
          bounds: bounds,
          padding: const EdgeInsets.fromLTRB(48, 130, 48, 330),
        ),
      );
    } catch (_) {}
  }

  Future<void> _captureCurrentLocation({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _busy = true;
        _busyText = 'กำลังจับตำแหน่ง GPS...';
      });
    }
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (!silent) _toast('กรุณาเปิด GPS ของโทรศัพท์');
        return;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied && !silent) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (!silent) _toast('ยังไม่ได้อนุญาตให้เข้าถึงตำแหน่ง GPS');
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 8),
        ),
      );
      if (!mounted) return;
      setState(() => _currentLoc = LatLng(pos.latitude, pos.longitude));
      await _persist();
      if (!silent) {
        _moveMap(_currentLoc!, 15);
        _toast('อัปเดตตำแหน่งปัจจุบันแล้ว');
      }
    } catch (_) {
      if (!silent) _toast('ไม่สามารถจับตำแหน่ง GPS ได้ในขณะนี้');
    } finally {
      if (!silent && mounted) {
        setState(() {
          _busy = false;
          _busyText = '';
        });
      }
    }
  }

  Future<void> _startLiveGpsStream() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return;
      final perm = await Geolocator.checkPermission();
      if (perm != LocationPermission.always &&
          perm != LocationPermission.whileInUse) {
        return;
      }
      await _gpsSub?.cancel();
      _gpsSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 8,
        ),
      ).listen((pos) {
        if (!mounted) return;
        final pt = LatLng(pos.latitude, pos.longitude);
        final next = _nextPendingStop;
        String? approaching;
        var shouldVibrate = false;

        if (next != null && next.point != null) {
          final distM = RouteOptimizer.haversineKm(pt, next.point!) * 1000.0;
          if (distM <= 100.0) {
            approaching = next.id;
            if (!_announcedArrivalIds.contains(next.id)) {
              _announcedArrivalIds.add(next.id);
              shouldVibrate = true;
            }
          }
        }

        setState(() {
          _currentLoc = pt;
          if (pos.heading.isFinite && pos.heading >= 0) {
            _headingDegrees = pos.heading;
          }
          _approachingStopId = approaching;
        });

        if (_autoFollowGps) {
          _moveMap(pt, 15.5);
        }
        if (shouldVibrate && next != null) {
          HapticFeedback.heavyImpact();
          _toast('ใกล้ถึงจุดส่ง "${next.displayTitle}" (<100 ม.) แล้วครับ');
        }
      }, onError: (_) {});
    } catch (_) {}
  }

  bool _isUnpairedPin(DeliveryStop s) {
    return s.status == StopStatus.pending &&
        !s.hasCustomerInfo &&
        s.phone.trim().isEmpty &&
        s.codAmount == 0;
  }

  DeliveryStop? _findDuplicateStop({
    required LatLng? point,
    String phone = '',
    double maxMeters = 35.0,
    String? excludeId,
  }) {
    final normPhone = phone.replaceAll(RegExp(r'\D'), '');
    for (final s in _stops) {
      if (excludeId != null && s.id == excludeId) continue;
      if (s.status == StopStatus.delivered || s.status == StopStatus.failed) {
        continue;
      }
      final sPhone = s.phone.replaceAll(RegExp(r'\D'), '');
      if (normPhone.length >= 9 && sPhone == normPhone) {
        return s;
      }
      if (point != null && s.point != null) {
        final dMeters = RouteOptimizer.haversineKm(point, s.point!) * 1000.0;
        if (dMeters <= maxMeters) return s;
      }
    }
    return null;
  }

  Future<bool> _maybeMergeDuplicate(
    DeliveryStop incoming, {
    double maxMeters = 35.0,
  }) async {
    final dup = _findDuplicateStop(
      point: incoming.point,
      phone: incoming.phone,
      maxMeters: maxMeters,
    );
    if (dup == null || !mounted) return false;

    final distText = (incoming.point != null && dup.point != null)
        ? ' (ห่าง ${(RouteOptimizer.haversineKm(incoming.point!, dup.point!) * 1000).round()} ม.)'
        : '';

    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('พบจุดส่งใกล้กัน / ซ้ำกัน!'),
        content: Text(
          'ตำแหน่งหรือเบอร์โทรซ้ำกับ "${dup.displayTitle}"$distText\n\n'
          'ต้องการรวมกล่องเข้าจุดเดิม (+${incoming.parcelCount} ชิ้น${incoming.codAmount > 0 ? ' และบวก COD' : ''}) หรือเพิ่มแยกเป็นอีกจุดครับ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'separate'),
            child: const Text('เพิ่มแยกจุด'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'merge'),
            child: const Text('รวมกล่องเข้าจุดเดิม'),
          ),
        ],
      ),
    );
    if (choice == 'merge' && mounted) {
      setState(() {
        dup.parcelCount += incoming.parcelCount;
        dup.codAmount += incoming.codAmount;
        if (incoming.note.trim().isNotEmpty &&
            !dup.note.contains(incoming.note.trim())) {
          dup.note = [dup.note, incoming.note.trim()]
              .where((e) => e.isNotEmpty)
              .join(' • ');
        }
      });
      await _persist();
      _toast(
          'รวมกล่องเข้า "${dup.displayTitle}" แล้ว (รวม ${dup.parcelCount} ชิ้น)');
      return true;
    }
    return false;
  }

  Future<void> _searchPlaces() async {
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) {
      setState(() => _searchHits = []);
      return;
    }
    setState(() {
      _busy = true;
      _busyText = 'กำลังค้นหาสถานที่...';
    });
    final hits = await LinkParser.searchPlaces(q);
    if (!mounted) return;
    setState(() {
      _searchHits = hits;
      _busy = false;
      _busyText = '';
    });
    if (hits.isEmpty) {
      _toast('ไม่พบสถานที่ "$q" ลองพิมพ์ให้สั้นลงครับ');
    }
  }

  void _showQuickAddedSnack(DeliveryStop stop, int stopNumber,
      {bool showUndo = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('ปักหมุดจุดที่ $stopNumber: ${stop.displayTitle}'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
          action: showUndo
              ? SnackBarAction(
                  label: 'เลิกทำ',
                  onPressed: () {
                    setState(() {
                      _stops.removeWhere((s) => s.id == stop.id);
                      _roadPolyline = [];
                    });
                    _recomputeFallbackSummary();
                    _persist();
                  },
                )
              : SnackBarAction(
                  label: 'แก้ไข',
                  onPressed: () =>
                      _openStopEditor(initial: stop, isEditing: true),
                ),
        ),
      );
  }

  Future<void> _fillAddressInBackground(DeliveryStop stop) async {
    final pt = stop.point;
    if (pt == null) return;
    try {
      final marks = await placemarkFromCoordinates(
        pt.latitude,
        pt.longitude,
      ).timeout(const Duration(seconds: 5));
      if (marks.isEmpty || !mounted) return;
      final m = marks.first;
      final parts = <String?>[
        m.street,
        m.subLocality,
        m.locality,
        m.administrativeArea,
      ]
          .whereType<String>()
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList();
      if (parts.isEmpty) return;
      // Only update if user hasn't already edited the name/address manually
      if (stop.customerName.startsWith('จุดที่ ') ||
          stop.address.startsWith('พิกัด ')) {
        setState(() {
          stop.address = parts.join(' ');
          if (stop.customerName.startsWith('จุดที่ ')) {
            stop.customerName = parts.join(' ');
          }
        });
        await _persist();
      }
    } catch (_) {}
  }

  Future<void> _onMapTap(LatLng point) async {
    if (_searchHits.isNotEmpty) {
      setState(() => _searchHits = []);
    }
    if (_pickTarget == _PickTarget.none) return;

    final target = _pickTarget;

    if (target == _PickTarget.depot) {
      setState(() {
        _pickTarget = _PickTarget.none;
        _depot = point;
        _returnToDepot = true;
        _depotCtrl.text =
            'Depot (${point.latitude.toStringAsFixed(4)}, ${point.longitude.toStringAsFixed(4)})';
      });
      await _persist();
      _toast('บันทึกตำแหน่ง Depot จากแผนที่แล้ว');
      return;
    }

    if (target == _PickTarget.moveStop && _movingStop != null) {
      final s = _movingStop!;
      setState(() {
        s.lat = point.latitude;
        s.lng = point.longitude;
        _movingStop = null;
        _pickTarget = _PickTarget.none;
        _roadPolyline = [];
      });
      _recomputeFallbackSummary();
      await _persist();
      _toast('ย้ายตำแหน่งหมุด "${s.displayTitle}" เรียบร้อยแล้ว');
      return;
    }

    if (target == _PickTarget.editDraft && _pendingDraftStop != null) {
      setState(() => _pickTarget = _PickTarget.none);
      final updated = _pendingDraftStop!.copyWith(
        lat: point.latitude,
        lng: point.longitude,
      );
      final wasEditing = _pendingDraftIsEditing;
      _pendingDraftStop = null;
      await _openStopEditor(initial: updated, isEditing: wasEditing);
      return;
    }

    // Continuous rapid pinning: drop pin immediately & stay in pin mode!
    if (_stops.length >= 200) {
      setState(() => _pickTarget = _PickTarget.none);
      _toast('รอบนี้ครบ 200 จุดแล้ว');
      return;
    }

    final nextNum = _stops.length + 1;
    final coordLabel =
        'พิกัด ${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}';
    final stop = DeliveryStop(
      id: 'st_${DateTime.now().microsecondsSinceEpoch}',
      customerName: 'จุดที่ $nextNum',
      address: coordLabel,
      lat: point.latitude,
      lng: point.longitude,
    );

    if (await _maybeMergeDuplicate(stop, maxMeters: 20.0)) {
      return;
    }

    setState(() {
      _stops.add(stop);
      _roadPolyline = [];
    });
    _recomputeFallbackSummary();
    await _persist();
    _showQuickAddedSnack(stop, nextNum, showUndo: true);
    _fillAddressInBackground(stop);
  }

  // ---------------------------------------------------------------------------
  // Stop CRUD & Route Optimization
  // ---------------------------------------------------------------------------

  Future<void> _openBatchOrderSheet() async {
    if (_stops.isEmpty) {
      _toast('กรุณามาร์กจุดบนแผนที่ก่อน แล้วค่อยวางหลายออเดอร์ครับ');
      return;
    }
    final mapped = await showModalBottomSheet<Map<int, ParsedBatchOrder>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => BatchOrderSheet(stops: _stops),
    );
    if (mapped == null || mapped.isEmpty || !mounted) return;

    setState(() {
      for (final entry in mapped.entries) {
        final idx = entry.key;
        final order = entry.value;
        if (idx >= 0 && idx < _stops.length) {
          final s = _stops[idx];
          s.customerName = order.title;
          s.address = order.address;
          if (order.phone.isNotEmpty) s.phone = order.phone;
          s.codAmount = order.codAmount;
          if (order.note.isNotEmpty) s.note = order.note;
          s.hasCustomerInfo = true;
        }
      }
    });
    await _persist();
    _toast('อัปเดตข้อมูลลูกค้าลงหมุด ${mapped.length} จุดเรียบร้อยแล้ว!');
  }

  Future<void> _openStopEditor({
    DeliveryStop? initial,
    bool isEditing = false,
  }) async {
    final result = await showModalBottomSheet<StopEditorResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => StopEditorSheet(
        initialStop: initial,
        isEditing: isEditing,
      ),
    );
    if (result == null || !mounted) return;

    if (result.requestMapPick) {
      setState(() {
        _pendingDraftStop = result.draftStop;
        _pendingDraftIsEditing = isEditing;
        _pickTarget = _PickTarget.editDraft;
        _tab = 0;
      });
      _toast('แตะตำแหน่งบนแผนที่เพื่อเลือกพิกัดได้เลยครับ');
      return;
    }

    if (result.deleted && initial != null) {
      setState(() {
        _stops.removeWhere((s) => s.id == initial.id);
        _roadPolyline = [];
      });
      _recomputeFallbackSummary();
      await _persist();
      _toast('ลบจุดส่งแล้ว');
      return;
    }

    if (result.stop != null) {
      result.stop!.hasCustomerInfo = true;
      setState(() {
        if (isEditing) {
          final idx = _stops.indexWhere((s) => s.id == result.stop!.id);
          if (idx != -1) _stops[idx] = result.stop!;
        } else {
          _stops.add(result.stop!);
        }
        _roadPolyline = [];
      });
      _recomputeFallbackSummary();
      await _persist();
      if (result.stop!.point != null) {
        _moveMap(result.stop!.point!, 14.5);
      }
      _toast(isEditing ? 'อัปเดตจุดส่งแล้ว' : 'เพิ่มจุด "${result.stop!.displayTitle}" แล้ว');
    }
  }

  void _recomputeFallbackSummary() {
    final active = _stops
        .where((s) =>
            s.status != StopStatus.delivered &&
            s.status != StopStatus.failed &&
            s.point != null)
        .toList();
    if (active.isEmpty) {
      _totalDistKm = 0;
      _totalDurationMin = 0;
      return;
    }
    var dist = 0.0;
    var prev = _currentLoc ?? active.first.point!;
    for (final s in active) {
      final d = RouteOptimizer.haversineKm(prev, s.point!);
      dist += d;
      s.legDistanceKm ??= d;
      prev = s.point!;
    }
    if (_returnToDepot && _depot != null) {
      dist += RouteOptimizer.haversineKm(prev, _depot!);
    }
    _totalDistKm = dist;
    _totalDurationMin = (dist / (_vehicle == 'car' ? 24.0 : 30.0) * 60).round();
  }

  Future<void> _optimizeRoute() async {
    final active = _stops
        .where((s) =>
            s.status == StopStatus.pending || s.status == StopStatus.deferred)
        .toList();
    final finished = _stops
        .where((s) =>
            s.status == StopStatus.delivered || s.status == StopStatus.failed)
        .toList();

    if (active.isEmpty) {
      _toast('ไม่มีจุดที่รอจัดส่งครับ');
      return;
    }
    final missingPin = active.where((s) => s.point == null).length;
    if (missingPin > 0) {
      _toast('ยังมี $missingPin จุดที่ไม่มีพิกัด กรุณาแตะแก้ไขเพื่อปักหมุดก่อน');
      return;
    }

    setState(() {
      _busy = true;
      _busyText = 'กำลังคำนวณเส้นทางถนนจริง...';
    });

    if (_currentLoc == null) {
      await _captureCurrentLocation(silent: true);
    }
    final origin = _currentLoc ?? active.first.point!;

    final result = await RouteOptimizer.optimizeWithRealRoads(
      origin: origin,
      activeStops: active,
      depot: _depot,
      returnToDepot: _returnToDepot,
      vehicle: _vehicle,
    );

    if (!mounted) return;
    setState(() {
      _stops
        ..clear()
        ..addAll(result.orderedStops)
        ..addAll(finished);
      _roadPolyline = result.roadPolyline;
      _totalDistKm = result.totalDistanceKm;
      _totalDurationMin = result.totalDurationMinutes;
      _usedRealRoads = result.usedRealRoads;
      _busy = false;
      _busyText = '';
    });

    await _persist();
    _fitAllPoints();
    _toast(
      result.usedRealRoads
          ? 'เรียงเส้นทางตามถนนจริงแล้ว (${result.totalDistanceKm.toStringAsFixed(1)} กม. • ~${result.totalDurationMinutes} นาที)'
          : 'เรียงลำดับใกล้สุดแล้ว (โหมดออฟไลน์ 2-Opt)',
    );
  }

  // ---------------------------------------------------------------------------
  // Navigation, Phone & Status Actions
  // ---------------------------------------------------------------------------

  Future<void> _navigateSingle(DeliveryStop? stop) async {
    final dest = stop?.point ?? (stop == null ? _depot : null);
    if (dest == null) {
      _toast('จุดหมายนี้ยังไม่มีพิกัด');
      return;
    }
    final mode = _vehicle == 'car' ? 'driving' : 'two-wheeler';
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&destination=${dest.latitude},${dest.longitude}'
      '&travelmode=$mode'
      '${_currentLoc != null ? '&origin=${_currentLoc!.latitude},${_currentLoc!.longitude}' : ''}',
    );
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _toast('ไม่สามารถเปิด Google Maps ได้');
    }
  }

  Future<void> _navigateMultiStop() async {
    final pending = _stops
        .where((s) =>
            (s.status == StopStatus.pending ||
                s.status == StopStatus.deferred) &&
            s.point != null)
        .toList();
    if (pending.isEmpty) {
      _toast('ไม่มีจุดที่รอจัดส่งครับ');
      return;
    }

    final batch = pending.take(10).toList();
    if (pending.length > 10) {
      _toast('ส่ง 10 จุดแรกเข้า Google Maps (ข้อจำกัดสูงสุดของ Maps)');
    }

    final mode = _vehicle == 'car' ? 'driving' : 'two-wheeler';
    final dest = batch.last.point!;
    final waypoints = batch.length > 1
        ? batch
            .take(batch.length - 1)
            .map((s) => '${s.lat},${s.lng}')
            .join('|')
        : '';

    final params = <String, String>{
      'api': '1',
      'travelmode': mode,
      'destination': '${dest.latitude},${dest.longitude}',
      if (_currentLoc != null)
        'origin': '${_currentLoc!.latitude},${_currentLoc!.longitude}',
      if (waypoints.isNotEmpty) 'waypoints': waypoints,
    };
    final uri = Uri.https('www.google.com', '/maps/dir/', params);
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _toast('ไม่สามารถเปิด Google Maps ได้');
    }
  }

  Future<void> _callPhone(String phone) async {
    final clean = phone.replaceAll(RegExp(r'[^\d+]'), '');
    if (clean.isEmpty) return;
    final uri = Uri(scheme: 'tel', path: clean);
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _markDelivered(DeliveryStop stop, {bool withPhoto = false}) async {
    var chosenPayment = stop.codAmount > 0
        ? (stop.paymentMethod == PaymentMethod.none
            ? PaymentMethod.cash
            : stop.paymentMethod)
        : PaymentMethod.none;

    if (stop.codAmount > 0 && mounted) {
      final picked = await showDialog<PaymentMethod>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('เก็บยอด COD ฿${_formatMoney(stop.codAmount)}'),
          content: Text('ลูกค้า "${stop.displayTitle}" ชำระแบบใดครับ?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('ยกเลิก'),
            ),
            FilledButton.tonalIcon(
              onPressed: () => Navigator.pop(ctx, PaymentMethod.transfer),
              icon: const Icon(Icons.qr_code_2),
              label: const Text('โอนเงิน'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, PaymentMethod.cash),
              icon: const Icon(Icons.payments_outlined),
              label: const Text('เงินสด'),
            ),
          ],
        ),
      );
      if (picked == null) return;
      chosenPayment = picked;
    }

    if (withPhoto) {
      try {
        final img = await ImagePicker().pickImage(
          source: ImageSource.camera,
          imageQuality: 75,
          maxWidth: 1280,
        );
        if (img != null) stop.photoPath = img.path;
      } catch (_) {}
    }

    final prevStatus = stop.status;
    final prevCompletedAt = stop.completedAt;
    final prevPayment = stop.paymentMethod;

    setState(() {
      stop.status = StopStatus.delivered;
      stop.paymentMethod = chosenPayment;
      stop.completedAt = DateTime.now();
      if (_approachingStopId == stop.id) _approachingStopId = null;
    });
    _recomputeFallbackSummary();
    await _persist();

    if (!mounted) return;
    final next = _nextPendingStop;
    final msg = next == null
        ? 'ส่งครบทุกจุดแล้ว! กดปิดรอบเพื่อบันทึกบัญชีได้เลย'
        : 'ส่ง "${stop.displayTitle}" สำเร็จ • จุดถัดไป: ${next.displayTitle}';

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 5),
          action: SnackBarAction(
            label: 'เลิกทำ',
            onPressed: () async {
              setState(() {
                stop.status = prevStatus;
                stop.completedAt = prevCompletedAt;
                stop.paymentMethod = prevPayment;
              });
              _recomputeFallbackSummary();
              await _persist();
            },
          ),
        ),
      );
  }

  Future<void> _askFailReason(DeliveryStop stop) async {
    const reasons = [
      'ติดต่อไม่ได้ / ไม่รับสาย',
      'ลูกค้าไม่อยู่บ้าน',
      'เลื่อนวันรับสินค้า',
      'ที่อยู่ไม่ถูกต้อง',
      'ปฏิเสธรับสินค้า',
    ];
    final chosen = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'เลือกเหตุผลที่ส่งไม่สำเร็จ',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
            ...reasons.map(
              (r) => ListTile(
                leading: const Icon(Icons.error_outline, color: Colors.red),
                title: Text(r),
                onTap: () => Navigator.pop(ctx, r),
              ),
            ),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    setState(() {
      stop.status = StopStatus.failed;
      stop.note = stop.note.isEmpty ? chosen : '${stop.note} • $chosen';
    });
    _recomputeFallbackSummary();
    await _persist();
    _toast('บันทึกส่งไม่สำเร็จ: $chosen');
  }

  Future<void> _showStopMenu(DeliveryStop stop) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              title: Text(
                stop.displayTitle,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: Text(
                [
                  if (stop.phone.isNotEmpty) 'โทร: ${stop.phone}',
                  if (stop.codAmount > 0) 'COD: ฿${_formatMoney(stop.codAmount)}',
                  if (stop.note.isNotEmpty) stop.note,
                ].join(' • '),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.edit_outlined, color: Colors.amber),
              title: const Text('เพิ่มรายละเอียด / แก้ไขข้อมูล (ชื่อ-เบอร์-COD)'),
              onTap: () {
                Navigator.pop(ctx);
                _openStopEditor(initial: stop, isEditing: true);
              },
            ),
            ListTile(
              leading: const Icon(Icons.open_with, color: Colors.purple),
              title: const Text('ย้ายตำแหน่งหมุดนี้บนแผนที่'),
              onTap: () {
                Navigator.pop(ctx);
                setState(() {
                  _movingStop = stop;
                  _pickTarget = _PickTarget.moveStop;
                  _tab = 0;
                });
                _toast(
                    'แตะตำแหน่งใหม่บนแผนที่เพื่อย้ายหมุด "${stop.displayTitle}"');
              },
            ),
            ListTile(
              leading: const Icon(Icons.navigation, color: Colors.blue),
              title: const Text('นำทางไปจุดนี้ (Google Maps)'),
              onTap: () {
                Navigator.pop(ctx);
                _navigateSingle(stop);
              },
            ),
            if (stop.phone.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.phone, color: Colors.green),
                title: Text('โทรหาลูกค้า (${stop.phone})'),
                onTap: () {
                  Navigator.pop(ctx);
                  _callPhone(stop.phone);
                },
              ),
            ListTile(
              leading: const Icon(Icons.check_circle, color: Colors.green),
              title: const Text('ส่งสำเร็จแล้ว'),
              onTap: () {
                Navigator.pop(ctx);
                _markDelivered(stop);
              },
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt, color: Colors.teal),
              title: const Text('ถ่ายรูปหลักฐาน + ส่งสำเร็จ (POD)'),
              onTap: () {
                Navigator.pop(ctx);
                _markDelivered(stop, withPhoto: true);
              },
            ),
            ListTile(
              leading: const Icon(Icons.pause_circle, color: Colors.orange),
              title: const Text('พักไว้ / เลื่อนส่ง'),
              onTap: () async {
                Navigator.pop(ctx);
                setState(() => stop.status = StopStatus.deferred);
                await _persist();
              },
            ),
            ListTile(
              leading: const Icon(Icons.cancel, color: Colors.red),
              title: const Text('ส่งไม่สำเร็จ / โทรไม่ติด'),
              onTap: () {
                Navigator.pop(ctx);
                _askFailReason(stop);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _finishRound() async {
    if (_stops.isEmpty) return;
    final fuelCtrl = TextEditingController();
    final extraCtrl = TextEditingController();

    final cashTotal = _stops
        .where((s) =>
            s.status == StopStatus.delivered &&
            (s.paymentMethod == PaymentMethod.cash ||
                (s.paymentMethod == PaymentMethod.none && s.codAmount > 0)))
        .fold<double>(0, (sum, s) => sum + s.codAmount);
    final transferTotal = _stops
        .where((s) =>
            s.status == StopStatus.delivered &&
            s.paymentMethod == PaymentMethod.transfer)
        .fold<double>(0, (sum, s) => sum + s.codAmount);

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('ปิดรอบวิ่ง & บันทึกบัญชี?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'ส่งสำเร็จ $_deliveredCount/${_stops.length} จุด\n'
                '💵 เงินสด: ฿${_formatMoney(cashTotal)}\n'
                '📱 เงินโอน: ฿${_formatMoney(transferTotal)}\n'
                '💰 รวม COD: ฿${_formatMoney(_codCollected)}',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: fuelCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'ค่าน้ำมันรอบนี้ (บาท - ไม่บังคับ)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: extraCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'ค่าใช้จ่ายอื่น / ทางด่วน (บาท)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('ยกเลิก'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('ปิดรอบเลย'),
          ),
        ],
      ),
    );
    final fuelCost = double.tryParse(fuelCtrl.text.replaceAll(',', '')) ?? 0;
    final extraExpense = double.tryParse(extraCtrl.text.replaceAll(',', '')) ?? 0;
    fuelCtrl.dispose();
    extraCtrl.dispose();
    if (ok != true) return;

    final round = DeliveryRound(
      id: 'rd_${DateTime.now().millisecondsSinceEpoch}',
      finishedAt: DateTime.now(),
      stops: _stops.map((s) => s.copyWith()).toList(),
      totalDistanceKm: _totalDistKm,
      fuelCost: fuelCost,
      extraExpense: extraExpense,
    );
    setState(() {
      _history.insert(0, round);
      _stops.clear();
      _roadPolyline = [];
      _totalDistKm = 0;
      _totalDurationMin = 0;
      _approachingStopId = null;
      _announcedArrivalIds.clear();
      _tab = 1;
    });
    await _persist();
    _toast('บันทึกประวัติรอบวิ่งเรียบร้อยแล้ว');
  }

  // ---------------------------------------------------------------------------
  // Computed getters
  // ---------------------------------------------------------------------------

  DeliveryStop? get _nextPendingStop {
    for (final s in _stops) {
      if (s.status == StopStatus.pending) return s;
    }
    for (final s in _stops) {
      if (s.status == StopStatus.deferred) return s;
    }
    return null;
  }

  int get _deliveredCount =>
      _stops.where((s) => s.status == StopStatus.delivered).length;
  double get _codTotal => _stops.fold(0, (sum, s) => sum + s.codAmount);
  double get _codCollected => _stops
      .where((s) => s.status == StopStatus.delivered)
      .fold(0, (sum, s) => sum + s.codAmount);

  List<DeliveryStop> get _filteredStops {
    return switch (_filter) {
      'pending' => _stops.where((s) => s.status == StopStatus.pending).toList(),
      'delivered' =>
        _stops.where((s) => s.status == StopStatus.delivered).toList(),
      'issue' => _stops
          .where((s) =>
              s.status == StopStatus.failed || s.status == StopStatus.deferred)
          .toList(),
      _ => _stops,
    };
  }

  Color _statusColor(StopStatus s) => switch (s) {
        StopStatus.pending => AppTheme.primaryPurple,
        StopStatus.delivered => AppTheme.successEmerald,
        StopStatus.deferred => AppTheme.codAmber,
        StopStatus.failed => AppTheme.urgentRose,
      };

  String _statusLabel(StopStatus s) => switch (s) {
        StopStatus.pending => 'รอส่ง',
        StopStatus.delivered => 'ส่งแล้ว',
        StopStatus.deferred => 'พักไว้',
        StopStatus.failed => 'ไม่สำเร็จ',
      };

  // ---------------------------------------------------------------------------
  // Map Layers
  // ---------------------------------------------------------------------------

  List<Marker> _buildMarkers() {
    final markers = <Marker>[];
    if (_currentLoc != null) {
      markers.add(
        Marker(
          point: _currentLoc!,
          width: 38,
          height: 38,
          child: Transform.rotate(
            angle: _headingDegrees * math.pi / 180.0,
            child: Container(
              decoration: BoxDecoration(
                color: Colors.teal,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2.5),
                boxShadow: const [
                  BoxShadow(color: Colors.black38, blurRadius: 6),
                ],
              ),
              child: const Icon(
                Icons.navigation,
                color: Colors.white,
                size: 20,
              ),
            ),
          ),
        ),
      );
    }
    if (_depot != null && _returnToDepot) {
      markers.add(
        Marker(
          point: _depot!,
          width: 36,
          height: 36,
          child: const Icon(Icons.flag_circle, color: Colors.teal, size: 34),
        ),
      );
    }
    for (var i = 0; i < _stops.length; i++) {
      final stop = _stops[i];
      if (stop.point == null) continue;
      final unpaired = _isUnpairedPin(stop);
      markers.add(
        Marker(
          point: stop.point!,
          width: unpaired ? 40 : 36,
          height: unpaired ? 40 : 36,
          child: GestureDetector(
            onTap: () => _showStopMenu(stop),
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _statusColor(stop.status),
                shape: BoxShape.circle,
                border: Border.all(
                  color: unpaired ? Colors.amberAccent : Colors.white,
                  width: unpaired ? 3.8 : 2.5,
                ),
                boxShadow: unpaired
                    ? const [
                        BoxShadow(
                          color: Colors.amber,
                          blurRadius: 8,
                          spreadRadius: 1.5,
                        ),
                      ]
                    : const [
                        BoxShadow(color: Colors.black38, blurRadius: 5),
                      ],
              ),
              child: Text(
                '${i + 1}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ),
      );
    }
    return markers;
  }

  List<Polyline> _buildPolylines() {
    if (_roadPolyline.length >= 2) {
      return [
        Polyline(
          points: _roadPolyline,
          color: _usedRealRoads
              ? AppTheme.brightPurple
              : AppTheme.primaryPurple.withAlpha(200),
          strokeWidth: 5.0,
        ),
      ];
    }
    final pts = <LatLng>[
      if (_currentLoc != null) _currentLoc!,
      ..._stops
          .where((s) =>
              (s.status == StopStatus.pending ||
                  s.status == StopStatus.deferred) &&
              s.point != null)
          .map((s) => s.point!),
      if (_returnToDepot && _depot != null) _depot!,
    ];
    if (pts.length < 2) return [];
    return [
      Polyline(
        points: pts,
        color: AppTheme.brightPurple.withAlpha(155),
        strokeWidth: 3.5,
      ),
    ];
  }

  // ---------------------------------------------------------------------------
  // Build UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          _buildMapAndQueueTab(),
          HistoryTab(
            history: _history,
            onReopenUnfinished: (round) {
              final pending = round.stops
                  .where((s) => s.status != StopStatus.delivered)
                  .map((s) => s.copyWith(
                        id: 'st_${DateTime.now().microsecondsSinceEpoch}_${s.id}',
                        status: StopStatus.pending,
                      ))
                  .toList();
              setState(() {
                _stops.addAll(pending);
                _tab = 0;
              });
              _recomputeFallbackSummary();
              _persist();
              _toast('ดึง ${pending.length} จุดค้างส่งกลับมาในรอบใหม่แล้ว');
            },
            onUpdateExpenses: (roundId, fuelCost, extraExpense) {
              setState(() {
                final idx = _history.indexWhere((r) => r.id == roundId);
                if (idx != -1) {
                  _history[idx].fuelCost = fuelCost;
                  _history[idx].extraExpense = extraExpense;
                }
              });
              _persist();
              _toast('อัปเดตค่าน้ำมัน/ค่าใช้จ่ายแล้ว');
            },
            onDeleteRound: (id) {
              setState(() => _history.removeWhere((r) => r.id == id));
              _persist();
            },
            onClearAll: () {
              setState(() => _history.clear());
              _persist();
            },
          ),
          _buildSettingsTab(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (v) => setState(() => _tab = v),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.map_outlined),
            selectedIcon: const Icon(Icons.map),
            label: 'รอบส่ง (${_stops.length})',
          ),
          NavigationDestination(
            icon: const Icon(Icons.history_outlined),
            selectedIcon: const Icon(Icons.history),
            label: 'ประวัติ/COD',
          ),
          const NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'ตั้งค่า',
          ),
        ],
      ),
    );
  }

  Widget _buildMapAndQueueTab() {
    final cs = Theme.of(context).colorScheme;
    final nextStop = _nextPendingStop;

    return Stack(
      children: [
        // 1. Fullscreen OpenStreetMap
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: _currentLoc ?? const LatLng(13.7563, 100.5018),
            initialZoom: 12,
            onTap: (_, pt) => _onMapTap(pt),
          ),
          children: [
            TileLayer(
              key: ValueKey(_satelliteMode),
              urlTemplate: _satelliteMode
                  ? 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'
                  : 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.example.delivery_navigator',
            ),
            PolylineLayer(polylines: _buildPolylines()),
            MarkerLayer(markers: _buildMarkers()),
          ],
        ),

        // 2. Top Search + Paste FB Bar
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Material(
                  elevation: 6,
                  shadowColor: AppTheme.primaryPurple.withAlpha(45),
                  borderRadius: BorderRadius.circular(20),
                  color: cs.surface,
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: AppTheme.primaryPurple.withAlpha(35),
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        const SizedBox(width: 12),
                        const Icon(
                          Icons.search_rounded,
                          size: 21,
                          color: AppTheme.primaryPurple,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _searchCtrl,
                            textInputAction: TextInputAction.search,
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (_) => _searchPlaces(),
                            decoration: const InputDecoration(
                              hintText: 'ค้นหาสถานที่ในไทย...',
                              filled: false,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              isDense: true,
                            ),
                          ),
                        ),
                        if (_searchCtrl.text.isNotEmpty)
                          IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _searchHits = []);
                            },
                          ),
                        IconButton(
                          icon: const Icon(Icons.search_rounded),
                          tooltip: 'ค้นหา',
                          onPressed: _searchPlaces,
                        ),
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: AppTheme.primaryPurple,
                              foregroundColor: Colors.white,
                              minimumSize: const Size(0, 38),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            onPressed: _pasteFromClipboard,
                            icon: const Icon(Icons.content_paste_go, size: 16),
                            label: const Text('วาง FB'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                if (_searchHits.isNotEmpty)
                  Card(
                    margin: const EdgeInsets.only(top: 6),
                    elevation: 6,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 220),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: _searchHits.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final h = _searchHits[i];
                          return ListTile(
                            dense: true,
                            leading: const Icon(Icons.place_outlined),
                            title: Text(h.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(h.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                            onTap: () async {
                              if (_stops.length >= 200) {
                                _toast('รอบนี้ครบ 200 จุดแล้ว');
                                return;
                              }
                              final stop = DeliveryStop(
                                id: 'st_${DateTime.now().microsecondsSinceEpoch}',
                                customerName: h.title,
                                address: '${h.title} ${h.subtitle}'.trim(),
                                lat: h.point.latitude,
                                lng: h.point.longitude,
                              );
                              setState(() => _searchHits = []);
                              _searchCtrl.clear();
                              if (await _maybeMergeDuplicate(stop,
                                  maxMeters: 35.0)) {
                                _moveMap(h.point, 15.5);
                                return;
                              }
                              setState(() {
                                _stops.add(stop);
                                _roadPolyline = [];
                              });
                              _recomputeFallbackSummary();
                              await _persist();
                              _moveMap(h.point, 15.5);
                              _showQuickAddedSnack(stop, _stops.length);
                            },
                          );
                        },
                      ),
                    ),
                  ),

                if (_pickTarget != _PickTarget.none)
                  Container(
                    margin: const EdgeInsets.only(top: 8),
                    decoration: BoxDecoration(
                      gradient: AppTheme.purpleGradient,
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: AppTheme.primaryPurple.withAlpha(80),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    child: Row(
                      children: [
                        const Icon(Icons.touch_app, color: Colors.white),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _pickTarget == _PickTarget.depot
                                ? 'แตะแผนที่เพื่อตั้งจุด Depot'
                                : _pickTarget == _PickTarget.moveStop
                                    ? 'แตะแผนที่เพื่อย้ายหมุด "${_movingStop?.displayTitle ?? ''}"'
                                    : _pickTarget == _PickTarget.editDraft
                                        ? 'แตะแผนที่เพื่อเลือกพิกัดใหม่'
                                        : 'โหมดปักหมุดต่อเนื่อง (${_stops.length} จุด) — แตะเพิ่มได้เรื่อยๆ',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: AppTheme.primaryPurple,
                            minimumSize: const Size(0, 34),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                          ),
                          onPressed: () => setState(() {
                            _pickTarget = _PickTarget.none;
                            _movingStop = null;
                          }),
                          child: Text(
                            _pickTarget == _PickTarget.newStop
                                ? 'เสร็จ'
                                : 'ยกเลิก',
                          ),
                        ),
                      ],
                    ),
                  ),

                if (_approachingStopId != null &&
                    nextStop != null &&
                    _approachingStopId == nextStop.id)
                  Card(
                    margin: const EdgeInsets.only(top: 6),
                    color: AppTheme.successEmerald,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: Row(
                        children: [
                          const Icon(Icons.notifications_active,
                              color: Colors.white, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'ใกล้ถึงจุดส่ง "${nextStop.displayTitle}" (<100 ม.)',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                if (_pickTarget == _PickTarget.none &&
                    _stops.any(_isUnpairedPin))
                  Card(
                    margin: const EdgeInsets.only(top: 6),
                    color: const Color(0xFFFFFBEB),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(color: AppTheme.codAmber.withAlpha(140)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      child: Row(
                        children: [
                          Icon(Icons.info_outline,
                              color: Colors.amber.shade900, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'หมุดเปล่าที่ยังไม่ได้ใส่ข้อมูล ${_stops.where(_isUnpairedPin).length} จุด',
                              style: TextStyle(
                                color: Colors.amber.shade900,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: AppTheme.codAmber,
                              foregroundColor: Colors.black87,
                              minimumSize: const Size(0, 34),
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                            ),
                            onPressed: _openBatchOrderSheet,
                            child: const Text('วางชุดจับคู่'),
                          ),
                        ],
                      ),
                    ),
                  ),

                if (_busy)
                  Card(
                    margin: const EdgeInsets.only(top: 8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: Row(
                        children: [
                          const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 10),
                          Expanded(child: Text(_busyText)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),

        // 3. Floating Map Controls (Right Side)
        Positioned(
          right: 12,
          top: 138,
          child: Column(
            children: [
              FloatingActionButton.small(
                heroTag: 'pick_pin',
                tooltip: 'แตะแผนที่เพื่อปักหมุด',
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                backgroundColor: _pickTarget == _PickTarget.newStop
                    ? AppTheme.primaryPurple
                    : cs.surface,
                foregroundColor: _pickTarget == _PickTarget.newStop
                    ? Colors.white
                    : cs.onSurface,
                onPressed: () => setState(() {
                  _pickTarget = _pickTarget == _PickTarget.newStop
                      ? _PickTarget.none
                      : _PickTarget.newStop;
                }),
                child: const Icon(Icons.add_location_alt),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'fit_all',
                tooltip: 'ซูมให้เห็นทุกจุด',
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                backgroundColor: cs.surface,
                foregroundColor: cs.onSurface,
                onPressed: _fitAllPoints,
                child: const Icon(Icons.fit_screen),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'toggle_sat',
                tooltip: _satelliteMode
                    ? 'สลับเป็นแผนที่ถนน'
                    : 'สลับเป็นภาพดาวเทียม',
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                backgroundColor:
                    _satelliteMode ? AppTheme.brightPurple : cs.surface,
                foregroundColor: _satelliteMode ? Colors.white : cs.onSurface,
                onPressed: () =>
                    setState(() => _satelliteMode = !_satelliteMode),
                child: Icon(_satelliteMode ? Icons.map : Icons.satellite_alt),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'my_gps',
                tooltip: _autoFollowGps
                    ? 'กำลังตาม GPS อัตโนมัติ (แตะเพื่อปิด)'
                    : 'ตำแหน่งปัจจุบัน & ตามรถ',
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                backgroundColor:
                    _autoFollowGps ? AppTheme.successEmerald : cs.surface,
                foregroundColor: _autoFollowGps ? Colors.white : cs.onSurface,
                onPressed: () async {
                  setState(() => _autoFollowGps = !_autoFollowGps);
                  await _captureCurrentLocation(silent: false);
                  _startLiveGpsStream();
                },
                child: const Icon(Icons.my_location),
              ),
            ],
          ),
        ),

        // 4. Draggable Bottom Queue Sheet (Modern Grab / LINE MAN Style)
        DraggableScrollableSheet(
          initialChildSize: 0.46,
          minChildSize: 0.22,
          maxChildSize: 0.88,
          builder: (ctx, scrollCtrl) {
            final visibleStops = _filteredStops;
            return Container(
              decoration: BoxDecoration(
                color: cs.surface,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(26)),
                boxShadow: [
                  BoxShadow(
                    color: AppTheme.primaryPurple.withAlpha(38),
                    blurRadius: 20,
                    offset: const Offset(0, -4),
                  ),
                ],
              ),
              child: CustomScrollView(
                controller: scrollCtrl,
                slivers: [
                  // Drag handle + Summary + Action Bar + Next Stop Hero
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Center(
                            child: Container(
                              width: 44,
                              height: 4.5,
                              decoration: BoxDecoration(
                                color: AppTheme.primaryPurple.withAlpha(65),
                                borderRadius: BorderRadius.circular(99),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),

                          // Compact Modern Stats Strip
                          Row(
                            children: [
                              _miniStat(
                                'ส่งแล้ว',
                                '$_deliveredCount/${_stops.length}',
                                AppTheme.primaryPurple.withAlpha(24),
                                Icons.check_circle_outline,
                                AppTheme.primaryPurple,
                              ),
                              const SizedBox(width: 6),
                              _miniStat(
                                'เก็บ COD',
                                '฿${_formatMoney(_codCollected)}/${_formatMoney(_codTotal)}',
                                AppTheme.codAmber.withAlpha(32),
                                Icons.payments_outlined,
                                Colors.amber.shade800,
                              ),
                              const SizedBox(width: 6),
                              _miniStat(
                                'ระยะ/เวลา',
                                '${_totalDistKm.toStringAsFixed(1)}กม • ${_totalDurationMin}น.',
                                AppTheme.successEmerald.withAlpha(26),
                                Icons.route_outlined,
                                AppTheme.successEmerald,
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),

                          // Quick 4-Action Row
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: AppTheme.primaryPurple,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 10, horizontal: 6),
                                  ),
                                  onPressed: _busy ? null : _optimizeRoute,
                                  icon: const Icon(Icons.auto_awesome, size: 17),
                                  label: const Text('เรียงถนนจริง',
                                      style: TextStyle(fontSize: 12)),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: FilledButton.tonalIcon(
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 10, horizontal: 6),
                                  ),
                                  onPressed: _navigateMultiStop,
                                  icon: const Icon(Icons.alt_route, size: 17),
                                  label: const Text('ไป Maps',
                                      style: TextStyle(fontSize: 12)),
                                ),
                              ),
                              const SizedBox(width: 6),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 10, horizontal: 10),
                                ),
                                onPressed: _openBatchOrderSheet,
                                icon: const Icon(Icons.playlist_add_check,
                                    size: 18),
                                label: const Text('วางชุด',
                                    style: TextStyle(fontSize: 12)),
                              ),
                              const SizedBox(width: 6),
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 10, horizontal: 10),
                                  minimumSize: const Size(44, 46),
                                ),
                                onPressed: () => _openStopEditor(),
                                child: const Icon(Icons.add, size: 20),
                              ),
                            ],
                          ),

                          // Modern Grab/LINE MAN Style Next Stop Hero Card
                          if (nextStop != null) ...[
                            const SizedBox(height: 12),
                            Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: AppTheme.primaryPurple.withAlpha(65),
                                  width: 1.2,
                                ),
                                color: cs.surface,
                                boxShadow: [
                                  BoxShadow(
                                    color: AppTheme.primaryPurple.withAlpha(28),
                                    blurRadius: 12,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    decoration: const BoxDecoration(
                                      gradient: AppTheme.purpleGradient,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 8),
                                    child: Row(
                                      children: [
                                        const Icon(Icons.bolt,
                                            size: 16, color: Colors.amberAccent),
                                        const SizedBox(width: 5),
                                        const Text(
                                          'จุดส่งถัดไป',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w800,
                                            color: Colors.white,
                                          ),
                                        ),
                                        const Spacer(),
                                        if (nextStop.etaMinutes != null)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: Colors.white.withAlpha(42),
                                              borderRadius:
                                                  BorderRadius.circular(99),
                                            ),
                                            child: Text(
                                              '~${nextStop.etaMinutes} นาที',
                                              style: const TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w700,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ),
                                        if (nextStop.codAmount > 0) ...[
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: AppTheme.codAmber,
                                              borderRadius:
                                                  BorderRadius.circular(99),
                                            ),
                                            child: Text(
                                              'COD ฿${_formatMoney(nextStop.codAmount)}',
                                              style: const TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w900,
                                                color: Colors.black87,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        12, 10, 12, 12),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          nextStop.displayTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 16.5,
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                        if (nextStop.note.isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            nextStop.note,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 12.5,
                                              color: Colors.grey,
                                            ),
                                          ),
                                        ],
                                        const SizedBox(height: 10),
                                        Row(
                                          children: [
                                            Expanded(
                                              flex: 3,
                                              child: FilledButton.icon(
                                                style: FilledButton.styleFrom(
                                                  backgroundColor:
                                                      AppTheme.primaryPurple,
                                                  foregroundColor: Colors.white,
                                                ),
                                                onPressed: () =>
                                                    _navigateSingle(nextStop),
                                                icon: const Icon(
                                                    Icons.navigation,
                                                    size: 17),
                                                label: const Text('นำทาง'),
                                              ),
                                            ),
                                            if (nextStop.phone.isNotEmpty) ...[
                                              const SizedBox(width: 6),
                                              FilledButton.tonal(
                                                style: FilledButton.styleFrom(
                                                  minimumSize:
                                                      const Size(46, 46),
                                                  padding: EdgeInsets.zero,
                                                ),
                                                onPressed: () =>
                                                    _callPhone(nextStop.phone),
                                                child: const Icon(Icons.phone,
                                                    size: 20),
                                              ),
                                            ],
                                            const SizedBox(width: 6),
                                            Expanded(
                                              flex: 3,
                                              child: FilledButton.icon(
                                                style: FilledButton.styleFrom(
                                                  backgroundColor:
                                                      AppTheme.successEmerald,
                                                  foregroundColor: Colors.white,
                                                ),
                                                onPressed: () =>
                                                    _markDelivered(nextStop),
                                                icon: const Icon(
                                                    Icons.check_circle,
                                                    size: 17),
                                                label: const Text('ส่งแล้ว'),
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            IconButton.filledTonal(
                                              tooltip:
                                                  'ถ่ายรูปหลักฐาน + ส่งแล้ว',
                                              onPressed: () => _markDelivered(
                                                  nextStop,
                                                  withPhoto: true),
                                              icon: const Icon(
                                                  Icons.camera_alt_outlined,
                                                  size: 20),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],

                          // Filter Chips
                          if (_stops.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  _filterChip('all', 'ทั้งหมด (${_stops.length})'),
                                  const SizedBox(width: 6),
                                  _filterChip(
                                    'pending',
                                    'รอส่ง (${_stops.where((s) => s.status == StopStatus.pending).length})',
                                  ),
                                  const SizedBox(width: 6),
                                  _filterChip(
                                      'delivered', 'ส่งแล้ว ($_deliveredCount)'),
                                  const SizedBox(width: 6),
                                  _filterChip(
                                    'issue',
                                    'พัก/ปัญหา (${_stops.where((s) => s.status == StopStatus.failed || s.status == StopStatus.deferred).length})',
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                  // Empty State or Reorderable Stop List
                  if (_stops.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          children: [
                            const Icon(Icons.add_location_alt_outlined,
                                size: 48, color: Colors.grey),
                            const SizedBox(height: 8),
                            const Text(
                              'ยังไม่มีจุดส่งในรอบนี้',
                              style: TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'กดลิงก์/หมุดพิกัดจาก Facebook หรือ Messenger แล้วเลือกเปิดด้วยแอปนี้\nหรือคัดลอกข้อความแล้วกดปุ่ม "วาง FB" ด้านบนครับ',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Colors.grey, fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (_filter == 'all')
                    SliverReorderableList(
                      itemCount: _stops.length,
                      onReorder: (oldIdx, newIdx) {
                        setState(() {
                          if (newIdx > oldIdx) newIdx -= 1;
                          final item = _stops.removeAt(oldIdx);
                          _stops.insert(newIdx, item);
                          _roadPolyline = [];
                        });
                        _recomputeFallbackSummary();
                        _persist();
                      },
                      itemBuilder: (ctx, idx) =>
                          _buildStopTile(_stops[idx], idx, reorderable: true),
                    )
                  else
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (ctx, idx) {
                          final stop = visibleStops[idx];
                          final realIdx = _stops.indexOf(stop);
                          return _buildStopTile(stop, realIdx,
                              reorderable: false);
                        },
                        childCount: visibleStops.length,
                      ),
                    ),

                  // Finish Round Footer
                  if (_stops.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                          onPressed: _finishRound,
                          icon: const Icon(Icons.flag_outlined),
                          label: const Text('ปิดรอบวิ่ง & บันทึกประวัติยอด COD'),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _miniStat(
    String label,
    String value,
    Color bg,
    IconData icon,
    Color iconColor,
  ) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: iconColor.withAlpha(45)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 13, color: iconColor),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 10.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterChip(String key, String label) {
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: _filter == key,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() => _filter = key),
    );
  }

  Widget _buildStopTile(DeliveryStop stop, int index,
      {required bool reorderable}) {
    final priorityBadge = switch (stop.priority) {
      StopPriority.first => '⚡ ด่วน ',
      StopPriority.last => '🏁 ท้ายสุด ',
      StopPriority.normal => '',
    };
    final payStr = stop.status == StopStatus.delivered && stop.codAmount > 0
        ? (stop.paymentMethod == PaymentMethod.transfer ? ' (โอน)' : ' (สด)')
        : '';
    final subtitleParts = <String>[
      _statusLabel(stop.status),
      if (_isUnpairedPin(stop)) '⚠️ ยังไม่ใส่ข้อมูล',
      if (stop.parcelCount > 1) '${stop.parcelCount} ชิ้น',
      if (stop.legDistanceKm != null)
        '${stop.legDistanceKm!.toStringAsFixed(1)} กม.',
      if (stop.etaMinutes != null && stop.status == StopStatus.pending)
        '~${stop.etaMinutes} น.',
      if (stop.codAmount > 0) 'COD ฿${_formatMoney(stop.codAmount)}$payStr',
      if (stop.phone.isNotEmpty) stop.phone,
    ];

    final unpaired = _isUnpairedPin(stop);
    return Container(
      key: ValueKey(stop.id),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Card(
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: unpaired
                ? AppTheme.codAmber.withAlpha(170)
                : Colors.black.withAlpha(12),
            width: unpaired ? 1.4 : 1,
          ),
        ),
        child: ListTile(
          contentPadding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          leading: Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _statusColor(stop.status),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '${index + 1}',
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: 14,
              ),
            ),
          ),
          title: Text(
            '$priorityBadge${stop.displayTitle}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              decoration: stop.status == StopStatus.delivered
                  ? TextDecoration.lineThrough
                  : null,
            ),
          ),
          subtitle: Text(
            '${subtitleParts.join(' • ')}${stop.note.isNotEmpty ? '\n${stop.note}' : ''}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12),
          ),
          onTap: () => _showStopMenu(stop),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (stop.status == StopStatus.pending ||
                  stop.status == StopStatus.deferred)
                IconButton(
                  icon: Icon(
                    stop.lockedOrder ? Icons.lock : Icons.lock_open_outlined,
                    size: 18,
                    color:
                        stop.lockedOrder ? Colors.amber.shade700 : Colors.grey,
                  ),
                  tooltip:
                      stop.lockedOrder ? 'ปลดล็อกลำดับ' : 'ล็อกลำดับไม่ให้จัดใหม่',
                  visualDensity: VisualDensity.compact,
                  onPressed: () async {
                    setState(() => stop.lockedOrder = !stop.lockedOrder);
                    await _persist();
                  },
                ),
              IconButton(
                icon: const Icon(Icons.edit_outlined, size: 19),
                tooltip: 'เพิ่มรายละเอียด / แก้ไข',
                visualDensity: VisualDensity.compact,
                onPressed: () =>
                    _openStopEditor(initial: stop, isEditing: true),
              ),
              IconButton(
                icon: const Icon(Icons.navigation_outlined, size: 20),
                tooltip: 'นำทาง',
                visualDensity: VisualDensity.compact,
                onPressed: () => _navigateSingle(stop),
              ),
              if (reorderable)
                ReorderableDragStartListener(
                  index: index,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: Icon(Icons.drag_handle, color: Colors.grey),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsTab() {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ตั้งค่า & คู่มือ'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppTheme.softPurple,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      _vehicle == 'car'
                          ? Icons.directions_car
                          : Icons.two_wheeler,
                      color: AppTheme.primaryPurple,
                    ),
                  ),
                  title: const Text('ยานพาหนะสำหรับ Google Maps',
                      style: TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(
                      _vehicle == 'car' ? 'รถยนต์ (Driving)' : 'มอเตอร์ไซค์ (Two-wheeler)'),
                  trailing: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'motorcycle', label: Text('มอไซค์')),
                      ButtonSegment(value: 'car', label: Text('รถยนต์')),
                    ],
                    selected: {_vehicle},
                    onSelectionChanged: (v) {
                      setState(() => _vehicle = v.first);
                      _persist();
                    },
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppTheme.softPurple,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.brightness_6_outlined,
                      color: AppTheme.primaryPurple,
                    ),
                  ),
                  title: const Text('ธีมหน้าจอ',
                      style: TextStyle(fontWeight: FontWeight.w700)),
                  trailing: SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(value: ThemeMode.system, label: Text('ออโต้')),
                      ButtonSegment(value: ThemeMode.light, label: Text('สว่าง')),
                      ButtonSegment(value: ThemeMode.dark, label: Text('มืด')),
                    ],
                    selected: {widget.themeMode},
                    onSelectionChanged: (v) {
                      widget.onThemeModeChanged(v.first);
                      _persist();
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppTheme.softPurple,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.home_work_outlined,
                            color: AppTheme.primaryPurple, size: 20),
                      ),
                      const SizedBox(width: 10),
                      const Text(
                        'จุดกลับ Depot (ไม่บังคับ)',
                        style: TextStyle(
                            fontSize: 15.5, fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('เรียงเส้นทางแบบวนกลับ Depot'),
                    subtitle: const Text(
                        'หากปิดไว้ ระบบจะเรียงจุดใกล้สุดโดยไม่ต้องบังคับกลับ Depot'),
                    value: _returnToDepot,
                    onChanged: (v) {
                      setState(() => _returnToDepot = v);
                      _persist();
                    },
                  ),
                  TextField(
                    controller: _depotCtrl,
                    decoration: const InputDecoration(
                      labelText: 'ชื่อหรือพิกัด Depot',
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            setState(() {
                              _pickTarget = _PickTarget.depot;
                              _tab = 0;
                            });
                            _toast('แตะตำแหน่ง Depot บนแผนที่ได้เลยครับ');
                          },
                          icon: const Icon(Icons.place_outlined, size: 18),
                          label: const Text('ปักหมุด Depot บนแผนที่'),
                        ),
                      ),
                      if (_depot != null) ...[
                        const SizedBox(width: 8),
                        IconButton.filledTonal(
                          tooltip: 'ล้าง Depot',
                          icon: const Icon(Icons.delete_outline,
                              color: Colors.red),
                          onPressed: () {
                            setState(() {
                              _depot = null;
                              _returnToDepot = false;
                              _depotCtrl.clear();
                            });
                            _persist();
                          },
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppTheme.softPurple,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.menu_book_outlined,
                            color: AppTheme.primaryPurple, size: 20),
                      ),
                      const SizedBox(width: 10),
                      const Text(
                        'วิธีรับพิกัดจาก Facebook / Messenger',
                        style: TextStyle(
                            fontSize: 15.5, fontWeight: FontWeight.w800),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '1. กดที่หมุดพิกัดหรือลิงก์แผนที่ (maps.app.goo.gl) ในแชท แล้วเลือกเปิดด้วย "Delivery Navigator"\n'
                    '2. หรือกดค้างที่ข้อความลูกค้าที่มีลิงก์+เบอร์โทร+ยอด COD แล้วกด แชร์ → Delivery Navigator\n'
                    '3. หรือคัดลอกข้อความแล้วกลับมาแตะปุ่ม "วาง FB" ด้านบนแผนที่\n'
                    '4. กด "เรียงถนนจริง" เพื่อจัดลำดับตามถนนจริงด้วย OSRM (ฟรี) แล้วกดนำทางทีละจุดหรือส่ง 10 จุดเข้า Google Maps',
                    style: TextStyle(height: 1.55),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AppTheme.urgentRose,
              side: BorderSide(color: AppTheme.urgentRose.withAlpha(110)),
            ),
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('ล้างจุดส่งรอบปัจจุบันทั้งหมด?'),
                  content: const Text(
                      'จุดส่งที่ยังไม่ได้ปิดรอบจะถูกลบ (ประวัติเดิมยังคงอยู่)'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('ยกเลิก'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('ล้างเลย'),
                    ),
                  ],
                ),
              );
              if (ok == true) {
                setState(() {
                  _stops.clear();
                  _roadPolyline = [];
                  _totalDistKm = 0;
                  _totalDurationMin = 0;
                });
                await _persist();
                _toast('ล้างรอบจัดส่งปัจจุบันแล้ว');
              }
            },
            icon: const Icon(Icons.delete_sweep),
            label: const Text('ล้างรายการจุดส่งรอบปัจจุบัน'),
          ),
        ],
      ),
    );
  }
}
