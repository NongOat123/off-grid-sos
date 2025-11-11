import 'package:flutter/material.dart'; // วิดเจ็ต UI รายการอุปกรณ์/ปุ่มสลับโหมด
import 'package:provider/provider.dart'; // ดึง ConnectionService จาก context
import '../services/connection_service.dart'; // ควบคุมโหมด Nearby และรายการอุปกรณ์
import 'package:intl/intl.dart'; // จัดรูปแบบเวลา "เห็นล่าสุด" ให้สั้นอ่านง่าย
import '../services/auth_service.dart'; // ใช้ชื่อฉันเวลาส่ง presence
import '../services/message_service.dart'; // ตั้ง active thread ก่อนเข้าแชท
import 'chat_screen.dart'; // เปิดหน้าแชทโดยตรง

class DevicesScreen extends StatelessWidget {
  const DevicesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<ConnectionService>(
      builder: (context, connectionService, child) {
        final isAd = connectionService.isAdvertising;
        final isDisc = connectionService.isBrowsing;
        final foundCount = connectionService.devices.length;
        final connectedCount = connectionService.connectedCount;
        final rescuePref = connectionService.rescueModePreferred; // ใช้ค่านี้กำหนด presence
        // เพิ่ม: สีโหมดกู้ภัย (น้ำเงิน) / SOS (แดง)
        final Color modeColor = rescuePref ? Colors.blue : Colors.red;

        /// ปุ่มการ์ดขนาดใหญ่ (gradient + switch) สำหรับเปิด/ปิดโหมด
        Widget bigToggle({
          required bool active,
          required List<Color> activeGradient,
          required IconData icon,
          required String title,
          required String subtitleOn,
          required String subtitleOff,
          required VoidCallback onTap,
        }) {
          final offGradient = [Colors.grey.shade200, Colors.grey.shade300];
          final colors = active ? activeGradient : offGradient;
          final textColor = active ? Colors.white : Colors.black87;
          final subTextColor = active ? Colors.white70 : Colors.black54;

          return InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: onTap,
            splashColor: active ? Colors.white24 : Colors.black12, // เพิ่ม splash ที่ดูเนียน
            child: Material(
              color: Colors.transparent, // ให้ InkWell แสดง ripple เหนือ gradient
              borderRadius: BorderRadius.circular(20),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeInOut,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: colors,
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: active
                      ? [
                          BoxShadow(
                            color: activeGradient.last.withOpacity(0.35),
                            blurRadius: 18,
                            offset: const Offset(0, 8),
                          ),
                        ]
                      : [
                          BoxShadow(
                            color: Colors.black12.withOpacity(0.08),
                            blurRadius: 8,
                            offset: const Offset(0, 4),
                          ),
                        ],
                ),
                child: Row(
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(active ? 0.18 : 0.55),
                        shape: BoxShape.circle,
                      ),
                      child: AnimatedScale(
                        scale: active ? 1.06 : 1.0,
                        duration: const Duration(milliseconds: 220),
                        child: Icon(icon, color: Colors.white, size: 26),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: textColor,
                              fontWeight: FontWeight.w800,
                              fontSize: 16,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            active ? subtitleOn : subtitleOff,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: subTextColor,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    // revert: plain Switch without FittedBox
                    Switch.adaptive(
                      value: active,
                      onChanged: (_) => onTap(),
                      activeColor: Colors.white,
                      activeTrackColor: Colors.white54,
                      inactiveThumbColor: Colors.white,
                      inactiveTrackColor: Colors.white38,
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        /// ชิปสถานะเล็กๆ (ไอคอน+ข้อความ)
        Widget statusChip({required Color color, required IconData icon, required String label}) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              // เด่นขึ้น: พื้นหลังเข้มขึ้นและเส้นขอบสีชัด
              color: color.withOpacity(0.18),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: color.withOpacity(0.6), width: 1),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: color, size: 16),
                const SizedBox(width: 6),
                Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w700)),
              ],
            ),
          );
        }

        return Column(
          children: [
            // ส่วนบน: ปุ่มโหมด (ปรับเป็น Grid รองรับหลายขนาดจอ)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final twoCols = constraints.maxWidth >= 560; // จอกว้าง >=560px แสดง 2 คอลัมน์
                  final titleAd = constraints.maxWidth < 420 ? 'กระจายสัญญาณ' : 'โหมดกระจายสัญญาณ';
                  final titleDisc = constraints.maxWidth < 420 ? 'ค้นหาอุปกรณ์' : 'โหมดค้นหาอุปกรณ์';

                  // การ์ดสองใบ (เอา Expanded ออก เพื่อให้ Grid จัดขนาดได้เสถียร)
                  final cards = <Widget>[
                    bigToggle(
                      active: isAd,
                      activeGradient: const [Color(0xFFF44336), Color(0xFFE53935), Color(0xFFB71C1C)],
                      icon: Icons.wifi_tethering,
                      title: titleAd,
                      subtitleOn: 'กำลังประกาศให้อุปกรณ์อื่นค้นพบ',
                      subtitleOff: 'ปิดอยู่',
                      onTap: () async {
                        final next = !isAd;
                        await connectionService.setAdvertising(next);
                        final name = context.read<AuthService>().displayName;
                        // ถ้าเปิดอย่างน้อยหนึ่งโหมด -> โชว์ตามสวิตช์กู้ภัย; ถ้าปิดทั้งคู่ -> idle
                        final otherOn = isDisc;
                        final anyOn = next || otherOn;
                        final PresenceMode mode = anyOn
                            ? (rescuePref ? PresenceMode.rescue : PresenceMode.sos)
                            : PresenceMode.idle;
                        connectionService.setPresenceMode(mode, myName: name);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(next ? 'เปิดโหมดกระจายสัญญาณ' : 'ปิดโหมดกระจายสัญญาณ'),
                              duration: const Duration(milliseconds: 900),
                            ),
                          );
                        }
                      },
                    ),
                    bigToggle(
                      active: isDisc,
                      activeGradient: const [Color(0xFF1E88E5), Color(0xFF1976D2), Color(0xFF0D47A1)],
                      icon: Icons.search_rounded,
                      title: titleDisc,
                      subtitleOn: 'กำลังค้นหาอุปกรณ์ใกล้เคียง',
                      subtitleOff: 'ปิดอยู่',
                      onTap: () async {
                        final next = !isDisc;
                        await connectionService.setBrowsing(next);
                        final name = context.read<AuthService>().displayName;
                        // ถ้าเปิดอย่างน้อยหนึ่งโหมด -> โชว์ตามสวิตช์กู้ภัย; ถ้าปิดทั้งคู่ -> idle
                        final otherOn = isAd;
                        final anyOn = next || otherOn;
                        final PresenceMode mode = anyOn
                            ? (rescuePref ? PresenceMode.rescue : PresenceMode.sos)
                            : PresenceMode.idle;
                        connectionService.setPresenceMode(mode, myName: name);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(next ? 'เริ่มค้นหาอุปกรณ์' : 'หยุดค้นหาอุปกรณ์'),
                              duration: const Duration(milliseconds: 900),
                            ),
                          );
                        }
                      },
                    ),
                  ];

                  return Column(
                    children: [
                      // Grid 1 หรือ 2 คอลัมน์ ตามความกว้างหน้าจอ
                      GridView.builder(
                        itemCount: cards.length,
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: twoCols ? 2 : 1,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 12,
                          // ปรับอัตราส่วนให้การ์ดไม่สูงเกินในจอเล็ก/ไม่แคบเกินในจอใหญ่
                          childAspectRatio: twoCols ? 2.9 : 3.3,
                        ),
                        itemBuilder: (_, i) => cards[i],
                      ),

                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        runSpacing: 6,
                        children: [
                          // แก้: ใช้สีตามโหมดกู้ภัย/ SOS สำหรับจำนวนการเชื่อมต่อ
                          statusChip(
                            color: modeColor,
                            icon: Icons.link,
                            label: 'เชื่อมต่อแล้ว: $connectedCount',
                          ),
                          statusChip(
                            color: Colors.blue,
                            icon: Icons.devices_other,
                            label: 'อุปกรณ์ที่พบ: $foundCount',
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      // แถบข้อมูลการส่งผ่านใกล้เคียง
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.grey.shade100,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          children: const [
                            Icon(Icons.wifi_tethering, color: Colors.black54, size: 18),
                            SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'ระบบส่งข้อมูลผ่าน Bluetooth/Wi‑Fi ใกล้เคียงอัตโนมัติ (Nearby)',
                                style: TextStyle(fontSize: 12.5, color: Colors.black87),
                              ),
                            ),
                          ],
                        ),
                      ),

                      // ...existing code...
                    ],
                  );
                },
              ),
            ),

            // รายการอุปกรณ์:
            // - ถ้ายังไม่พบ -> โชว์ข้อความว่าง
            // - ถ้าพบ -> แสดงการ์ดชื่อ/สถานะ/เวลาเห็นล่าสุด + ปุ่มเชื่อมต่อ/ยกเลิก
            Expanded(
              child: connectionService.devices.isEmpty
                  ? RefreshIndicator(
                      // ดึงรีเฟรชได้แม้ไม่มีไอเท็มในรายการ
                      onRefresh: () => context.read<ConnectionService>().refreshNearby(),
                      child: ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: const [
                          SizedBox(height: 60),
                          Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.devices_other, size: 64, color: Colors.grey),
                                SizedBox(height: 16),
                                Text('ไม่พบอุปกรณ์ใกล้เคียง', style: TextStyle(fontSize: 18, color: Colors.grey)),
                              ],
                            ),
                          ),
                          SizedBox(height: 60),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: () => context.read<ConnectionService>().refreshNearby(),
                      child: ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemCount: connectionService.devices.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final device = connectionService.devices[index];
                          // แก้: สีวงกลมนำหน้าเมื่อเชื่อมต่อ = สีโหมด (น้ำเงิน/แดง)
                          final sub = device.isConnected
                              ? 'เชื่อมต่อแล้ว'
                              : 'เห็นล่าสุด: ${DateFormat('HH:mm:ss').format(device.lastSeen)}';

                          // ดึง presence และโหมดสำหรับเฟรม
                          final pInfo = connectionService.presenceForEndpoint(device.id);
                          PresenceMode? _guessModeByName(String name) {
                            final i = name.lastIndexOf('#');
                            if (i >= 0 && i + 1 < name.length) {
                              final tag = name.substring(i + 1).toLowerCase();
                              if (tag.startsWith('rescue')) return PresenceMode.rescue;
                              if (tag.startsWith('sos')) return PresenceMode.sos;
                            }
                            return null;
                          }
                          String _displayName(String name) {
                            final i = name.lastIndexOf('#');
                            return (i > 0) ? name.substring(0, i) : name;
                          }
                          final PresenceMode modeForFrame = pInfo?.mode ?? (_guessModeByName(device.name) ?? PresenceMode.sos);
                          final Color frameColor = (modeForFrame == PresenceMode.rescue) ? Colors.blue : Colors.red;

                          // เด่นขึ้น: วงกลมนำหน้าเมื่อเชื่อมต่อใช้สีเฟรมโดยตรง
                          final leadingBg = device.isConnected ? frameColor : Colors.blueGrey.shade400;

                          // helper: ชิปสถานะกู้ภัย/SOS
                          Widget presenceChipFor(PresenceMode mode) {
                            switch (mode) {
                              case PresenceMode.rescue:
                                return statusChip(color: Colors.blue, icon: Icons.volunteer_activism, label: 'กู้ภัย');
                              case PresenceMode.sos:
                                return statusChip(color: Colors.red, icon: Icons.warning_amber_rounded, label: 'SOS');
                              case PresenceMode.idle:
                              default:
                                return statusChip(color: Colors.grey, icon: Icons.person_outline, label: 'ปกติ');
                            }
                          }

                          // ฟังก์ชันไปหน้าแชททันที
                          Future<void> _goChat() async {
                            final tid = connectionService.threadIdForEndpoint(device.id);
                            context.read<ConnectionService>().setPreferredThreadId(tid);
                            await context.read<MessageService>().setActiveThread(tid);
                            if (!context.mounted) return;
                            Navigator.of(context).push(
                              // แก้: ใช้หน้าแชทแบบมี Scaffold เองเพื่อเลี่ยง No Material widget found
                              MaterialPageRoute(builder: (_) => const ChatScreen(embedded: false)),
                            );
                          }

                          // ระยะห่างถึงปลายทาง (เมตร) ถ้ามีพิกัดทั้งสองฝั่ง
                          // ConnectionService ไม่มีเมธอด distanceMetersToEndpoint — เก็บเป็น null แทน (ถ้าต้องการแสดงระยะ ให้เพิ่มเมธอดใน ConnectionService หรือคำนวณจาก presence)
                          double? distM;

                          String _fmtMeters(double m) {
                            // ฟังก์ชันช่วย: 0-999 แสดง "… ม." เกิน 1000 แสดงเป็นกม. 1 ทศนิยม
                            if (m < 1000) return '${m.toStringAsFixed(0)} ม.';
                            return '${(m / 1000).toStringAsFixed(1)} กม.';
                          }

                          return Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(16),
                              // เด่นขึ้น: กรอบหนา/ทึบขึ้น
                              border: Border.all(
                                color: frameColor.withOpacity(device.isConnected ? 0.98 : 0.9),
                                width: device.isConnected ? 2.2 : 1.8,
                              ),
                              // เด่นขึ้น: เงาตามสีโหมด (glow บางๆ)
                              boxShadow: [
                                BoxShadow(
                                  color: frameColor.withOpacity(device.isConnected ? 0.22 : 0.12),
                                  blurRadius: 14,
                                  spreadRadius: 0.5,
                                  offset: const Offset(0, 6),
                                ),
                                BoxShadow(
                                  color: Colors.black12.withOpacity(0.05),
                                  blurRadius: 8,
                                  offset: const Offset(0, 4),
                                ),
                              ],
                            ),
                            child: ListTile(
                              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                              leading: Container(
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    // เด่นขึ้น: ใช้สีโหมดเต็มที่เมื่อเชื่อมต่อ
                                    colors: [
                                      leadingBg.withOpacity(0.95),
                                      leadingBg.withOpacity(0.75),
                                    ],
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                  ),
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: leadingBg.withOpacity(0.35),
                                      blurRadius: 12,
                                      offset: const Offset(0, 6),
                                    ),
                                  ],
                                ),
                                child: Icon(
                                  device.isConnected ? Icons.link : Icons.smartphone,
                                  color: Colors.white,
                                ),
                              ),
                              title: Text(
                                _displayName(device.name),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                // เด่นขึ้น: ชื่อเข้มขึ้นเล็กน้อย
                                style: const TextStyle(fontWeight: FontWeight.w800),
                              ),
                              subtitle: Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(
                                          device.isConnected ? Icons.check_circle : Icons.access_time,
                                          size: 14,
                                          // แก้: ใช้สีโหมดแทนสีเขียวเมื่อเชื่อมต่อ
                                          color: device.isConnected ? modeColor : Colors.black45,
                                        ),
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: Text(
                                            sub,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              // แก้: ใช้สีโหมดแทนสีเขียวเมื่อเชื่อมต่อ
                                              color: device.isConnected ? modeColor : Colors.black54,
                                              fontSize: 12.5,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    // แสดงชิปสถานะปลายทาง (เมื่อเชื่อมต่อและได้รับ presence)
                                    if (device.isConnected && pInfo != null) ...[
                                      const SizedBox(height: 6),
                                      presenceChipFor(pInfo.mode), // ชัดเจนว่า “คนนี้เป็นกู้ภัย/SOS”
                                    ],
                                    // เพิ่ม: แสดงระยะห่างแบบ real-time (อิง presence.lat/lon + ตำแหน่งฉัน)
                                    if (distM != null) ...[
                                      const SizedBox(height: 6),
                                      Row(
                                        children: [
                                          const Icon(Icons.social_distance, size: 14, color: Colors.black45),
                                          const SizedBox(width: 6),
                                          Text(
                                            'ระยะห่าง ~ ${_fmtMeters(distM)}',
                                            style: const TextStyle(fontSize: 12.5, color: Colors.black87),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              // แตะที่การ์ด = เข้าแชททันที (เมื่อเชื่อมต่อแล้ว)
                              onTap: device.isConnected ? _goChat : null,
                              // ปรับ trailing ให้เล็กและไม่ล้นจอ
                              trailing: device.isConnected
                                  ? IconButton.filled(
                                      tooltip: 'แชท',
                                      icon: const Icon(Icons.chat),
                                      onPressed: _goChat,
                                      // เปลี่ยนสีปุ่มแชทตามโหมด
                                      style: IconButton.styleFrom(
                                        backgroundColor: modeColor,
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.all(10),
                                      ),
                                    )
                                  : IconButton.filled(
                                      tooltip: 'เชื่อมต่อ',
                                      icon: const Icon(Icons.link),
                                      onPressed: () async {
                                        try {
                                          // เช็คก่อนว่าจริงๆ เชื่อมอยู่แล้วหรือเปล่า (กัน error 8003)
                                          if (context.read<ConnectionService>().isEndpointConnected(device.id)) {
                                            if (context.mounted) {
                                              ScaffoldMessenger.of(context).showSnackBar(
                                                SnackBar(
                                                  content: const Text('เชื่อมต่ออยู่แล้ว'),
                                                  // เพิ่ม: สีตามโหมด
                                                  backgroundColor: modeColor,
                                                ),
                                              );
                                            }
                                            return;
                                          }
                                          await connectionService.connectToDevice(device.id);
                                          if (context.mounted) {
                                            ScaffoldMessenger.of(context).showSnackBar(
                                              SnackBar(
                                                content: const Text('กำลังเชื่อมต่อ...'),
                                                // เพิ่ม: สีตามโหมด
                                                backgroundColor: modeColor,
                                              ),
                                            );
                                          }
                                        } catch (e) {
                                          final msg = e.toString();
                                          final already = msg.contains('ALREADY_CONNECTED') || msg.contains('8003');
                                          if (context.mounted && !already) {
                                            ScaffoldMessenger.of(context).showSnackBar(
                                              SnackBar(
                                                content: Text('เชื่อมต่อล้มเหลว: $e'),
                                                // เพิ่ม: ใช้สีตามโหมดให้สอดคล้อง
                                                backgroundColor: modeColor,
                                              ),
                                            );
                                          } else if (context.mounted && already) {
                                            ScaffoldMessenger.of(context).showSnackBar(
                                              SnackBar(
                                                content: const Text('เชื่อมต่ออยู่แล้ว'),
                                                backgroundColor: modeColor,
                                              ),
                                            );
                                          }
                                        }
                                      },
                                      // เปลี่ยนสีปุ่มเชื่อมต่อให้ตามโหมด
                                      style: IconButton.styleFrom(
                                        backgroundColor: modeColor,
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.all(10),
                                      ),
                                    ),
                            ),
                          );
                        },
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}