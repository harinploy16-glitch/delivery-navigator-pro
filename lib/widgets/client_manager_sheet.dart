import 'package:flutter/material.dart';
import '../models/delivery_models.dart';
import '../theme/app_theme.dart';

class ClientManagerSheet extends StatefulWidget {
  const ClientManagerSheet({
    super.key,
    required this.clients,
    required this.stopCountsByClient,
    required this.onChanged,
  });

  final List<DeliveryClient> clients;
  final Map<String, int> stopCountsByClient;
  final ValueChanged<List<DeliveryClient>> onChanged;

  @override
  State<ClientManagerSheet> createState() => _ClientManagerSheetState();
}

class _ClientManagerSheetState extends State<ClientManagerSheet> {
  late List<DeliveryClient> _clients;
  final _newNameCtrl = TextEditingController();
  final _newFeeCtrl = TextEditingController();
  ClientFeeType _newFeeType = ClientFeeType.perStop;
  int _newColorValue = DeliveryClient.presetColorValues[2];

  @override
  void initState() {
    super.initState();
    _clients = widget.clients.map((c) => c.copyWith()).toList();
    _pickNextUnusedColor();
  }

  @override
  void dispose() {
    _newNameCtrl.dispose();
    _newFeeCtrl.dispose();
    super.dispose();
  }

  void _pickNextUnusedColor() {
    final used = _clients.map((c) => c.colorValue).toSet();
    final next = DeliveryClient.presetColorValues.firstWhere(
      (v) => !used.contains(v),
      orElse: () => DeliveryClient.presetColorValues[
          _clients.length % DeliveryClient.presetColorValues.length],
    );
    _newColorValue = next;
  }

  void _notifyParent() {
    widget.onChanged(_clients.map((c) => c.copyWith()).toList());
  }

