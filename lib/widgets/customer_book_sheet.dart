import 'package:flutter/material.dart';
import '../models/delivery_models.dart';
import '../theme/app_theme.dart';

/// Manage regular customer address book entries with search, 1-tap add to round, and delete.
class CustomerBookSheet extends StatefulWidget {
  const CustomerBookSheet({
    super.key,
    required this.customers,
    required this.clients,
    required this.onAddToRound,
    required this.onDeleteCustomer,
    this.onUpdateCustomer,
  });

  final List<SavedCustomer> customers;
  final List<DeliveryClient> clients;
  final ValueChanged<SavedCustomer> onAddToRound;
  final ValueChanged<String> onDeleteCustomer;
  final ValueChanged<SavedCustomer>? onUpdateCustomer;

  @override
  State<CustomerBookSheet> createState() => _CustomerBookSheetState();
}

class _CustomerBookSheetState extends State<CustomerBookSheet> {
  final _searchCtrl = TextEditingController();
  late List<SavedCustomer> _items;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _items = List<SavedCustomer>.from(widget.customers)
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  DeliveryClient? _clientById(String id) {
    if (id.isEmpty) return null;
    for (final c in widget.clients) {
      if (c.id == id) return c;
    }
    return null;
  }

  List<SavedCustomer> get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _items;
    final digits = q.replaceAll(RegExp(r'\D'), '');
    return _items.where((c) {
      if (c.name.toLowerCase().contains(q)) return true;
      if (c.address.toLowerCase().contains(q)) return true;
      if (c.note.toLowerCase().contains(q)) return true;
      if (digits.isNotEmpty && c.phone.contains(digits)) return true;
      return false;
    }).toList();
  }

  Future<void> _editCustomer(SavedCustomer customer) async {
    var name = customer.name;
    var address = customer.address;
    var note = customer.note;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('แก้ไขข้อมูลลูกค้าประจำ'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: name,
                onChanged: (v) => name = v,
                decoration: const InputDecoration(
                  labelText: 'ชื่อลูกค้า',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextFormField(
                initialValue: address,
                onChanged: (v) => address = v,
                decoration: const InputDecoration(
                  labelText: 'ที่อยู่ / จุดสังเกต',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextFormField(
                initialValue: note,
                onChanged: (v) => note = v,
                decoration: const InputDecoration(
                  labelText: 'หมายเหตุประจำ (เช่น ฝากป้อมยาม)',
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
            child: const Text('บันทึก'),
          ),
        ],
      ),
    );
    if (saved == true && mounted) {
      final updated = customer.copyWith(
        name: name.trim().isEmpty ? customer.name : name.trim(),
        address: address.trim(),
        note: note.trim(),
        updatedAt: DateTime.now(),
      );
      setState(() {
        final idx = _items.indexWhere((e) => e.id == customer.id);
        if (idx != -1) _items[idx] = updated;
      });
      widget.onUpdateCustomer?.call(updated);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _filtered;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          4,
          16,
          MediaQuery.of(context).viewInsets.bottom + 14,
        ),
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
                      Icons.contacts_rounded,
                      color: AppTheme.primaryPurple,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'สมุดลูกค้าประจำ (${_items.length})',
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w800),
                        ),
                        const Text(
                          'จำพิกัดอัตโนมัติเมื่อส่งสำเร็จ • รอบหน้าเบอร์เดิมดึงพิกัดให้ทันที',
                          style: TextStyle(fontSize: 11.5, color: Colors.grey),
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
              TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: 'ค้นหาชื่อ เบอร์โทร ที่อยู่ หรือหมายเหตุ...',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: _query.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _query = '');
                          },
                        )
                      : null,
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              if (visible.isEmpty)
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.person_pin_circle_outlined,
                              size: 50, color: Colors.grey),
                          const SizedBox(height: 10),
                          Text(
                            _items.isEmpty
                                ? 'ยังไม่มีรายชื่อลูกค้าประจำ'
                                : 'ไม่พบลูกค้าที่ตรงกับ "$_query"',
                            style: const TextStyle(
                                fontSize: 15, fontWeight: FontWeight.bold),
                          ),
                          if (_items.isEmpty) ...[
                            const SizedBox(height: 6),
                            const Text(
                              'เมื่อคุณกด "ส่งสำเร็จ" จุดที่มีเบอร์โทรและพิกัด แอพจะจดจำลูกค้าคนนั้นไว้ให้อัตโนมัติครับ',
                              textAlign: TextAlign.center,
                              style:
                                  TextStyle(fontSize: 12.5, color: Colors.grey),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                )
              else
                Expanded(
                  child: ListView.separated(
                    itemCount: visible.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (ctx, idx) {
                      final c = visible[idx];
                      final client = _clientById(c.clientId);
                      final accent = client != null
                          ? Color(client.colorValue)
                          : AppTheme.primaryPurple;

                      return Card(
                        margin: EdgeInsets.zero,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CircleAvatar(
                                radius: 19,
                                backgroundColor: accent.withAlpha(32),
                                child: Icon(
                                  Icons.location_on,
                                  color: accent,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            c.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w800,
                                              fontSize: 14.5,
                                            ),
                                          ),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 7, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: AppTheme.successEmerald
                                                .withAlpha(30),
                                            borderRadius:
                                                BorderRadius.circular(99),
                                          ),
                                          child: Text(
                                            'เคยส่ง ${c.deliveredCount} ครั้ง',
                                            style: const TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w700,
                                              color: AppTheme.successEmerald,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      [
                                        if (c.phone.isNotEmpty) '📞 ${c.phone}',
                                        if (client != null) client.name,
                                        if (c.hasTimeLimit)
                                          '⏰ ${c.timeLimitLabel}',
                                      ].join(' • '),
                                      style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600),
                                    ),
                                    if (c.address.isNotEmpty &&
                                        c.address != c.name)
                                      Text(
                                        c.address,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontSize: 11.5, color: Colors.grey),
                                      ),
                                    if (c.note.isNotEmpty)
                                      Text(
                                        '📝 ${c.note}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: Colors.amber.shade900,
                                        ),
                                      ),
                                    const SizedBox(height: 6),
                                    Row(
                                      children: [
                                        FilledButton.tonalIcon(
                                          style: FilledButton.styleFrom(
                                            minimumSize: const Size(0, 34),
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 10),
                                          ),
                                          onPressed: () {
                                            widget.onAddToRound(c);
                                            Navigator.pop(context);
                                          },
                                          icon: const Icon(
                                              Icons.add_location_alt,
                                              size: 16),
                                          label: const Text('เพิ่มลงรอบนี้',
                                              style: TextStyle(fontSize: 12)),
                                        ),
                                        const SizedBox(width: 6),
                                        IconButton(
                                          tooltip: 'แก้ไข',
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.edit_outlined,
                                              size: 18),
                                          onPressed: () => _editCustomer(c),
                                        ),
                                        IconButton(
                                          tooltip: 'ลบ',
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(
                                            Icons.delete_outline,
                                            size: 18,
                                            color: Colors.red,
                                          ),
                                          onPressed: () {
                                            setState(() => _items.removeWhere(
                                                (e) => e.id == c.id));
                                            widget.onDeleteCustomer(c.id);
                                          },
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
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
