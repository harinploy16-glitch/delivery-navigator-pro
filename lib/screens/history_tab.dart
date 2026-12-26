import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/delivery_models.dart';
import '../services/intent_bridge.dart';
import '../theme/app_theme.dart';

class HistoryTab extends StatefulWidget {
  const HistoryTab({
    super.key,
    required this.history,
    required this.clients,
    required this.onReopenUnfinished,
    required this.onUpdateExpenses,
    required this.onUpdateFees,
    this.onToggleClientSettled,
    required this.onDeleteRound,
    required this.onClearAll,
  });

  final List<DeliveryRound> history;
  final List<DeliveryClient> clients;
  final void Function(List<DeliveryStop> unfinishedStops) onReopenUnfinished;
  final void Function(String roundId, double fuelCost, double extraExpense)
      onUpdateExpenses;
  final void Function(
    String roundId,
    Map<String, double> clientFees,
    double roundFee,
  ) onUpdateFees;
  final void Function(String roundId, String clientId, bool settled)?
      onToggleClientSettled;
  final void Function(String roundId) onDeleteRound;
  final VoidCallback onClearAll;

  @override
  State<HistoryTab> createState() => _HistoryTabState();
}

enum _HistoryPeriod { all, today, week }

class _HistoryTabState extends State<HistoryTab> {
  String _selectedClientId = ''; // '' = รวมทุกเจ้า
  _HistoryPeriod _period = _HistoryPeriod.all;
  bool _pendingOnly = false;

