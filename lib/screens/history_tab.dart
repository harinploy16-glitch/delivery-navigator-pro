import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/delivery_models.dart';
import '../services/intent_bridge.dart';

class HistoryTab extends StatelessWidget {
  const HistoryTab({
    super.key,
    required this.history,
    required this.onReopenUnfinished,
    required this.onUpdateExpenses,
    required this.onDeleteRound,
    required this.onClearAll,
  });

  final List<DeliveryRound> history;
  final void Function(DeliveryRound round) onReopenUnfinished;
  final void Function(String roundId, double fuelCost, double extraExpense)
      onUpdateExpenses;
  final void Function(String roundId) onDeleteRound;
  final VoidCallback onClearAll;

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

  String _buildSummaryText(DeliveryRound round) {
    final lines = <String>[
      '📦 สรุปรอบจัดส่ง (${_formatDate(round.finishedAt)})',
      '✅ ส่งสำเร็จ: ${round.deliveredCount}/${round.totalCount} จุด',
      if (round.failedCount > 0) '❌ ส่งไม่สำเร็จ: ${round.failedCount} จุด',
      if (round.deferredCount > 0) '⏸️ เลื่อนส่ง: ${round.deferredCount} จุด',
      '💵 เงินสดที่เก็บได้: ฿${_formatMoney(round.cashCollected)}',
      '📱 เงินโอน: ฿${_formatMoney(round.transferCollected)}',
      '💰 รวมยอด COD: ฿${_formatMoney(round.codCollected)}',
      if (round.totalExpenses > 0) ...[
        '⛽ ค่าน้ำมัน/ค่าใช้จ่าย: -฿${_formatMoney(round.totalExpenses)}',
        '🧾 เงินสดสุทธิในมือ: ฿${_formatMoney(round.netCashOnHand)}',
      ],
      if (round.totalDistanceKm > 0)
        '🛣️ ระยะทางรวม: ${round.totalDistanceKm.toStringAsFixed(1)} กม.',
      '--- รายการจุดส่ง ---',
    ];
    for (var i = 0; i < round.stops.length; i++) {
      final s = round.stops[i];
      final icon = switch (s.status) {
        StopStatus.delivered => '✅',
        StopStatus.failed => '❌',
        StopStatus.deferred => '⏸️',
        StopStatus.pending => '🔵',
      };
      final payLabel = s.paymentMethod == PaymentMethod.transfer ? 'โอน' : 'สด';
      final cod = s.codAmount > 0
          ? ' ($payLabel ฿${_formatMoney(s.codAmount)})'
          : '';
      lines.add('${i + 1}. $icon ${s.displayTitle}$cod');
    }
    return lines.join('\n');
  }

  String _buildCsvText(DeliveryRound round) {
    String esc(String v) => (v.contains(',') || v.contains('"') || v.contains('\n'))
        ? '"${v.replaceAll('"', '""')}"'
        : v;

    final buf = StringBuffer('\uFEFF');
    buf.writeln('ลำดับ,ชื่อลูกค้า,เบอร์โทร,ที่อยู่,สถานะ,วิธีชำระ,ยอดCOD,จำนวนชิ้น,หมายเหตุ');
    for (var i = 0; i < round.stops.length; i++) {
      final s = round.stops[i];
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
      buf.writeln([
        '${i + 1}',
        esc(s.displayTitle),
        esc(s.phone),
        esc(s.address),
        statusStr,
        payStr,
        s.codAmount.toStringAsFixed(0),
        '${s.parcelCount}',
        esc(s.note),
      ].join(','));
    }
    return buf.toString();
  }

