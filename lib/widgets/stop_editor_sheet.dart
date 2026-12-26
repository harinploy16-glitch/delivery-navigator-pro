import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import '../models/delivery_models.dart';
import '../services/link_parser.dart';
import '../theme/app_theme.dart';

class StopEditorResult {
  StopEditorResult({
    this.stop,
    this.deleted = false,
    this.requestMapPick = false,
    this.draftStop,
  });

  final DeliveryStop? stop;
  final bool deleted;
  final bool requestMapPick;
  final DeliveryStop? draftStop;
}

class StopEditorSheet extends StatefulWidget {
  const StopEditorSheet({
    super.key,
    this.initialStop,
    this.isEditing = false,
    this.clients = const [],
    this.defaultClientId = '',
    this.savedCustomers = const [],
  });

  final DeliveryStop? initialStop;
  final bool isEditing;
  final List<DeliveryClient> clients;
  final String defaultClientId;
  final List<SavedCustomer> savedCustomers;

  @override
  State<StopEditorSheet> createState() => _StopEditorSheetState();
}

class _StopEditorSheetState extends State<StopEditorSheet> {
  final _rawCtrl = TextEditingController();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _addrCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _codCtrl;
  late final TextEditingController _latCtrl;
  late final TextEditingController _lngCtrl;
  late final TextEditingController _noteCtrl;

  late String _clientId;
  late StopStatus _status;
  late StopPriority _priority;
  late DeliveryTimeConstraintType _timeConstraintType;
  String _timeWindowStart = '';
  String _timeWindowEnd = '';
  String _photoPath = '';
  bool _parsing = false;
  String _parseSummary = '';
  SavedCustomer? _matchedCustomer;

  @override
  void initState() {
    super.initState();
    final s = widget.initialStop;
    _nameCtrl = TextEditingController(text: s?.customerName ?? '');
    _addrCtrl = TextEditingController(text: s?.address ?? '');
    _phoneCtrl = TextEditingController(text: s?.phone ?? '');
    _codCtrl = TextEditingController(
      text: s != null && s.codAmount > 0 ? s.codAmount.round().toString() : '',
    );
    _latCtrl = TextEditingController(
      text: s?.lat != null ? s!.lat!.toStringAsFixed(6) : '',
    );
    _lngCtrl = TextEditingController(
      text: s?.lng != null ? s!.lng!.toStringAsFixed(6) : '',
    );
    _noteCtrl = TextEditingController(text: s?.note ?? '');
    _clientId = s != null
        ? (s.clientId.isNotEmpty || widget.isEditing
            ? s.clientId
            : widget.defaultClientId)
        : widget.defaultClientId;
    _status = s?.status ?? StopStatus.pending;
    _priority = s?.priority ?? StopPriority.normal;
    _timeConstraintType =
        s?.timeConstraintType ?? DeliveryTimeConstraintType.none;
    _timeWindowStart = s?.timeWindowStart ?? '';
    _timeWindowEnd = s?.timeWindowEnd ?? '';
    _photoPath = s?.photoPath ?? '';
    _matchedCustomer = _findSavedCustomerByPhone(_phoneCtrl.text);
  }

  SavedCustomer? _findSavedCustomerByPhone(String rawPhone) {
    final norm = SavedCustomer.normalizePhone(rawPhone);
    if (norm.length < 9) return null;
    for (final c in widget.savedCustomers) {
      if (c.phone == norm) return c;
    }
    return null;
  }

  void _applySavedCustomer(SavedCustomer c, {bool overwriteAll = false}) {
    setState(() {
      if (overwriteAll || _latCtrl.text.trim().isEmpty || _lngCtrl.text.trim().isEmpty) {
        _latCtrl.text = c.lat.toStringAsFixed(6);
        _lngCtrl.text = c.lng.toStringAsFixed(6);
      }
      if (overwriteAll || _nameCtrl.text.trim().isEmpty) {
        _nameCtrl.text = c.name;
      }
      if (overwriteAll || _addrCtrl.text.trim().isEmpty) {
        _addrCtrl.text = c.address;
      }
      if (overwriteAll || (_noteCtrl.text.trim().isEmpty && c.note.isNotEmpty)) {
        _noteCtrl.text = c.note;
      }
      if ((overwriteAll ||
              _timeConstraintType == DeliveryTimeConstraintType.none) &&
          c.hasTimeLimit) {
        _timeConstraintType = c.timeConstraintType;
        _timeWindowStart = c.timeWindowStart;
        _timeWindowEnd = c.timeWindowEnd;
      }
    });
  }