  String _formatDate(DateTime dt) {
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final y = (dt.year + 543).toString().substring(2);
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$d/$m/$y เวลา $hh:$mm';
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

  Map<String, String> get _liveClientNameMap => {
        for (final c in widget.clients) c.id: c.name,
      };

  DeliveryClient? _clientById(String id) {
    if (id.isEmpty) return null;
    for (final c in widget.clients) {
      if (c.id == id) return c;
    }
    return null;
  }

  Color _clientColor(String cid) {
    final c = _clientById(cid);
    return c != null ? Color(c.colorValue) : Colors.grey;
  }

  String _resolveClientName(String cid, [DeliveryRound? round]) {
    if (cid.isEmpty) return 'ไม่ระบุเจ้า';
    final live = _clientById(cid);
    if (live != null) return live.name;
    if (round != null) {
      return round.resolveClientName(cid, fallbackNames: _liveClientNameMap);
    }
    for (final r in widget.history) {
      final n = r.clientNames[cid];
      if (n != null && n.isNotEmpty) return n;
      if (r.clientId == cid && r.clientName.isNotEmpty) return r.clientName;
    }
    return 'ลูกค้า';
  }

  /// All filterable client IDs (current clients + any historical client IDs still in rounds).
  List<String> get _filterClientIds {
    final ids = <String>[];
    final seen = <String>{};
    for (final c in widget.clients) {
      if (seen.add(c.id)) ids.add(c.id);
    }
    for (final r in widget.history) {
      for (final cid in r.clientIdsInRound) {
        if (cid.isNotEmpty && seen.add(cid)) {
          ids.add(cid);
        }
      }
    }
    return ids;
  }

  String _buildSummaryText(DeliveryRound round, {String? filterClientId}) {
    final scopedStops = filterClientId != null
        ? round.stopsForClient(filterClientId)
        : round.stops;
    final delivered =
        scopedStops.where((s) => s.status == StopStatus.delivered).length;
    final failed =
        scopedStops.where((s) => s.status == StopStatus.failed).length;
    final deferred =
        scopedStops.where((s) => s.status == StopStatus.deferred).length;
    final cash = filterClientId != null
        ? round.cashCollectedForClient(filterClientId)
        : round.cashCollected;
    final transfer = filterClientId != null
        ? round.transferCollectedForClient(filterClientId)
        : round.transferCollected;
    final cod = cash + transfer;
    final fee = filterClientId != null
        ? round.feeForClient(filterClientId)
        : round.totalRoundFee;
    final netToRemit = cod - fee;

    final distinctIds = scopedStops.map((s) => s.clientId).toSet();
    final isMixed = filterClientId == null && distinctIds.length > 1;
    final singleClientId = filterClientId ??
        (distinctIds.length == 1 && distinctIds.first.isNotEmpty
            ? distinctIds.first
            : (round.clientId.isNotEmpty ? round.clientId : null));
    final headerClient = singleClientId != null
        ? ' • ${_resolveClientName(singleClientId, round)}'
        : '';

    final includeRoundExpenses =
        filterClientId == null || round.clientIdsInRound.length <= 1;

    final lines = <String>[
      '📦 สรุปรอบจัดส่ง$headerClient (${_formatDate(round.finishedAt)})',
      '✅ ส่งสำเร็จ: $delivered/${scopedStops.length} จุด',
      if (failed > 0) '❌ ส่งไม่สำเร็จ: $failed จุด',
      if (deferred > 0) '⏸️ เลื่อนส่ง: $deferred จุด',
      '💵 เงินสดที่เก็บได้: ฿${_formatMoney(cash)}',
      '📱 เงินโอน: ฿${_formatMoney(transfer)}',
      '💰 รวมยอด COD: ฿${_formatMoney(cod)}',
      if (fee > 0) ...[
        '🛵 หักค่ารอบจัดส่ง: -฿${_formatMoney(fee)}',
        netToRemit >= 0
            ? '🏦 ยอดสุทธิส่งคืนร้าน (หลังหักค่ารอบ): ฿${_formatMoney(netToRemit)}'
            : '🏦 ยอดสุทธิส่งคืนร้าน (หลังหักค่ารอบ): ฿${_formatMoney(netToRemit)} (ร้านค้างจ่ายค่ารอบ ฿${_formatMoney(-netToRemit)})',
      ],
      if (includeRoundExpenses && round.totalExpenses > 0) ...[
        '⛽ ค่าน้ำมัน/ค่าใช้จ่าย: -฿${_formatMoney(round.totalExpenses)}',
        if (fee > 0)
          '💼 รายได้สุทธิไรเดอร์ (ค่ารอบ - ค่าใช้จ่าย): ฿${_formatMoney(fee - round.totalExpenses)}'
        else
          '🧾 เงินสดสุทธิในมือ: ฿${_formatMoney(cash - round.totalExpenses)}',
      ],
      if (filterClientId == null && round.totalDistanceKm > 0)
        '🛣️ ระยะทางรวม: ${round.totalDistanceKm.toStringAsFixed(1)} กม.',
    ];

    if (isMixed) {
      lines.add('--- สรุปแยกตามเจ้า ---');
      for (final cid in round.clientIdsInRound) {
        final name = _resolveClientName(cid, round);
        final cStops = round.stopsForClient(cid);
        final cDel = round.deliveredCountForClient(cid);
        final cCash = round.cashCollectedForClient(cid);
        final cTrans = round.transferCollectedForClient(cid);
        final cCod = cCash + cTrans;
        final cFee = round.feeForClient(cid);
        final cNet = cCod - cFee;
        final feeStr = cFee > 0
            ? ' • หักค่ารอบ -฿${_formatMoney(cFee)} = คืนร้าน ฿${_formatMoney(cNet)}'
            : '';
        lines.add(
          '• $name: ส่งแล้ว $cDel/${cStops.length} จุด • สด ฿${_formatMoney(cCash)} | โอน ฿${_formatMoney(cTrans)} (รวม ฿${_formatMoney(cCod)})$feeStr',
        );
      }
    }

    lines.add('--- รายการจุดส่ง ---');
    for (var i = 0; i < scopedStops.length; i++) {
      final s = scopedStops[i];
      final icon = switch (s.status) {
        StopStatus.delivered => '✅',
        StopStatus.failed => '❌',
        StopStatus.deferred => '⏸️',
        StopStatus.pending => '🔵',
      };
      final tag = isMixed ? '[${_resolveClientName(s.clientId, round)}] ' : '';
      final timeTag = s.hasTimeLimit ? ' [⏰ ${s.timeLimitLabel}]' : '';
      final payLabel = s.paymentMethod == PaymentMethod.transfer ? 'โอน' : 'สด';
      final codText =
          s.codAmount > 0 ? ' ($payLabel ฿${_formatMoney(s.codAmount)})' : '';
      lines.add('${i + 1}. $icon $tag${s.displayTitle}$timeTag$codText');
    }
    return lines.join('\n');
  }

  String _buildCsvText(DeliveryRound round, {String? filterClientId}) {
    String esc(String v) =>
        (v.contains(',') || v.contains('"') || v.contains('\n'))
            ? '"${v.replaceAll('"', '""')}"'
            : v;

    final scopedStops = filterClientId != null
        ? round.stopsForClient(filterClientId)
        : round.stops;

    final buf = StringBuffer('\uFEFF');
    buf.writeln(
        'ลำดับ,เจ้าที่ใช้บริการ,ชื่อผู้รับ,เบอร์โทร,ที่อยู่,สถานะ,วิธีชำระ,ยอดCOD,จำนวนชิ้น,หมายเหตุ');
    for (var i = 0; i < scopedStops.length; i++) {
      final s = scopedStops[i];
      final statusStr = switch (s.status) {
        StopStatus.delivered => 'ส่งแล้ว',
        StopStatus.failed => 'ไม่สำเร็จ',
        StopStatus.deferred => 'เลื่อนส่ง',
        StopStatus.pending => 'รอส่ง',
      };
      final payStr = switch (s.paymentMethod) {
        PaymentMethod.cash => 'เงินสด',
        PaymentMethod.transfer => 'โอน',
        PaymentMethod.none => s.codAmount > 0 ? 'เงินสด' : '-',
      };
      final noteWithTime = [
        if (s.hasTimeLimit) 'เวลา: ${s.timeLimitLabel}',
        if (s.note.isNotEmpty) s.note,
      ].join(' • ');
      buf.writeln([
        '${i + 1}',
        esc(_resolveClientName(s.clientId, round)),
        esc(s.displayTitle),
        esc(s.phone),
        esc(s.address),
        statusStr,
        payStr,
        s.codAmount.toStringAsFixed(0),
        '${s.parcelCount}',
        esc(noteWithTime),
      ].join(','));
    }

    // Append fee & net remittance summary rows
    final cids = filterClientId != null
        ? [filterClientId]
        : round.clientIdsInRound;
    final hasAnyFee = cids.any((cid) => round.feeForClient(cid) > 0);
    if (hasAnyFee) {
      for (final cid in cids) {
        final cFee = round.feeForClient(cid);
        final cCod = round.codCollectedForClient(cid);
        final cNet = cCod - cFee;
        buf.writeln([
          'สรุป',
          esc(_resolveClientName(cid, round)),
          'หักค่ารอบ',
          '',
          '',
          'COD ${cCod.toStringAsFixed(0)}',
          'ค่ารอบ -${cFee.toStringAsFixed(0)}',
          cNet.toStringAsFixed(0),
          '',
          'ยอดสุทธิส่งคืนร้าน',
        ].join(','));
      }
    }

    return buf.toString();
  }

  Future<void> _shareSummary(DeliveryRound round,
      {String? filterClientId}) async {
    final text = _buildSummaryText(round, filterClientId: filterClientId);
    await Clipboard.setData(ClipboardData(text: text));
    await IntentBridge.shareText(text);
  }

  Future<void> _showShareByClientPicker(DeliveryRound round) async {
    final cids = round.clientIdsInRound;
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
                'เลือกเจ้าที่ต้องการแชร์สรุปยอด COD',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
            ...cids.map((cid) {
              final name = _resolveClientName(cid, round);
              final color = _clientColor(cid);
              final count = round.stopsForClient(cid).length;
              final delivered = round.deliveredCountForClient(cid);
              final cash = round.cashCollectedForClient(cid);
              final transfer = round.transferCollectedForClient(cid);
              final cod = cash + transfer;
              final fee = round.feeForClient(cid);
              final net = cod - fee;
              return ListTile(
                leading: CircleAvatar(
                  radius: 15,
                  backgroundColor: color,
                  child: const Icon(Icons.storefront,
                      size: 14, color: Colors.white),
                ),
                title: Text(
                  name,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  fee > 0
                      ? 'ส่งแล้ว $delivered/$count จุด • COD ฿${_formatMoney(cod)} - ค่ารอบ ฿${_formatMoney(fee)}'
                      : 'ส่งแล้ว $delivered/$count จุด • สด ฿${_formatMoney(cash)} | โอน ฿${_formatMoney(transfer)}',
                ),
                trailing: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '฿${_formatMoney(fee > 0 ? net : cod)}',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: fee > 0
                            ? AppTheme.successEmerald
                            : Colors.amber.shade800,
                        fontSize: 15,
                      ),
                    ),
                    if (fee > 0)
                      const Text(
                        'คืนร้าน',
                        style: TextStyle(fontSize: 10, color: Colors.grey),
                      ),
                  ],
                ),
                onTap: () => Navigator.pop(ctx, cid),
              );
            }),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    await _shareSummary(round, filterClientId: chosen);
  }

  Future<void> _editFeesDialog(
    BuildContext context,
    DeliveryRound round,
  ) async {
    final cids = round.clientIdsInRound.isNotEmpty
        ? round.clientIdsInRound
        : <String>[''];
    final feeTexts = <String, String>{
      for (final cid in cids)
        cid: round.feeForClient(cid) > 0
            ? round.feeForClient(cid).toStringAsFixed(0)
            : '',
    };

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          var totalFee = 0.0;
          for (final cid in cids) {
            final v =
                double.tryParse((feeTexts[cid] ?? '').replaceAll(',', '')) ?? 0;
            if (v > 0) totalFee += v;
          }
          final totalNet = round.codCollected - totalFee;

          return AlertDialog(
            title: const Text('กำหนด / แก้ไขค่ารอบ'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'กรอกค่ารอบของแต่ละเจ้า ระบบจะหักออกจากยอด COD ของเจ้านั้นให้อัตโนมัติครับ',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const SizedBox(height: 10),
                  ...cids.map((cid) {
                    final name = _resolveClientName(cid, round);
                    final cCod = round.codCollectedForClient(cid);
                    final cDel = round.deliveredCountForClient(cid);
                    final cFee = double.tryParse(
                            (feeTexts[cid] ?? '').replaceAll(',', '')) ??
                        0;
                    final cleanFee = cFee > 0 ? cFee : 0.0;
                    final cNet = cCod - cleanFee;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextFormField(
                            key: ValueKey('hist_fee_$cid'),
                            initialValue: feeTexts[cid],
                            keyboardType: TextInputType.number,
                            onChanged: (v) =>
                                setDialogState(() => feeTexts[cid] = v),
                            decoration: InputDecoration(
                              labelText: 'ค่ารอบ $name ($cDel จุดสำเร็จ)',
                              suffixText: 'บาท',
                              prefixIcon: Icon(
                                Icons.two_wheeler,
                                size: 18,
                                color: _clientColor(cid),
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
                              fontWeight: FontWeight.w600,
                              color: cNet >= 0
                                  ? AppTheme.primaryPurple
                                  : AppTheme.urgentRose,
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                  const Divider(height: 14),
                  Text(
                    'รวมค่ารอบ: ฿${_formatMoney(totalFee)}\n'
                    'ยอดสุทธิส่งคืนร้านรวม: ฿${_formatMoney(totalNet)}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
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
                child: const Text('บันทึกค่ารอบ'),
              ),
            ],
          );
        },
      ),
    );

    if (ok == true) {
      final updatedFees = <String, double>{};
      var sum = 0.0;
      for (final cid in cids) {
        final v =
            double.tryParse((feeTexts[cid] ?? '').replaceAll(',', '')) ?? 0;
        final clean = v > 0 ? v : 0.0;
        if (clean > 0) {
          updatedFees[cid] = clean;
          sum += clean;
        }
      }
      widget.onUpdateFees(round.id, updatedFees, sum);
    }
  }

  Future<void> _editExpensesDialog(
    BuildContext context,
    DeliveryRound round,
  ) async {
    var fuelText = round.fuelCost > 0 ? round.fuelCost.toStringAsFixed(0) : '';
    var extraText =
        round.extraExpense > 0 ? round.extraExpense.toStringAsFixed(0) : '';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('แก้ไขค่าน้ำมัน / ค่าใช้จ่าย'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              initialValue: fuelText,
              keyboardType: TextInputType.number,
              onChanged: (v) => fuelText = v,
              decoration: const InputDecoration(
                labelText: 'ค่าน้ำมัน (บาท)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            TextFormField(
              initialValue: extraText,
              keyboardType: TextInputType.number,
              onChanged: (v) => extraText = v,
              decoration: const InputDecoration(
                labelText: 'ค่าใช้จ่ายอื่น / ทางด่วน (บาท)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('ยกเลิก'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('บันทึก'),
          ),
        ],
      ),
    );
    if (ok == true) {
      final fuel = double.tryParse(fuelText.replaceAll(',', '')) ?? 0;
      final extra = double.tryParse(extraText.replaceAll(',', '')) ?? 0;
      widget.onUpdateExpenses(round.id, fuel, extra);
    }
  }

  Widget _clientPill(String name, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withAlpha(32),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withAlpha(130)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4),
          Text(
            name,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  bool _matchesPeriod(DateTime dt, DateTime now) {
    return switch (_period) {
      _HistoryPeriod.all => true,
      _HistoryPeriod.today =>
        dt.year == now.year && dt.month == now.month && dt.day == now.day,
      _HistoryPeriod.week => now.difference(dt).inDays < 7 && !dt.isAfter(now.add(const Duration(days: 1))),
    };
  }

  void _toggleSettled(DeliveryRound round, String cid, bool settled) {
    setState(() {
      round.clientSettled[cid] = settled;
    });
    widget.onToggleClientSettled?.call(round.id, cid, settled);
  }

  Widget _settlementChip(bool settled, VoidCallback onTap, {bool compact = false}) {
    final bg = settled
        ? AppTheme.successEmerald.withAlpha(32)
        : AppTheme.codAmber.withAlpha(38);
    final fg = settled ? AppTheme.successEmerald : Colors.amber.shade900;
    return InkWell(
      borderRadius: BorderRadius.circular(99),
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 7 : 9,
          vertical: compact ? 2.5 : 4,
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: fg.withAlpha(140)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              settled ? Icons.check_circle : Icons.schedule,
              size: compact ? 12 : 14,
              color: fg,
            ),
            const SizedBox(width: 4),
            Text(
              settled ? 'เคลียร์แล้ว' : 'รอโอนคืน',
              style: TextStyle(
                fontSize: compact ? 10.5 : 11.5,
                fontWeight: FontWeight.w800,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final filterIds = _filterClientIds;
    if (_selectedClientId.isNotEmpty &&
        !filterIds.contains(_selectedClientId)) {
      _selectedClientId = '';
    }

    final periodFiltered =
        widget.history.where((r) => _matchesPeriod(r.finishedAt, now)).toList();

    final clientFiltered = _selectedClientId.isEmpty
        ? periodFiltered
        : periodFiltered
            .where((r) => r.hasClient(_selectedClientId))
            .toList();

    final visibleHistory = _pendingOnly
        ? clientFiltered.where((r) {
            if (_selectedClientId.isNotEmpty) {
              return !r.isClientSettled(_selectedClientId);
            }
            return !r.isAllSettled;
          }).toList()
        : clientFiltered;

    double grandCash = 0;
    double grandTransfer = 0;
    double grandFee = 0;
    double grandExpense = 0;
    double grandPendingRemit = 0;
    int grandDelivered = 0;
    int pendingRoundsCount = 0;
    final perClientGrandCod = <String, double>{};
    final perClientGrandFee = <String, double>{};
    final perClientGrandDelivered = <String, int>{};
    final perClientPendingRemit = <String, double>{};

    for (final r in visibleHistory) {
      if (_selectedClientId.isEmpty) {
        grandCash += r.cashCollected;
        grandTransfer += r.transferCollected;
        grandFee += r.totalRoundFee;
        grandExpense += r.totalExpenses;
        grandDelivered += r.deliveredCount;
        grandPendingRemit += r.totalPendingRemit;
        if (!r.isAllSettled) pendingRoundsCount++;
        for (final cid in r.clientIdsInRound) {
          perClientGrandCod[cid] =
              (perClientGrandCod[cid] ?? 0) + r.codCollectedForClient(cid);
          perClientGrandFee[cid] =
              (perClientGrandFee[cid] ?? 0) + r.feeForClient(cid);
          perClientGrandDelivered[cid] = (perClientGrandDelivered[cid] ?? 0) +
              r.deliveredCountForClient(cid);
          perClientPendingRemit[cid] = (perClientPendingRemit[cid] ?? 0) +
              r.pendingRemitForClient(cid);
        }
      } else {
        grandCash += r.cashCollectedForClient(_selectedClientId);
        grandTransfer += r.transferCollectedForClient(_selectedClientId);
        grandFee += r.feeForClient(_selectedClientId);
        grandPendingRemit += r.pendingRemitForClient(_selectedClientId);
        if (!r.isClientSettled(_selectedClientId)) pendingRoundsCount++;
        if (r.clientIdsInRound.length <= 1) {
          grandExpense += r.totalExpenses;
        }
        grandDelivered += r.deliveredCountForClient(_selectedClientId);
      }
    }

    final grandCod = grandCash + grandTransfer;
    final grandNetToRemit = grandCod - grandFee;
    final grandRiderNet = grandFee - grandExpense;

    final selectedClientName = _selectedClientId.isNotEmpty
        ? _resolveClientName(_selectedClientId)
        : null;
    final selectedColor = _selectedClientId.isNotEmpty
        ? _clientColor(_selectedClientId)
        : AppTheme.primaryPurple;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'ประวัติ & บัญชี COD',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          if (widget.history.isNotEmpty)
            TextButton(
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('ล้างประวัติทั้งหมด?'),
                    content: const Text(
                        'ข้อมูลรอบวิ่งย้อนหลังทั้งหมดจะถูกลบออกจากเครื่อง'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('ยกเลิก'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('ล้างทั้งหมด'),
                      ),
                    ],
                  ),
                );
                if (ok == true) widget.onClearAll();
              },
              child: const Text('ล้างประวัติ'),
            ),
        ],
      ),
      body: widget.history.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.receipt_long_outlined,
                        size: 56, color: Colors.grey),
                    SizedBox(height: 12),
                    Text(
                      'ยังไม่มีประวัติรอบจัดส่ง',
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'เมื่อส่งเสร็จแล้วกด "ปิดรอบวิ่ง & บันทึกประวัติ"\nยอดเงินสด เงินโอน ค่ารอบ ค่าน้ำมัน และยอดคืนแต่ละเจ้าจะถูกเก็บไว้ที่นี่ครับ',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey),
                    ),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                // Period & Pending Remittance filter bar
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ChoiceChip(
                        label: const Text('ทั้งหมด',
                            style: TextStyle(fontSize: 12)),
                        selected: _period == _HistoryPeriod.all,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) =>
                            setState(() => _period = _HistoryPeriod.all),
                      ),
                      const SizedBox(width: 6),
                      ChoiceChip(
                        label: const Text('วันนี้',
                            style: TextStyle(fontSize: 12)),
                        selected: _period == _HistoryPeriod.today,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) =>
                            setState(() => _period = _HistoryPeriod.today),
                      ),
                      const SizedBox(width: 6),
                      ChoiceChip(
                        label: const Text('7 วันล่าสุด',
                            style: TextStyle(fontSize: 12)),
                        selected: _period == _HistoryPeriod.week,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) =>
                            setState(() => _period = _HistoryPeriod.week),
                      ),
                      const SizedBox(width: 6),
                      FilterChip(
                        avatar: Icon(
                          Icons.schedule,
                          size: 14,
                          color: _pendingOnly
                              ? Colors.amber.shade900
                              : Colors.grey,
                        ),
                        label: const Text('เฉพาะค้างโอนคืน',
                            style: TextStyle(fontSize: 12)),
                        selected: _pendingOnly,
                        selectedColor: AppTheme.codAmber.withAlpha(55),
                        visualDensity: VisualDensity.compact,
                        onSelected: (v) => setState(() => _pendingOnly = v),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),

                // Client filter strip
                if (filterIds.isNotEmpty) ...[
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        ChoiceChip(
                          label: Text(
                            'รวมทุกเจ้า (${periodFiltered.length})',
                            style: const TextStyle(fontSize: 12),
                          ),
                          selected: _selectedClientId.isEmpty,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) =>
                              setState(() => _selectedClientId = ''),
                        ),
                        ...filterIds.map((cid) {
                          final name = _resolveClientName(cid);
                          final color = _clientColor(cid);
                          final cnt = periodFiltered
                              .where((r) => r.hasClient(cid))
                              .length;
                          final selected = _selectedClientId == cid;
                          return Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: ChoiceChip(
                              avatar:
                                  Icon(Icons.circle, size: 11, color: color),
                              label: Text(
                                '$name ($cnt)',
                                style: const TextStyle(fontSize: 12),
                              ),
                              selected: selected,
                              selectedColor: color.withAlpha(48),
                              side: selected
                                  ? BorderSide(color: color, width: 1.3)
                                  : null,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _selectedClientId = cid),
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                ],

                // Grand COD Summary Card (Modern Purple Gradient / Client Accent)
                Container(
                  decoration: BoxDecoration(
                    gradient: _selectedClientId.isEmpty
                        ? AppTheme.purpleGradient
                        : LinearGradient(
                            colors: [
                              selectedColor.withAlpha(235),
                              selectedColor,
                            ],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                    borderRadius: BorderRadius.circular(22),
                    boxShadow: [
                      BoxShadow(
                        color: selectedColor.withAlpha(70),
                        blurRadius: 14,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              selectedClientName != null
                                  ? 'ยอด COD สะสม ($selectedClientName)'
                                  : 'สรุปสะสม ${visibleHistory.length} รอบ • สำเร็จ $grandDelivered จุด',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9, vertical: 3),
                            decoration: BoxDecoration(
                              color: Colors.white.withAlpha(40),
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: Text(
                              selectedClientName != null
                                  ? '${visibleHistory.length} รอบ • $grandDelivered จุด'
                                  : (pendingRoundsCount > 0
                                      ? 'ค้างโอน $pendingRoundsCount รอบ'
                                      : 'เคลียร์ครบแล้ว'),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '฿${_formatMoney(grandCod)}',
                        style: const TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _StatPill(
                              label: '💵 เงินสด',
                              value: '฿${_formatMoney(grandCash)}',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _StatPill(
                              label: '📱 โอน',
                              value: '฿${_formatMoney(grandTransfer)}',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _StatPill(
                              label: '🛵 ค่ารอบ',
                              value: '฿${_formatMoney(grandFee)}',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _StatPill(
                              label: grandPendingRemit != 0
                                  ? '⏳ ค้างโอนคืนร้าน'
                                  : '✅ สถานะคืนร้าน',
                              value: grandPendingRemit != 0
                                  ? '฿${_formatMoney(grandPendingRemit)}'
                                  : 'เคลียร์แล้ว',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _StatPill(
                              label: grandFee > 0 || grandExpense > 0
                                  ? '🏦 คืนร้านรวม'
                                  : '⛽ ค่าใช้จ่าย',
                              value: grandFee > 0 || grandExpense > 0
                                  ? '฿${_formatMoney(grandNetToRemit)}'
                                  : '฿${_formatMoney(grandExpense)}',
                            ),
                          ),
                          if (grandExpense > 0) ...[
                            const SizedBox(width: 8),
                            Expanded(
                              child: _StatPill(
                                label: '💼 สุทธิไรเดอร์',
                                value: '฿${_formatMoney(grandRiderNet)}',
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (_selectedClientId.isEmpty &&
                          perClientGrandCod.length > 1) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white.withAlpha(30),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'ยอดสะสมแยกตามเจ้า (หักค่ารอบแล้ว):',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white70,
                                ),
                              ),
                              const SizedBox(height: 6),
                              ...perClientGrandCod.entries.map((e) {
                                final name = _resolveClientName(e.key);
                                final color = _clientColor(e.key);
                                final del = perClientGrandDelivered[e.key] ?? 0;
                                final fee = perClientGrandFee[e.key] ?? 0;
                                final net = e.value - fee;
                                final pending =
                                    perClientPendingRemit[e.key] ?? 0;
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 9,
                                        height: 9,
                                        decoration: BoxDecoration(
                                          color: color,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                              color: Colors.white, width: 1.2),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          fee > 0
                                              ? '$name ($del จุด • COD ฿${_formatMoney(e.value)} - ค่ารอบ ฿${_formatMoney(fee)})'
                                              : '$name ($del จุด)',
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: Colors.white,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        pending != 0
                                            ? 'ค้าง ฿${_formatMoney(pending)}'
                                            : (fee > 0
                                                ? '✅ ฿${_formatMoney(net)}'
                                                : '✅ ฿${_formatMoney(e.value)}'),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 12.5,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                if (visibleHistory.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _pendingOnly
                          ? 'ไม่มีรอบที่ค้างโอนคืนร้านแล้วครับ 🎉'
                          : selectedClientName != null
                              ? 'ยังไม่มีประวัติรอบวิ่งของ "$selectedClientName" ในช่วงเวลานี้ครับ'
                              : 'ยังไม่มีประวัติรอบวิ่งในช่วงเวลานี้ครับ',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.grey),
                    ),
                  )
                else
                  ...visibleHistory.map((round) {
                    final scopedStops = _selectedClientId.isEmpty
                        ? round.stops
                        : round.stopsForClient(_selectedClientId);
                    final deliveredCount = _selectedClientId.isEmpty
                        ? round.deliveredCount
                        : round.deliveredCountForClient(_selectedClientId);
                    final cashCollected = _selectedClientId.isEmpty
                        ? round.cashCollected
                        : round.cashCollectedForClient(_selectedClientId);
                    final transferCollected = _selectedClientId.isEmpty
                        ? round.transferCollected
                        : round.transferCollectedForClient(_selectedClientId);
                    final codCollected = cashCollected + transferCollected;
                    final roundFee = _selectedClientId.isEmpty
                        ? round.totalRoundFee
                        : round.feeForClient(_selectedClientId);
                    final netToRemit = codCollected - roundFee;
                    final unfinishedStops = scopedStops
                        .where((s) => s.status != StopStatus.delivered)
                        .toList();
                    final cidsInRound = round.clientIdsInRound;
                    final isMixedRound =
                        _selectedClientId.isEmpty && cidsInRound.length > 1;
                    final isRoundSettled = _selectedClientId.isNotEmpty
                        ? round.isClientSettled(_selectedClientId)
                        : round.isAllSettled;
                    final singleSettleCid = _selectedClientId.isNotEmpty
                        ? _selectedClientId
                        : (cidsInRound.length == 1 ? cidsInRound.first : null);

                    // Badge widget for round header
                    Widget? roundBadge;
                    if (_selectedClientId.isNotEmpty) {
                      roundBadge = _clientPill(
                        _resolveClientName(_selectedClientId, round),
                        _clientColor(_selectedClientId),
                      );
                    } else if (cidsInRound.length == 1 &&
                        cidsInRound.first.isNotEmpty) {
                      roundBadge = _clientPill(
                        _resolveClientName(cidsInRound.first, round),
                        _clientColor(cidsInRound.first),
                      );
                    } else if (cidsInRound.length > 1) {
                      roundBadge = _clientPill(
                        'รวม ${cidsInRound.length} เจ้า',
                        AppTheme.primaryPurple,
                      );
                    }

                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      child: ExpansionTile(
                        shape: const Border(),
                        collapsedShape: const Border(),
                        leading: Container(
                          width: 40,
                          height: 40,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isRoundSettled
                                ? AppTheme.successEmerald.withAlpha(32)
                                : (_selectedClientId.isNotEmpty
                                    ? selectedColor.withAlpha(32)
                                    : AppTheme.softPurple),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            isRoundSettled
                                ? Icons.verified_rounded
                                : Icons.receipt_long_rounded,
                            color: isRoundSettled
                                ? AppTheme.successEmerald
                                : (_selectedClientId.isNotEmpty
                                    ? selectedColor
                                    : AppTheme.primaryPurple),
                            size: 20,
                          ),
                        ),
                        tilePadding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 6),
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _formatDate(round.finishedAt),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w800, fontSize: 14),
                              ),
                            ),
                            if (roundBadge != null) ...[
                              const SizedBox(width: 6),
                              roundBadge,
                            ],
                          ],
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'ส่งแล้ว $deliveredCount/${scopedStops.length} จุด'
                              ' • สด ฿${_formatMoney(cashCollected)} | โอน ฿${_formatMoney(transferCollected)}'
                              '${roundFee > 0 ? '\n🛵 ค่ารอบ -฿${_formatMoney(roundFee)} → 🏦 คืนร้าน ฿${_formatMoney(netToRemit)}' : ''}'
                              '${(_selectedClientId.isEmpty || cidsInRound.length <= 1) && round.totalExpenses > 0 ? ' • จ่าย ฿${_formatMoney(round.totalExpenses)}' : ''}',
                            ),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 6,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 7, vertical: 1.5),
                                  decoration: BoxDecoration(
                                    color: isRoundSettled
                                        ? AppTheme.successEmerald.withAlpha(28)
                                        : AppTheme.codAmber.withAlpha(34),
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                  child: Text(
                                    isRoundSettled
                                        ? '✅ โอนคืนร้านครบแล้ว'
                                        : '⏳ รอเคลียร์ยอดคืนร้าน',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      color: isRoundSettled
                                          ? AppTheme.successEmerald
                                          : Colors.amber.shade900,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                        trailing: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: (roundFee > 0
                                        ? AppTheme.successEmerald
                                        : AppTheme.codAmber)
                                    .withAlpha(35),
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Text(
                                '฿${_formatMoney(roundFee > 0 ? netToRemit : codCollected)}',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: roundFee > 0
                                      ? AppTheme.successEmerald
                                      : Colors.amber.shade800,
                                ),
                              ),
                            ),
                            if (roundFee > 0)
                              const Text(
                                'คืนร้าน',
                                style:
                                    TextStyle(fontSize: 10, color: Colors.grey),
                              ),
                          ],
                        ),
                        childrenPadding:
                            const EdgeInsets.fromLTRB(14, 0, 14, 12),
                        children: [
                          if (isMixedRound) ...[
                            Container(
                              padding: const EdgeInsets.all(10),
                              margin: const EdgeInsets.only(bottom: 8),
                              decoration: BoxDecoration(
                                color: AppTheme.primaryPurple.withAlpha(16),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: AppTheme.primaryPurple.withAlpha(45),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'สรุปยอด COD ค่ารอบ & สถานะโอนคืนแยกเจ้า (แตะป้ายเพื่อติ๊กเคลียร์):',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.grey,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  ...cidsInRound.map((cid) {
                                    final name = _resolveClientName(cid, round);
                                    final color = _clientColor(cid);
                                    final cnt =
                                        round.stopsForClient(cid).length;
                                    final del =
                                        round.deliveredCountForClient(cid);
                                    final cCash =
                                        round.cashCollectedForClient(cid);
                                    final cTrans =
                                        round.transferCollectedForClient(cid);
                                    final cod = cCash + cTrans;
                                    final cFee = round.feeForClient(cid);
                                    final cNet = cod - cFee;
                                    final settled = round.isClientSettled(cid);
                                    return Padding(
                                      padding: const EdgeInsets.only(bottom: 6),
                                      child: Row(
                                        children: [
                                          Icon(Icons.circle,
                                              size: 9, color: color),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  cFee > 0
                                                      ? '$name ($del/$cnt • คืน ฿${_formatMoney(cNet)})'
                                                      : '$name ($del/$cnt • ฿${_formatMoney(cod)})',
                                                  style: const TextStyle(
                                                    fontSize: 12.5,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                                if (cFee > 0)
                                                  Text(
                                                    'COD ฿${_formatMoney(cod)} - ค่ารอบ ฿${_formatMoney(cFee)}',
                                                    style: const TextStyle(
                                                      fontSize: 11,
                                                      color: Colors.grey,
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          _settlementChip(
                                            settled,
                                            () => _toggleSettled(
                                                round, cid, !settled),
                                            compact: true,
                                          ),
                                        ],
                                      ),
                                    );
                                  }),
                                ],
                              ),
                            ),
                          ],
                          const Divider(height: 12),
                          ...scopedStops.asMap().entries.map((entry) {
                            final i = entry.key;
                            final s = entry.value;
                            final icon = switch (s.status) {
                              StopStatus.delivered => Icons.check_circle,
                              StopStatus.failed => Icons.cancel,
                              StopStatus.deferred => Icons.pause_circle,
                              StopStatus.pending =>
                                Icons.radio_button_unchecked,
                            };
                            final color = switch (s.status) {
                              StopStatus.delivered => Colors.green,
                              StopStatus.failed => Colors.red,
                              StopStatus.deferred => Colors.orange,
                              StopStatus.pending => Colors.blue,
                            };
                            final payTag =
                                s.paymentMethod == PaymentMethod.transfer
                                    ? 'โอน '
                                    : 'สด ';
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  Icon(icon, size: 18, color: color),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${i + 1}. ${s.displayTitle}${s.parcelCount > 1 ? ' (${s.parcelCount} ชิ้น)' : ''}',
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        if (s.hasTimeLimit)
                                          Text(
                                            '⏰ ${s.timeLimitLabel}',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.amber.shade900,
                                            ),
                                          ),
                                        if (isMixedRound)
                                          Text(
                                            _resolveClientName(
                                                s.clientId, round),
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: _clientColor(s.clientId),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (s.photoPath.isNotEmpty &&
                                      File(s.photoPath).existsSync())
                                    IconButton(
                                      icon: const Icon(Icons.photo, size: 18),
                                      tooltip: 'ดูรูปหลักฐานส่งของ',
                                      onPressed: () {
                                        showDialog<void>(
                                          context: context,
                                          builder: (ctx) => Dialog(
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Image.file(File(s.photoPath)),
                                                TextButton(
                                                  onPressed: () =>
                                                      Navigator.pop(ctx),
                                                  child: const Text('ปิด'),
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  if (s.codAmount > 0)
                                    Text(
                                      '$payTag฿${_formatMoney(s.codAmount)}',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: s.paymentMethod ==
                                                PaymentMethod.transfer
                                            ? Colors.lightBlue
                                            : Colors.amber.shade800,
                                      ),
                                    ),
                                ],
                              ),
                            );
                          }),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (singleSettleCid != null)
                                FilledButton.tonalIcon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: isRoundSettled
                                        ? AppTheme.successEmerald.withAlpha(42)
                                        : AppTheme.codAmber.withAlpha(55),
                                    foregroundColor: isRoundSettled
                                        ? AppTheme.successEmerald
                                        : Colors.amber.shade900,
                                  ),
                                  onPressed: () => _toggleSettled(
                                    round,
                                    singleSettleCid,
                                    !isRoundSettled,
                                  ),
                                  icon: Icon(
                                    isRoundSettled
                                        ? Icons.check_circle
                                        : Icons.task_alt,
                                    size: 18,
                                  ),
                                  label: Text(
                                    isRoundSettled
                                        ? 'เคลียร์ยอดแล้ว'
                                        : 'ติ๊กโอนคืนร้านแล้ว',
                                  ),
                                ),
                              OutlinedButton.icon(
                                onPressed: () => _shareSummary(
                                  round,
                                  filterClientId: _selectedClientId.isNotEmpty
                                      ? _selectedClientId
                                      : null,
                                ),
                                icon: const Icon(Icons.share, size: 18),
                                label: Text(
                                  selectedClientName != null
                                      ? 'แชร์ยอด ($selectedClientName)'
                                      : (isMixedRound
                                          ? 'แชร์สรุปรวม'
                                          : 'แชร์สรุปยอด'),
                                ),
                              ),
                              if (isMixedRound)
                                FilledButton.tonalIcon(
                                  onPressed: () =>
                                      _showShareByClientPicker(round),
                                  icon: const Icon(Icons.call_split, size: 18),
                                  label: const Text('แชร์แยกเจ้า'),
                                ),
                              OutlinedButton.icon(
                                onPressed: () =>
                                    _editFeesDialog(context, round),
                                icon: const Icon(Icons.two_wheeler, size: 18),
                                label: const Text('ค่ารอบ'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () =>
                                    _editExpensesDialog(context, round),
                                icon: const Icon(Icons.local_gas_station,
                                    size: 18),
                                label: const Text('ค่าน้ำมัน'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () async {
                                  final csv = _buildCsvText(
                                    round,
                                    filterClientId: _selectedClientId.isNotEmpty
                                        ? _selectedClientId
                                        : null,
                                  );
                                  await Clipboard.setData(
                                      ClipboardData(text: csv));
                                  await IntentBridge.shareText(csv);
                                },
                                icon: const Icon(Icons.table_view, size: 18),
                                label: const Text('แชร์ CSV'),
                              ),
                              if (unfinishedStops.isNotEmpty)
                                FilledButton.tonalIcon(
                                  onPressed: () => widget
                                      .onReopenUnfinished(unfinishedStops),
                                  icon: const Icon(Icons.replay, size: 18),
                                  label: Text(
                                      'ดึง ${unfinishedStops.length} จุดค้างส่ง'),
                                ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline,
                                    color: Colors.red),
                                tooltip: 'ลบรอบนี้',
                                onPressed: () => widget.onDeleteRound(round.id),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }),
              ],
            ),
    );
  }
}

class _StatPill extends StatelessWidget {
  const _StatPill({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(36),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withAlpha(45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 10.5, color: Colors.white70),
          ),
          const SizedBox(height: 1),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}
