import 'package:flutter/material.dart'; // วิดเจ็ต UI หลักของแอป (หน้า/ปุ่ม/แถบด้านบน)
import 'package:provider/provider.dart'; // จัดการ state และดึง Service ผ่าน context.watch/read
import 'package:flutter_foreground_task/flutter_foreground_task.dart'; // เพิ่ม: ใช้บริการพื้นหลัง
import 'dart:isolate'; // เพิ่ม: ใช้กับ TaskHandler/SendPort
import '../services/connection_service.dart'; // เชื่อมต่อ-ค้นหา-ส่งข้อมูลกับอุปกรณ์ใกล้เคียง (Bluetooth/Wi‑Fi Nearby)
import '../services/message_service.dart'; // เก็บ/อ่านข้อความแบบ local-first แล้วซิงก์ขึ้น Cloud อัตโนมัติ
import '../services/auth_service.dart'; // จัดการเข้าสู่ระบบ/ชื่อผู้ใช้/โปรไฟล์
import 'devices_screen.dart'; // หน้าดูและจัดการอุปกรณ์ใกล้เคียง (ค้นหา/เชื่อมต่อ/ตัดการเชื่อมต่อ)
import 'chat_screen.dart'; // หน้าห้องแชทหลัก (ส่งข้อความ/ไฟล์/ตำแหน่ง)
import 'ai_chat_screen.dart'; // หน้าผู้ช่วย AI (ตอบคำถามปฐมพยาบาล ใช้เน็ต/Wi‑Fi)
import 'auth_screen.dart'; // หน้าตั้งค่า/สมัคร/เข้าสู่ระบบ/แก้โปรไฟล์ และตั้งค่า Multi-hop

// เพิ่ม callback สำหรับ Foreground service ไว้ในไฟล์นี้ (เลี่ยงการ import main.dart วนกัน)
// ทำงาน: ลงทะเบียน TaskHandler ให้ service ทำงานซ้ำเป็นระยะในพื้นหลัง
@pragma('vm:entry-point')
void startFgCallback() {
  FlutterForegroundTask.setTaskHandler(_HomeFgTaskHandler());
}

