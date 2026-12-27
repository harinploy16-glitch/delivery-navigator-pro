import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';
import '../models/delivery_models.dart';
import '../services/web_sync_service.dart';
import '../theme/app_theme.dart';

/// Bottom sheet allowing riders in the same zone to browse unclaimed orders,
/// filter by their zone or all zones, sort by distance from current GPS, and
/// pick/claim individual or multiple orders along their own route atomically.
class ZonePoolSheet extends StatefulWidget {
  const ZonePoolSheet({
    super.key,
    required this.poolOrders,
    required this.riderProfile,
    required this.currentLocation,
    required this.onRefresh,
    required this.onClaimOrders,
  });

  final List<WebSyncOrder> poolOrders;
  final WebSyncRiderProfile? riderProfile;
  final LatLng? currentLocation;
  final Future<List<WebSyncOrder>> Function() onRefresh;
  final Future<List<String>> Function(List<WebSyncOrder> selected) onClaimOrders;

  @override
  State<ZonePoolSheet> createState() => _ZonePoolSheetState();
}

class _ZonePoolSheetState extends State<ZonePoolSheet> {
  late List<WebSyncOrder> _orders;
  final Set<String> _selectedIds = {};
  bool _onlyMyZone = true;
  bool _refreshing = false;
  bool _claiming = false;

  @override
  void initState() {
    super.initState();
    _orders = List<WebSyncOrder>.from(widget.poolOrders);
    // If no orders in rider's own zone, automatically show all zones so the list isn't empty
    if (_orders.where((o) => o.inMyZone).isEmpty && _orders.isNotEmpty) {
      _onlyMyZone = false;
    }
  }

