import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/delivery_models.dart';
import '../services/link_parser.dart';
import '../theme/app_theme.dart';

class BatchOrderSheet extends StatefulWidget {
  const BatchOrderSheet({
    super.key,
    required this.stops,
    this.clients = const [],
    this.initialClientId = '',
    this.savedCustomers = const [],
    this.onAutoMatchedNewStops,
  });

  final List<DeliveryStop> stops;
  final List<DeliveryClient> clients;
  final String initialClientId;
  final List<SavedCustomer> savedCustomers;
  final ValueChanged<List<DeliveryStop>>? onAutoMatchedNewStops;

  @override
  State<BatchOrderSheet> createState() => _BatchOrderSheetState();
}

enum _MatchMode { byNumber, sequential }

class _BatchOrderSheetState extends State<BatchOrderSheet> {
  final _textCtrl = TextEditingController();
  List<ParsedBatchOrder> _orders = [];
  _MatchMode _mode = _MatchMode.byNumber;
  int _startAtStop = 1; // 1-based for sequential mode
  late String _targetClientId;

  /// Optional manual pin override per parsed order index (null = use auto, -1 = skip)
  final Map<int, int> _manualOverrides = {};

  @override
  void initState() {
    super.initState();
    _targetClientId = widget.initialClientId;
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  List<DeliveryStop> get _targetStops {
    if (_targetClientId.isEmpty) return widget.stops;
    return widget.stops.where((s) => s.clientId == _targetClientId).toList();
  }

  DeliveryClient? get _selectedClient {
    if (_targetClientId.isEmpty) return null;
    for (final c in widget.clients) {
      if (c.id == _targetClientId) return c;
    }
    return null;
  }

  SavedCustomer? _findSavedCustomer(String phone) {
    final norm = SavedCustomer.normalizePhone(phone);
    if (norm.length < 9) return null;
    for (final c in widget.savedCustomers) {
      if (c.phone == norm) return c;
    }
    return null;
  }

  void _selectClient(String clientId) {
    setState(() {
      _targetClientId = clientId;
      _manualOverrides.clear();
      final count = _targetStops.length;
      if (count == 0 || _startAtStop > count) {
        _startAtStop = 1;
      }
      if (_orders.isNotEmpty) {
        final hasNumbers = _orders.any((o) => o.orderNumber != null);
        final byNumberHits = _orders
            .where((o) =>
                o.orderNumber != null &&
                o.orderNumber! >= 1 &&
                o.orderNumber! <= count)
            .length;
        if (!hasNumbers || byNumberHits == 0) {
          _mode = _MatchMode.sequential;
        } else {
          _mode = _MatchMode.byNumber;
        }
      }
    });
  }

  void _parse(String text) {
    final parsed = LinkParser.parseBatchOrders(text);
    final targetLen = _targetStops.length;
    final hasNumbers = parsed.any((o) => o.orderNumber != null);
    final byNumberHits = parsed
        .where((o) =>
            o.orderNumber != null &&
            o.orderNumber! >= 1 &&
            o.orderNumber! <= targetLen)
        .length;

    setState(() {
      _orders = parsed;
      _manualOverrides.clear();
      // Auto-switch to sequential if no numbers OR if numbers exceed pinned stop count (e.g. 13..15 vs 5 pins)
      if (!hasNumbers || byNumberHits == 0) {
        _mode = _MatchMode.sequential;
      } else {
        _mode = _MatchMode.byNumber;
      }
    });
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ไม่พบข้อความในคลิปบอร์ด')),
      );
      return;
    }
    _textCtrl.text = text;
    _parse(text);
  }

  /// Returns list of (targetStopIndex0BasedInTargetStops?, targetStop?, ParsedBatchOrder, SavedCustomer?)
  List<(int?, DeliveryStop?, ParsedBatchOrder, SavedCustomer?)> _computeMatches() {
    final target = _targetStops;
    final results = <(int?, DeliveryStop?, ParsedBatchOrder, SavedCustomer?)>[];
    for (var i = 0; i < _orders.length; i++) {
      final order = _orders[i];
      int? targetIdx;

      if (_manualOverrides.containsKey(i)) {
        final manual = _manualOverrides[i]!;
        targetIdx = (manual >= 0 && manual < target.length) ? manual : null;
      } else if (_mode == _MatchMode.byNumber && order.orderNumber != null) {
        final idx = order.orderNumber! - 1;
        if (idx >= 0 && idx < target.length) {
          targetIdx = idx;
        }
      } else {
        final idx = (_startAtStop - 1) + i;
        if (idx >= 0 && idx < target.length) {
          targetIdx = idx;
        }
      }
      final targetStop = targetIdx != null ? target[targetIdx] : null;
      final savedMatch = (targetStop == null && _manualOverrides[i] != -1)
          ? _findSavedCustomer(order.phone)
          : null;
      results.add((targetIdx, targetStop, order, savedMatch));
    }
    return results;
  }

  Future<void> _pickManualStop(int orderIdx, int? currentStopIdx) async {
    FocusScope.of(context).unfocus();
    final target = _targetStops;
    final chosen = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('เลือกหมุดสำหรับ "${_orders[orderIdx].title}"'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, -1),
            child: const Row(
              children: [
                Icon(Icons.block, color: Colors.orange, size: 18),
                SizedBox(width: 8),
                Text('ข้ามรายการนี้ (ไม่จับคู่)'),
              ],
            ),
          ),
          const Divider(height: 1),
          for (var s = 0; s < target.length; s++)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, s),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 13,
                    backgroundColor: currentStopIdx == s
                        ? AppTheme.successEmerald
                        : (_selectedClient != null
                            ? Color(_selectedClient!.colorValue)
                            : AppTheme.primaryPurple),
                    child: Text(
                      '${s + 1}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'จุดที่ ${s + 1}: ${target[s].displayTitle}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    if (chosen != null && mounted) {
      setState(() => _manualOverrides[orderIdx] = chosen);
    }
  }

  void _applyAll() {
    final matches = _computeMatches();
    final mapped = <String, ParsedBatchOrder>{};
    final autoNewStops = <DeliveryStop>[];
    final effectiveClientId = _targetClientId.isNotEmpty
        ? _targetClientId
        : (widget.clients.isNotEmpty ? widget.clients.first.id : '');

    for (var i = 0; i < matches.length; i++) {
      final (_, stop, order, savedMatch) = matches[i];
      if (stop != null) {
        mapped[stop.id] = order;
      } else if (savedMatch != null && widget.onAutoMatchedNewStops != null) {
        autoNewStops.add(
          DeliveryStop(
            id: 'st_auto_${DateTime.now().microsecondsSinceEpoch}_$i',
            clientId: effectiveClientId.isNotEmpty
                ? effectiveClientId
                : savedMatch.clientId,
            customerName:
                order.title.isNotEmpty ? order.title : savedMatch.name,
            address: order.address.isNotEmpty
                ? order.address
                : savedMatch.address,
            phone: order.phone.isNotEmpty ? order.phone : savedMatch.phone,
            codAmount: order.codAmount,
            note: order.note.isNotEmpty ? order.note : savedMatch.note,
            timeConstraintType: order.hasTimeLimit
                ? order.timeConstraintType
                : savedMatch.timeConstraintType,
            timeWindowStart: order.hasTimeLimit
                ? order.timeWindowStart
                : savedMatch.timeWindowStart,
            timeWindowEnd: order.hasTimeLimit
                ? order.timeWindowEnd
                : savedMatch.timeWindowEnd,
            lat: savedMatch.lat,
            lng: savedMatch.lng,
            hasCustomerInfo: true,
          ),
        );
      }
    }
    if (mapped.isEmpty && autoNewStops.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('ยังไม่มีออเดอร์ที่จับคู่กับหมุดได้ ลองแตะเลือกจุดเองครับ'),
        ),
      );
      return;
    }
    if (autoNewStops.isNotEmpty) {
      widget.onAutoMatchedNewStops?.call(autoNewStops);
    }
    Navigator.pop(context, mapped);
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final screenH = MediaQuery.of(context).size.height;
    final cs = Theme.of(context).colorScheme;
    final targetStops = _targetStops;
    final matches = _computeMatches();
    final pinMatchedCount = matches.where((m) => m.$2 != null).length;
    final autoBookCount = matches
        .where((m) =>
            m.$2 == null && m.$4 != null && widget.onAutoMatchedNewStops != null)
        .length;
    final matchedCount = pinMatchedCount + autoBookCount;
    final selectedClient = _selectedClient;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, bottomInset + 12),
        child: SizedBox(
          height: (screenH - bottomInset) * 0.84,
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
                      Icons.playlist_add_check,
                      color: AppTheme.primaryPurple,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'วางหลายออเดอร์ทีเดียว (จับคู่ลงหมุด)',
                      style:
                          TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                  IconButton.filledTonal(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
              Expanded(
                child: ListView(
                  children: [
                    // Target client selector so each client's 1..N numbers match cleanly
                    if (widget.clients.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            ChoiceChip(
                              label: Text(
                                'ทุกเจ้า (${widget.stops.length})',
                                style: const TextStyle(fontSize: 12),
                              ),
                              selected: _targetClientId.isEmpty,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => _selectClient(''),
                            ),
                            ...widget.clients.map((c) {
                              final cnt = widget.stops
                                  .where((s) => s.clientId == c.id)
                                  .length;
                              final active = _targetClientId == c.id;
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
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  selected: active,
                                  selectedColor: cColor.withAlpha(45),
                                  side: active
                                      ? BorderSide(color: cColor, width: 1.3)
                                      : null,
                                  visualDensity: VisualDensity.compact,
                                  onSelected: (_) => _selectClient(c.id),
                                ),
                              );
                            }),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                    Text(
                      selectedClient != null
                          ? 'จับคู่ลงหมุดของ "${selectedClient.name}" (${targetStops.length} จุด) — เลขข้อ 1, 2, 3 จะตรงกับหมุดของเจ้านี้โดยไม่ปนเจ้าอื่น'
                          : 'มาร์กไว้ทั้งหมด ${targetStops.length} จุด — วางออเดอร์ได้หลายข้อพร้อมกัน แล้วแตะเปลี่ยนหมุดแต่ละรายการได้ทันที',
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _textCtrl,
                      minLines: 3,
                      maxLines: 5,
                      onChanged: _parse,
                      decoration: const InputDecoration(
                        hintText:
                            'วางข้อความหลายออเดอร์ที่นี่ เช่น:\n13.ส่งร้านส้มตำหน้าวัดเจ็ดยอด\n0647924827\n200\n14.กุ้งขาว 2 ถุง รพ.เชียงราย...\n0632644477\n200',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.tonalIcon(
                            onPressed: _pasteClipboard,
                            icon: const Icon(Icons.content_paste_go, size: 18),
                            label: const Text('วางจากคลิปบอร์ด'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () {
                            _textCtrl.clear();
                            setState(() {
                              _orders = [];
                              _manualOverrides.clear();
                            });
                          },
                          child: const Text('ล้าง'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<_MatchMode>(
                      segments: const [
                        ButtonSegment(
                          value: _MatchMode.byNumber,
                          label: Text('ตามเลขข้อ (13→จุด13)'),
                        ),
                        ButtonSegment(
                          value: _MatchMode.sequential,
                          label: Text('เรียงต่อกันตามลำดับ'),
                        ),
                      ],
                      selected: {_mode},
                      onSelectionChanged: (v) => setState(() {
                        _mode = v.first;
                        _manualOverrides.clear();
                      }),
                    ),
                    if (_mode == _MatchMode.sequential &&
                        targetStops.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          const Text('เริ่มใส่ตั้งแต่จุดที่: ',
                              style: TextStyle(fontSize: 13)),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: _startAtStop > 1
                                ? () => setState(() => _startAtStop--)
                                : null,
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                          Text(
                            '$_startAtStop',
                            style: const TextStyle(
                                fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: _startAtStop < targetStops.length
                                ? () => setState(() => _startAtStop++)
                                : null,
                            icon: const Icon(Icons.add_circle_outline),
                          ),
                        ],
                      ),
                    ],
                    if (_orders.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        'ตัวอย่างการจับคู่ (พบ ${_orders.length} ออเดอร์ • จับคู่ได้ $matchedCount จุด${autoBookCount > 0 ? ' • ลูกค้าประจำ $autoBookCount' : ''} • แตะแถวเพื่อเปลี่ยนหมุด)',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: cs.primary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      for (var i = 0; i < matches.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        _buildMatchRow(
                          i,
                          matches[i].$1,
                          matches[i].$2,
                          matches[i].$3,
                          matches[i].$4,
                          selectedClient,
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: matchedCount > 0 ? _applyAll : null,
                icon: const Icon(Icons.done_all),
                label: Text('บันทึกข้อมูลลงหมุดทั้งหมด ($matchedCount จุด)'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMatchRow(
    int orderIdx,
    int? targetIdx,
    DeliveryStop? targetStop,
    ParsedBatchOrder order,
    SavedCustomer? savedMatch,
    DeliveryClient? selectedClient,
  ) {
    final ok = targetIdx != null && targetStop != null;
    final autoBook =
        !ok && savedMatch != null && widget.onAutoMatchedNewStops != null;
    final badgeColor = selectedClient != null
        ? Color(selectedClient.colorValue)
        : AppTheme.primaryPurple;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 3),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: ok
              ? badgeColor.withAlpha(55)
              : autoBook
                  ? AppTheme.successEmerald.withAlpha(150)
                  : AppTheme.codAmber.withAlpha(140),
        ),
      ),
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
        onTap: () => _pickManualStop(orderIdx, targetIdx),
        leading: Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: ok
                ? badgeColor
                : autoBook
                    ? AppTheme.successEmerald
                    : AppTheme.codAmber,
            borderRadius: BorderRadius.circular(10),
          ),
          child: ok
              ? Text(
                  '${targetIdx + 1}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                )
              : autoBook
                  ? const Icon(Icons.auto_awesome, color: Colors.white, size: 17)
                  : const Text(
                      '?',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
        ),
        title: Text(
          order.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          [
            ok
                ? '→ จุดที่ ${targetIdx + 1}${selectedClient != null ? ' (${selectedClient.name})' : ''} (${targetStop.displayTitle})'
                : autoBook
                    ? '✨ พบพิกัดลูกค้าประจำ "${savedMatch.name}" (จะสร้างหมุดอัตโนมัติ)'
                    : '⚠️ แตะเพื่อเลือกจุดที่ต้องการจับคู่',
            if (order.hasTimeLimit) '⏰ ${order.timeLimitLabel}',
            if (order.phone.isNotEmpty) '📞 ${order.phone}',
            if (order.codAmount > 0) 'COD ฿${order.codAmount.round()}',
          ].join(' • '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            color: ok
                ? null
                : autoBook
                    ? AppTheme.successEmerald
                    : Colors.orange.shade800,
          ),
        ),
        trailing: Icon(
          Icons.edit_location_alt_outlined,
          size: 18,
          color: autoBook ? AppTheme.successEmerald : badgeColor,
        ),
      ),
    );
  }
}
