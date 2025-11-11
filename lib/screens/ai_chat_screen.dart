import 'package:flutter/material.dart'; // วิดเจ็ต UI หลักของแอป (Scaffold, AppBar, ปุ่ม ฯลฯ)
import 'package:provider/provider.dart'; // จัดการ state ด้วย Provider (read/watch service)
import '../services/ai_assistant_service.dart'; // Service แชตบอต AI สำหรับถาม-ตอบ

/// หน้าจอสนทนากับผู้ช่วย AI (Gemini)
class AiChatScreen extends StatefulWidget {
  const AiChatScreen({super.key});

  @override
  State<AiChatScreen> createState() => _AiChatScreenState();
}

class _AiChatScreenState extends State<AiChatScreen> {
  final _ctrl = TextEditingController();
  bool _sending = false;

  /// คำถามด่วนที่กดครั้งเดียวแล้วส่งทันที (ช่วยให้ผู้ใช้เริ่มต้นได้เร็ว)
  final _quick = const [
    'เลือดออกมาก',
    'หมดสติ/CPR',
    'ไฟไหม้/น้ำร้อนลวก',
    'สำลัก',
    'กระดูกหัก',
    'งูกัด',
    'ช็อก',
    'อุบัติเหตุรถ',
  ];

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  /// กดส่ง:
  /// - ตั้งสถานะ _sending = true (ปิดปุ่มชั่วคราว)
  /// - เรียก service.ask()
  /// - ล้างช่อง และคืนสถานะปุ่ม
  Future<void> _send(String text) async {
    if (text.trim().isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await context.read<AiAssistantService>().ask(text);
      _ctrl.clear();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    /// ส่วนประกอบ:
    /// - แบนเนอร์เตือนใช้ได้เมื่อ Wi‑Fi (สอดคล้อง service)
    /// - ชิปคำถามด่วน (แตะครั้งเดียวส่งทันที)
    /// - รายการบทสนทนา (avatar ฝั่งบอต)
    /// - ช่องพิมพ์ + ปุ่มส่ง (โชว์หมุนเมื่อกำลังส่ง)
    final svc = context.watch<AiAssistantService>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI ช่วยเหลือเหตุฉุกเฉิน'),
        backgroundColor: Colors.red,   // หัวแอปสีแดง: คงธีม "ฉุกเฉิน" ให้สอดคล้องทั้งแอป
        foregroundColor: Colors.white, // ตัวหนังสือ/ไอคอนสีขาว: อ่านชัดบนพื้นแดง
        actions: [
          IconButton(
            tooltip: 'ล้างบทสนทนา',
            onPressed: svc.history.isEmpty ? null : svc.clear,
            icon: const Icon(Icons.refresh),
          )
        ],
      ),
      body: Column(
        children: [
          // แบนเนอร์แจ้งว่าแชตบอตใช้ได้เมื่อเชื่อมต่อ Wi‑Fi (สอดคล้อง logic ใน service)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.secondaryContainer.withOpacity(0.45),
              border: Border(
                left: BorderSide(color: Theme.of(context).colorScheme.secondary, width: 3),
              ),
            ),
            child: Row(
              children: [
                const Icon(Icons.wifi, color: Colors.black54, size: 18),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'หมายเหตุ: แชตบอตใช้งานได้เฉพาะเมื่อเชื่อมต่อ Wi‑Fi',
                    style: TextStyle(fontSize: 12.5, color: Colors.black87),
                  ),
                ),
              ],
            ),
          ),

          // ชิป “คำถามด่วน” (แนวนอน กดแล้วส่งทันที)
          SizedBox(
            height: 48,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              scrollDirection: Axis.horizontal,
              itemBuilder: (_, i) {
                final cs = Theme.of(context).colorScheme;
                return ActionChip(
                  label: Text(_quick[i]),
                  backgroundColor: cs.secondaryContainer,
                  labelStyle: TextStyle(color: cs.onSecondaryContainer),
                  onPressed: _sending ? null : () => _send(_quick[i]),
                  elevation: 0,
                );
              },
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemCount: _quick.length,
            ),
          ),

          // รายการบทสนทนา (โชว์ Avatar ฝั่งบอตให้แยกชัดเจน)
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async {
                await context.read<AiAssistantService>().diagnostics(); // รีเฟรชสถานะบริการ
                if (mounted) setState(() {}); // กระตุ้นวาดใหม่
              },
              child: svc.history.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: const [
                        SizedBox(height: 120),
                        Center(
                          child: Text(
                            'พิมพ์คำถามเกี่ยวกับเหตุฉุกเฉินได้เลย\nเช่น “เลือดออกมากทำอย่างไร”',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey),
                          ),
                        ),
                        SizedBox(height: 120),
                      ],
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(12),
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: svc.history.length,
                      itemBuilder: (context, i) {
                        final m = svc.history[i];
                        final isBot = m.role == AiRole.bot;

                        if (isBot) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // Avatar บอต
                                CircleAvatar(
                                  radius: 14,
                                  backgroundColor: Colors.black87,
                                  child: Icon(Icons.smart_toy, size: 16, color: Colors.white),
                                ),
                                const SizedBox(width: 8),
                                // กล่องข้อความบอต
                                Flexible(
                                  child: Container(
                                    padding: const EdgeInsets.all(12),
                                    constraints: BoxConstraints(
                                      maxWidth: MediaQuery.of(context).size.width * 0.8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.red.shade50,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: Colors.red.shade100),
                                    ),
                                    child: Text(m.text),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }

                        // ข้อความผู้ใช้ (ชิดขวา ไม่มี avatar)
                        return Align(
                          alignment: Alignment.centerRight,
                          child: Container(
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            padding: const EdgeInsets.all(12),
                            constraints: BoxConstraints(
                              maxWidth: MediaQuery.of(context).size.width * 0.8,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.blue.shade50,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: Colors.blue.shade100),
                            ),
                            child: Text(m.text),
                          ),
                        );
                      },
                    ),
            ),
          ),

          // ช่องพิมพ์ + ปุ่มส่ง (โชว์วงกลมหมุนเมื่อส่ง)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    minLines: 1,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      hintText: 'อธิบายเหตุฉุกเฉินที่พบ...',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _send(_ctrl.text),
                  ),
                ),
                const SizedBox(width: 8),
                // revert to simple button
                FilledButton.icon(
                  onPressed: _sending ? null : () => _send(_ctrl.text),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.red,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  ),
                  icon: _sending
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.send),
                  label: Text(_sending ? 'กำลังส่ง' : 'ส่ง'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}