  Future<void> _editExpensesDialog(
    BuildContext context,
    DeliveryRound round,
  ) async {
    final fuelCtrl = TextEditingController(
      text: round.fuelCost > 0 ? round.fuelCost.toStringAsFixed(0) : '',
    );
    final extraCtrl = TextEditingController(
      text: round.extraExpense > 0 ? round.extraExpense.toStringAsFixed(0) : '',
    );

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('แก้ไขค่าน้ำมัน / ค่าใช้จ่าย'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: fuelCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'ค่าน้ำมัน (บาท)',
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
      final fuel = double.tryParse(fuelCtrl.text.replaceAll(',', '')) ?? 0;
      final extra = double.tryParse(extraCtrl.text.replaceAll(',', '')) ?? 0;
      onUpdateExpenses(round.id, fuel, extra);
    }
    fuelCtrl.dispose();
    extraCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final grandCash =
        history.fold<double>(0, (sum, r) => sum + r.cashCollected);
    final grandTransfer =
        history.fold<double>(0, (sum, r) => sum + r.transferCollected);
    final grandExpense =
        history.fold<double>(0, (sum, r) => sum + r.totalExpenses);
    final grandDelivered =
        history.fold<int>(0, (sum, r) => sum + r.deliveredCount);

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'ประวัติ & บัญชี COD',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          if (history.isNotEmpty)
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
                if (ok == true) onClearAll();
              },
              child: const Text('ล้างประวัติ'),
            ),
        ],
      ),
      body: history.isEmpty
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
                      'เมื่อส่งเสร็จแล้วกด "ปิดรอบวิ่ง & บันทึกประวัติ"\nยอดเงินสด เงินโอน และค่าน้ำมันจะถูกเก็บไว้ที่นี่ครับ',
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
                Card(
                  color: Theme.of(context).colorScheme.primaryContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'สรุปสะสม ${history.length} รอบ (ส่งสำเร็จ $grandDelivered จุด)',
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold),
                              ),
                            ),
                            Text(
                              'รวม ฿${_formatMoney(grandCash + grandTransfer)}',
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: _StatPill(
                                label: '💵 เงินสด',
                                value: '฿${_formatMoney(grandCash)}',
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: _StatPill(
                                label: '📱 โอน',
                                value: '฿${_formatMoney(grandTransfer)}',
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: _StatPill(
                                label: '⛽ ค่าใช้จ่าย',
                                value: '฿${_formatMoney(grandExpense)}',
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                ...history.map((round) {
                  final unfinished = round.stops
                      .where((s) => s.status != StopStatus.delivered)
                      .length;
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: ExpansionTile(
                      tilePadding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 4),
                      title: Text(
                        _formatDate(round.finishedAt),
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      subtitle: Text(
                        'ส่งแล้ว ${round.deliveredCount}/${round.totalCount} จุด'
                        ' • สด ฿${_formatMoney(round.cashCollected)} | โอน ฿${_formatMoney(round.transferCollected)}'
                        '${round.totalExpenses > 0 ? ' • จ่าย ฿${_formatMoney(round.totalExpenses)}' : ''}',
                      ),
                      trailing: Text(
                        '฿${_formatMoney(round.codCollected)}',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: Colors.amber,
                        ),
                      ),
                      childrenPadding:
                          const EdgeInsets.fromLTRB(14, 0, 14, 12),
                      children: [
                        const Divider(height: 12),
                        ...round.stops.asMap().entries.map((entry) {
                          final i = entry.key;
                          final s = entry.value;
                          final icon = switch (s.status) {
                            StopStatus.delivered => Icons.check_circle,
                            StopStatus.failed => Icons.cancel,
                            StopStatus.deferred => Icons.pause_circle,
                            StopStatus.pending => Icons.radio_button_unchecked,
                          };
                          final color = switch (s.status) {
                            StopStatus.delivered => Colors.green,
                            StopStatus.failed => Colors.red,
                            StopStatus.deferred => Colors.orange,
                            StopStatus.pending => Colors.blue,
                          };
                          final payTag = s.paymentMethod == PaymentMethod.transfer
                              ? 'โอน '
                              : 'สด ';
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Icon(icon, size: 18, color: color),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '${i + 1}. ${s.displayTitle}${s.parcelCount > 1 ? ' (${s.parcelCount} ชิ้น)' : ''}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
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
                                          : Colors.amber,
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
                            OutlinedButton.icon(
                              onPressed: () async {
                                final text = _buildSummaryText(round);
                                await Clipboard.setData(
                                    ClipboardData(text: text));
                                await IntentBridge.shareText(text);
                              },
                              icon: const Icon(Icons.share, size: 18),
                              label: const Text('แชร์สรุปยอด'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () async {
                                final csv = _buildCsvText(round);
                                await Clipboard.setData(
                                    ClipboardData(text: csv));
                                await IntentBridge.shareText(csv);
                              },
                              icon: const Icon(Icons.table_view, size: 18),
                              label: const Text('แชร์ CSV'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () =>
                                  _editExpensesDialog(context, round),
                              icon: const Icon(Icons.local_gas_station,
                                  size: 18),
                              label: const Text('ค่าน้ำมัน'),
                            ),
                            if (unfinished > 0)
                              FilledButton.tonalIcon(
                                onPressed: () => onReopenUnfinished(round),
                                icon: const Icon(Icons.replay, size: 18),
                                label: Text('ดึง $unfinished จุดค้างส่ง'),
                              ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline,
                                  color: Colors.red),
                              tooltip: 'ลบรอบนี้',
                              onPressed: () => onDeleteRound(round.id),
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
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface.withAlpha(180),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 11)),
          Text(
            value,
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
          ),
        ],
      ),
    );
  }
}
