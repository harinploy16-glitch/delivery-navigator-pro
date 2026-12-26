import 'package:flutter/material.dart';
import '../models/delivery_models.dart';
import '../theme/app_theme.dart';

/// Reverse-order cargo loading checklist (Load Sequence):
/// Last delivery goes in first (bottom of bag/box), first delivery goes in last (on top).
class LoadSequenceSheet extends StatefulWidget {
  const LoadSequenceSheet({
    super.key,
    required this.activeStops,
    required this.clients,
  });

  /// Active pending/deferred stops in current delivery order (index 0 = deliver first).
  final List<DeliveryStop> activeStops;
  final List<DeliveryClient> clients;

  @override
  State<LoadSequenceSheet> createState() => _LoadSequenceSheetState();
}

class _LoadSequenceSheetState extends State<LoadSequenceSheet> {
  final Set<String> _loadedIds = {};

  DeliveryClient? _clientById(String id) {
    if (id.isEmpty) return null;
    for (final c in widget.clients) {
      if (c.id == id) return c;
    }
    return null;
  }

  String _formatMoney(double v) {
    final whole = v.round();
    final digits = whole.abs().toString().replaceAllMapped(
          RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
          (m) => '${m[1]},',
        );
    return whole < 0 ? '-$digits' : digits;
  }

  @override
  Widget build(BuildContext context) {
    final stops = widget.activeStops;
    // Reverse order: pack last stop first (bottom), first stop last (top)
    final loadList = <(int deliveryNumber, DeliveryStop stop)>[
      for (var i = stops.length - 1; i >= 0; i--) (i + 1, stops[i]),
    ];
    final totalParcels =
        stops.fold<int>(0, (sum, s) => sum + (s.parcelCount > 0 ? s.parcelCount : 1));
    final loadedParcels = stops
        .where((s) => _loadedIds.contains(s.id))
        .fold<int>(0, (sum, s) => sum + (s.parcelCount > 0 ? s.parcelCount : 1));
    final allLoaded = stops.isNotEmpty && _loadedIds.length == stops.length;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.82,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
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
                      Icons.inventory_2_rounded,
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
                          'ลำดับจัดของขึ้นรถ (Load Sequence)',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w800),
                        ),
                        Text(
                          'ใส่จุดสุดท้ายลงล่างสุด → จุดที่ 1 วางบนสุดหยิบส่งก่อน',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton.filledTonal(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Progress Header
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: allLoaded
                      ? AppTheme.successEmerald.withAlpha(28)
                      : AppTheme.primaryPurple.withAlpha(20),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: allLoaded
                        ? AppTheme.successEmerald
                        : AppTheme.primaryPurple.withAlpha(70),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          allLoaded
                              ? Icons.check_circle
                              : Icons.local_shipping_outlined,
                          size: 18,
                          color: allLoaded
                              ? AppTheme.successEmerald
                              : AppTheme.primaryPurple,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            allLoaded
                                ? 'จัดของขึ้นรถครบทุกกล่องแล้ว! พร้อมออกวิ่ง'
                                : 'จัดขึ้นรถแล้ว ${_loadedIds.length}/${stops.length} จุด ($loadedParcels/$totalParcels ชิ้น)',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                              color: allLoaded
                                  ? AppTheme.successEmerald
                                  : AppTheme.primaryPurple,
                            ),
                          ),
                        ),
                        if (_loadedIds.isNotEmpty)
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                            ),
                            onPressed: () => setState(() => _loadedIds.clear()),
                            child: const Text('รีเซ็ต'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: stops.isEmpty
                            ? 0
                            : _loadedIds.length / stops.length,
                        minHeight: 7,
                        backgroundColor: Colors.black.withAlpha(18),
                        color: allLoaded
                            ? AppTheme.successEmerald
                            : AppTheme.primaryPurple,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),

              if (loadList.isEmpty)
                const Expanded(
                  child: Center(
                    child: Text(
                      'ยังไม่มีจุดรอส่งสำหรับจัดของขึ้นรถครับ',
                      style: TextStyle(color: Colors.grey),
                    ),
                  ),
                )
              else
                Expanded(
                  child: ListView.separated(
                    itemCount: loadList.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (ctx, idx) {
                      final (deliveryNum, stop) = loadList[idx];
                      final packStep = idx + 1;
                      final checked = _loadedIds.contains(stop.id);
                      final client = _clientById(stop.clientId);
                      final badgeColor = client != null
                          ? Color(client.colorValue)
                          : AppTheme.primaryPurple;

                      String positionHint = '';
                      if (idx == 0 && loadList.length > 1) {
                        positionHint = '⬇️ วางล่างสุด / ในสุด';
                      } else if (idx == loadList.length - 1) {
                        positionHint = '⬆️ วางบนสุด (ส่งก่อน)';
                      }

                      return Card(
                        margin: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(
                            color: checked
                                ? AppTheme.successEmerald
                                : badgeColor.withAlpha(75),
                            width: checked ? 1.5 : 1,
                          ),
                        ),
                        child: CheckboxListTile(
                          value: checked,
                          controlAffinity: ListTileControlAffinity.trailing,
                          activeColor: AppTheme.successEmerald,
                          onChanged: (v) {
                            setState(() {
                              if (v == true) {
                                _loadedIds.add(stop.id);
                              } else {
                                _loadedIds.remove(stop.id);
                              }
                            });
                          },
                          secondary: Container(
                            width: 46,
                            height: 46,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 3, vertical: 2),
                            decoration: BoxDecoration(
                              color: checked
                                  ? AppTheme.successEmerald
                                  : badgeColor,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'หยิบ $packStep',
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 9.5,
                                      height: 1.05,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    '#$deliveryNum',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                      height: 1.1,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  stop.displayTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    decoration: checked
                                        ? TextDecoration.lineThrough
                                        : null,
                                  ),
                                ),
                              ),
                              if (stop.parcelCount > 1) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: AppTheme.codAmber.withAlpha(45),
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                  child: Text(
                                    '${stop.parcelCount} ชิ้น',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.amber.shade900,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (positionHint.isNotEmpty)
                                Text(
                                  positionHint,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: idx == loadList.length - 1
                                        ? AppTheme.primaryPurple
                                        : Colors.grey.shade700,
                                  ),
                                ),
                              Text(
                                [
                                  'ส่งลำดับที่ $deliveryNum',
                                  if (client != null) client.name,
                                  if (stop.codAmount > 0)
                                    'COD ฿${_formatMoney(stop.codAmount)}',
                                  if (stop.hasTimeLimit)
                                    '⏰ ${stop.timeLimitLabel}',
                                ].join(' • '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