// TaskHandler เบาๆ: แค่คง service ไว้ ไม่ทำงานหนัก
class _HomeFgTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, SendPort? sendPort) async {
    // ...no-op...
  }

  // เรียกซ้ำเป็นระยะตามค่า interval ที่ตั้งไว้ตอน startService
  @override
  Future<void> onRepeatEvent(DateTime timestamp, SendPort? sendPort) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }

  @override
  Future<void> onDestroy(DateTime timestamp, SendPort? sendPort) async {
    // ...no-op...
  }

  @override
  void onButtonPressed(String id) {
    // ...no-op...
  }

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp('/');
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    _initializeServices(); // เริ่มต้นบริการและขอสิทธิ์
  }

  Future<void> _initializeServices() async {
    // เก็บ service ล่วงหน้าเพื่อหลีกเลี่ยงการใช้ context หลัง await
    final connectionService = context.read<ConnectionService>();
    final msgSvc = context.read<MessageService>();

    final permissionGranted = await connectionService.requestPermissions();
    if (permissionGranted) {
      // เริ่ม Foreground service ให้ทำงานต่อเนื่อง
      await FlutterForegroundTask.startService(
        // เปลี่ยนหัวข้อแจ้งเตือนให้ขึ้นต้นด้วยสัญลักษณ์ SOS ให้สังเกตเห็นง่าย
        notificationTitle: '🆘 Off-Grid SOS',
        notificationText: 'กำลังค้นหา/เชื่อมต่ออุปกรณ์ใกล้เคียง…',
        callback: startFgCallback, // ใช้ callback ที่ประกาศในไฟล์นี้
      );

      await connectionService.initialize();
      // ผูก handler ก่อนเริ่มต้นสื่อสาร (ใช้ตัวแปร msgSvc แทน context หลัง await)
      connectionService.setOnIncomingMessage((msg) {
        // รับข้อความจาก Nearby แล้วส่งเข้า MessageService
        msgSvc.addMessage(msg);
      });
      connectionService.setOnMarkSent((threadId, messageId) {
        msgSvc.markSent(threadId, messageId);
      });
      // ใหม่: เมื่อทราบเพื่อน/ได้ deviceId -> สร้างห้องล่วงหน้า
      connectionService.setOnEnsureThread((tid) {
        msgSvc.ensureThreadExists(tid);
      });
      await connectionService.startAdvertising();
      await connectionService.startBrowsing();

      // ตั้ง Presence ตามสวิตช์โหมดกู้ภัยที่ผู้ใช้ตั้งไว้
      final name = context.read<AuthService>().displayName;
      final prefRescue = connectionService.rescueModePreferred;
      connectionService.setPresenceMode(
        prefRescue ? PresenceMode.rescue : PresenceMode.sos,
        myName: name,
      );
    } else {
      _showPermissionDialog();
    }
  }

  void _showPermissionDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('ต้องการสิทธิ์'),
        content: const Text('แอพต้องการสิทธิ์ Bluetooth และ Location เพื่อค้นหาอุปกรณ์ใกล้เคียง'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('ตกลง'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screens = [
      const DevicesScreen(),
      const ChatScreen(),
      const AiChatScreen(), // เพิ่มหน้าจอ AI
    ];
    final auth = context.watch<AuthService>();

    return Scaffold(
      appBar: AppBar(
        // เพิ่มอีโมจิ SOS ให้เด่นขึ้น (ช่วยยืนยันกับผู้ใช้ว่าธีมใหม่ถูกใช้แล้ว)
        title: const Text('🆘 Off-Grid SOS'),
        backgroundColor: Colors.red,   // แถบหัวสีแดง: ทำให้ผู้ใช้รู้สึกถึง "โหมดช่วยเหลือ/ฉุกเฉิน"
        foregroundColor: Colors.white, // ตัวหนังสือและไอคอนบนแถบหัวเป็น "สีขาว" เพื่อความคมชัด
        actions: [
          IconButton(
            tooltip: 'ตั้งชื่อผู้ใช้',
            icon: const Icon(Icons.account_circle),
            onPressed: () async {
              final ctrl = TextEditingController(text: auth.displayName);
              await showDialog(
                context: context,
                builder: (_) => AlertDialog(
                  title: const Text('โปรไฟล์ผู้ใช้'),
                  content: TextField(
                    controller: ctrl,
                    decoration: const InputDecoration(
                      labelText: 'ชื่อที่แสดง',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(context), child: const Text('ยกเลิก')),
                    ElevatedButton(
                      onPressed: () async {
                        await context.read<AuthService>().setDisplayName(ctrl.text);
                        if (mounted) Navigator.pop(context);
                      },
                      child: const Text('บันทึก'),
                    ),
                  ],
                ),
              );
            },
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (v) async {
              if (v == 'signout') {
                await context.read<AuthService>().signOut();
                // ผู้ใช้จะถูกพากลับไปหน้า AuthGate อัตโนมัติ
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'email',
                enabled: false,
                child: Text('Email: ${auth.email.isEmpty ? "-" : auth.email}'),
              ),
              PopupMenuItem(
                value: 'uid',
                enabled: false,
                child: Text('UID: ${auth.uid.isEmpty ? "-" : auth.uid.substring(0, 8)}'),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'signout',
                child: Text('ออกจากระบบ'),
              ),
            ],
          ),
        ],
      ),
      body: screens[_currentIndex],
      bottomNavigationBar: SafeArea(
        top: false,
        child: BottomNavigationBar(
          type: BottomNavigationBarType.fixed,
          backgroundColor: Colors.white, // แถบนำทางล่างพื้นสีขาว: ดูสะอาดตา อ่านชื่อแท็บง่าย
          elevation: 8,                  // เงาจางๆ ใต้แถบ: ช่วยแยกชั้น UI ระหว่างเนื้อหาและแท็บ
          currentIndex: _currentIndex,
          onTap: (index) {
            if (index == 3) {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SettingsScreen()), // เปลี่ยนเป็น SettingsScreen
              );
              return;
            }
            setState(() => _currentIndex = index);
          },
          items: const [
            BottomNavigationBarItem(
              icon: Icon(Icons.devices),
              label: 'อุปกรณ์',     // ไอคอน+ชื่อแท็บ: ชี้ชัดว่าหน้านี้ใช้จัดการ "อุปกรณ์ใกล้เคียง"
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.chat),
              label: 'แชท',         // ใช้สนทนา/ส่งข้อความ/สื่อ
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.health_and_safety),
              label: 'AI ช่วยเหลือ', // ถาม-ตอบคำแนะนำฉุกเฉินกับผู้ช่วย AI
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.settings),
              label: 'ตั้งค่า',       // จัดการบัญชี/โปรไฟล์/การตั้งค่า
            ),
          ],
        ),
      ),
    );
  }
}