  double? _distanceKm(WebSyncOrder o) {
    final loc = widget.currentLocation;
    if (loc == null || o.lat == null || o.lng == null) return null;
    const r = 6371.0;
    double rad(double d) => d * math.pi / 180.0;
    final dLat = rad(o.lat! - loc.latitude);
    final dLng = rad(o.lng! - loc.longitude);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(rad(loc.latitude)) *
            math.cos(rad(o.lat!)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return 2 * r * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  List<WebSyncOrder> get _visibleOrders {
    final filtered = _onlyMyZone
        ? _orders.where((o) => o.inMyZone).toList()
        : List<WebSyncOrder>.from(_orders);
    if (widget.currentLocation != null) {
      filtered.sort((a, b) {
        final da = _distanceKm(a) ?? 99999;
        final db = _distanceKm(b) ?? 99999;
        return da.compareTo(db);
      });
    }
    return filtered;
  }

  Future<void> _doRefresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      final latest = await widget.onRefresh();
      if (!mounted) return;
      setState(() {
        _orders = latest;
        final validIds = latest.map((o) => o.id).toSet();
        _selectedIds.removeWhere((id) => !validIds.contains(id));
      });
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _claimList(List<WebSyncOrder> targets) async {
    if (_claiming || targets.isEmpty) return;
    setState(() => _claiming = true);
    try {
      final claimedIds = await widget.onClaimOrders(targets);
      if (!mounted) return;
      final claimedSet = claimedIds.toSet();
      setState(() {
        _orders.removeWhere((o) => claimedSet.contains(o.id));
        _selectedIds.removeAll(claimedSet);
      });
      if (_orders.isEmpty && mounted) {
        Navigator.pop(context);
      }
    } finally {
      if (mounted) setState(() => _claiming = false);
    }
  }

  String _timeLabel(WebSyncOrder o) {
    return switch (o.timeConstraintType) {
      DeliveryTimeConstraintType.none => '',
      DeliveryTimeConstraintType.before =>
        o.timeWindowEnd.isNotEmpty ? 'ก่อน ${o.timeWindowEnd}' : '',
      DeliveryTimeConstraintType.after =>
        o.timeWindowStart.isNotEmpty ? 'หลัง ${o.timeWindowStart}' : '',
      DeliveryTimeConstraintType.window =>
        '${o.timeWindowStart}-${o.timeWindowEnd}',
    };
  }

  @override
  Widget build(BuildContext context) {
    final myZoneCount = _orders.where((o) => o.inMyZone).length;
    final visible = _visibleOrders;
    final rider = widget.riderProfile;
    final canSeeAll = rider == null || rider.allowAllZones;
    final zoneSubtitle = rider == null
        ? 'เลือกหยิบออเดอร์ตามเส้นทางที่จะวิ่ง'
        : rider.zoneNames.isNotEmpty
            ? '🛵 ${rider.name} • โซนประจำ: ${rider.zoneNames.join(', ')}'
            : '🛵 ${rider.name} • ทุกโซน';

    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.84,
        child: Column(
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 12, 8),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppTheme.primaryPurple.withAlpha(28),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.inbox_rounded,
                      color: AppTheme.primaryPurple,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'คัดงานรอรับในโซน',
                          style: TextStyle(
                              fontSize: 16.5, fontWeight: FontWeight.w800),
                        ),
                        Text(
                          zoneSubtitle,
                          style: TextStyle(
                            fontSize: 12,
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'รีเฟรชงานใหม่',
                    onPressed: _refreshing ? null : _doRefresh,
                    icon: _refreshing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
            ),

            // Filter Pills (My Zone vs All Zones)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  ChoiceChip(
                    label: Text('โซนของฉัน ($myZoneCount)'),
                    selected: _onlyMyZone,
                    onSelected: (_) => setState(() => _onlyMyZone = true),
                    visualDensity: VisualDensity.compact,
                  ),
                  if (canSeeAll) ...[
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: Text('ทุกโซน / งานกลาง (${_orders.length})'),
                      selected: !_onlyMyZone,
                      onSelected: (_) => setState(() => _onlyMyZone = false),
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                  const Spacer(),
                  if (visible.isNotEmpty)
                    TextButton(
                      onPressed: () {
                        setState(() {
                          final allSelected = visible
                              .every((o) => _selectedIds.contains(o.id));
                          if (allSelected) {
                            for (final o in visible) {
                              _selectedIds.remove(o.id);
                            }
                          } else {
                            for (final o in visible) {
                              _selectedIds.add(o.id);
                            }
                          }
                        });
                      },
                      child: Text(
                        visible.every((o) => _selectedIds.contains(o.id))
                            ? 'ล้างที่เลือก'
                            : 'เลือกทั้งหมด',
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                    ),
                ],
              ),
            ),

            const Divider(height: 1),

            // Orders List
            Expanded(
              child: visible.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.check_circle_outline_rounded,
                                size: 46, color: Colors.grey.shade400),
                            const SizedBox(height: 10),
                            const Text(
                              'ยังไม่มีงานรอคัดในโซนนี้ครับ',
                              style: TextStyle(
                                  fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'กดปุ่มรีเฟรชด้านบนเพื่อเช็กงานใหม่ หรือสลับดู "ทุกโซน"',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 12.5, color: Colors.grey.shade600),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 16),
                      itemCount: visible.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (ctx, idx) {
                        final o = visible[idx];
                        final checked = _selectedIds.contains(o.id);
                        final distKm = _distanceKm(o);
                        final timeLbl = _timeLabel(o);

                        return Card(
                          margin: EdgeInsets.zero,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                            side: BorderSide(
                              color: checked
                                  ? AppTheme.primaryPurple
                                  : Colors.grey.shade300,
                              width: checked ? 1.8 : 1,
                            ),
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(16),
                            onTap: () {
                              setState(() {
                                if (checked) {
                                  _selectedIds.remove(o.id);
                                } else {
                                  _selectedIds.add(o.id);
                                }
                              });
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Checkbox(
                                        value: checked,
                                        visualDensity: VisualDensity.compact,
                                        materialTapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        onChanged: (v) {
                                          setState(() {
                                            if (v == true) {
                                              _selectedIds.add(o.id);
                                            } else {
                                              _selectedIds.remove(o.id);
                                            }
                                          });
                                        },
                                      ),
                                      const SizedBox(width: 4),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: Color(o.zoneColorValue),
                                          borderRadius:
                                              BorderRadius.circular(99),
                                        ),
                                        child: Text(
                                          o.zoneName.isNotEmpty
                                              ? 'โซน${o.zoneName}'
                                              : 'งานกลาง',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          '${o.orderCode} • ${o.shopName}',
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      if (distKm != null)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 7, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: AppTheme.primaryPurple
                                                .withAlpha(22),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: Text(
                                            '${distKm.toStringAsFixed(1)} กม.',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800,
                                              color: AppTheme.primaryPurple,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    '${o.customerName}${o.phone.isNotEmpty ? ' • ${o.phone}' : ''}',
                                    style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w800),
                                  ),
                                  if (o.address.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Text(
                                        '📍 ${o.address}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  if (o.itemsSummary.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 3),
                                      child: Text(
                                        '🍽️ ${o.itemsSummary}',
                                        style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: (o.codAmount > 0
                                                  ? Colors.amber.shade700
                                                  : AppTheme.successEmerald)
                                              .withAlpha(28),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          o.codAmount > 0
                                              ? 'COD ฿${o.codAmount.round()}'
                                              : 'โอนแล้ว',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w800,
                                            color: o.codAmount > 0
                                                ? Colors.amber.shade900
                                                : AppTheme.successEmerald,
                                          ),
                                        ),
                                      ),
                                      if (timeLbl.isNotEmpty) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: Colors.red.withAlpha(22),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: Text(
                                            '⏰ $timeLbl',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800,
                                              color: Colors.red.shade800,
                                            ),
                                          ),
                                        ),
                                      ],
                                      const Spacer(),
                                      FilledButton.tonalIcon(
                                        style: FilledButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 6),
                                        ),
                                        onPressed: _claiming
                                            ? null
                                            : () => _claimList([o]),
                                        icon: const Icon(
                                            Icons.add_task_rounded,
                                            size: 16),
                                        label: const Text(
                                          'รับงานนี้',
                                          style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w800),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),

            // Multi-Select Claim Footer
            if (_selectedIds.isNotEmpty)
              Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  border: Border(
                    top: BorderSide(color: Colors.grey.shade200),
                  ),
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _claiming
                        ? null
                        : () {
                            final chosen = _orders
                                .where((o) => _selectedIds.contains(o.id))
                                .toList();
                            _claimList(chosen);
                          },
                    icon: _claiming
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.playlist_add_check_rounded),
                    label: Text(
                      _claiming
                          ? 'กำลังรับงานเข้าคิว...'
                          : 'รับ ${_selectedIds.length} งานที่เลือกเข้าคิวส่ง',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