  void _addClient() {
    final name = _newNameCtrl.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('กรุณาใส่ชื่อลูกค้า / ร้านค้าก่อนครับ')),
      );
      return;
    }
    final feeRate =
        double.tryParse(_newFeeCtrl.text.replaceAll(',', '').trim()) ?? 0;
    setState(() {
      _clients.add(
        DeliveryClient(
          id: 'cl_${DateTime.now().microsecondsSinceEpoch}',
          name: name,
          colorValue: _newColorValue,
          feeType: _newFeeType,
          feeRate: feeRate > 0 ? feeRate : 0,
        ),
      );
      _newNameCtrl.clear();
      _newFeeCtrl.clear();
      _pickNextUnusedColor();
    });
    _notifyParent();
  }

  Future<void> _editClient(DeliveryClient client) async {
    var nameText = client.name;
    var feeText = client.feeRate > 0 ? client.feeRate.round().toString() : '';
    var selectedColor = client.colorValue;
    var selectedFeeType = client.feeType;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('แก้ไขข้อมูลลูกค้า / เจ้า'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  initialValue: nameText,
                  autofocus: true,
                  onChanged: (v) => nameText = v,
                  decoration: const InputDecoration(
                    labelText: 'ชื่อลูกค้า / ร้านค้า',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'ค่ารอบประจำเจ้านี้ (หักออกจากยอด COD หลังส่งเสร็จ)',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 6),
                SegmentedButton<ClientFeeType>(
                  segments: const [
                    ButtonSegment(
                      value: ClientFeeType.perStop,
                      label: Text('บาท/จุด'),
                    ),
                    ButtonSegment(
                      value: ClientFeeType.flatRound,
                      label: Text('เหมา/รอบ'),
                    ),
                  ],
                  selected: {selectedFeeType},
                  onSelectionChanged: (v) =>
                      setDialogState(() => selectedFeeType = v.first),
                ),
                const SizedBox(height: 8),
                TextFormField(
                  initialValue: feeText,
                  keyboardType: TextInputType.number,
                  onChanged: (v) => feeText = v,
                  decoration: InputDecoration(
                    labelText: selectedFeeType == ClientFeeType.perStop
                        ? 'ค่าส่งต่อจุดที่ส่งสำเร็จ (บาท)'
                        : 'ค่ารอบแบบเหมาต่อรอบ (บาท)',
                    hintText: selectedFeeType == ClientFeeType.perStop
                        ? 'เช่น 20'
                        : 'เช่น 300',
                    prefixIcon: const Icon(Icons.two_wheeler, size: 18),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'สีหมุดและป้ายกำกับ',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: DeliveryClient.presetColorValues.map((cv) {
                    final active = cv == selectedColor;
                    return GestureDetector(
                      onTap: () => setDialogState(() => selectedColor = cv),
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: Color(cv),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: active ? Colors.black87 : Colors.white,
                            width: active ? 3 : 1.5,
                          ),
                        ),
                        child: active
                            ? const Icon(Icons.check,
                                size: 16, color: Colors.white)
                            : null,
                      ),
                    );
                  }).toList(),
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
              onPressed: () {
                if (nameText.trim().isEmpty) return;
                Navigator.pop(ctx, true);
              },
              child: const Text('บันทึก'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && mounted) {
      final parsedFee =
          double.tryParse(feeText.replaceAll(',', '').trim()) ?? 0;
      setState(() {
        client.name = nameText.trim();
        client.colorValue = selectedColor;
        client.feeType = selectedFeeType;
        client.feeRate = parsedFee > 0 ? parsedFee : 0;
      });
      _notifyParent();
    }
  }

  Future<void> _deleteClient(DeliveryClient client) async {
    final count = widget.stopCountsByClient[client.id] ?? 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('ลบ "${client.name}"?'),
        content: Text(
          count > 0
              ? 'ขณะนี้มีจุดส่ง $count จุดของเจ้านี้อยู่ในรอบปัจจุบัน\n'
                  'จุดส่งจะไม่ถูกลบ แต่จะถูกย้ายไปเป็น "ไม่ระบุเจ้า" แทนครับ'
              : 'ต้องการลบรายชื่อลูกค้าเจ้านี้ออกจากระบบใช่ไหมครับ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('ยกเลิก'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.urgentRose),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('ลบ'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      setState(() {
        _clients.removeWhere((c) => c.id == client.id);
      });
      _notifyParent();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final cs = Theme.of(context).colorScheme;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 8, 16, bottomInset + 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.88,
        ),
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
                      Icons.storefront_rounded,
                      color: AppTheme.primaryPurple,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'จัดการลูกค้า / เจ้าที่ใช้บริการ',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                  ),
                  IconButton.filledTonal(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'ตั้งชื่อ สี และค่ารอบประจำแต่ละเจ้า เพื่อให้ดูหมุด วางชุดออเดอร์ และหักค่ารอบออกจากยอด COD แยกกันได้ชัดเจนครับ',
                style: TextStyle(fontSize: 12.5, color: Colors.grey),
              ),
              const SizedBox(height: 12),

              // Current clients list
              if (_clients.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    'ยังไม่มีรายชื่อลูกค้า เพิ่มด้านล่างได้เลยครับ',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.grey),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _clients.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final c = _clients[i];
                      final count = widget.stopCountsByClient[c.id] ?? 0;
                      return ListTile(
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 4),
                        leading: CircleAvatar(
                          radius: 17,
                          backgroundColor: Color(c.colorValue),
                          child: const Icon(
                            Icons.storefront,
                            size: 16,
                            color: Colors.white,
                          ),
                        ),
                        title: Text(
                          c.name,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          'รอบปัจจุบัน $count จุด • ${c.feeLabel}',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'แก้ไขชื่อ/สี/ค่ารอบ',
                              icon: const Icon(Icons.edit_outlined, size: 20),
                              onPressed: () => _editClient(c),
                            ),
                            IconButton(
                              tooltip: 'ลบเจ้านี้',
                              icon: const Icon(
                                Icons.delete_outline,
                                size: 20,
                                color: AppTheme.urgentRose,
                              ),
                              onPressed: () => _deleteClient(c),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),

              const SizedBox(height: 12),
              // Add new client card
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.primaryPurple.withAlpha(16),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: AppTheme.primaryPurple.withAlpha(55),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'เพิ่มลูกค้า / เจ้าใหม่',
                      style:
                          TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const Key('client_name_field'),
                            controller: _newNameCtrl,
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(
                              hintText: 'เช่น ร้านกุ้งสด, ปี่นุ้ย...',
                              border: OutlineInputBorder(),
                              isDense: true,
                              filled: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppTheme.primaryPurple,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: _addClient,
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('เพิ่ม'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          flex: 5,
                          child: SegmentedButton<ClientFeeType>(
                            style: SegmentedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              textStyle: const TextStyle(fontSize: 12),
                            ),
                            segments: const [
                              ButtonSegment(
                                value: ClientFeeType.perStop,
                                label: Text('บาท/จุด'),
                              ),
                              ButtonSegment(
                                value: ClientFeeType.flatRound,
                                label: Text('เหมา/รอบ'),
                              ),
                            ],
                            selected: {_newFeeType},
                            onSelectionChanged: (v) =>
                                setState(() => _newFeeType = v.first),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 4,
                          child: TextField(
                            key: const Key('client_fee_field'),
                            controller: _newFeeCtrl,
                            keyboardType: TextInputType.number,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => _addClient(),
                            decoration: InputDecoration(
                              hintText: _newFeeType == ClientFeeType.perStop
                                  ? 'ค่ารอบ/จุด'
                                  : 'เหมา/รอบ',
                              suffixText: '฿',
                              border: const OutlineInputBorder(),
                              isDense: true,
                              filled: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: DeliveryClient.presetColorValues.map((cv) {
                        final selected = cv == _newColorValue;
                        return GestureDetector(
                          onTap: () => setState(() => _newColorValue = cv),
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: Color(cv),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: selected ? cs.onSurface : Colors.white,
                                width: selected ? 2.5 : 1.5,
                              ),
                            ),
                            child: selected
                                ? const Icon(Icons.check,
                                    size: 15, color: Colors.white)
                                : null,
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              FilledButton.tonal(
                onPressed: () => Navigator.pop(context),
                child: const Text('เสร็จสิ้น'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
