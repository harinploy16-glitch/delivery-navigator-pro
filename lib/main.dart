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
import 'services/web_sync_service.dart';
import 'theme/app_theme.dart';
import 'widgets/batch_order_sheet.dart';
import 'widgets/client_manager_sheet.dart';
import 'widgets/customer_book_sheet.dart';
import 'widgets/load_sequence_sheet.dart';
import 'widgets/stop_editor_sheet.dart';
import 'widgets/zone_pool_sheet.dart';

export 'models/delivery_models.dart';

void main() => runApp(const DeliveryNavigatorApp());

class DeliveryNavigatorApp extends StatefulWidget {
  const DeliveryNavigatorApp({super.key});

  @override
  State<DeliveryNavigatorApp> createState() => _DeliveryNavigatorAppState();
}

class _DeliveryNavigatorAppState extends State<DeliveryNavigatorApp> {
  ThemeMode _themeMode = ThemeMode.system;
  bool _sunlightMode = false;

  void _setThemeMode(ThemeMode mode) => setState(() => _themeMode = mode);
  void _setSunlightMode(bool enabled) =>
      setState(() => _sunlightMode = enabled);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Delivery Navigator',
      debugShowCheckedModeBanner: false,
      themeMode: _sunlightMode ? ThemeMode.light : _themeMode,
      theme: _sunlightMode ? AppTheme.sunlight() : AppTheme.light(),
      darkTheme: AppTheme.dark(),
      home: DeliveryHomePage(
        themeMode: _themeMode,
        onThemeModeChanged: _setThemeMode,
        sunlightMode: _sunlightMode,
        onSunlightModeChanged: _setSunlightMode,
      ),
    );
  }
}

class DeliveryHomePage extends StatefulWidget {
  const DeliveryHomePage({
    super.key,
    required this.themeMode,
    required this.onThemeModeChanged,
    this.sunlightMode = false,
    this.onSunlightModeChanged,
  });

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final bool sunlightMode;
  final ValueChanged<bool>? onSunlightModeChanged;

  @override
  State<DeliveryHomePage> createState() => _DeliveryHomePageState();
}

enum _PickTarget { none, newStop, editDraft, depot, moveStop }

class _DeliveryHomePageState extends State<DeliveryHomePage> {
  final MapController _mapController = MapController();
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _depotCtrl = TextEditingController();
  final TextEditingController _webSyncUrlCtrl =
      TextEditingController(text: PersistedAppState.defaultWebSyncUrl);
  final TextEditingController _webSyncKeyCtrl = TextEditingController();

  final List<DeliveryStop> _stops = [];
  final List<DeliveryRound> _history = [];
  final List<DeliveryClient> _clients = DeliveryClient.defaultClients();
  final List<SavedCustomer> _savedCustomers = [];
  String _activeClientId = ''; // '' = รวมทุกเจ้า
  String _pinningClientId = 'client_1';
  List<LatLng> _roadPolyline = [];
  List<PlaceSearchHit> _searchHits = [];
  String _searchNotFoundQuery = '';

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
  RouteSortMode _routeSortMode = RouteSortMode.nearestFirst;

  bool _keepScreenOn = false;
  bool _voiceAlertEnabled = false;
  bool _webAutoSync = false;
  bool _webSyncing = false;
  DateTime? _lastWebSyncAt;
  WebSyncRiderProfile? _webRiderProfile;
  List<WebSyncOrder> _webPoolOrders = [];

  String _filter = 'all'; // all | timed | pending | delivered | issue
  _PickTarget _pickTarget = _PickTarget.none;
  DeliveryStop? _pendingDraftStop;
  bool _pendingDraftIsEditing = false;
  DeliveryStop? _movingStop;

  StreamSubscription<Position>? _gpsSub;
  Timer? _clockTimer;
  Timer? _webSyncTimer;
  double _headingDegrees = 0;
  bool _autoFollowGps = false;
  bool _satelliteMode = false;
  String? _approachingStopId;
  final Set<String> _announcedArrivalIds = {};

