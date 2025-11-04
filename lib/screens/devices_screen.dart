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
              color: color.withOpacity(0.12),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: color.withOpacity(0.35)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: color, size: 16),
                const SizedBox(width: 6),
                Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w600)),
              ],
            ),
          );
        }

        return Column(
          children: [
            // ส่วนบน: ปุ่มโหมด (แยก layout จอแคบ/จอกว้าง)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isNarrow = constraints.maxWidth < 420;
                  final titleAd = isNarrow ? 'กระจายสัญญาณ' : 'โหมดกระจายสัญญาณ';
                  final titleDisc = isNarrow ? 'ค้นหาอุปกรณ์' : 'โหมดค้นหาอุปกรณ์';

                  // สร้างการ์ด (ไม่ใส่ Expanded ตรงนี้)
                  final toggles = [
                    Expanded(
                      child: bigToggle(
                        active: isAd,
                        activeGradient: const [Color(0xFFF44336), Color(0xFFE53935), Color(0xFFB71C1C)],
                        icon: Icons.wifi_tethering,
                        title: titleAd,
                        subtitleOn: 'กำลังประกาศให้อุปกรณ์อื่นค้นพบ',
                        subtitleOff: 'ปิดอยู่',
                        onTap: () async {
                          final next = !isAd;
                          await connectionService.setAdvertising(next);
                          // ตั้งสถานะอัตโนมัติ: โฆษณา = SOS, ถ้าปิดและยังค้นหาอยู่ = หน่วยกู้ภัย, ไม่งั้น = ปกติ
                          final name = context.read<AuthService>().displayName;
                          final PresenceMode mode = next
                              ? PresenceMode.sos
                              : (isDisc ? PresenceMode.rescue : PresenceMode.idle);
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
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: bigToggle(
                        active: isDisc,
                        activeGradient: const [Color(0xFF1E88E5), Color(0xFF1976D2), Color(0xFF0D47A1)],
                        icon: Icons.search_rounded,
                        title: titleDisc,
                        subtitleOn: 'กำลังค้นหาอุปกรณ์ใกล้เคียง',
                        subtitleOff: 'ปิดอยู่',
                        onTap: () async {
                          final next = !isDisc;
                          await connectionService.setBrowsing(next);
                          // ตั้งสถานะอัตโนมัติ: ค้นหา = หน่วยกู้ภัย, ถ้าปิดและยังโฆษณาอยู่ = SOS, ไม่งั้น = ปกติ
                          final name = context.read<AuthService>().displayName;
                          final PresenceMode mode = next
                              ? PresenceMode.rescue
                              : (isAd ? PresenceMode.sos : PresenceMode.idle);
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
                    ),
                  ];

                  return Column(
                    children: [
                      if (isNarrow) ...[
                        // revert back: use Row wrappers and index 2 for the second card
                        Row(children: [toggles[0]]),
                        const SizedBox(height: 12),
                        Row(children: [toggles[2]]), // แก้ index ผิด
                      ] else
                        Row(children: toggles),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        runSpacing: 6,
                        children: [
                          statusChip(
                            color: Colors.green,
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
                                'ระบบส่งข้อมูลผ่าน Bluetooth/Wi‑Fi ใกล้เคียงให้อัตโนมัติ (Nearby)',
                                style: TextStyle(fontSize: 12.5, color: Colors.black87),
                              ),
                            ),
                          ],
                        ),
                      ),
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
                  ? const Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.devices_other, size: 64, color: Colors.grey),
                          SizedBox(height: 16),
                          Text('ไม่พบอุปกรณ์ใกล้เคียง', style: TextStyle(fontSize: 18, color: Colors.grey)),
                        ],
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      itemCount: connectionService.devices.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final device = connectionService.devices[index];
                        final leadingBg = device.isConnected ? Colors.green : Colors.blueGrey.shade300;
                        final sub = device.isConnected
                            ? 'เชื่อมต่อแล้ว'
                            : 'เห็นล่าสุด: ${DateFormat('HH:mm:ss').format(device.lastSeen)}';

                        // ดึงสถานะเพื่อนจาก presence (endpointId = device.id)
                        final p = connectionService.peerPresence[device.id];
                        Widget? presenceChip;
                        if (p != null) {
                          if (p.mode == PresenceMode.sos) {
                            presenceChip = _presenceChip('SOS', Colors.red);
                          } else if (p.mode == PresenceMode.rescue) {
                            presenceChip = _presenceChip('หน่วยกู้ภัย', Colors.blue);
                          }
                        }

                        return Container(
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(16),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black12.withOpacity(0.06),
                                blurRadius: 10,
                                offset: const Offset(0, 6),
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
                                  colors: [
                                    leadingBg.withOpacity(0.9),
                                    leadingBg.withOpacity(0.65),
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
                              device.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                            subtitle: Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Row(
                                children: [
                                  Icon(
                                    device.isConnected ? Icons.check_circle : Icons.access_time,
                                    size: 14,
                                    color: device.isConnected ? Colors.green : Colors.black45,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    sub,
                                    style: TextStyle(
                                      color: device.isConnected ? Colors.green : Colors.black54,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                  if (presenceChip != null) ...[
                                    const SizedBox(width: 10),
                                    presenceChip,
                                  ],
                                ],
                              ),
                            ),
                            trailing: device.isConnected
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      // ปุ่มแชท: เข้าห้องสนทนาของปลายทางนี้ทันที
                                      TextButton.icon(
                                        icon: const Icon(Icons.chat, size: 18),
                                        label: const Text('แชท'),
                                        onPressed: () async {
                                          final tid = connectionService.threadIdForEndpoint(device.id);
                                          context.read<ConnectionService>().setPreferredThreadId(tid);
                                          await context.read<MessageService>().setActiveThread(tid);
                                          if (!context.mounted) return;
                                          Navigator.of(context).push(
                                            MaterialPageRoute(builder: (_) => const ChatScreen()),
                                          );
                                        },
                                      ),
                                      const SizedBox(width: 8),
                                      OutlinedButton.icon(
                                        // ...existing ยกเลิกเชื่อมต่อ...
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: Colors.red,
                                          side: const BorderSide(color: Colors.red),
                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                        ),
                                        icon: const Icon(Icons.link_off, size: 18),
                                        label: const Text('ยกเลิก'),
                                        onPressed: () async {
                                          try {
                                            await connectionService.disconnectFromDevice(device.id);
                                            if (context.mounted) {
                                              ScaffoldMessenger.of(context).showSnackBar(
                                                const SnackBar(content: Text('ตัดการเชื่อมต่อแล้ว')),
                                              );
                                            }
                                          } catch (e) {
                                            if (context.mounted) {
                                              ScaffoldMessenger.of(context).showSnackBar(
                                                SnackBar(content: Text('ตัดการเชื่อมต่อล้มเหลว: $e')),
                                              );
                                            }
                                          }
                                        },
                                      ),
                                    ],
                                  )
                                : ElevatedButton.icon(
                                    // ...existing เชื่อมต่อ...
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.blueAccent,
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                      elevation: 0,
                                    ),
                                    icon: const Icon(Icons.link, size: 18),
                                    label: const Text('เชื่อมต่อ'),
                                    onPressed: () async {
                                      try {
                                        await connectionService.connectToDevice(device.id);
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            const SnackBar(content: Text('กำลังเชื่อมต่อ...')),
                                          );
                                        }
                                      } catch (e) {
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            SnackBar(content: Text('เชื่อมต่อล้มเหลว: $e')),
                                          );
                                        }
                                      }
                                    },
                                  ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  // ชิปสถานะของเพื่อน (SOS/หน่วยกู้ภัย)
  Widget _presenceChip(String label, MaterialColor color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.shade50,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.shade200),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(label == 'SOS' ? Icons.warning : Icons.health_and_safety, size: 14, color: color.shade700),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(color: color.shade700, fontWeight: FontWeight.w700, fontSize: 12)),
        ],
      ),
    );
  }
}