  @override
  void dispose() {
    _rawCtrl.dispose();
    _nameCtrl.dispose();
    _addrCtrl.dispose();
    _phoneCtrl.dispose();
    _codCtrl.dispose();
    _latCtrl.dispose();
    _lngCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  DeliveryStop _buildCurrentDraft() {
    final lat = double.tryParse(_latCtrl.text.trim());
    final lng = double.tryParse(_lngCtrl.text.trim());
    final orig = widget.initialStop;
    final cleanType = _timeConstraintType == DeliveryTimeConstraintType.none
        ? DeliveryTimeConstraintType.none
        : _timeConstraintType;
    return DeliveryStop(
      id: orig?.id ?? 'st_${DateTime.now().microsecondsSinceEpoch}',
      clientId: _clientId,
      customerName: _nameCtrl.text.trim(),
      address: _addrCtrl.text.trim().isNotEmpty
          ? _addrCtrl.text.trim()
          : _nameCtrl.text.trim(),
      phone: _phoneCtrl.text.trim(),
      codAmount: double.tryParse(_codCtrl.text.replaceAll(',', '').trim()) ?? 0,
      paymentMethod: orig?.paymentMethod ?? PaymentMethod.none,
      parcelCount: orig?.parcelCount ?? 1,
      lockedOrder: orig?.lockedOrder ?? false,
      hasCustomerInfo: orig?.hasCustomerInfo ?? false,
      note: _noteCtrl.text.trim(),
      lat: lat,
      lng: lng,
      status: _status,
      priority: _priority,
      timeConstraintType: cleanType,
      timeWindowStart: cleanType == DeliveryTimeConstraintType.after ||
              cleanType == DeliveryTimeConstraintType.window
          ? _timeWindowStart
          : '',
      timeWindowEnd: cleanType == DeliveryTimeConstraintType.before ||
              cleanType == DeliveryTimeConstraintType.window
          ? _timeWindowEnd
          : '',
      photoPath: _photoPath,
      completedAt: _status == StopStatus.delivered
          ? (orig?.completedAt ?? DateTime.now())
          : null,
    );
  }

  Future<void> _pickClockTime({required bool isStart}) async {
    final currentStr = isStart ? _timeWindowStart : _timeWindowEnd;
    final parsed = DeliveryStop.parseTimeToday(currentStr, DateTime.now());
    final initial = parsed != null
        ? TimeOfDay(hour: parsed.hour, minute: parsed.minute)
        : TimeOfDay.now();

    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
        child: child ?? const SizedBox.shrink(),
      ),
    );
    if (picked == null || !mounted) return;
    final formatted =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    setState(() {
      if (isStart) {
        _timeWindowStart = formatted;
      } else {
        _timeWindowEnd = formatted;
      }
    });
  }

  void _applyParsedResult(ParsedPinResult parsed, {bool showBanner = true}) {
    final found = <String>[];
    setState(() {
      if (parsed.name.isNotEmpty) {
        _nameCtrl.text = parsed.name;
        found.add('ชื่อ');
      }
      if (parsed.address.isNotEmpty) {
        _addrCtrl.text = parsed.address;
        found.add('ที่อยู่');
      }
      if (parsed.phone.isNotEmpty) {
        _phoneCtrl.text = parsed.phone;
        found.add('เบอร์ ${parsed.phone}');
      }
      if (parsed.codAmount > 0) {
        _codCtrl.text = parsed.codAmount.round().toString();
        found.add('COD ฿${parsed.codAmount.round()}');
      }
      if (parsed.hasTimeLimit) {
        _timeConstraintType = parsed.timeConstraintType;
        _timeWindowStart = parsed.timeWindowStart;
        _timeWindowEnd = parsed.timeWindowEnd;
        found.add('⏰ ${parsed.timeLimitLabel}');
      }
      if (parsed.note.isNotEmpty) {
        _noteCtrl.text = parsed.note;
      }
      // Only overwrite Lat/Lng if pasted text actually contained coordinates/map link!
      if (parsed.point != null) {
        _latCtrl.text = parsed.point!.latitude.toStringAsFixed(6);
        _lngCtrl.text = parsed.point!.longitude.toStringAsFixed(6);
        found.add('พิกัด');
      }
      // Auto-match regular customer by phone!
      final match = _findSavedCustomerByPhone(_phoneCtrl.text);
      _matchedCustomer = match;
      if (match != null) {
        if (parsed.point == null &&
            (_latCtrl.text.trim().isEmpty || _lngCtrl.text.trim().isEmpty)) {
          _latCtrl.text = match.lat.toStringAsFixed(6);
          _lngCtrl.text = match.lng.toStringAsFixed(6);
          found.add('✨ พิกัดลูกค้าประจำ');
        }
        if (_noteCtrl.text.trim().isEmpty && match.note.isNotEmpty) {
          _noteCtrl.text = match.note;
        }
        if (_timeConstraintType == DeliveryTimeConstraintType.none &&
            match.hasTimeLimit) {
          _timeConstraintType = match.timeConstraintType;
          _timeWindowStart = match.timeWindowStart;
          _timeWindowEnd = match.timeWindowEnd;
        }
      }
      if (showBanner) {
        _parseSummary = found.isEmpty
            ? 'แยกข้อมูลไม่เจอ ลองเช็กข้อความอีกครั้งครับ'
            : 'แยกอัตโนมัติแล้ว: ${found.join(' • ')}';
      }
    });
  }

  Future<void> _parseRawText(String text, {bool resolveUrl = true}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    // 1. Instant offline split (0ms) for Name, Address, Phone, COD, direct coords
    final offline = LinkParser.parseOffline(trimmed);
    _applyParsedResult(offline, showBanner: true);

    // 2. If there is a short URL without direct coords, resolve asynchronously
    if (resolveUrl &&
        offline.point == null &&
        offline.sourceUrl.startsWith('http')) {
      setState(() => _parsing = true);
      try {
        final full = await LinkParser.parseAsync(trimmed);
        if (!mounted) return;
        _applyParsedResult(full, showBanner: true);
      } finally {
        if (mounted) setState(() => _parsing = false);
      }
    }
  }

  Future<void> _pasteAndClassifyFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ยังไม่มีข้อความในคลิปบอร์ด')),
      );
      return;
    }
    _rawCtrl.text = text;
    await _parseRawText(text);
  }

  Future<void> _takePodPhoto() async {
    try {
      final img = await ImagePicker().pickImage(
        source: ImageSource.camera,
        imageQuality: 75,
        maxWidth: 1280,
      );
      if (img != null && mounted) {
        setState(() => _photoPath = img.path);
      }
    } catch (_) {}
  }

  void _save() {
    final draft = _buildCurrentDraft();
    final pt = draft.point;
    if (pt == null ||
        pt.latitude < -90 ||
        pt.latitude > 90 ||
        pt.longitude < -180 ||
        pt.longitude > 180) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('กรุณาระบุพิกัด หรือกดปุ่ม "เลือกพิกัดบนแผนที่" ก่อนบันทึก'),
        ),
      );
      return;
    }
    Navigator.pop(context, StopEditorResult(stop: draft));
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final cs = Theme.of(context).colorScheme;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 8, 16, bottomInset + 16),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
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
                    Icons.edit_location_alt_outlined,
                    color: AppTheme.primaryPurple,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.isEditing
                        ? 'เพิ่มรายละเอียด / แก้ไขจุดส่ง'
                        : 'เพิ่มจุดจัดส่ง',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                IconButton.filledTonal(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, size: 18),
                ),
              ],
            ),

            const SizedBox(height: 10),
            // Smart One-Paste Box (ALWAYS visible — both when editing marked pins & adding new!)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.primaryPurple.withAlpha(18),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: AppTheme.primaryPurple.withAlpha(75),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.auto_fix_high, size: 18),
                      const SizedBox(width: 6),
                      const Expanded(
                        child: Text(
                          'วางข้อความลูกค้าครั้งเดียว (แยกชื่อ/ที่อยู่/เบอร์/COD อัตโนมัติ)',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _rawCtrl,
                    minLines: 2,
                    maxLines: 4,
                    onChanged: (val) {
                      // Auto-classify immediately when user pastes multi-char text
                      if (val.trim().length >= 8) {
                        _parseRawText(val, resolveUrl: false);
                      }
                    },
                    decoration: const InputDecoration(
                      hintText:
                          'เช่น คุณสมชาย 123/4 ซ.ลาดพร้าว 101 089-123-4567 350\n(วางได้ทั้งชื่อ ที่อยู่ เบอร์ ราคา ลิงก์แผนที่)',
                      border: OutlineInputBorder(),
                      isDense: true,
                      filled: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _parsing
                              ? null
                              : _pasteAndClassifyFromClipboard,
                          icon: const Icon(Icons.content_paste_go, size: 17),
                          label: const Text('วางจากคลิปบอร์ด & แยกทันที'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: _parsing
                            ? null
                            : () => _parseRawText(_rawCtrl.text),
                        child: _parsing
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Text('แยกข้อมูล'),
                      ),
                    ],
                  ),
                  if (_parseSummary.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      _parseSummary,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: cs.primary,
                      ),
                    ),
                  ],
                ],
              ),
            ),

            if (widget.clients.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'ลูกค้า / เจ้าที่ใช้บริการส่งของ',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ...widget.clients.map((c) {
                    final selected = _clientId == c.id;
                    final cColor = Color(c.colorValue);
                    return ChoiceChip(
                      avatar: Icon(
                        Icons.circle,
                        size: 11,
                        color: cColor,
                      ),
                      label: Text(
                        c.name,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                      selected: selected,
                      selectedColor: cColor.withAlpha(48),
                      side: selected
                          ? BorderSide(color: cColor, width: 1.3)
                          : null,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => _clientId = c.id),
                    );
                  }),
                  ChoiceChip(
                    label:
                        const Text('ไม่ระบุ', style: TextStyle(fontSize: 12.5)),
                    selected: _clientId.isEmpty,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _clientId = ''),
                  ),
                ],
              ),
            ],

            const SizedBox(height: 12),
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: 'ชื่อผู้รับ / ชื่อจุดส่ง',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _addrCtrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'ที่อยู่ / รายละเอียดตำแหน่ง',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _phoneCtrl,
                    keyboardType: TextInputType.phone,
                    onChanged: (v) {
                      final match = _findSavedCustomerByPhone(v);
                      if (match?.id != _matchedCustomer?.id) {
                        setState(() => _matchedCustomer = match);
                        if (match != null &&
                            (_latCtrl.text.trim().isEmpty ||
                                _lngCtrl.text.trim().isEmpty)) {
                          _applySavedCustomer(match);
                        }
                      }
                    },
                    decoration: const InputDecoration(
                      labelText: 'เบอร์โทรลูกค้า',
                      prefixIcon: Icon(Icons.phone, size: 18),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _codCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'ยอด COD (บาท)',
                      prefixIcon: Icon(Icons.payments_outlined, size: 18),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            if (_matchedCustomer != null) ...[
              const SizedBox(height: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: AppTheme.successEmerald.withAlpha(24),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: AppTheme.successEmerald.withAlpha(130)),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.auto_awesome,
                      size: 17,
                      color: AppTheme.successEmerald,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'พบลูกค้าประจำ: ${_matchedCustomer!.name} (เคยส่ง ${_matchedCustomer!.deliveredCount} ครั้ง)',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () => _applySavedCustomer(
                        _matchedCustomer!,
                        overwriteAll: true,
                      ),
                      child: const Text('ดึงพิกัด/ข้อมูล'),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _latCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'ละติจูด (Lat)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _lngCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                      signed: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'ลองจิจูด (Lng)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(
                  context,
                  StopEditorResult(
                    requestMapPick: true,
                    draftStop: _buildCurrentDraft(),
                  ),
                );
              },
              icon: const Icon(Icons.add_location_alt_outlined),
              label: const Text('ย้าย/เลือกพิกัดบนแผนที่'),
            ),
            const SizedBox(height: 12),
            // Delivery Time Limit / Window Section
            Container(
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: _timeConstraintType != DeliveryTimeConstraintType.none
                    ? AppTheme.codAmber.withAlpha(24)
                    : cs.surfaceContainerHighest.withAlpha(90),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _timeConstraintType != DeliveryTimeConstraintType.none
                      ? AppTheme.codAmber.withAlpha(140)
                      : Colors.black.withAlpha(18),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.schedule,
                          size: 17, color: AppTheme.primaryPurple),
                      SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'จำกัดเวลาส่งของลูกค้า (บันทึกจำไว้ในออเดอร์)',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        label: const Text('ไม่จำกัด',
                            style: TextStyle(fontSize: 12)),
                        selected: _timeConstraintType ==
                            DeliveryTimeConstraintType.none,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() {
                          _timeConstraintType = DeliveryTimeConstraintType.none;
                          _timeWindowStart = '';
                          _timeWindowEnd = '';
                        }),
                      ),
                      ChoiceChip(
                        label: const Text('ส่งก่อนเวลา',
                            style: TextStyle(fontSize: 12)),
                        selected: _timeConstraintType ==
                            DeliveryTimeConstraintType.before,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() {
                          _timeConstraintType =
                              DeliveryTimeConstraintType.before;
                          if (_timeWindowEnd.isEmpty) _timeWindowEnd = '16:00';
                        }),
                      ),
                      ChoiceChip(
                        label: const Text('ช่วงเวลา',
                            style: TextStyle(fontSize: 12)),
                        selected: _timeConstraintType ==
                            DeliveryTimeConstraintType.window,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() {
                          _timeConstraintType =
                              DeliveryTimeConstraintType.window;
                          if (_timeWindowStart.isEmpty) {
                            _timeWindowStart = '12:00';
                          }
                          if (_timeWindowEnd.isEmpty) _timeWindowEnd = '16:00';
                        }),
                      ),
                      ChoiceChip(
                        label: const Text('ส่งหลังเวลา',
                            style: TextStyle(fontSize: 12)),
                        selected: _timeConstraintType ==
                            DeliveryTimeConstraintType.after,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() {
                          _timeConstraintType =
                              DeliveryTimeConstraintType.after;
                          if (_timeWindowStart.isEmpty) {
                            _timeWindowStart = '17:00';
                          }
                        }),
                      ),
                    ],
                  ),
                  if (_timeConstraintType !=
                      DeliveryTimeConstraintType.none) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        if (_timeConstraintType ==
                                DeliveryTimeConstraintType.after ||
                            _timeConstraintType ==
                                DeliveryTimeConstraintType.window)
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => _pickClockTime(isStart: true),
                              icon: const Icon(Icons.access_time, size: 17),
                              label: Text(
                                _timeWindowStart.isNotEmpty
                                    ? 'ตั้งแต่ $_timeWindowStart'
                                    : 'เลือกเวลาเริ่ม',
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                          ),
                        if (_timeConstraintType ==
                            DeliveryTimeConstraintType.window)
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 6),
                            child: Text('-',
                                style: TextStyle(fontWeight: FontWeight.bold)),
                          ),
                        if (_timeConstraintType ==
                                DeliveryTimeConstraintType.before ||
                            _timeConstraintType ==
                                DeliveryTimeConstraintType.window)
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => _pickClockTime(isStart: false),
                              icon: const Icon(Icons.timer_outlined, size: 17),
                              label: Text(
                                _timeWindowEnd.isNotEmpty
                                    ? 'ไม่เกิน $_timeWindowEnd'
                                    : 'เลือกเวลาจำกัด',
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final preset in const [
                          '12:00',
                          '14:00',
                          '15:00',
                          '16:00',
                          '17:00',
                          '18:00',
                        ])
                          ActionChip(
                            label: Text(preset,
                                style: const TextStyle(fontSize: 11.5)),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(() {
                              if (_timeConstraintType ==
                                  DeliveryTimeConstraintType.after) {
                                _timeWindowStart = preset;
                              } else {
                                _timeWindowEnd = preset;
                              }
                            }),
                          ),
                      ],
                    ),
                    Builder(
                      builder: (_) {
                        final st = _buildCurrentDraft().evaluateTimeLimit();
                        if (st == null) return const SizedBox.shrink();
                        final color = switch (st.urgency) {
                          TimeUrgency.overdue ||
                          TimeUrgency.urgent =>
                            AppTheme.urgentRose,
                          TimeUrgency.soon => Colors.orange.shade800,
                          TimeUrgency.waiting => Colors.blue.shade700,
                          TimeUrgency.normal => AppTheme.primaryPurple,
                        };
                        return Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Row(
                            children: [
                              Icon(Icons.hourglass_bottom,
                                  size: 14, color: color),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  st.label,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: color,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'ลำดับความสำคัญ (สำหรับปุ่มจัดเรียงอัตโนมัติ)',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 6),
            SegmentedButton<StopPriority>(
              segments: const [
                ButtonSegment(
                  value: StopPriority.first,
                  label: Text('ส่งก่อน'),
                  icon: Icon(Icons.bolt, size: 16),
                ),
                ButtonSegment(
                  value: StopPriority.normal,
                  label: Text('ปกติ'),
                ),
                ButtonSegment(
                  value: StopPriority.last,
                  label: Text('ส่งท้ายสุด'),
                  icon: Icon(Icons.flag, size: 16),
                ),
              ],
              selected: {_priority},
              onSelectionChanged: (v) => setState(() => _priority = v.first),
            ),
            const SizedBox(height: 10),
            const Text(
              'สถานะจัดส่ง',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('รอส่ง'),
                  selected: _status == StopStatus.pending,
                  onSelected: (_) => setState(() => _status = StopStatus.pending),
                ),
                ChoiceChip(
                  label: const Text('ส่งแล้ว'),
                  selected: _status == StopStatus.delivered,
                  onSelected: (_) =>
                      setState(() => _status = StopStatus.delivered),
                ),
                ChoiceChip(
                  label: const Text('พักไว้'),
                  selected: _status == StopStatus.deferred,
                  onSelected: (_) =>
                      setState(() => _status = StopStatus.deferred),
                ),
                ChoiceChip(
                  label: const Text('ไม่สำเร็จ'),
                  selected: _status == StopStatus.failed,
                  onSelected: (_) => setState(() => _status = StopStatus.failed),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _noteCtrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'หมายเหตุ (เช่น ฝากป้อมยาม, บ้านสีฟ้า)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _takePodPhoto,
                  icon: const Icon(Icons.camera_alt_outlined, size: 18),
                  label: Text(_photoPath.isEmpty
                      ? 'ถ่ายรูปหลักฐาน (POD)'
                      : 'ถ่ายรูปใหม่'),
                ),
                if (_photoPath.isNotEmpty && File(_photoPath).existsSync()) ...[
                  const SizedBox(width: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.file(
                      File(_photoPath),
                      width: 48,
                      height: 48,
                      fit: BoxFit.cover,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                if (widget.isEditing) ...[
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red,
                    ),
                    onPressed: () =>
                        Navigator.pop(context, StopEditorResult(deleted: true)),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('ลบ'),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _save,
                    icon: const Icon(Icons.save),
                    label: const Text('บันทึกจุดส่ง'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