  @override
  void initState() {
    super.initState();
    _initApp();
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && _stops.any((s) => s.hasTimeLimit)) {
        setState(() {});
      }
    });
  }

  Future<void> _initApp() async {
    await _restore();
    IntentBridge.listen(_handleIncomingExternalText);
    await _captureCurrentLocation(silent: true);
    _startLiveGpsStream();
  }

  @override
  void dispose() {
    if (_keepScreenOn) {
      IntentBridge.setKeepScreenOn(false);
    }
    IntentBridge.stopSpeaking();
    _clockTimer?.cancel();
    _webSyncTimer?.cancel();
    _gpsSub?.cancel();
    _mapController.dispose();
    _searchCtrl.dispose();
    _depotCtrl.dispose();
    _webSyncUrlCtrl.dispose();
    _webSyncKeyCtrl.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Client helpers
  // ---------------------------------------------------------------------------

  DeliveryClient? _clientById(String id) {
    if (id.isEmpty) return null;
    for (final c in _clients) {
      if (c.id == id) return c;
    }
    return null;
  }

  DeliveryClient? get _activeClient => _clientById(_activeClientId);

  String get _effectiveNewStopClientId {
    if (_activeClientId.isNotEmpty && _clientById(_activeClientId) != null) {
      return _activeClientId;
    }
    if (_pinningClientId.isNotEmpty && _clientById(_pinningClientId) != null) {
      return _pinningClientId;
    }
    if (_clients.isNotEmpty) return _clients.first.id;
    return '';
  }

  List<DeliveryStop> get _clientScopedStops {
    if (_activeClientId.isEmpty) return _stops;
    return _stops.where((s) => s.clientId == _activeClientId).toList();
  }

  int _countStopsForClient(String clientId) =>
      _stops.where((s) => s.clientId == clientId).length;

  void _selectActiveClient(String clientId) {
    setState(() {
      _activeClientId = clientId;
      if (clientId.isNotEmpty) {
        _pinningClientId = clientId;
      }
      _roadPolyline = [];
    });
    _recomputeFallbackSummary();
    _persist();
    if (_clientScopedStops.any((s) => s.point != null)) {
      _fitAllPoints();
    }
  }

  Future<void> _openClientManager() async {
    final counts = <String, int>{
      for (final c in _clients) c.id: _countStopsForClient(c.id),
    };
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ClientManagerSheet(
        clients: _clients,
        stopCountsByClient: counts,
        onChanged: (updated) {
          final validIds = updated.map((c) => c.id).toSet();
          setState(() {
            _clients
              ..clear()
              ..addAll(updated);
            if (_activeClientId.isNotEmpty &&
                !validIds.contains(_activeClientId)) {
              _activeClientId = '';
            }
            if (_pinningClientId.isNotEmpty &&
                !validIds.contains(_pinningClientId)) {
              _pinningClientId = _clients.isNotEmpty ? _clients.first.id : '';
            }
            for (final s in _stops) {
              if (s.clientId.isNotEmpty && !validIds.contains(s.clientId)) {
                s.clientId = '';
              }
            }
            _roadPolyline = [];
          });
          _recomputeFallbackSummary();
          _persist();
        },
      ),
    );
  }

  Future<void> _pickClientForStop(DeliveryStop stop) async {
    if (_clients.isEmpty) {
      await _openClientManager();
      return;
    }
    final chosen = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                'ย้ายจุด "${stop.displayTitle}" ไปเจ้าไหน?',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
            ..._clients.map(
              (c) => ListTile(
                leading: CircleAvatar(
                  radius: 14,
                  backgroundColor: Color(c.colorValue),
                  child: const Icon(Icons.storefront,
                      size: 14, color: Colors.white),
                ),
                title: Text(c.name,
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                trailing: stop.clientId == c.id
                    ? const Icon(Icons.check, color: AppTheme.successEmerald)
                    : null,
                onTap: () => Navigator.pop(ctx, c.id),
              ),
            ),
            ListTile(
              leading: const CircleAvatar(
                radius: 14,
                backgroundColor: Colors.grey,
                child: Icon(Icons.help_outline, size: 14, color: Colors.white),
              ),
              title: const Text('ไม่ระบุเจ้า'),
              trailing: stop.clientId.isEmpty
                  ? const Icon(Icons.check, color: AppTheme.successEmerald)
                  : null,
              onTap: () => Navigator.pop(ctx, ''),
            ),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() {
      stop.clientId = chosen;
      _roadPolyline = [];
    });
    _recomputeFallbackSummary();
    await _persist();
    final newClient = _clientById(chosen);
    _toast(newClient != null
        ? 'ย้ายไป "${newClient.name}" แล้ว'
        : 'เปลี่ยนเป็น "ไม่ระบุเจ้า" แล้ว');
  }

  // ---------------------------------------------------------------------------
  // Customer Book (Auto-Match) & Load Sequence Helpers
  // ---------------------------------------------------------------------------

  SavedCustomer? _findSavedCustomerByPhone(String rawPhone) {
    final norm = SavedCustomer.normalizePhone(rawPhone);
    if (norm.length < 9) return null;
    for (final c in _savedCustomers) {
      if (c.phone == norm) return c;
    }
    return null;
  }

  void _upsertSavedCustomerFromStop(
    DeliveryStop stop, {
    bool incrementDelivered = false,
  }) {
    final pt = stop.point;
    final normPhone = SavedCustomer.normalizePhone(stop.phone);
    if (pt == null || normPhone.length < 9) return;

    final idx = _savedCustomers.indexWhere((c) => c.phone == normPhone);
    final resolvedName = stop.customerName.trim().isNotEmpty
        ? stop.customerName.trim()
        : stop.displayTitle;
    if (idx != -1) {
      final old = _savedCustomers[idx];
      _savedCustomers[idx] = old.copyWith(
        name: resolvedName.isNotEmpty ? resolvedName : old.name,
        address: stop.address.trim().isNotEmpty ? stop.address.trim() : old.address,
        lat: pt.latitude,
        lng: pt.longitude,
        note: stop.note.trim().isNotEmpty ? stop.note.trim() : old.note,
        clientId: stop.clientId.isNotEmpty ? stop.clientId : old.clientId,
        timeConstraintType: stop.hasTimeLimit
            ? stop.timeConstraintType
            : old.timeConstraintType,
        timeWindowStart:
            stop.hasTimeLimit ? stop.timeWindowStart : old.timeWindowStart,
        timeWindowEnd:
            stop.hasTimeLimit ? stop.timeWindowEnd : old.timeWindowEnd,
        deliveredCount:
            incrementDelivered ? old.deliveredCount + 1 : old.deliveredCount,
        updatedAt: DateTime.now(),
      );
    } else {
      _savedCustomers.insert(
        0,
        SavedCustomer(
          id: 'cust_${DateTime.now().microsecondsSinceEpoch}',
          phone: normPhone,
          name: resolvedName,
          address: stop.address.trim(),
          lat: pt.latitude,
          lng: pt.longitude,
          note: stop.note.trim(),
          clientId: stop.clientId,
          timeConstraintType: stop.timeConstraintType,
          timeWindowStart: stop.timeWindowStart,
          timeWindowEnd: stop.timeWindowEnd,
          deliveredCount: incrementDelivered ? 1 : 0,
          updatedAt: DateTime.now(),
        ),
      );
    }
  }

  Future<void> _openCustomerBook() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => CustomerBookSheet(
        customers: _savedCustomers,
        clients: _clients,
        onAddToRound: (customer) async {
          if (_stops.length >= 200) {
            _toast('รอบนี้ครบ 200 จุดแล้ว');
            return;
          }
          final targetClientId = _activeClientId.isNotEmpty
              ? _activeClientId
              : (customer.clientId.isNotEmpty
                  ? customer.clientId
                  : _effectiveNewStopClientId);
          final stop = DeliveryStop(
            id: 'st_book_${DateTime.now().microsecondsSinceEpoch}',
            clientId: targetClientId,
            customerName: customer.name,
            address: customer.address.isNotEmpty
                ? customer.address
                : customer.name,
            phone: customer.phone,
            note: customer.note,
            timeConstraintType: customer.timeConstraintType,
            timeWindowStart: customer.timeWindowStart,
            timeWindowEnd: customer.timeWindowEnd,
            lat: customer.lat,
            lng: customer.lng,
            hasCustomerInfo: true,
          );
          setState(() {
            _stops.add(stop);
            _roadPolyline = [];
            _tab = 0;
          });
          _recomputeFallbackSummary();
          await _persist();
          _moveMap(customer.point, 15);
          _toast('เพิ่มลูกค้าประจำ "${customer.name}" ลงรอบส่งแล้ว');
        },
        onUpdateCustomer: (updated) {
          setState(() {
            final idx = _savedCustomers.indexWhere((c) => c.id == updated.id);
            if (idx != -1) _savedCustomers[idx] = updated;
          });
          _persist();
        },
        onDeleteCustomer: (id) {
          setState(() => _savedCustomers.removeWhere((c) => c.id == id));
          _persist();
        },
      ),
    );
  }

  Future<void> _openLoadSequenceSheet() async {
    final active = _clientScopedStops
        .where((s) =>
            s.status == StopStatus.pending || s.status == StopStatus.deferred)
        .toList();
    if (active.isEmpty) {
      _toast('ยังไม่มีจุดรอส่งสำหรับจัดของขึ้นรถครับ');
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => LoadSequenceSheet(
        activeStops: active,
        clients: _clients,
      ),
    );
  }

  Future<void> _setKeepScreenOn(bool enabled) async {
    setState(() => _keepScreenOn = enabled);
    await IntentBridge.setKeepScreenOn(enabled);
    await _persist();
  }

  Future<void> _speakStop(DeliveryStop stop, {int? distanceMeters}) async {
    final speech = IntentBridge.buildThaiArrivalSpeech(
      stop,
      distanceMeters: distanceMeters,
      clientName: _clientById(stop.clientId)?.name,
    );
    await IntentBridge.speakThai(speech);
  }

  // ---------------------------------------------------------------------------
  // Persistence
  // ---------------------------------------------------------------------------

  Future<void> _restore() async {
    final loaded = await StorageService.load();
    if (loaded == null || !mounted) return;
    widget.onThemeModeChanged(loaded.themeMode);
    widget.onSunlightModeChanged?.call(loaded.sunlightMode);
    setState(() {
      _stops
        ..clear()
        ..addAll(loaded.stops);
      _history
        ..clear()
        ..addAll(loaded.history);
      _clients
        ..clear()
        ..addAll(loaded.clients);
      _savedCustomers
        ..clear()
        ..addAll(loaded.savedCustomers);
      _activeClientId = loaded.activeClientId;
      _pinningClientId = loaded.activeClientId.isNotEmpty
          ? loaded.activeClientId
          : (_clients.isNotEmpty ? _clients.first.id : '');
      _vehicle = loaded.vehicle;
      _returnToDepot = loaded.returnToDepot;
      _keepScreenOn = loaded.keepScreenOn;
      _voiceAlertEnabled = loaded.voiceAlertEnabled;
      _routeSortMode = RouteOptimizer.parseSortMode(loaded.routeSortMode);
      _webSyncUrlCtrl.text = loaded.webSyncUrl.isNotEmpty
          ? loaded.webSyncUrl
          : PersistedAppState.defaultWebSyncUrl;
      _webSyncKeyCtrl.text = loaded.webSyncKey;
      _webAutoSync = loaded.webAutoSync;
      _currentLoc = loaded.start;
      _depot = loaded.depot;
      _depotCtrl.text = loaded.depotAddress;
    });
    if (_keepScreenOn) {
      await IntentBridge.setKeepScreenOn(true);
    }
    _recomputeFallbackSummary();
    _configureWebSyncTimer();
  }

  Future<void> _persist() async {
    await StorageService.save(
      PersistedAppState(
        stops: _stops,
        history: _history,
        clients: _clients,
        savedCustomers: _savedCustomers,
        activeClientId: _activeClientId,
        keepScreenOn: _keepScreenOn,
        sunlightMode: widget.sunlightMode,
        voiceAlertEnabled: _voiceAlertEnabled,
        routeSortMode: _routeSortMode.name,
        webSyncUrl: _webSyncUrlCtrl.text.trim().isNotEmpty
            ? _webSyncUrlCtrl.text.trim()
            : PersistedAppState.defaultWebSyncUrl,
        webSyncKey: _webSyncKeyCtrl.text.trim(),
        webAutoSync: _webAutoSync,
        vehicle: _vehicle,
        returnToDepot: _returnToDepot,
        depotAddress: _depotCtrl.text.trim(),
        themeMode: widget.themeMode,
        start: _currentLoc,
        depot: _depot,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Two-Way Web Food Order Sync
  // ---------------------------------------------------------------------------

  bool get _hasWebSyncConfig =>
      _webSyncUrlCtrl.text.trim().isNotEmpty &&
      _webSyncKeyCtrl.text.trim().length >= 8;

  void _configureWebSyncTimer() {
    _webSyncTimer?.cancel();
    _webSyncTimer = null;
    if (_webAutoSync && _hasWebSyncConfig) {
      _webSyncTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        if (mounted && !_webSyncing) {
          _syncFromWeb(silent: true);
        }
      });
    }
  }

  Future<void> _openFoodOrderWeb() async {
    final normalized = WebSyncService.normalizeBaseUrl(
      _webSyncUrlCtrl.text.trim().isNotEmpty
          ? _webSyncUrlCtrl.text.trim()
          : PersistedAppState.defaultWebSyncUrl,
    );
    if (normalized.isEmpty) return;
    final uri = Uri.tryParse(normalized);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  DeliveryStop _buildStopFromWebOrder(WebSyncOrder order) {
    String resolvedClientId = '';
    if (order.clientId.isNotEmpty && _clientById(order.clientId) != null) {
      resolvedClientId = order.clientId;
    } else if (order.shopName.isNotEmpty) {
      final byName = _clients.where((c) => c.name == order.shopName);
      if (byName.isNotEmpty) {
        resolvedClientId = byName.first.id;
      }
    }
    if (resolvedClientId.isEmpty) {
      resolvedClientId = _effectiveNewStopClientId;
    }

    return DeliveryStop(
      id: 'web_${order.id}',
      webOrderId: order.id,
      webOrderCode: order.orderCode,
      clientId: resolvedClientId,
      address: order.address.isNotEmpty
          ? order.address
          : (order.shopName.isNotEmpty
              ? 'ออเดอร์ ${order.shopName}'
              : 'ออเดอร์จากเว็บ'),
      customerName: order.customerName,
      phone: order.phone,
      codAmount: order.codAmount,
      parcelCount: order.parcelCount,
      hasCustomerInfo: true,
      note: order.fullNote,
      lat: order.lat,
      lng: order.lng,
      timeConstraintType: order.timeConstraintType,
      timeWindowStart: order.timeWindowStart,
      timeWindowEnd: order.timeWindowEnd,
    );
  }

  Future<WebSyncPayload?> _syncFromWeb({bool silent = false}) async {
    if (_webSyncing) return null;
    if (!_hasWebSyncConfig) {
      if (!silent) {
        _toast('กรุณากรอก Rider Sync Key ในหน้า "ตั้งค่า" ก่อนซิงค์ครับ');
        setState(() => _tab = 3);
      }
      return null;
    }

    final prevMyZonePoolIds = _webPoolOrders
        .where((o) => o.inMyZone)
        .map((o) => o.id)
        .toSet();

    setState(() => _webSyncing = true);
    try {
      final payload = await WebSyncService.fetchOrders(
        baseUrl: _webSyncUrlCtrl.text,
        syncKey: _webSyncKeyCtrl.text,
      );
      if (!mounted) return null;

      var addedCount = 0;
      var updatedClients = false;

      setState(() {
        // 1. Sync shops into DeliveryClient list (match by clientId)
        for (final shop in payload.shops) {
          final targetId =
              shop.clientId.isNotEmpty ? shop.clientId : 'web_shop_${shop.id}';
          final existingIdx = _clients.indexWhere((c) => c.id == targetId);
          if (existingIdx == -1) {
            _clients.add(
              DeliveryClient(
                id: targetId,
                name: shop.name,
                colorValue: shop.colorValue,
              ),
            );
            updatedClients = true;
          } else {
            final existing = _clients[existingIdx];
            if (existing.name == 'ลูกค้าเจ้าที่ 1' ||
                existing.name == 'ลูกค้าเจ้าที่ 2') {
              existing.name = shop.name;
              existing.colorValue = shop.colorValue;
              updatedClients = true;
            }
          }
        }

        // 2. Import my assigned active orders not already in queue
        final existingWebIds = _stops
            .where((s) => s.webOrderId.isNotEmpty)
            .map((s) => s.webOrderId)
            .toSet();

        for (final order in payload.orders) {
          if (!order.isActiveForRider) continue;
          if (existingWebIds.contains(order.id)) continue;

          _stops.add(_buildStopFromWebOrder(order));
          existingWebIds.add(order.id);
          addedCount++;
        }

        _webRiderProfile = payload.rider;
        _webPoolOrders = payload.poolOrders
            .where((o) => !existingWebIds.contains(o.id))
            .toList();
        _lastWebSyncAt = DateTime.now();
      });

      if (addedCount > 0 || updatedClients) {
        _recomputeFallbackSummary();
        await _persist();
      }

      final newPoolInMyZone = _webPoolOrders
          .where((o) => o.inMyZone && !prevMyZonePoolIds.contains(o.id))
          .length;

      if (addedCount > 0) {
        _toast('🆕 ซิงค์เข้ามา $addedCount ออเดอร์ใหม่เข้าคิวของคุณแล้ว!');
        if (_voiceAlertEnabled) {
          IntentBridge.speakThai(
              'มีออเดอร์อาหารใหม่เข้ามา $addedCount ออเดอร์ครับ');
        }
      } else if (newPoolInMyZone > 0) {
        _toast(
            '📥 มีงานรอคัดในโซนใหม่ $newPoolInMyZone รายการ! กดปุ่ม "คัดงานโซน" เพื่อเลือกวิ่งได้เลย');
        if (_voiceAlertEnabled) {
          IntentBridge.speakThai(
              'มีงานใหม่รอคัดในโซน $newPoolInMyZone รายการครับ');
        }
      } else if (!silent) {
        final myZoneWaiting = _webPoolOrders.where((o) => o.inMyZone).length;
        if (myZoneWaiting > 0) {
          _toast(
              'ซิงค์แล้ว • มีงานรอคัดในโซน $myZoneWaiting รายการ (กดปุ่ม "คัดงานโซน" เพื่อเลือก)');
        } else {
          _toast('ซิงค์เว็บเรียบร้อย • ยังไม่มีออเดอร์ใหม่ครับ');
        }
      }
      return payload;
    } on WebSyncException catch (e) {
      if (!silent) _toast(e.message);
      return null;
    } finally {
      if (mounted) {
        setState(() => _webSyncing = false);
      }
    }
  }

  Future<void> _openZonePoolSheet() async {
    if (!_hasWebSyncConfig) {
      _toast('กรุณากรอก Rider Sync Key ส่วนตัวในหน้า "ตั้งค่า" ก่อนครับ');
      setState(() => _tab = 3);
      return;
    }
    await _syncFromWeb(silent: true);
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ZonePoolSheet(
        poolOrders: _webPoolOrders,
        riderProfile: _webRiderProfile,
        currentLocation: _currentLoc,
        onRefresh: () async {
          await _syncFromWeb(silent: true);
          return _webPoolOrders;
        },
        onClaimOrders: _claimWebOrders,
      ),
    );
  }

  Future<List<String>> _claimWebOrders(List<WebSyncOrder> selected) async {
    final claimedIds = <String>[];
    String? conflictMsg;

    for (final ord in selected) {
      try {
        final claimed = await WebSyncService.claimOrder(
          baseUrl: _webSyncUrlCtrl.text,
          syncKey: _webSyncKeyCtrl.text,
          orderId: ord.id,
        );
        claimedIds.add(ord.id);
        if (!mounted) continue;
        setState(() {
          if (!_stops.any((s) => s.webOrderId == claimed.id)) {
            _stops.add(_buildStopFromWebOrder(claimed));
          }
          _webPoolOrders.removeWhere((p) => p.id == ord.id);
        });
      } on WebSyncException catch (e) {
        conflictMsg = e.message;
        if (e.isConflict && mounted) {
          setState(() {
            _webPoolOrders.removeWhere((p) => p.id == ord.id);
          });
        }
      }
    }

    if (claimedIds.isNotEmpty) {
      _recomputeFallbackSummary();
      await _persist();
    }

    if (claimedIds.isNotEmpty && conflictMsg == null) {
      _toast('✅ รับ ${claimedIds.length} งานเข้าคิวส่งเรียบร้อย!');
    } else if (claimedIds.isNotEmpty && conflictMsg != null) {
      _toast('รับเข้าคิวแล้ว ${claimedIds.length} งาน • $conflictMsg');
    } else if (conflictMsg != null) {
      _toast(conflictMsg);
    }

    return claimedIds;
  }

  Future<void> _releaseWebOrder(DeliveryStop stop) async {
    if (!stop.isWebOrder || !_hasWebSyncConfig) return;
    final ok = await WebSyncService.releaseOrder(
      baseUrl: _webSyncUrlCtrl.text,
      syncKey: _webSyncKeyCtrl.text,
      orderId: stop.webOrderId,
    );
    if (!mounted) return;
    if (ok) {
      setState(() {
        _stops.removeWhere((s) => s.id == stop.id);
      });
      _recomputeFallbackSummary();
      await _persist();
      _toast('ปล่อยงาน "${stop.displayTitle}" คืนโซนให้ไรเดอร์อื่นรับแทนแล้ว');
      unawaited(_syncFromWeb(silent: true));
    } else {
      _toast('ปล่อยงานคืนโซนไม่สำเร็จ กรุณาเช็กอินเทอร์เน็ตครับ');
    }
  }

  void _pushWebOrderStatus(
    DeliveryStop stop,
    String status, {
    PaymentMethod? paymentMethod,
    String? note,
  }) {
    if (!stop.isWebOrder || !_hasWebSyncConfig) return;
    unawaited(
      WebSyncService.pushOrderStatus(
        baseUrl: _webSyncUrlCtrl.text,
        syncKey: _webSyncKeyCtrl.text,
        orderId: stop.webOrderId,
        status: status,
        paymentMethod: paymentMethod,
        note: note,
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
    final whole = v.round();
    final isNeg = whole < 0;
    final digits = whole.abs().toString().replaceAllMapped(
          RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
          (m) => '${m[1]},',
        );
    return isNeg ? '-$digits' : digits;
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
      final targetClientId = _effectiveNewStopClientId;
      final targetClientName = _clientById(targetClientId)?.name;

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
                clientId: targetClientId,
                customerName: parsed.name,
                address: parsed.address,
                phone: parsed.phone,
                codAmount: parsed.codAmount,
                hasCustomerInfo: parsed.phone.isNotEmpty ||
                    parsed.codAmount > 0 ||
                    parsed.note.isNotEmpty ||
                    parsed.hasTimeLimit,
                note: parsed.note,
                timeConstraintType: parsed.timeConstraintType,
                timeWindowStart: parsed.timeWindowStart,
                timeWindowEnd: parsed.timeWindowEnd,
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
        _toast(
          'เพิ่มพิกัดอัตโนมัติ $added จุด${targetClientName != null ? ' ($targetClientName)' : ''}แล้ว',
        );
        return;
      }

      // Single pin / chat message -> auto-save immediately if coords found or auto-matched from Customer Book
      final parsed = await LinkParser.parseAsync(rawText);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyText = '';
      });

      final matchedCustomer = parsed.point == null
          ? _findSavedCustomerByPhone(parsed.phone)
          : null;

      final draft = DeliveryStop(
        id: 'st_${DateTime.now().microsecondsSinceEpoch}',
        clientId: targetClientId,
        customerName: parsed.name.isNotEmpty
            ? parsed.name
            : (matchedCustomer?.name ?? ''),
        address: parsed.address.isNotEmpty
            ? parsed.address
            : (matchedCustomer?.address ?? ''),
        phone: parsed.phone.isNotEmpty
            ? parsed.phone
            : (matchedCustomer?.phone ?? ''),
        codAmount: parsed.codAmount,
        hasCustomerInfo: parsed.phone.isNotEmpty ||
            parsed.codAmount > 0 ||
            parsed.note.isNotEmpty ||
            parsed.hasTimeLimit ||
            matchedCustomer != null,
        note: parsed.note.isNotEmpty
            ? parsed.note
            : (matchedCustomer?.note ?? ''),
        timeConstraintType: parsed.hasTimeLimit
            ? parsed.timeConstraintType
            : (matchedCustomer?.timeConstraintType ??
                DeliveryTimeConstraintType.none),
        timeWindowStart: parsed.hasTimeLimit
            ? parsed.timeWindowStart
            : (matchedCustomer?.timeWindowStart ?? ''),
        timeWindowEnd: parsed.hasTimeLimit
            ? parsed.timeWindowEnd
            : (matchedCustomer?.timeWindowEnd ?? ''),
        lat: parsed.point?.latitude ?? matchedCustomer?.lat,
        lng: parsed.point?.longitude ?? matchedCustomer?.lng,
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
        if (matchedCustomer != null) {
          _toast(
            '✨ จับคู่ลูกค้าประจำ "${matchedCustomer.name}" พร้อมพิกัดอัตโนมัติแล้ว!',
          );
        } else {
          _showQuickAddedSnack(draft, _clientScopedStops.length);
        }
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
      ..._clientScopedStops.where((s) => s.point != null).map((s) => s.point!),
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

  Future<bool> _captureCurrentLocation({
    bool silent = false,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (!silent) {
      setState(() {
        _busy = true;
        _busyText = 'กำลังจับตำแหน่ง GPS...';
      });
    }
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (!silent) _toast('กรุณาเปิด GPS ของโทรศัพท์');
        return false;
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied && !silent) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (!silent) _toast('ยังไม่ได้อนุญาตให้เข้าถึงตำแหน่ง GPS');
        return false;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: timeout,
        ),
      );
      if (!mounted) return false;
      setState(() => _currentLoc = LatLng(pos.latitude, pos.longitude));
      _recomputeFallbackSummary();
      await _persist();
      if (!silent) {
        _moveMap(_currentLoc!, 15);
        _toast('อัปเดตตำแหน่งปัจจุบันแล้ว');
      }
      return true;
    } catch (_) {
      if (!silent) _toast('ไม่สามารถจับตำแหน่ง GPS ได้ในขณะนี้');
      return false;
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
        int? approachingMeters;

        if (next != null && next.point != null) {
          final distM = RouteOptimizer.haversineKm(pt, next.point!) * 1000.0;
          if (distM <= 100.0) {
            approaching = next.id;
            approachingMeters = distM.round();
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
          if (_voiceAlertEnabled) {
            _speakStop(next, distanceMeters: approachingMeters);
          }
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
    String clientId = '',
    double maxMeters = 35.0,
    String? excludeId,
  }) {
    final normPhone = phone.replaceAll(RegExp(r'\D'), '');
    for (final s in _stops) {
      if (excludeId != null && s.id == excludeId) continue;
      if (s.status == StopStatus.delivered || s.status == StopStatus.failed) {
        continue;
      }
      // Do not merge orders belonging to different clients so their COD stays separate
      if (clientId.isNotEmpty &&
          s.clientId.isNotEmpty &&
          s.clientId != clientId) {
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
      clientId: incoming.clientId,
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

  LatLng? get _searchBiasPoint {
    if (_currentLoc != null) return _currentLoc;
    try {
      return _mapController.camera.center;
    } catch (_) {
      for (final s in _clientScopedStops) {
        if (s.point != null) return s.point;
      }
      return null;
    }
  }

  /// Uses Android's built-in Google Play Services Geocoder (free, no API key)
  /// to find Thai shops, villages, and alleys that OSM/Nominatim may miss.
  Future<List<PlaceSearchHit>> _deviceGeocodeSearch(String term) async {
    try {
      final hasCountry =
          term.contains('ไทย') || term.toLowerCase().contains('thailand');
      final queryWithCountry = hasCountry ? term : '$term ประเทศไทย';
      var locs = await locationFromAddress(queryWithCountry)
          .timeout(const Duration(seconds: 5));
      if (locs.isEmpty && queryWithCountry != term) {
        locs = await locationFromAddress(term)
            .timeout(const Duration(seconds: 4));
      }
      if (locs.isEmpty) return [];

      final hits = <PlaceSearchHit>[];
      for (final loc in locs.take(3)) {
        // Keep results within Thailand geographic bounds
        if (loc.latitude < 5.5 ||
            loc.latitude > 20.6 ||
            loc.longitude < 97.2 ||
            loc.longitude > 105.8) {
          continue;
        }
        var sub =
            'พิกัด ${loc.latitude.toStringAsFixed(5)}, ${loc.longitude.toStringAsFixed(5)}';
        try {
          final marks = await placemarkFromCoordinates(
            loc.latitude,
            loc.longitude,
          ).timeout(const Duration(seconds: 3));
          if (marks.isNotEmpty) {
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
            if (parts.isNotEmpty) sub = parts.join(', ');
          }
        } catch (_) {}
        hits.add(
          PlaceSearchHit(
            title: term,
            subtitle: sub,
            point: LatLng(loc.latitude, loc.longitude),
            source: 'Google',
          ),
        );
      }
      return hits;
    } catch (_) {
      return [];
    }
  }

  Future<void> _openGoogleMapsSearch(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    final uri = Uri.https('www.google.com', '/maps/search/', {
      'api': '1',
      'query': q,
    });
    if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      _toast(
          'เจอตำแหน่งใน Google Maps แล้ว กด "แชร์" → เลือก Delivery Navigator ได้เลยครับ!');
    } else {
      _toast('ไม่สามารถเปิด Google Maps ได้');
    }
  }

  Future<void> _searchPlaces() async {
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) {
      setState(() {
        _searchHits = [];
        _searchNotFoundQuery = '';
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _busyText = 'กำลังค้นหาสถานที่ (Google + OSM + ลูกค้าประจำ)...';
      _searchNotFoundQuery = '';
    });
    final hits = await LinkParser.searchPlaces(
      q,
      limit: 8,
      biasPoint: _searchBiasPoint,
      savedCustomers: _savedCustomers,
      deviceGeocoder: _deviceGeocodeSearch,
    );
    if (!mounted) return;
    setState(() {
      _searchHits = hits;
      _searchNotFoundQuery = hits.isEmpty ? q : '';
      _busy = false;
      _busyText = '';
    });
    if (hits.isEmpty) {
      _toast('ไม่พบ "$q" — กดปุ่มค้นใน Google Maps ด้านล่างได้เลยครับ');
    }
  }

  void _showQuickAddedSnack(DeliveryStop stop, int stopNumber,
      {bool showUndo = false}) {
    if (!mounted) return;
    final client = _clientById(stop.clientId);
    final clientSuffix = client != null ? ' [${client.name}]' : '';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content:
              Text('ปักหมุดจุดที่ $stopNumber$clientSuffix: ${stop.displayTitle}'),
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
    if (_searchHits.isNotEmpty || _searchNotFoundQuery.isNotEmpty) {
      setState(() {
        _searchHits = [];
        _searchNotFoundQuery = '';
      });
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

    final targetClientId = _effectiveNewStopClientId;
    final nextNum = targetClientId.isNotEmpty
        ? _countStopsForClient(targetClientId) + 1
        : _stops.length + 1;
    final coordLabel =
        'พิกัด ${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}';
    final stop = DeliveryStop(
      id: 'st_${DateTime.now().microsecondsSinceEpoch}',
      clientId: targetClientId,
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
    _showQuickAddedSnack(stop, _clientScopedStops.length, showUndo: true);
    _fillAddressInBackground(stop);
  }

  // ---------------------------------------------------------------------------
  // Stop CRUD & Route Optimization
  // ---------------------------------------------------------------------------

  Future<void> _openBatchOrderSheet() async {
    if (_stops.isEmpty && _savedCustomers.isEmpty) {
      _toast('กรุณามาร์กจุดบนแผนที่ก่อน แล้วค่อยวางหลายออเดอร์ครับ');
      return;
    }
    final autoCreatedStops = <DeliveryStop>[];
    final mapped = await showModalBottomSheet<Map<String, ParsedBatchOrder>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => BatchOrderSheet(
        stops: _stops,
        clients: _clients,
        initialClientId: _activeClientId,
        savedCustomers: _savedCustomers,
        onAutoMatchedNewStops: (list) => autoCreatedStops.addAll(list),
      ),
    );
    if (!mounted) return;
    if ((mapped == null || mapped.isEmpty) && autoCreatedStops.isEmpty) return;

    var updatedCount = 0;
    setState(() {
      if (mapped != null) {
        for (final s in _stops) {
          final order = mapped[s.id];
          if (order == null) continue;
          s.customerName = order.title;
          s.address = order.address;
          if (order.phone.isNotEmpty) s.phone = order.phone;
          s.codAmount = order.codAmount;
          if (order.note.isNotEmpty) s.note = order.note;
          if (order.hasTimeLimit) {
            s.timeConstraintType = order.timeConstraintType;
            s.timeWindowStart = order.timeWindowStart;
            s.timeWindowEnd = order.timeWindowEnd;
          }
          s.hasCustomerInfo = true;
          updatedCount++;
        }
      }
      if (autoCreatedStops.isNotEmpty) {
        final room = math.max(0, 200 - _stops.length);
        _stops.addAll(autoCreatedStops.take(room));
        _roadPolyline = [];
      }
    });
    _recomputeFallbackSummary();
    await _persist();
    if (autoCreatedStops.isNotEmpty) {
      _fitAllPoints();
    }
    final parts = <String>[
      if (updatedCount > 0) 'จับคู่ลงหมุด $updatedCount จุด',
      if (autoCreatedStops.isNotEmpty)
        'สร้างหมุดลูกค้าประจำอัตโนมัติ ${autoCreatedStops.length} จุด',
    ];
    _toast('${parts.join(' + ')} เรียบร้อยแล้ว!');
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
        clients: _clients,
        defaultClientId: _effectiveNewStopClientId,
        savedCustomers: _savedCustomers,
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
      _toast(isEditing
          ? 'อัปเดตจุดส่งแล้ว'
          : 'เพิ่มจุด "${result.stop!.displayTitle}" แล้ว');
    }
  }

  DeliveryStop? get _nearestActiveStop {
    final loc = _currentLoc;
    if (loc == null) return null;
    final active = _clientScopedStops.where((s) =>
        (s.status == StopStatus.pending || s.status == StopStatus.deferred) &&
        s.point != null);
    return RouteOptimizer.findNearestStop(loc, active);
  }

  double? _distanceFromMeKm(DeliveryStop stop) {
    final loc = _currentLoc;
    final pt = stop.point;
    if (loc == null || pt == null) return null;
    return RouteOptimizer.haversineKm(loc, pt);
  }

  String _formatDistanceThai(double km) {
    if (km < 1.0) {
      return '${(km * 1000).round()} ม.';
    }
    return '${km.toStringAsFixed(1)} กม.';
  }

  void _recomputeFallbackSummary() {
    final active = _clientScopedStops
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
    var cumMin = 0;
    var prev = _currentLoc ?? active.first.point!;
    final speedKmPerMin = (_vehicle == 'car' ? 24.0 : 30.0) / 60.0;
    for (final s in active) {
      final d = RouteOptimizer.haversineKm(prev, s.point!);
      dist += d;
      cumMin += math.max(1, (d / speedKmPerMin).round());
      s.legDistanceKm = d;
      s.etaMinutes = cumMin;
      prev = s.point!;
    }
    if (_returnToDepot && _depot != null) {
      final d = RouteOptimizer.haversineKm(prev, _depot!);
      dist += d;
      cumMin += math.max(1, (d / speedKmPerMin).round());
    }
    _totalDistKm = dist;
    _totalDurationMin = cumMin;
  }

  Future<void> _showOptimizeRoutePicker() async {
    final active = _clientScopedStops
        .where((s) =>
            s.status == StopStatus.pending || s.status == StopStatus.deferred)
        .toList();
    if (active.isEmpty) {
      _toast('ไม่มีจุดที่รอจัดส่งครับ');
      return;
    }
    final timedCount = active.where((s) => s.hasTimeLimit).length;

    final chosen = await showModalBottomSheet<RouteSortMode>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.alt_route, color: AppTheme.primaryPurple),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'เลือกวิธีเรียงเส้นทาง',
                      style:
                          TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: (_currentLoc != null
                              ? AppTheme.successEmerald
                              : AppTheme.codAmber)
                          .withAlpha(32),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      _currentLoc != null ? '📍 มี GPS ปัจจุบัน' : '⚠️ รอจับ GPS',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: _currentLoc != null
                            ? AppTheme.successEmerald
                            : Colors.amber.shade900,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'ระบบจะอัปเดตพิกัด GPS สดของคุณก่อนคำนวณเส้นทางทุกครั้งครับ',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 10),
              _routeModeTile(
                ctx: ctx,
                mode: RouteSortMode.nearestFirst,
                icon: Icons.near_me_rounded,
                iconColor: AppTheme.successEmerald,
                title: 'ใกล้ตัวเราที่สุดก่อน (แนะนำ)',
                subtitle: 'ส่งจุดที่ใกล้ตำแหน่ง GPS ปัจจุบันไล่ไปทีละจุด ไม่ข้ามจุดใกล้',
              ),
              const SizedBox(height: 6),
              _routeModeTile(
                ctx: ctx,
                mode: RouteSortMode.deadlineFirst,
                icon: Icons.schedule_rounded,
                iconColor: AppTheme.urgentRose,
                title: timedCount > 0
                    ? 'เน้นส่งทันเวลาจำกัดก่อน ($timedCount จุดมี ⏰)'
                    : 'เน้นส่งทันเวลาจำกัดก่อน',
                subtitle:
                    'จัดจุดใกล้ครบเวลาขึ้นมาก่อน แล้วเรียงจุดที่เหลือตามระยะใกล้สุด',
              ),
              const SizedBox(height: 6),
              _routeModeTile(
                ctx: ctx,
                mode: RouteSortMode.shortestTotal,
                icon: Icons.auto_awesome,
                iconColor: AppTheme.primaryPurple,
                title: 'รวมระยะทางทั้งรอบสั้นสุด (OSRM)',
                subtitle:
                    'คำนวณเส้นทางรวมทั้งรอบให้ประหยัดน้ำมันที่สุด (อาจไม่เริ่มจุดใกล้สุด)',
              ),
            ],
          ),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    await _optimizeRoute(mode: chosen);
  }

  Widget _routeModeTile({
    required BuildContext ctx,
    required RouteSortMode mode,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
  }) {
    final selected = _routeSortMode == mode;
    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? iconColor : Colors.black.withAlpha(22),
          width: selected ? 1.8 : 1,
        ),
      ),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: iconColor.withAlpha(32),
          child: Icon(icon, color: iconColor, size: 20),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
        trailing: selected
            ? Icon(Icons.check_circle, color: iconColor)
            : const Icon(Icons.chevron_right, color: Colors.grey),
        onTap: () => Navigator.pop(ctx, mode),
      ),
    );
  }

  Future<void> _optimizeRoute({RouteSortMode? mode}) async {
    final selectedMode = mode ?? _routeSortMode;
    final scoped = _clientScopedStops;
    final active = scoped
        .where((s) =>
            s.status == StopStatus.pending || s.status == StopStatus.deferred)
        .toList();
    final finished = scoped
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
      _routeSortMode = selectedMode;
      _busy = true;
      _busyText = 'กำลังจับ GPS สดและคำนวณเส้นทาง...';
    });

    // Always attempt a fresh live GPS fix so we don't optimize from stale coordinates!
    final gotFreshGps = await _captureCurrentLocation(
      silent: true,
      timeout: const Duration(seconds: 5),
    );
    final usedFallbackFirstStop = _currentLoc == null;
    final origin = _currentLoc ?? active.first.point!;

    final result = await RouteOptimizer.optimizeWithRealRoads(
      origin: origin,
      activeStops: active,
      depot: _depot,
      returnToDepot: _returnToDepot,
      vehicle: _vehicle,
      mode: selectedMode,
    );

    if (!mounted) return;
    setState(() {
      if (_activeClientId.isEmpty) {
        _stops
          ..clear()
          ..addAll(result.orderedStops)
          ..addAll(finished);
      } else {
        final otherClients =
            _stops.where((s) => s.clientId != _activeClientId).toList();
        _stops
          ..clear()
          ..addAll(result.orderedStops)
          ..addAll(finished)
          ..addAll(otherClients);
      }
      _roadPolyline = result.roadPolyline;
      _totalDistKm = result.totalDistanceKm;
      _totalDurationMin = result.totalDurationMinutes;
      _usedRealRoads = result.usedRealRoads;
      _busy = false;
      _busyText = '';
    });

    await _persist();
    _fitAllPoints();
    final scopeTag =
        _activeClient != null ? ' (${_activeClient!.name})' : '';
    final modeLabel = RouteOptimizer.sortModeLabel(selectedMode);
    final gpsWarn = usedFallbackFirstStop
        ? ' • ⚠️ ไม่พบ GPS จึงเริ่มจากจุดแรกแทน'
        : (!gotFreshGps ? ' • ใช้พิกัด GPS ล่าสุด' : '');
    _toast(
      result.usedRealRoads
          ? 'เรียงแบบ "$modeLabel" แล้ว$scopeTag (${result.totalDistanceKm.toStringAsFixed(1)} กม. • ~${result.totalDurationMinutes} นาที)$gpsWarn'
          : 'เรียงแบบ "$modeLabel" แล้ว$scopeTag (${result.totalDistanceKm.toStringAsFixed(1)} กม.)$gpsWarn',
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
    if (stop != null && stop.isWebOrder && stop.status == StopStatus.pending) {
      _pushWebOrderStatus(stop, 'delivering');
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
    final pending = _clientScopedStops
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
      _upsertSavedCustomerFromStop(stop, incrementDelivered: true);
    });
    _recomputeFallbackSummary();
    await _persist();
    _pushWebOrderStatus(
      stop,
      'delivered',
      paymentMethod: chosenPayment,
    );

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
              _pushWebOrderStatus(
                stop,
                'delivering',
                paymentMethod: prevPayment,
              );
            },
          ),
        ),
      );
  }

  Future<void> _deferStop(DeliveryStop stop) async {
    final prevStatus = stop.status;
    final prevIndex = _stops.indexOf(stop);

    setState(() {
      stop.status = StopStatus.deferred;
      if (_approachingStopId == stop.id) _approachingStopId = null;
      if (prevIndex >= 0 && prevIndex < _stops.length - 1) {
        _stops.removeAt(prevIndex);
        _stops.add(stop);
      }
    });
    _recomputeFallbackSummary();
    await _persist();

    if (!mounted) return;
    final next = _nextPendingStop;
    final msg = next == null || next.id == stop.id
        ? 'เลื่อนส่ง "${stop.displayTitle}" ไว้ท้ายคิวแล้ว'
        : 'เลื่อนส่ง "${stop.displayTitle}" แล้ว • จุดถัดไป: ${next.displayTitle}';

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
                final currentIdx = _stops.indexOf(stop);
                if (currentIdx >= 0 && prevIndex >= 0) {
                  _stops.removeAt(currentIdx);
                  _stops.insert(prevIndex.clamp(0, _stops.length), stop);
                }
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
    _pushWebOrderStatus(stop, 'failed', note: chosen);
    _toast('บันทึกส่งไม่สำเร็จ: $chosen');
  }

  Future<void> _showStopMenu(DeliveryStop stop) async {
    final client = _clientById(stop.clientId);
    final canSaveCustomer = stop.point != null &&
        SavedCustomer.normalizePhone(stop.phone).length >= 9;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              title: Row(
                children: [
                  Expanded(
                    child: Text(
                      stop.displayTitle,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  if (client != null) ...[
                    const SizedBox(width: 6),
                    _buildClientBadge(client.id),
                  ],
                ],
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (stop.hasTimeLimit) ...[
                    const SizedBox(height: 4),
                    _buildTimeLimitBadge(stop),
                  ],
                  if (stop.phone.isNotEmpty ||
                      stop.codAmount > 0 ||
                      stop.note.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      [
                        if (stop.phone.isNotEmpty) 'โทร: ${stop.phone}',
                        if (stop.codAmount > 0)
                          'COD: ฿${_formatMoney(stop.codAmount)}',
                        if (stop.note.isNotEmpty) stop.note,
                      ].join(' • '),
                    ),
                  ],
                ],
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: Icon(
                Icons.storefront_outlined,
                color: client != null
                    ? Color(client.colorValue)
                    : AppTheme.primaryPurple,
              ),
              title: Text(
                client != null
                    ? 'เปลี่ยนเจ้า / ย้ายลูกค้า (ตอนนี้: ${client.name})'
                    : 'ระบุเจ้า / ลูกค้าที่ใช้บริการ',
              ),
              onTap: () {
                Navigator.pop(ctx);
                _pickClientForStop(stop);
              },
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined, color: Colors.amber),
              title: const Text('เพิ่มรายละเอียด / แก้ไขข้อมูล (ชื่อ-เบอร์-COD)'),
              onTap: () {
                Navigator.pop(ctx);
                _openStopEditor(initial: stop, isEditing: true);
              },
            ),
            if (stop.isWebOrder &&
                stop.status != StopStatus.delivered &&
                _hasWebSyncConfig)
              ListTile(
                leading: const Icon(Icons.undo_rounded, color: Colors.orange),
                title: const Text('ปล่อยงานคืนโซน (ให้ไรเดอร์อื่นรับแทน)'),
                onTap: () {
                  Navigator.pop(ctx);
                  _releaseWebOrder(stop);
                },
              ),
            if (canSaveCustomer)
              ListTile(
                leading: const Icon(Icons.contacts_outlined,
                    color: AppTheme.successEmerald),
                title: const Text('บันทึกลงสมุดลูกค้าประจำ'),
                onTap: () async {
                  Navigator.pop(ctx);
                  setState(() => _upsertSavedCustomerFromStop(stop));
                  await _persist();
                  _toast('บันทึก "${stop.displayTitle}" ลงสมุดลูกค้าประจำแล้ว');
                },
              ),
            ListTile(
              leading: const Icon(Icons.volume_up_outlined,
                  color: AppTheme.primaryPurple),
              title: const Text('อ่านข้อมูลจุดส่งด้วยเสียงภาษาไทย'),
              onTap: () {
                Navigator.pop(ctx);
                _speakStop(stop);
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
              onTap: () {
                Navigator.pop(ctx);
                _deferStop(stop);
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
    final initialScoped = _clientScopedStops;
    if (initialScoped.isEmpty) return;

    var fuelText = '';
    var extraText = '';

    // Distinct clients that actually have stops in _stops (preserving order)
    final presentClientIds = <String>[];
    for (final s in _stops) {
      if (!presentClientIds.contains(s.clientId)) {
        presentClientIds.add(s.clientId);
      }
    }

    // Pre-filled custom fee values per present client from client's default rate
    final feeTexts = <String, String>{};
    for (final cid in presentClientIds) {
      final c = _clientById(cid);
      final delCount = _stops
          .where((s) => s.clientId == cid && s.status == StopStatus.delivered)
          .length;
      final autoFee = c != null ? c.calculateFee(delCount) : 0.0;
      feeTexts[cid] = autoFee > 0 ? autoFee.round().toString() : '';
    }

    final canPickScope =
        _activeClientId.isEmpty && presentClientIds.length > 1;
    var selectedScopeId = _activeClientId; // '' = all, or specific clientId

    final chosenScope = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final targetStops = selectedScopeId.isEmpty
              ? _stops
              : _stops.where((s) => s.clientId == selectedScopeId).toList();
          final targetClientIds = selectedScopeId.isEmpty
              ? presentClientIds
              : <String>[selectedScopeId];
          final delivered = targetStops
              .where((s) => s.status == StopStatus.delivered)
              .length;
          final cashTotal = targetStops
              .where((s) =>
                  s.status == StopStatus.delivered &&
                  (s.paymentMethod == PaymentMethod.cash ||
                      (s.paymentMethod == PaymentMethod.none &&
                          s.codAmount > 0)))
              .fold<double>(0, (sum, s) => sum + s.codAmount);
          final transferTotal = targetStops
              .where((s) =>
                  s.status == StopStatus.delivered &&
                  s.paymentMethod == PaymentMethod.transfer)
              .fold<double>(0, (sum, s) => sum + s.codAmount);
          final cod = cashTotal + transferTotal;
          final targetClient = _clientById(selectedScopeId);

          var totalCustomFee = 0.0;
          for (final cid in targetClientIds) {
            final raw = (feeTexts[cid] ?? '').replaceAll(',', '').trim();
            final parsed = double.tryParse(raw) ?? 0;
            if (parsed > 0) totalCustomFee += parsed;
          }
          final netToRemitTotal = cod - totalCustomFee;
          final fuelPreview =
              double.tryParse(fuelText.replaceAll(',', '').trim()) ?? 0;
          final extraPreview =
              double.tryParse(extraText.replaceAll(',', '').trim()) ?? 0;
          final totalExpPreview = fuelPreview + extraPreview;

          return AlertDialog(
            title: Text(
              targetClient != null
                  ? 'ปิดรอบ "${targetClient.name}"?'
                  : 'ปิดรอบวิ่ง & บันทึกบัญชี?',
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (canPickScope) ...[
                    const Text(
                      'เลือกขอบเขตที่จะปิดรอบ:',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        ChoiceChip(
                          label: Text('รวมทุกเจ้า (${_stops.length})',
                              style: const TextStyle(fontSize: 12)),
                          selected: selectedScopeId.isEmpty,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) =>
                              setDialogState(() => selectedScopeId = ''),
                        ),
                        ..._clients
                            .where((c) => presentClientIds.contains(c.id))
                            .map((c) {
                          final cnt = _countStopsForClient(c.id);
                          return ChoiceChip(
                            avatar: Icon(Icons.circle,
                                size: 10, color: Color(c.colorValue)),
                            label: Text('${c.name} ($cnt)',
                                style: const TextStyle(fontSize: 12)),
                            selected: selectedScopeId == c.id,
                            selectedColor: Color(c.colorValue).withAlpha(45),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) =>
                                setDialogState(() => selectedScopeId = c.id),
                          );
                        }),
                      ],
                    ),
                    const SizedBox(height: 10),
                  ],
                  Text(
                    'ส่งสำเร็จ $delivered/${targetStops.length} จุด\n'
                    '💵 เงินสด: ฿${_formatMoney(cashTotal)}\n'
                    '📱 เงินโอน: ฿${_formatMoney(transferTotal)}\n'
                    '💰 รวม COD: ฿${_formatMoney(cod)}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 10),
                  const Divider(height: 12),
                  const Text(
                    'ค่ารอบจัดส่ง (กำหนดเองได้ • หักออกจากยอดแต่ละเจ้า):',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.grey,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...targetClientIds.map((cid) {
                    final c = _clientById(cid);
                    final name = c?.name ?? 'ไม่ระบุเจ้า';
                    final color =
                        c != null ? Color(c.colorValue) : AppTheme.primaryPurple;
                    final cStops =
                        _stops.where((s) => s.clientId == cid).toList();
                    final cDel = cStops
                        .where((s) => s.status == StopStatus.delivered)
                        .length;
                    final cCod = cStops
                        .where((s) => s.status == StopStatus.delivered)
                        .fold<double>(0, (sum, s) => sum + s.codAmount);
                    final cFee = double.tryParse(
                            (feeTexts[cid] ?? '').replaceAll(',', '').trim()) ??
                        0;
                    final cleanFee = cFee > 0 ? cFee : 0.0;
                    final cNet = cCod - cleanFee;
                    final rateHint = c != null && c.feeRate > 0
                        ? ' • ${c.feeLabel}'
                        : '';
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextFormField(
                            key: ValueKey('finish_fee_$cid'),
                            initialValue: feeTexts[cid],
                            keyboardType: TextInputType.number,
                            onChanged: (v) =>
                                setDialogState(() => feeTexts[cid] = v),
                            decoration: InputDecoration(
                              labelText:
                                  'ค่ารอบ $name ($cDel/${cStops.length} จุด$rateHint)',
                              hintText: 'กรอกค่ารอบ (บาท)',
                              suffixText: '฿',
                              prefixIcon: Icon(
                                Icons.two_wheeler,
                                size: 18,
                                color: color,
                              ),
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'COD ฿${_formatMoney(cCod)} - ค่ารอบ ฿${_formatMoney(cleanFee)} = คืนร้าน ฿${_formatMoney(cNet)}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: cNet >= 0
                                  ? AppTheme.primaryPurple
                                  : AppTheme.urgentRose,
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                  if (totalCustomFee > 0) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppTheme.primaryPurple.withAlpha(20),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppTheme.primaryPurple.withAlpha(65),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '🛵 ค่ารอบรวม: ฿${_formatMoney(totalCustomFee)}',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            '🏦 ยอดสุทธิส่งคืนร้านรวม: ฿${_formatMoney(netToRemitTotal)}',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: netToRemitTotal >= 0
                                  ? AppTheme.successEmerald
                                  : AppTheme.urgentRose,
                            ),
                          ),
                          if (totalExpPreview > 0)
                            Text(
                              '💼 รายได้สุทธิไรเดอร์ (ค่ารอบ-จ่าย): ฿${_formatMoney(totalCustomFee - totalExpPreview)}',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.primaryPurple,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  TextFormField(
                    initialValue: fuelText,
                    keyboardType: TextInputType.number,
                    onChanged: (v) => setDialogState(() => fuelText = v),
                    decoration: const InputDecoration(
                      labelText: 'ค่าน้ำมันรอบนี้ (บาท - ไม่บังคับ)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    initialValue: extraText,
                    keyboardType: TextInputType.number,
                    onChanged: (v) => setDialogState(() => extraText = v),
                    decoration: const InputDecoration(
                      labelText: 'ค่าใช้จ่ายอื่น / ทางด่วน (บาท)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    targetClient != null
                        ? 'จะบันทึกและเคลียร์เฉพาะรายการของ "${targetClient.name}" (ออเดอร์ของเจ้าอื่นจะยังคงอยู่ครับ)'
                        : 'รายการทั้งหมดจะถูกเก็บไว้ในแท็บ "ประวัติ & บัญชี COD" และสามารถแชร์สรุปยอดหักค่ารอบแยกเจ้าได้ครับ',
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('ยกเลิก'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, selectedScopeId),
                child: Text(
                  targetClient != null
                      ? 'ปิดรอบ ${targetClient.name}'
                      : 'ปิดรอบเลย',
                ),
              ),
            ],
          );
        },
      ),
    );

    if (chosenScope == null) return;

    final fuelCost = double.tryParse(fuelText.replaceAll(',', '')) ?? 0;
    final extraExpense = double.tryParse(extraText.replaceAll(',', '')) ?? 0;

    final savedFees = <String, double>{};
    var savedTotalFee = 0.0;
    final scopeIds =
        chosenScope.isEmpty ? presentClientIds : <String>[chosenScope];
    for (final cid in scopeIds) {
      final raw = (feeTexts[cid] ?? '').replaceAll(',', '').trim();
      final v = double.tryParse(raw) ?? 0;
      if (v > 0) {
        savedFees[cid] = v;
        savedTotalFee += v;
      }
    }

    final closingStops = chosenScope.isEmpty
        ? _stops.map((s) => s.copyWith()).toList()
        : _stops
            .where((s) => s.clientId == chosenScope)
            .map((s) => s.copyWith())
            .toList();
    if (closingStops.isEmpty) return;

    final closingClient = _clientById(chosenScope);
    final nameSnapshot = <String, String>{};
    for (final s in closingStops) {
      if (s.clientId.isNotEmpty) {
        final c = _clientById(s.clientId);
        if (c != null) nameSnapshot[c.id] = c.name;
      }
    }

    final round = DeliveryRound(
      id: 'rd_${DateTime.now().millisecondsSinceEpoch}',
      finishedAt: DateTime.now(),
      stops: closingStops,
      totalDistanceKm: chosenScope == _activeClientId ? _totalDistKm : 0,
      fuelCost: fuelCost,
      extraExpense: extraExpense,
      roundFee: savedTotalFee,
      clientFees: savedFees,
      clientId: chosenScope,
      clientName: closingClient?.name ?? '',
      clientNames: nameSnapshot,
    );

    setState(() {
      _history.insert(0, round);
      if (chosenScope.isEmpty) {
        _stops.clear();
      } else {
        _stops.removeWhere((s) => s.clientId == chosenScope);
      }
      _roadPolyline = [];
      _approachingStopId = null;
      _announcedArrivalIds.clear();
      _tab = 1;
    });
    _recomputeFallbackSummary();
    await _persist();
    _toast(
      closingClient != null
          ? 'ปิดรอบ "${closingClient.name}" และบันทึกยอด COD แล้ว'
          : 'บันทึกประวัติรอบวิ่งเรียบร้อยแล้ว',
    );
  }

  // ---------------------------------------------------------------------------
  // Computed getters (scoped to active client or all clients)
  // ---------------------------------------------------------------------------

  DeliveryStop? get _nextPendingStop {
    final scoped = _clientScopedStops;
    for (final s in scoped) {
      if (s.status == StopStatus.pending) return s;
    }
    for (final s in scoped) {
      if (s.status == StopStatus.deferred) return s;
    }
    return null;
  }

  int get _deliveredCount =>
      _clientScopedStops.where((s) => s.status == StopStatus.delivered).length;
  double get _codTotal =>
      _clientScopedStops.fold(0, (sum, s) => sum + s.codAmount);
  double get _codCollected => _clientScopedStops
      .where((s) => s.status == StopStatus.delivered)
      .fold(0, (sum, s) => sum + s.codAmount);

  List<DeliveryStop> get _filteredStops {
    final scoped = _clientScopedStops;
    return switch (_filter) {
      'timed' => scoped.where((s) => s.hasTimeLimit).toList(),
      'pending' => scoped.where((s) => s.status == StopStatus.pending).toList(),
      'delivered' =>
        scoped.where((s) => s.status == StopStatus.delivered).toList(),
      'issue' => scoped
          .where((s) =>
              s.status == StopStatus.failed || s.status == StopStatus.deferred)
          .toList(),
      _ => scoped,
    };
  }

  (DeliveryStop, TimeLimitStatus)? _mostUrgentTimedStop(
      List<DeliveryStop> stops) {
    (DeliveryStop, TimeLimitStatus)? best;
    for (final s in stops) {
      if (s.status != StopStatus.pending && s.status != StopStatus.deferred) {
        continue;
      }
      final st = s.evaluateTimeLimit();
      if (st == null) continue;
      if (st.urgency != TimeUrgency.overdue &&
          st.urgency != TimeUrgency.urgent) {
        continue;
      }
      if (best == null || st.minutesRemaining < best.$2.minutesRemaining) {
        best = (s, st);
      }
    }
    return best;
  }

  Widget _buildTimeLimitBadge(DeliveryStop stop) {
    if (!stop.hasTimeLimit) return const SizedBox.shrink();
    final isDone =
        stop.status == StopStatus.delivered || stop.status == StopStatus.failed;
    final st = isDone ? null : stop.evaluateTimeLimit();
    final riskyEta = !isDone && stop.isEtaRisky();

    final Color fg;
    final Color bg;
    final IconData icon;
    final String text;

    if (isDone || st == null) {
      fg = Colors.grey.shade700;
      bg = Colors.grey.withAlpha(28);
      icon = Icons.schedule;
      text = 'จำกัดเวลา: ${stop.timeLimitLabel}';
    } else {
      switch (st.urgency) {
        case TimeUrgency.overdue:
          fg = Colors.white;
          bg = AppTheme.urgentRose;
          icon = Icons.alarm_off;
        case TimeUrgency.urgent:
          fg = Colors.white;
          bg = AppTheme.urgentRose;
          icon = Icons.alarm_on;
        case TimeUrgency.soon:
          fg = Colors.orange.shade900;
          bg = AppTheme.codAmber.withAlpha(48);
          icon = Icons.hourglass_bottom;
        case TimeUrgency.waiting:
          fg = Colors.blue.shade800;
          bg = Colors.blue.withAlpha(32);
          icon = Icons.schedule;
        case TimeUrgency.normal:
          fg = AppTheme.primaryPurple;
          bg = AppTheme.primaryPurple.withAlpha(26);
          icon = Icons.schedule;
      }
      text = riskyEta
          ? '${st.label} • ⚠️ ETA ~${stop.etaMinutes}น.'
          : st.label;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: fg == Colors.white ? bg : fg.withAlpha(110),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: fg),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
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

  Widget _buildClientBadge(
    String clientId, {
    bool compact = false,
    bool onDarkBg = false,
    bool showFeeRate = false,
  }) {
    final client = _clientById(clientId);
    final color = client != null ? Color(client.colorValue) : Colors.grey;
    final baseName = client?.name ?? 'ไม่ระบุเจ้า';
    final label = showFeeRate && client != null && client.feeRate > 0
        ? '$baseName (${client.feeLabel})'
        : baseName;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: compact ? 1.5 : 2.5,
      ),
      decoration: BoxDecoration(
        color: onDarkBg ? Colors.white.withAlpha(235) : color.withAlpha(32),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(
          color: onDarkBg ? Colors.white : color.withAlpha(130),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: compact ? 7 : 8,
            height: compact ? 7 : 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 10.5 : 11.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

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
    final scoped = _clientScopedStops;
    for (var i = 0; i < scoped.length; i++) {
      final stop = scoped[i];
      if (stop.point == null) continue;
      final unpaired = _isUnpairedPin(stop);
      final client = _clientById(stop.clientId);
      final baseColor = client != null
          ? Color(client.colorValue)
          : _statusColor(stop.status);
      final pinColor = stop.status == StopStatus.delivered
          ? baseColor.withAlpha(185)
          : baseColor;

      IconData? statusOverlayIcon;
      Color? statusOverlayBg;
      if (stop.status == StopStatus.delivered) {
        statusOverlayIcon = Icons.check;
        statusOverlayBg = AppTheme.successEmerald;
      } else if (stop.status == StopStatus.failed) {
        statusOverlayIcon = Icons.close;
        statusOverlayBg = AppTheme.urgentRose;
      } else if (stop.status == StopStatus.deferred) {
        statusOverlayIcon = Icons.pause;
        statusOverlayBg = AppTheme.codAmber;
      }

      final activeTimeSt = (stop.status == StopStatus.pending ||
              stop.status == StopStatus.deferred)
          ? stop.evaluateTimeLimit()
          : null;
      final isUrgentPin = activeTimeSt != null &&
          (activeTimeSt.urgency == TimeUrgency.overdue ||
              activeTimeSt.urgency == TimeUrgency.urgent);

      final diameter = unpaired ? 38.0 : 34.0;
      markers.add(
        Marker(
          point: stop.point!,
          width: 44,
          height: 44,
          child: GestureDetector(
            onTap: () => _showStopMenu(stop),
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: diameter,
                  height: diameter,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: pinColor,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: isUrgentPin
                          ? AppTheme.urgentRose
                          : unpaired
                              ? Colors.amberAccent
                              : Colors.white,
                      width: (unpaired || isUrgentPin) ? 3.5 : 2.5,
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
                if (statusOverlayIcon != null && statusOverlayBg != null)
                  Positioned(
                    right: 1,
                    top: 1,
                    child: Container(
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        color: statusOverlayBg,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 1.5),
                      ),
                      child: Icon(
                        statusOverlayIcon,
                        size: 10,
                        color: Colors.white,
                      ),
                    ),
                  ),
                if (activeTimeSt != null)
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        color: isUrgentPin
                            ? AppTheme.urgentRose
                            : AppTheme.codAmber,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 1.5),
                      ),
                      child: const Icon(
                        Icons.schedule,
                        size: 10,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    return markers;
  }

  List<Polyline> _buildPolylines() {
    final activeColor = _activeClient != null
        ? Color(_activeClient!.colorValue)
        : (_usedRealRoads
            ? AppTheme.brightPurple
            : AppTheme.primaryPurple.withAlpha(200));
    if (_roadPolyline.length >= 2) {
      return [
        Polyline(
          points: _roadPolyline,
          color: activeColor,
          strokeWidth: 5.0,
        ),
      ];
    }
    final pts = <LatLng>[
      if (_currentLoc != null) _currentLoc!,
      ..._clientScopedStops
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
        color: (_activeClient != null
                ? Color(_activeClient!.colorValue)
                : AppTheme.brightPurple)
            .withAlpha(155),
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
            clients: _clients,
            onReopenUnfinished: (unfinishedStops) {
              final pending = unfinishedStops
                  .map((s) => s.copyWith(
                        id: 'st_${DateTime.now().microsecondsSinceEpoch}_${s.id}',
                        status: StopStatus.pending,
                      ))
                  .toList();
              if (pending.isEmpty) return;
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
            onUpdateFees: (roundId, clientFees, roundFee) {
              setState(() {
                final idx = _history.indexWhere((r) => r.id == roundId);
                if (idx != -1) {
                  _history[idx].clientFees = clientFees;
                  _history[idx].roundFee = roundFee;
                }
              });
              _persist();
              _toast('อัปเดตค่ารอบเรียบร้อยแล้ว');
            },
            onToggleClientSettled: (roundId, clientId, settled) {
              setState(() {
                final idx = _history.indexWhere((r) => r.id == roundId);
                if (idx != -1) {
                  _history[idx].clientSettled[clientId] = settled;
                }
              });
              _persist();
              _toast(settled
                  ? 'บันทึกเคลียร์ยอดคืนร้านแล้ว ✅'
                  : 'เปลี่ยนกลับเป็นรอโอนคืนร้านแล้ว');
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
          const NavigationDestination(
            icon: Icon(Icons.history_outlined),
            selectedIcon: Icon(Icons.history),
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
    final scopedStops = _clientScopedStops;
    final nextStop = _nextPendingStop;
    final activeClient = _activeClient;
    final pinningClient = _clientById(_effectiveNewStopClientId);

    // Build per-client breakdown pills when viewing All Clients and >1 client has stops
    final activeClientIdsInStops = _stops.map((s) => s.clientId).toSet();
    final showPerClientBreakdown =
        _activeClientId.isEmpty && activeClientIdsInStops.length > 1;

    return Stack(
      children: [
        // 1. Fullscreen OpenStreetMap / Satellite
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
                            onChanged: (_) => setState(() {
                              if (_searchCtrl.text.trim().isEmpty) {
                                _searchHits = [];
                                _searchNotFoundQuery = '';
                              }
                            }),
                            onSubmitted: (_) => _searchPlaces(),
                            decoration: const InputDecoration(
                              hintText: 'ค้นหาสถานที่ / ชื่อร้าน / พิกัด / ลูกค้าประจำ...',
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
                              setState(() {
                                _searchHits = [];
                                _searchNotFoundQuery = '';
                              });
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
                      constraints: const BoxConstraints(maxHeight: 260),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: _searchHits.length + 1,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          if (i == _searchHits.length) {
                            return ListTile(
                              dense: true,
                              leading: const Icon(Icons.open_in_new,
                                  size: 18, color: Colors.blue),
                              title: const Text(
                                'ไม่เจอจุดที่ต้องการ? เปิดหาใน Google Maps',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.blue,
                                ),
                              ),
                              subtitle: const Text(
                                'เจอแล้วกด "แชร์" → เลือก Delivery Navigator พิกัดเข้าทันที',
                                style: TextStyle(fontSize: 11),
                              ),
                              onTap: () =>
                                  _openGoogleMapsSearch(_searchCtrl.text),
                            );
                          }
                          final h = _searchHits[i];
                          final distKm = _currentLoc != null
                              ? RouteOptimizer.haversineKm(
                                  _currentLoc!, h.point)
                              : null;
                          final badgeColor = switch (h.source) {
                            'ลูกค้าประจำ' => AppTheme.successEmerald,
                            'Google' => Colors.blue.shade700,
                            'พิกัด' => Colors.amber.shade900,
                            _ => AppTheme.primaryPurple,
                          };
                          final leadingIcon = switch (h.source) {
                            'ลูกค้าประจำ' => Icons.contacts_rounded,
                            'พิกัด' => Icons.my_location,
                            'Google' => Icons.location_on,
                            _ => Icons.place_outlined,
                          };
                          return ListTile(
                            dense: true,
                            leading: Icon(leadingIcon, color: badgeColor),
                            title: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    h.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w700),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 1.5),
                                  decoration: BoxDecoration(
                                    color: badgeColor.withAlpha(28),
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                  child: Text(
                                    h.source,
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                      color: badgeColor,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            subtitle: Text(
                              [
                                if (distKm != null)
                                  'ห่าง ${_formatDistanceThai(distKm)}',
                                if (h.subtitle.isNotEmpty) h.subtitle,
                              ].join(' • '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () async {
                              if (_stops.length >= 200) {
                                _toast('รอบนี้ครบ 200 จุดแล้ว');
                                return;
                              }
                              final mc = h.matchedCustomer;
                              final targetCid = _activeClientId.isNotEmpty
                                  ? _activeClientId
                                  : (mc != null && mc.clientId.isNotEmpty
                                      ? mc.clientId
                                      : _effectiveNewStopClientId);
                              final stop = DeliveryStop(
                                id: 'st_${DateTime.now().microsecondsSinceEpoch}',
                                clientId: targetCid,
                                customerName: h.title,
                                address: mc != null && mc.address.isNotEmpty
                                    ? mc.address
                                    : '${h.title} ${h.subtitle}'.trim(),
                                phone: mc?.phone ?? '',
                                note: mc?.note ?? '',
                                timeConstraintType: mc?.timeConstraintType ??
                                    DeliveryTimeConstraintType.none,
                                timeWindowStart: mc?.timeWindowStart ?? '',
                                timeWindowEnd: mc?.timeWindowEnd ?? '',
                                hasCustomerInfo: mc != null,
                                lat: h.point.latitude,
                                lng: h.point.longitude,
                              );
                              setState(() {
                                _searchHits = [];
                                _searchNotFoundQuery = '';
                              });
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
                              _showQuickAddedSnack(
                                  stop, _clientScopedStops.length);
                            },
                          );
                        },
                      ),
                    ),
                  ),

                if (_searchHits.isEmpty && _searchNotFoundQuery.isNotEmpty)
                  Card(
                    margin: const EdgeInsets.only(top: 6),
                    elevation: 6,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      child: Row(
                        children: [
                          const Icon(Icons.search_off_rounded,
                              color: Colors.orange, size: 22),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'ไม่พบ "$_searchNotFoundQuery"',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13,
                                  ),
                                ),
                                const Text(
                                  'กดเปิดค้นใน Google Maps แล้วแชร์กลับมาได้เลย',
                                  style: TextStyle(
                                      fontSize: 11.5, color: Colors.grey),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          FilledButton.tonalIcon(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 36),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                            ),
                            onPressed: () =>
                                _openGoogleMapsSearch(_searchNotFoundQuery),
                            icon: const Icon(Icons.map_outlined, size: 16),
                            label: const Text('Google Maps',
                                style: TextStyle(fontSize: 12)),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.close, size: 16),
                            onPressed: () =>
                                setState(() => _searchNotFoundQuery = ''),
                          ),
                        ],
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
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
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
                                            : 'โหมดปักหมุด (${pinningClient?.name ?? 'ทั่วไป'}: ${_countStopsForClient(_effectiveNewStopClientId)} จุด)',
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
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 14),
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
                        if (_pickTarget == _PickTarget.newStop &&
                            _clients.length > 1) ...[
                          const SizedBox(height: 6),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: _clients.map((c) {
                                final selected =
                                    _effectiveNewStopClientId == c.id;
                                return Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: ChoiceChip(
                                    avatar: Icon(
                                      Icons.circle,
                                      size: 10,
                                      color: Color(c.colorValue),
                                    ),
                                    label: Text(
                                      '${c.name} (${_countStopsForClient(c.id)})',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: selected
                                            ? FontWeight.w800
                                            : FontWeight.w600,
                                        color: selected
                                            ? AppTheme.primaryPurple
                                            : Colors.white,
                                      ),
                                    ),
                                    backgroundColor: Colors.white.withAlpha(38),
                                    selectedColor: Colors.white,
                                    side: BorderSide(
                                      color: selected
                                          ? Colors.white
                                          : Colors.white54,
                                    ),
                                    selected: selected,
                                    visualDensity: VisualDensity.compact,
                                    onSelected: (_) {
                                      setState(() {
                                        _pinningClientId = c.id;
                                        if (_activeClientId.isNotEmpty) {
                                          _activeClientId = c.id;
                                          _roadPolyline = [];
                                        }
                                      });
                                      _recomputeFallbackSummary();
                                      _persist();
                                    },
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ],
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

                Builder(
                  builder: (_) {
                    if (_pickTarget != _PickTarget.none) {
                      return const SizedBox.shrink();
                    }
                    final urgent = _mostUrgentTimedStop(scopedStops);
                    if (urgent == null) return const SizedBox.shrink();
                    final (uStop, uStatus) = urgent;
                    return Card(
                      margin: const EdgeInsets.only(top: 6),
                      color: AppTheme.urgentRose,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        child: Row(
                          children: [
                            const Icon(Icons.alarm_on,
                                color: Colors.white, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${uStop.displayTitle} • ${uStatus.label}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.white,
                                foregroundColor: AppTheme.urgentRose,
                                minimumSize: const Size(0, 32),
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                              ),
                              onPressed: () => _navigateSingle(uStop),
                              child: const Text('นำทาง'),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),

                if (_pickTarget == _PickTarget.none &&
                    scopedStops.any(_isUnpairedPin))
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
                              'หมุดเปล่าที่ยังไม่ได้ใส่ข้อมูล ${scopedStops.where(_isUnpairedPin).length} จุด',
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
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12),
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
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'toggle_sunlight',
                tooltip: widget.sunlightMode
                    ? 'ปิดโหมดสู้แดด (กลับเป็นธีมปกติ)'
                    : 'เปิดโหมดสู้แดด (สีชัดคอนทราสต์สูง)',
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                backgroundColor:
                    widget.sunlightMode ? AppTheme.codAmber : cs.surface,
                foregroundColor:
                    widget.sunlightMode ? Colors.black : cs.onSurface,
                onPressed: () {
                  final next = !widget.sunlightMode;
                  widget.onSunlightModeChanged?.call(next);
                  _persist();
                  _toast(next
                      ? 'เปิดโหมดสู้แดด (คอนทราสต์สูง) แล้ว ☀️'
                      : 'ปิดโหมดสู้แดดแล้ว');
                },
                child: Icon(
                  widget.sunlightMode
                      ? Icons.wb_sunny
                      : Icons.wb_sunny_outlined,
                ),
              ),
            ],
          ),
        ),

        // 4. Draggable Bottom Queue Sheet (Modern Grab / LINE MAN Style)
        DraggableScrollableSheet(
          initialChildSize: 0.48,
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
                  // Drag handle + Client Switcher + Summary + Action Bar + Next Stop Hero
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
                          const SizedBox(height: 10),

                          // Client / Sender Switcher Strip
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                ChoiceChip(
                                  label: Text(
                                    'รวมทุกเจ้า (${_stops.length})',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  selected: _activeClientId.isEmpty,
                                  visualDensity: VisualDensity.compact,
                                  onSelected: (_) => _selectActiveClient(''),
                                ),
                                ..._clients.map((c) {
                                  final cnt = _countStopsForClient(c.id);
                                  final selected = _activeClientId == c.id;
                                  final cColor = Color(c.colorValue);
                                  return Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: ChoiceChip(
                                      avatar: Icon(
                                        Icons.circle,
                                        size: 11,
                                        color: cColor,
                                      ),
                                      label: Text(
                                        '${c.name} ($cnt)',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: selected
                                              ? FontWeight.w800
                                              : FontWeight.w600,
                                        ),
                                      ),
                                      selected: selected,
                                      selectedColor: cColor.withAlpha(48),
                                      side: selected
                                          ? BorderSide(
                                              color: cColor, width: 1.4)
                                          : null,
                                      visualDensity: VisualDensity.compact,
                                      onSelected: (_) =>
                                          _selectActiveClient(c.id),
                                    ),
                                  );
                                }),
                                Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: ActionChip(
                                    avatar: const Icon(Icons.tune,
                                        size: 15,
                                        color: AppTheme.primaryPurple),
                                    label: const Text(
                                      'จัดการเจ้า',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _openClientManager,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 8),

                          // Compact Modern Stats Strip
                          Row(
                            children: [
                              _miniStat(
                                'ส่งแล้ว',
                                '$_deliveredCount/${scopedStops.length}',
                                activeClient != null
                                    ? Color(activeClient.colorValue)
                                        .withAlpha(32)
                                    : AppTheme.primaryPurple.withAlpha(24),
                                Icons.check_circle_outline,
                                activeClient != null
                                    ? Color(activeClient.colorValue)
                                    : AppTheme.primaryPurple,
                              ),
                              const SizedBox(width: 6),
                              _miniStat(
                                activeClient != null
                                    ? 'COD (${activeClient.name})'
                                    : 'เก็บ COD',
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

                          // Live delivery fee & net-to-remit strip for active client
                          if (activeClient != null &&
                              activeClient.feeRate > 0) ...[
                            const SizedBox(height: 8),
                            Builder(
                              builder: (_) {
                                final liveFee =
                                    activeClient.calculateFee(_deliveredCount);
                                final netRemit = _codCollected - liveFee;
                                final cColor = Color(activeClient.colorValue);
                                return Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 7),
                                  decoration: BoxDecoration(
                                    color: cColor.withAlpha(22),
                                    borderRadius: BorderRadius.circular(12),
                                    border:
                                        Border.all(color: cColor.withAlpha(90)),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(Icons.two_wheeler,
                                          size: 15, color: cColor),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          'ค่ารอบ (${activeClient.feeLabel}): ฿${_formatMoney(liveFee)}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: cColor,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        'คืนร้าน ฿${_formatMoney(netRemit)}',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w800,
                                          color: netRemit >= 0
                                              ? AppTheme.successEmerald
                                              : AppTheme.urgentRose,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],

                          // Per-client COD quick breakdown when viewing All Clients
                          if (showPerClientBreakdown) ...[
                            const SizedBox(height: 8),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  ..._clients
                                      .where((c) => activeClientIdsInStops
                                          .contains(c.id))
                                      .map((c) {
                                    final cStops = _stops
                                        .where((s) => s.clientId == c.id)
                                        .toList();
                                    final cDel = cStops
                                        .where((s) =>
                                            s.status == StopStatus.delivered)
                                        .length;
                                    final cCod = cStops
                                        .where((s) =>
                                            s.status == StopStatus.delivered)
                                        .fold<double>(
                                            0, (sum, s) => sum + s.codAmount);
                                    final cFee = c.calculateFee(cDel);
                                    final cNet = cCod - cFee;
                                    final cColor = Color(c.colorValue);
                                    return Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(10),
                                        onTap: () => _selectActiveClient(c.id),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 9, vertical: 5),
                                          decoration: BoxDecoration(
                                            color: cColor.withAlpha(24),
                                            borderRadius:
                                                BorderRadius.circular(10),
                                            border: Border.all(
                                                color: cColor.withAlpha(110)),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Container(
                                                width: 8,
                                                height: 8,
                                                decoration: BoxDecoration(
                                                  color: cColor,
                                                  shape: BoxShape.circle,
                                                ),
                                              ),
                                              const SizedBox(width: 5),
                                              Text(
                                                cFee > 0
                                                    ? '${c.name}: $cDel/${cStops.length} • ฿${_formatMoney(cCod)} - ค่ารอบ ฿${_formatMoney(cFee)} = คืน ฿${_formatMoney(cNet)}'
                                                    : '${c.name}: $cDel/${cStops.length} • ฿${_formatMoney(cCod)}',
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: cColor,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    );
                                  }),
                                ],
                              ),
                            ),
                          ],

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
                                  onPressed:
                                      _busy ? null : _showOptimizeRoutePicker,
                                  icon:
                                      const Icon(Icons.auto_awesome, size: 17),
                                  label: const Text('เรียงเส้นทาง',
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

                          // Quick Rider Tools Strip (Zone Pool, Web Sync, Load Sequence, Customer Book, Wakelock)
                          const SizedBox(height: 8),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                if (_hasWebSyncConfig) ...[
                                  ActionChip(
                                    avatar: Icon(
                                      Icons.inbox_rounded,
                                      size: 15,
                                      color: _webPoolOrders
                                              .any((o) => o.inMyZone)
                                          ? Colors.amber.shade900
                                          : AppTheme.primaryPurple,
                                    ),
                                    backgroundColor: _webPoolOrders
                                            .any((o) => o.inMyZone)
                                        ? Colors.amber.shade100
                                        : null,
                                    label: Text(
                                      _webPoolOrders.isNotEmpty
                                          ? 'คัดงานโซน (${_webPoolOrders.where((o) => o.inMyZone).length})'
                                          : 'คัดงานโซน',
                                      style: const TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800),
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _webSyncing
                                        ? null
                                        : _openZonePoolSheet,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                ActionChip(
                                  avatar: _webSyncing
                                      ? const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2),
                                        )
                                      : Icon(
                                          Icons.sync_rounded,
                                          size: 15,
                                          color: _hasWebSyncConfig
                                              ? AppTheme.primaryPurple
                                              : Colors.grey,
                                        ),
                                  label: Text(
                                    _webSyncing
                                        ? 'กำลังซิงค์...'
                                        : (_hasWebSyncConfig
                                            ? 'ซิงค์เว็บ'
                                            : 'เชื่อมเว็บสั่งอาหาร'),
                                    style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700),
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: _webSyncing
                                      ? null
                                      : () => _syncFromWeb(silent: false),
                                ),
                                const SizedBox(width: 6),
                                ActionChip(
                                  avatar: const Icon(Icons.inventory_2_outlined,
                                      size: 15, color: AppTheme.primaryPurple),
                                  label: const Text(
                                    'จัดของขึ้นรถ',
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700),
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: _openLoadSequenceSheet,
                                ),
                                const SizedBox(width: 6),
                                ActionChip(
                                  avatar: const Icon(Icons.contacts_outlined,
                                      size: 15, color: AppTheme.successEmerald),
                                  label: Text(
                                    'ลูกค้าประจำ (${_savedCustomers.length})',
                                    style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700),
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: _openCustomerBook,
                                ),
                                const SizedBox(width: 6),
                                FilterChip(
                                  avatar: Icon(
                                    _keepScreenOn
                                        ? Icons.screen_lock_portrait
                                        : Icons.phonelink_lock_outlined,
                                    size: 15,
                                    color: _keepScreenOn
                                        ? AppTheme.successEmerald
                                        : Colors.grey,
                                  ),
                                  label: Text(
                                    _keepScreenOn
                                        ? 'จอเปิดค้างอยู่'
                                        : 'เปิดจอค้าง',
                                    style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700),
                                  ),
                                  selected: _keepScreenOn,
                                  selectedColor:
                                      AppTheme.successEmerald.withAlpha(38),
                                  visualDensity: VisualDensity.compact,
                                  onSelected: (v) async {
                                    await _setKeepScreenOn(v);
                                    _toast(v
                                        ? 'เปิดหน้าจอค้างตลอดระหว่างวิ่งงานแล้ว'
                                        : 'ปิดโหมดหน้าจอค้างแล้ว');
                                  },
                                ),
                              ],
                            ),
                          ),

                          // Modern Grab/LINE MAN Style Next Stop Hero Card
                          if (nextStop != null) ...[
                            const SizedBox(height: 10),
                            Builder(
                              builder: (_) {
                                final distMeKm = _distanceFromMeKm(nextStop);
                                final nearest = _nearestActiveStop;
                                final isNearest = nearest?.id == nextStop.id;
                                return Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color:
                                          AppTheme.primaryPurple.withAlpha(65),
                                      width: 1.2,
                                    ),
                                    color: cs.surface,
                                    boxShadow: [
                                      BoxShadow(
                                        color: AppTheme.primaryPurple
                                            .withAlpha(28),
                                        blurRadius: 12,
                                        offset: const Offset(0, 4),
                                      ),
                                    ],
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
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
                                                size: 16,
                                                color: Colors.amberAccent),
                                            const SizedBox(width: 5),
                                            const Text(
                                              'จุดส่งถัดไป',
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w800,
                                                color: Colors.white,
                                              ),
                                            ),
                                            if (nextStop
                                                .clientId.isNotEmpty) ...[
                                              const SizedBox(width: 6),
                                              Flexible(
                                                child: _buildClientBadge(
                                                  nextStop.clientId,
                                                  compact: true,
                                                  onDarkBg: true,
                                                ),
                                              ),
                                            ],
                                            const Spacer(),
                                            if (distMeKm != null)
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 7,
                                                        vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: isNearest
                                                      ? AppTheme.successEmerald
                                                      : Colors.white
                                                          .withAlpha(42),
                                                  borderRadius:
                                                      BorderRadius.circular(99),
                                                ),
                                                child: Text(
                                                  isNearest
                                                      ? '📍 ใกล้สุด ${_formatDistanceThai(distMeKm)}'
                                                      : '📍 ${_formatDistanceThai(distMeKm)}',
                                                  style: const TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w800,
                                                    color: Colors.white,
                                                  ),
                                                ),
                                              )
                                            else if (nextStop.etaMinutes !=
                                                null)
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: Colors.white
                                                      .withAlpha(42),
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
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 2),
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
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    nextStop.displayTitle,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      fontSize: 16.5,
                                                      fontWeight:
                                                          FontWeight.w900,
                                                    ),
                                                  ),
                                                ),
                                                IconButton(
                                                  tooltip:
                                                      'อ่านข้อมูลด้วยเสียงไทย',
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                  icon: const Icon(
                                                    Icons.volume_up_outlined,
                                                    size: 20,
                                                    color:
                                                        AppTheme.primaryPurple,
                                                  ),
                                                  onPressed: () => _speakStop(
                                                    nextStop,
                                                    distanceMeters: distMeKm !=
                                                            null
                                                        ? (distMeKm * 1000)
                                                            .round()
                                                        : null,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            if (nextStop.hasTimeLimit) ...[
                                              const SizedBox(height: 4),
                                              _buildTimeLimitBadge(nextStop),
                                            ],
                                            if (nextStop.note.isNotEmpty) ...[
                                              const SizedBox(height: 3),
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
                                                    style:
                                                        FilledButton.styleFrom(
                                                      backgroundColor: AppTheme
                                                          .primaryPurple,
                                                      foregroundColor:
                                                          Colors.white,
                                                    ),
                                                    onPressed: () =>
                                                        _navigateSingle(
                                                            nextStop),
                                                    icon: const Icon(
                                                        Icons.navigation,
                                                        size: 17),
                                                    label: const Text('นำทาง'),
                                                  ),
                                                ),
                                                if (nextStop
                                                    .phone.isNotEmpty) ...[
                                                  const SizedBox(width: 6),
                                                  FilledButton.tonal(
                                                    style:
                                                        FilledButton.styleFrom(
                                                      minimumSize:
                                                          const Size(46, 46),
                                                      padding: EdgeInsets.zero,
                                                    ),
                                                    onPressed: () => _callPhone(
                                                        nextStop.phone),
                                                    child: const Icon(
                                                        Icons.phone,
                                                        size: 20),
                                                  ),
                                                ],
                                                const SizedBox(width: 6),
                                                Expanded(
                                                  flex: 3,
                                                  child: FilledButton.icon(
                                                    style:
                                                        FilledButton.styleFrom(
                                                      backgroundColor: AppTheme
                                                          .successEmerald,
                                                      foregroundColor:
                                                          Colors.white,
                                                    ),
                                                    onPressed: () =>
                                                        _markDelivered(
                                                            nextStop),
                                                    icon: const Icon(
                                                        Icons.check_circle,
                                                        size: 17),
                                                    label:
                                                        const Text('ส่งแล้ว'),
                                                  ),
                                                ),
                                                const SizedBox(width: 4),
                                                IconButton.filledTonal(
                                                  tooltip:
                                                      'ถ่ายรูปหลักฐาน + ส่งแล้ว',
                                                  onPressed: () =>
                                                      _markDelivered(nextStop,
                                                          withPhoto: true),
                                                  icon: const Icon(
                                                      Icons.camera_alt_outlined,
                                                      size: 20),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 6),
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: OutlinedButton.icon(
                                                    style: OutlinedButton
                                                        .styleFrom(
                                                      foregroundColor:
                                                          Colors.orange.shade900,
                                                      side: BorderSide(
                                                        color: Colors
                                                            .orange.shade400,
                                                      ),
                                                      backgroundColor: Colors
                                                          .orange
                                                          .withAlpha(20),
                                                      visualDensity:
                                                          VisualDensity.compact,
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          vertical: 8,
                                                          horizontal: 8),
                                                    ),
                                                    onPressed: () =>
                                                        _deferStop(nextStop),
                                                    icon: const Icon(
                                                        Icons
                                                            .pause_circle_outline,
                                                        size: 16),
                                                    label: const Text(
                                                      'เลื่อนส่ง',
                                                      style: TextStyle(
                                                          fontSize: 12.5,
                                                          fontWeight:
                                                              FontWeight.w800),
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 6),
                                                Expanded(
                                                  child: OutlinedButton.icon(
                                                    style: OutlinedButton
                                                        .styleFrom(
                                                      foregroundColor:
                                                          AppTheme.urgentRose,
                                                      side: BorderSide(
                                                        color: AppTheme
                                                            .urgentRose
                                                            .withAlpha(140),
                                                      ),
                                                      backgroundColor: AppTheme
                                                          .urgentRose
                                                          .withAlpha(18),
                                                      visualDensity:
                                                          VisualDensity.compact,
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          vertical: 8,
                                                          horizontal: 8),
                                                    ),
                                                    onPressed: () =>
                                                        _askFailReason(
                                                            nextStop),
                                                    icon: const Icon(
                                                        Icons.cancel_outlined,
                                                        size: 16),
                                                    label: const Text(
                                                      'ส่งไม่สำเร็จ',
                                                      style: TextStyle(
                                                          fontSize: 12.5,
                                                          fontWeight:
                                                              FontWeight.w800),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],

                          // Filter Chips
                          if (scopedStops.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  _filterChip('all',
                                      'ทั้งหมด (${scopedStops.length})'),
                                  if (scopedStops.any((s) => s.hasTimeLimit)) ...[
                                    const SizedBox(width: 6),
                                    _filterChip(
                                      'timed',
                                      '⏰ จำกัดเวลา (${scopedStops.where((s) => s.hasTimeLimit).length})',
                                    ),
                                  ],
                                  const SizedBox(width: 6),
                                  _filterChip(
                                    'pending',
                                    'รอส่ง (${scopedStops.where((s) => s.status == StopStatus.pending).length})',
                                  ),
                                  const SizedBox(width: 6),
                                  _filterChip('delivered',
                                      'ส่งแล้ว ($_deliveredCount)'),
                                  const SizedBox(width: 6),
                                  _filterChip(
                                    'issue',
                                    'พัก/ปัญหา (${scopedStops.where((s) => s.status == StopStatus.failed || s.status == StopStatus.deferred).length})',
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
                  if (scopedStops.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          children: [
                            const Icon(Icons.add_location_alt_outlined,
                                size: 48, color: Colors.grey),
                            const SizedBox(height: 8),
                            Text(
                              activeClient != null
                                  ? 'ยังไม่มีจุดส่งของ "${activeClient.name}"'
                                  : 'ยังไม่มีจุดส่งในรอบนี้',
                              style: const TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              activeClient != null
                                  ? 'จุดที่เพิ่ม วาง FB หรือปักหมุดตอนนี้ จะถูกจัดเข้า "${activeClient.name}" อัตโนมัติครับ'
                                  : 'กดลิงก์/หมุดพิกัดจาก Facebook หรือ Messenger แล้วเลือกเปิดด้วยแอปนี้\nหรือเลือกเจ้าด้านบนก่อนปักหมุด/วาง FB เพื่อแยกออเดอร์ได้ทันทีครับ',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  color: Colors.grey, fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (_filter == 'all')
                    SliverReorderableList(
                      itemCount: scopedStops.length,
                      onReorder: (oldIdx, newIdx) {
                        setState(() {
                          if (newIdx > oldIdx) newIdx -= 1;
                          if (_activeClientId.isEmpty) {
                            final item = _stops.removeAt(oldIdx);
                            _stops.insert(newIdx, item);
                          } else {
                            final scopedIndices = <int>[];
                            for (var i = 0; i < _stops.length; i++) {
                              if (_stops[i].clientId == _activeClientId) {
                                scopedIndices.add(i);
                              }
                            }
                            final reordered =
                                scopedIndices.map((i) => _stops[i]).toList();
                            final item = reordered.removeAt(oldIdx);
                            reordered.insert(newIdx, item);
                            for (var i = 0; i < scopedIndices.length; i++) {
                              _stops[scopedIndices[i]] = reordered[i];
                            }
                          }
                          _roadPolyline = [];
                        });
                        _recomputeFallbackSummary();
                        _persist();
                      },
                      itemBuilder: (ctx, idx) => _buildStopTile(
                        scopedStops[idx],
                        idx,
                        reorderable: true,
                      ),
                    )
                  else
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (ctx, idx) {
                          final stop = visibleStops[idx];
                          final scopedIdx = scopedStops.indexOf(stop);
                          return _buildStopTile(stop, scopedIdx,
                              reorderable: false);
                        },
                        childCount: visibleStops.length,
                      ),
                    ),

                  // Finish Round Footer
                  if (scopedStops.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                          onPressed: _finishRound,
                          icon: const Icon(Icons.flag_outlined),
                          label: Text(
                            activeClient != null
                                ? 'ปิดรอบของ "${activeClient.name}" & บันทึก COD'
                                : 'ปิดรอบวิ่ง & บันทึกประวัติยอด COD',
                          ),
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
    final client = _clientById(stop.clientId);
    final avatarColor = client != null
        ? Color(client.colorValue)
        : _statusColor(stop.status);
    final showClientTag = _activeClientId.isEmpty && _clients.isNotEmpty;

    final isActive =
        stop.status == StopStatus.pending || stop.status == StopStatus.deferred;
    final distFromMeKm = isActive ? _distanceFromMeKm(stop) : null;
    final isNearestStop = isActive && _nearestActiveStop?.id == stop.id;

    final payStr = stop.status == StopStatus.delivered && stop.codAmount > 0
        ? (stop.paymentMethod == PaymentMethod.transfer ? ' (โอน)' : ' (สด)')
        : '';
    final subtitleParts = <String>[
      _statusLabel(stop.status),
      if (_isUnpairedPin(stop)) '⚠️ ยังไม่ใส่ข้อมูล',
      if (stop.parcelCount > 1) '${stop.parcelCount} ชิ้น',
      if (distFromMeKm != null)
        'ห่าง ${_formatDistanceThai(distFromMeKm)}'
      else if (stop.legDistanceKm != null)
        '${stop.legDistanceKm!.toStringAsFixed(1)} กม.',
      if (stop.etaMinutes != null && stop.status == StopStatus.pending)
        '~${stop.etaMinutes} น.',
      if (stop.codAmount > 0) 'COD ฿${_formatMoney(stop.codAmount)}$payStr',
      if (stop.phone.isNotEmpty) stop.phone,
    ];

    IconData? statusOverlayIcon;
    Color? statusOverlayBg;
    if (stop.status == StopStatus.delivered) {
      statusOverlayIcon = Icons.check;
      statusOverlayBg = AppTheme.successEmerald;
    } else if (stop.status == StopStatus.failed) {
      statusOverlayIcon = Icons.close;
      statusOverlayBg = AppTheme.urgentRose;
    } else if (stop.status == StopStatus.deferred) {
      statusOverlayIcon = Icons.pause;
      statusOverlayBg = AppTheme.codAmber;
    }

    final unpaired = _isUnpairedPin(stop);
    final timeStatus = isActive ? stop.evaluateTimeLimit() : null;
    final isUrgentTime = timeStatus != null &&
        (timeStatus.urgency == TimeUrgency.overdue ||
            timeStatus.urgency == TimeUrgency.urgent);

    return Container(
      key: ValueKey(stop.id),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Card(
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: isUrgentTime
                ? AppTheme.urgentRose.withAlpha(185)
                : isNearestStop
                    ? AppTheme.successEmerald.withAlpha(180)
                    : unpaired
                        ? AppTheme.codAmber.withAlpha(170)
                        : Colors.black.withAlpha(12),
            width: (isUrgentTime || isNearestStop || unpaired) ? 1.5 : 1,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              contentPadding: const EdgeInsets.fromLTRB(12, 6, 6, 4),
          leading: SizedBox(
            width: 40,
            height: 40,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: stop.status == StopStatus.delivered
                        ? avatarColor.withAlpha(180)
                        : avatarColor,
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
                if (statusOverlayIcon != null && statusOverlayBg != null)
                  Positioned(
                    right: 0,
                    top: 0,
                    child: Container(
                      width: 16,
                      height: 16,
                      decoration: BoxDecoration(
                        color: statusOverlayBg,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 1.5),
                      ),
                      child: Icon(
                        statusOverlayIcon,
                        size: 10,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          title: Row(
            children: [
              Expanded(
                child: Text(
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
              ),
              if (isNearestStop) ...[
                const SizedBox(width: 4),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: AppTheme.successEmerald.withAlpha(32),
                    borderRadius: BorderRadius.circular(99),
                    border:
                        Border.all(color: AppTheme.successEmerald, width: 1),
                  ),
                  child: const Text(
                    '📍 ใกล้สุด',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.successEmerald,
                    ),
                  ),
                ),
              ],
              if (showClientTag) ...[
                const SizedBox(width: 6),
                _buildClientBadge(stop.clientId, compact: true),
              ],
            ],
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (stop.hasTimeLimit) ...[
                const SizedBox(height: 3),
                _buildTimeLimitBadge(stop),
              ],
              const SizedBox(height: 2),
              Text(
                '${subtitleParts.join(' • ')}${stop.note.isNotEmpty ? '\n${stop.note}' : ''}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ],
          ),
          onTap: () => _showStopMenu(stop),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isActive)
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
            if (isActive)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTheme.successEmerald,
                          side: BorderSide(
                            color: AppTheme.successEmerald.withAlpha(140),
                          ),
                          backgroundColor:
                              AppTheme.successEmerald.withAlpha(18),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                              vertical: 5, horizontal: 6),
                          minimumSize: const Size(0, 32),
                        ),
                        onPressed: () => _markDelivered(stop),
                        icon: const Icon(Icons.check_circle_outline, size: 14),
                        label: const Text(
                          'ส่งแล้ว',
                          style: TextStyle(
                              fontSize: 11.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.orange.shade900,
                          side: BorderSide(color: Colors.orange.shade400),
                          backgroundColor: Colors.orange.withAlpha(20),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                              vertical: 5, horizontal: 6),
                          minimumSize: const Size(0, 32),
                        ),
                        onPressed: () => _deferStop(stop),
                        icon:
                            const Icon(Icons.pause_circle_outline, size: 14),
                        label: const Text(
                          'เลื่อนส่ง',
                          style: TextStyle(
                              fontSize: 11.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTheme.urgentRose,
                          side: BorderSide(
                            color: AppTheme.urgentRose.withAlpha(135),
                          ),
                          backgroundColor: AppTheme.urgentRose.withAlpha(16),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                              vertical: 5, horizontal: 6),
                          minimumSize: const Size(0, 32),
                        ),
                        onPressed: () => _askFailReason(stop),
                        icon: const Icon(Icons.cancel_outlined, size: 14),
                        label: const Text(
                          'ไม่สำเร็จ',
                          style: TextStyle(
                              fontSize: 11.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSettingsTab() {
    final lastSyncLabel = _lastWebSyncAt == null
        ? null
        : '${_lastWebSyncAt!.hour.toString().padLeft(2, '0')}:${_lastWebSyncAt!.minute.toString().padLeft(2, '0')}:${_lastWebSyncAt!.second.toString().padLeft(2, '0')}';

    return Scaffold(
      appBar: AppBar(
        title: const Text('ตั้งค่า & คู่มือ'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          // Two-Way Food Order Website Sync Card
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
                          color: AppTheme.primaryPurple.withAlpha(32),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.cloud_sync_rounded,
                          color: AppTheme.primaryPurple,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'ซิงค์เว็บสั่งอาหาร (2 ทาง)',
                          style: TextStyle(
                              fontSize: 15.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                          color: (_hasWebSyncConfig
                                  ? AppTheme.successEmerald
                                  : Colors.grey)
                              .withAlpha(32),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          _hasWebSyncConfig ? 'พร้อมซิงค์' : 'ยังไม่ตั้งค่า',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: _hasWebSyncConfig
                                ? AppTheme.successEmerald
                                : Colors.grey.shade700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'ดึงออเดอร์อาหารจากเว็บเข้าคิวส่งอัตโนมัติ (แยกร้านให้ครบ + พิกัด + COD + เวลาจำกัด) และเมื่อกด "ส่งแล้ว" ในแอป สถานะบนเว็บจะอัปเดตให้ลูกค้าเห็นทันที',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _webSyncUrlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'URL เว็บสั่งอาหาร',
                      hintText: 'https://...',
                      prefixIcon: Icon(Icons.language_rounded, size: 18),
                      isDense: true,
                    ),
                    keyboardType: TextInputType.url,
                    onChanged: (_) {
                      setState(() {});
                      _persist();
                      _configureWebSyncTimer();
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _webSyncKeyCtrl,
                    decoration: InputDecoration(
                      labelText: 'Rider Sync Key (คัดลอกจากแท็บ ร้าน & ไรเดอร์ บนเว็บ)',
                      hintText: 'เช่น RDR-XXXX-XXXX...',
                      prefixIcon: const Icon(Icons.vpn_key_outlined, size: 18),
                      isDense: true,
                      suffixIcon: IconButton(
                        tooltip: 'วางจากคลิปบอร์ด',
                        icon: const Icon(Icons.content_paste_rounded, size: 18),
                        onPressed: () async {
                          final clip = await Clipboard.getData('text/plain');
                          final pasted = (clip?.text ?? '').trim();
                          if (pasted.isEmpty) {
                            _toast('ยังไม่มีข้อความในคลิปบอร์ดครับ');
                            return;
                          }
                          setState(() => _webSyncKeyCtrl.text = pasted);
                          await _persist();
                          _configureWebSyncTimer();
                          _toast('วาง Rider Sync Key เรียบร้อย กดซิงค์ได้เลย!');
                        },
                      ),
                    ),
                    onChanged: (_) {
                      setState(() {});
                      _persist();
                      _configureWebSyncTimer();
                    },
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary: const Icon(Icons.autorenew_rounded,
                        color: AppTheme.primaryPurple),
                    title: const Text('ดึงออเดอร์อัตโนมัติทุก 20 วินาที',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: const Text(
                        'ออเดอร์ใหม่เด้งเข้าคิวเองพร้อมเสียงแจ้งเตือน'),
                    value: _webAutoSync,
                    onChanged: (v) async {
                      setState(() => _webAutoSync = v);
                      await _persist();
                      _configureWebSyncTimer();
                      if (v && _hasWebSyncConfig) {
                        _syncFromWeb(silent: true);
                      }
                    },
                  ),
                  if (lastSyncLabel != null || _webRiderProfile != null) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_webRiderProfile != null)
                            Text(
                              '🛵 ไรเดอร์: ${_webRiderProfile!.name}${_webRiderProfile!.zoneNames.isNotEmpty ? ' • โซนประจำ: ${_webRiderProfile!.zoneNames.join(', ')}' : ' • ทุกโซน'}',
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: AppTheme.primaryPurple,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          if (lastSyncLabel != null)
                            Text(
                              'ซิงค์ล่าสุด: $lastSyncLabel${_webPoolOrders.isNotEmpty ? ' • งานรอคัดในโซน ${_webPoolOrders.where((o) => o.inMyZone).length} รายการ' : ''}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppTheme.successEmerald,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _webSyncing
                              ? null
                              : () async {
                                  await _persist();
                                  await _syncFromWeb(silent: false);
                                },
                          icon: _webSyncing
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.sync_rounded, size: 18),
                          label: Text(_webSyncing ? 'กำลังซิงค์...' : 'ซิงค์'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: _webSyncing ? null : _openZonePoolSheet,
                          icon: const Icon(Icons.inbox_rounded, size: 18),
                          label: Text(_webPoolOrders.isNotEmpty
                              ? 'คัดงานโซน (${_webPoolOrders.where((o) => o.inMyZone).length})'
                              : 'คัดงานโซน'),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton.outlined(
                        tooltip: 'เปิดเว็บสั่งอาหาร',
                        onPressed: _openFoodOrderWeb,
                        icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Outdoor Rider Mode Card (Wakelock + Sunlight Mode + Thai Voice Alert)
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
                          color: AppTheme.codAmber.withAlpha(45),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.wb_sunny_rounded,
                          color: Colors.amber.shade900,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'โหมดวิ่งงานกลางแจ้ง (Outdoor Mode)',
                          style: TextStyle(
                              fontSize: 15.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary: const Icon(Icons.screen_lock_portrait,
                        color: AppTheme.primaryPurple),
                    title: const Text('เปิดหน้าจอค้างตลอดเวลา (Wakelock)',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: const Text(
                        'กันจอดับขณะติดมือถือกับขาจับแฮนด์มอเตอร์ไซค์'),
                    value: _keepScreenOn,
                    onChanged: (v) async {
                      await _setKeepScreenOn(v);
                      _toast(v
                          ? 'เปิดหน้าจอค้างตลอดเวลาแล้ว'
                          : 'ปิดโหมดเปิดหน้าจอค้างแล้ว');
                    },
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary: Icon(Icons.contrast,
                        color: Colors.amber.shade900),
                    title: const Text('โหมดสู้แดด (คอนทราสต์สูง)',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: const Text(
                        'พื้นขาวตัวหนังสือดำเข้ม ขอบชัด อ่านง่ายกลางแดดจัด'),
                    value: widget.sunlightMode,
                    onChanged: (v) {
                      widget.onSunlightModeChanged?.call(v);
                      _persist();
                    },
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary: const Icon(Icons.record_voice_over_outlined,
                        color: AppTheme.successEmerald),
                    title: const Text('เสียงพูดไทยเตือนใกล้ถึงจุดส่ง (<100 ม.)',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: const Text(
                        'อ่านชื่อลูกค้า ยอด COD และเวลาจำกัดอัตโนมัติ ไม่ต้องก้มจ้องจอ'),
                    value: _voiceAlertEnabled,
                    onChanged: (v) {
                      setState(() => _voiceAlertEnabled = v);
                      _persist();
                      if (v) {
                        IntentBridge.speakThai(
                            'เปิดเสียงแจ้งเตือนภาษาไทยเรียบร้อยแล้วครับ');
                      }
                    },
                  ),
                  const SizedBox(height: 4),
                  OutlinedButton.icon(
                    onPressed: () {
                      final sample = _nextPendingStop;
                      if (sample != null) {
                        _speakStop(sample, distanceMeters: 80);
                      } else {
                        IntentBridge.speakThai(
                          'ทดสอบเสียงแจ้งเตือน ใกล้ถึงจุดส่ง อีก 80 เมตร คุณสมชาย เก็บเงินปลายทาง 250 บาท ส่งก่อนเที่ยงครับ',
                        );
                      }
                    },
                    icon: const Icon(Icons.volume_up_outlined, size: 18),
                    label: const Text('ทดสอบเสียงพูดไทย'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Regular Customer Address Book Card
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
                          color: AppTheme.successEmerald.withAlpha(32),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.contacts_rounded,
                          color: AppTheme.successEmerald,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'สมุดลูกค้าประจำ (Auto-Match พิกัด)',
                          style: TextStyle(
                              fontSize: 15.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppTheme.successEmerald.withAlpha(32),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          '${_savedCustomers.length} ราย',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.successEmerald,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'จดจำเบอร์โทร พิกัด หมายเหตุ และเวลาจำกัดจากจุดที่ส่งสำเร็จ รอบหน้ามีออเดอร์เบอร์เดิมเข้ามาจะดึงพิกัดให้อัตโนมัติ',
                    style: TextStyle(fontSize: 12.5, color: Colors.grey),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    onPressed: _openCustomerBook,
                    icon: const Icon(Icons.manage_search, size: 18),
                    label: const Text('เปิดดู / ค้นหาสมุดลูกค้าประจำ'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Client / Sender Management Card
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
                        child: const Icon(
                          Icons.storefront_rounded,
                          color: AppTheme.primaryPurple,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'ลูกค้า / เจ้าที่ใช้บริการส่งของ',
                          style: TextStyle(
                              fontSize: 15.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppTheme.softPurple,
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          '${_clients.length} เจ้า',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.primaryPurple,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'ตั้งชื่อ สี และค่ารอบประจำแต่ละเจ้า (บาท/จุด หรือ เหมา/รอบ) เพื่อแยกหมุด วางชุดออเดอร์ และหักค่ารอบออกจากยอด COD แยกกันได้ง่าย',
                    style: TextStyle(fontSize: 12.5, color: Colors.grey),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: _clients
                        .map((c) => _buildClientBadge(c.id, showFeeRate: true))
                        .toList(),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    onPressed: _openClientManager,
                    icon: const Icon(Icons.edit_note, size: 18),
                    label: const Text('จัดการ / เพิ่ม / ตั้งค่ารอบแต่ละเจ้า'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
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
                  subtitle: Text(_vehicle == 'car'
                      ? 'รถยนต์ (Driving)'
                      : 'มอเตอร์ไซค์ (Two-wheeler)'),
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
                      ButtonSegment(
                          value: ThemeMode.system, label: Text('ออโต้')),
                      ButtonSegment(
                          value: ThemeMode.light, label: Text('สว่าง')),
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
                      const Expanded(
                        child: Text(
                          'วิธีรับพิกัดและแยกลูกค้า (หลายเจ้า)',
                          style: TextStyle(
                              fontSize: 15.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '1. แตะปุ่ม "จัดการเจ้า" เพื่อตั้งชื่อและสีประจำลูกค้าแต่ละเจ้า (เช่น ปี่เก๋ สีฟ้า, ปี่ส้ม สีส้ม)\n'
                    '2. เลือกแท็บชื่อเจ้าก่อนปักหมุด/วาง FB/วางชุด ระบบจะแยกเลขข้อ 1, 2, 3 ของแต่ละเจ้าไม่ให้ชนกัน\n'
                    '3. เลือก "รวมทุกเจ้า" เมื่อต้องการเรียงเส้นทางวิ่งรวมกันในรอบเดียว หมุดบนแผนที่จะแยกสีชัดเจน\n'
                    '4. ตอนปิดรอบหรือดูประวัติ สามารถดูยอดสด/โอน/COD แยกเจ้า และกด "แชร์แยกเจ้า" ส่งสรุปให้แต่ละร้านได้ทันที',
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
                      'จุดส่งทุกเจ้าที่ยังไม่ได้ปิดรอบจะถูกลบ (ประวัติเดิมยังคงอยู่)'),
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
