import 'dart:async'; // Timer/Stream สำหรับสั่นเตือนและ watcher สถานะเน็ต
import 'dart:io'; // File สำหรับสื่อที่เลือก/อัด
import 'package:flutter/material.dart'; // วิดเจ็ต UI แชทหลัก
import 'package:provider/provider.dart'; // ใช้งาน service ต่างๆ ผ่าน Provider
import 'package:intl/intl.dart'; // จัดรูปแบบเวลาในฟองข้อความ
import 'package:url_launcher/url_launcher.dart'; // เปิดไฟล์/URL ภายนอก และเรียก SMS intent
import 'package:image_picker/image_picker.dart'; // เลือกรูป/วิดีโอจากเครื่อง
import 'package:record/record.dart'; // อัดเสียงแบบง่าย
import 'package:shared_preferences/shared_preferences.dart'; // เก็บเบอร์ติดต่อฉุกเฉิน/เวลา SOS อัตโนมัติ
import 'package:flutter/services.dart'; // HapticFeedback สำหรับสั่นเตือน
import 'package:video_player/video_player.dart'; // เล่นวิดีโอในฟองข้อความ
import 'package:connectivity_plus/connectivity_plus.dart'; // ตรวจออฟไลน์/ออนไลน์
import 'package:path_provider/path_provider.dart'; // หาโฟลเดอร์ชั่วคราวเพื่อสำเนาไฟล์ก่อนส่ง
import 'package:path/path.dart' as p; // จัดการชื่อไฟล์/นามสกุล/เส้นทางไฟล์
import 'package:flutter_map/flutter_map.dart'; // พรีวิวแผนที่ย่อในฟองตำแหน่ง
import 'package:latlong2/latlong.dart'; // โครงสร้าง LatLng ที่ใช้กับ flutter_map
import '../services/message_service.dart'; // จัดการข้อความ local-first + คิวซิงก์
import '../services/connection_service.dart'; // ส่งข้อความ/ไฟล์ผ่าน Nearby และสถานะการเชื่อมต่อ
import '../services/auth_service.dart'; // อ่านชื่อผู้ใช้แสดงผล
import '../models/message.dart'; // Enum/Model ของข้อความในแชท
import 'location_map_screen.dart'; // หน้าแผนที่เต็มเมื่อกดพรีวิวตำแหน่ง

/// หน้าจอแชทหลัก
/// - ใช้ Nearby ติดต่ออุปกรณ์ใกล้เคียง ส่งข้อความ/ไฟล์แบบ hop
/// - Demo mode: ใช้ทดสอบซิงก์ Cloud/หน้าตา UI ได้โดยไม่ต้องเชื่อมต่อจริง
/// - ฟองข้อความสื่อ/ตำแหน่งถูกทำให้ “เด่นและกดใช้งานได้”
class ChatScreen extends StatefulWidget {
  // เพิ่ม: ใช้แชทแบบฝังในแท็บ (true) หรือเป็นหน้าเดี่ยวพร้อม Scaffold (false)
  final bool embedded;
  const ChatScreen({super.key, this.embedded = true});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _messageController = TextEditingController();
  final FocusNode _inputFocus = FocusNode();
  final String _userId = DateTime.now().millisecondsSinceEpoch.toString();
  bool _alarmOn = false;
  final ImagePicker _picker = ImagePicker();
  final AudioRecorder _recorder = AudioRecorder();
  Timer? _alarmTimer;
  String? _lastThreadId;
  StreamSubscription<dynamic>? _connSub;
  bool _broadcast = false; // เพิ่ม: โหมดส่งทุกอุปกรณ์
  bool _showMore = false;  // เพิ่ม: ย่อ/ขยายส่วนหัว (รายละเอียดเพิ่มเติม)

  @override
  void initState() {
    super.initState();
    /// Hook กับ ConnectionService:
    /// - เมื่อมีข้อความเข้า -> ส่งให้ MessageService จัดเก็บตาม thread
    /// - เมื่อส่งสำเร็จ -> markSent ใน local
    /// - เปิด watcher สถานะเน็ต เพื่อ “ออฟไลน์แล้วอยู่โหมด SOS” ให้ส่ง SOS อัตโนมัติ
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final msg = context.read<MessageService>();
      final conn = context.read<ConnectionService>();
      // ตั้ง active thread เริ่มต้น ถ้ายังไม่ได้เลือก
      if (msg.activeThreadId == null && conn.primaryThreadId != null) {
        msg.setActiveThread(conn.primaryThreadId);
      }

      // เพิ่ม: แจ้ง runtime id ให้ ConnectionService ใช้เป็นไอดีสำรองตลอดเซสชัน
      conn.setRuntimeFallbackId(_userId);

      msg.ensureInitialized(); // subscribe connectivity + retry คิว
      conn.setOnIncomingMessage((incoming) {
        // ใส่ลง thread ที่สอดคล้อง (peerId จาก ConnectionService)
        msg.addMessage(incoming, threadId: incoming.peerId);
      });
      // ให้ ConnectionService เรียก markSent เมื่อส่งสำเร็จ (ทันที/จากคิว)
      conn.setOnMarkSent((threadId, messageId) {
        context.read<MessageService>().markSent(threadId, messageId);
      });
      // เริ่มเฝ้าสถานะเน็ต เพื่อ SOS อัตโนมัติเมื่อออฟไลน์
      _startOfflineSOSWatcher();
    });
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _alarmTimer?.cancel();
    _messageController.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  /// watcher สถานะเน็ต:
  /// - ขณะ “ตรวจจับออฟไลน์” ถ้าอยู่โหมด SOS -> เริ่ม “กำลังส่ง SOS อัตโนมัติ”
  /// - ป้องกันส่งถี่ด้วย timestamp (อย่างน้อยทุก 10 นาที)
  void _startOfflineSOSWatcher() {
    _connSub?.cancel();
    _connSub = Connectivity().onConnectivityChanged.listen((event) async {
      // รองรับทั้ง ConnectivityResult และ List<ConnectivityResult>
      bool offline = false;
      if (event is ConnectivityResult) {
        offline = event == ConnectivityResult.none;
      } else if (event is List<ConnectivityResult>) {
        offline = event.isEmpty || event.every((e) => e == ConnectivityResult.none);
      }
      if (!offline) return;

      // ใหม่: ส่ง SOS อัตโนมัติเมื่อออฟไลน์ “เฉพาะตอนอยู่ในโหมด SOS"
      final conn = context.read<ConnectionService>();
      if (conn.myPresence != PresenceMode.sos) return;

      // กันส่งถี่เกิน: อย่างน้อยทุก 10 นาที
      final prefs = await SharedPreferences.getInstance();
      final lastTs = prefs.getInt('last_auto_sos_ts') ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastTs < const Duration(minutes: 10).inMilliseconds) return;

      await _triggerAutoSOS();
      await prefs.setInt('last_auto_sos_ts', now);
    });
  }

  /// ทริกเกอร์ส่ง SOS อัตโนมัติ:
  /// 1) สร้างข้อความ SOS (แนบพิกัดถ้ามี)
  /// 2) addMessage -> “แสดงในห้องแชททันที”
  /// 3) ส่งผ่าน Nearby -> Callback ภายนอกจะ markSent เมื่อส่งสำเร็จ
  /// 4) แจ้ง SnackBar ว่า “ส่ง SOS อัตโนมัติแล้ว”
  Future<void> _triggerAutoSOS() async {
    try {
      final messageService = context.read<MessageService>();
      final connection = context.read<ConnectionService>();
      final localId = connection.myDeviceId ?? _userId;
      final senderName = context.read<AuthService>().displayName;
      final threadId = context.read<MessageService>().activeThreadId ?? connection.primaryThreadId;

      // สร้างข้อความ SOS และเพิ่มลงรายการทันที
      final message = await messageService.createSOSMessage(localId, senderName);
      messageService.addMessage(message, threadId: threadId);

      // พยายามส่งผ่าน Nearby
      await connection.sendMessageJson(message, targetThreadId: threadId);

      // ไม่ markSent ตรงนี้ ให้ callback จาก ConnectionService จัดการ (รองรับกรณีเข้าคิว)
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('ส่ง SOS อัตโนมัติ (ออฟไลน์)')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('ส่ง SOS อัตโนมัติไม่สำเร็จ: $e')),
      );
    }
  }

  /// ส่งข้อความตัวอักษร:
  /// 1) รวบรวมข้อมูลผู้ส่ง/ห้อง
  /// 2) สร้าง message -> addMessage (สถานะ “ก่อนบันทึกขึ้น Cloud” = pending)
  /// 3) โหมดจริง: ส่ง Nearby | โหมดเดโม: สั่ง syncNow กับ Cloud
  /// 4) ล้างช่องพิมพ์ และถ้าเดโมให้ยิง echo ตอบกลับ
  Future<void> _sendMessage() async {
    if (_messageController.text.trim().isEmpty) return;
    final messageService = context.read<MessageService>();
    final connection = context.read<ConnectionService>();
    final localId = connection.primarySelfId ?? _userId;
    final senderName = context.read<AuthService>().displayName;
    final activeTid = context.read<MessageService>().activeThreadId ?? connection.primaryThreadId;
    final targetTid = _broadcast ? null : activeTid; // ส่งทุกอุปกรณ์เมื่อเปิด broadcast

    final message = await messageService.createTextMessage(
      _messageController.text.trim(),
      localId,
      senderName,
    );

    messageService.addMessage(message, threadId: activeTid);
    await connection.sendMessageJson(message, targetThreadId: targetTid);
    if (!mounted) return;
    _messageController.clear();
  }

  /// ส่ง SOS ด้วยตนเอง:
  /// - ขั้นตอนเดียวกับ _triggerAutoSOS แต่มี Dialog สรุปผล
  Future<void> _sendSOS() async {
    final messageService = context.read<MessageService>();
    final connection = context.read<ConnectionService>();
    final localId = connection.primarySelfId ?? _userId;
    final senderName = context.read<AuthService>().displayName;
    final activeTid = context.read<MessageService>().activeThreadId ?? connection.primaryThreadId;
    final targetTid = _broadcast ? null : activeTid;

    final message = await messageService.createSOSMessage(localId, senderName);
    messageService.addMessage(message, threadId: activeTid);
    await connection.sendMessageJson(message, targetThreadId: targetTid);

    if (!mounted) return;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('🆘 ส่ง SOS แล้ว'),
        content: Text(
          message.latitude != null
              ? 'ส่งสัญญาณขอความช่วยเหลือพร้อมตำแหน่ง\nLat: ${message.latitude}\nLon: ${message.longitude}'
              : 'ส่งสัญญาณขอความช่วยเหลือ (ไม่มีข้อมูลตำแหน่ง)',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('ตกลง'),
          ),
        ],
      ),
    );
  }

  /// ส่งตำแหน่งปัจจุบัน:
  /// - ขอพิกัด -> สร้างข้อความ location -> addMessage -> ส่ง Nearby/syncNow
  Future<void> _sendLocation() async {
    final messageService = context.read<MessageService>();
    final connection = context.read<ConnectionService>();
    final localId = connection.primarySelfId ?? _userId;
    final senderName = context.read<AuthService>().displayName;
    final activeTid = context.read<MessageService>().activeThreadId ?? connection.primaryThreadId;
    final targetTid = _broadcast ? null : activeTid;

    final message = await messageService.createLocationMessage(localId, senderName);
    messageService.addMessage(message, threadId: activeTid);
    await connection.sendMessageJson(message, targetThreadId: targetTid);
  }

  /// เปิด/ปิดเสียงเตือน (สั่นจังหวะ)
  Future<void> _toggleAlarm() async {
    if (_alarmOn) {
      _alarmTimer?.cancel();
      _alarmTimer = null;
      if (!mounted) return;
      setState(() => _alarmOn = false);
    } else {
      // สั่นสั้นๆ ทุก 1 วินาที จนกว่าจะกดหยุด
      HapticFeedback.vibrate();
      _alarmTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        HapticFeedback.vibrate();
      });
      if (!mounted) return;
      setState(() => _alarmOn = true);
    }
  }

  /// ส่ง SMS ไปยังเบอร์ฉุกเฉินจากการตั้งค่า (รวมแนบตำแหน่งล่าสุดถ้ามี)
  Future<void> _sendSMSAlert() async {
    final messageService = context.read<MessageService>(); // เก็บก่อน await
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('emergency_contacts') ?? '';
    if (raw.trim().isEmpty) {
      if (!mounted) return;
      _editEmergencyContacts();
      return;
    }

    final contacts = raw.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    final pos = await messageService.getCurrentLocation();
    final body = StringBuffer()
      ..writeln('SOS! ต้องการความช่วยเหลือ')
      ..writeln('ตำแหน่ง: ${pos != null ? '${pos.latitude}, ${pos.longitude}' : 'ไม่ทราบ'}')
      ..writeln('ส่งจากแอป Off-Grid SOS');

    final uri = Uri(
      scheme: 'sms',
      path: contacts.join(','),
      queryParameters: {'body': body.toString()},
    );
    await launchUrl(uri);
  }

  /// ตั้งค่า/แก้ไขเบอร์ติดต่อฉุกเฉิน (เก็บใน SharedPreferences)
  Future<void> _editEmergencyContacts() async {
    final prefs = await SharedPreferences.getInstance();
    final TextEditingController ctrl =
        TextEditingController(text: prefs.getString('emergency_contacts') ?? '');
    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('ตั้งค่าเบอร์ติดต่อฉุกเฉิน'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            hintText: 'เช่น 0812345678,0899999999',
            border: OutlineInputBorder(),
          ),
          minLines: 1,
          maxLines: 3,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('ยกเลิก')),
          ElevatedButton(
            onPressed: () async {
              await prefs.setString('emergency_contacts', ctrl.text.trim());
              if (mounted) Navigator.pop(context);
            },
            child: const Text('บันทึก'),
          ),
        ],
      ),
    );
  }

  /// เลือกรูปภาพ -> copy ไป temp -> บันทึก message -> ส่งไฟล์ (หรือ syncNow ใน Demo)
  Future<void> _pickImage() async {
    final connection = context.read<ConnectionService>();
    final messageService = context.read<MessageService>();

    final x = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 80);
    if (x == null) return;

    // สำเนาไฟล์ไป temp เสมอ เพื่อได้ path ที่ส่งได้แน่นอน
    final tmp = await getTemporaryDirectory();
    final dest = p.join(tmp.path, 'img_${DateTime.now().millisecondsSinceEpoch}${p.extension(x.path)}');
    await x.saveTo(dest);

    final activeTid = context.read<MessageService>().activeThreadId ?? context.read<ConnectionService>().primaryThreadId;
    final targetTid = _broadcast ? null : activeTid;

    final m = Message(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      senderId: connection.primarySelfId ?? _userId,
      senderName: 'ฉัน',
      content: '',
      type: MessageType.media,
      timestamp: DateTime.now(),
      filePath: dest,
      mimeType: 'image/*',
      status: MessageStatus.pending,
    );
    messageService.addMessage(m, threadId: activeTid);
    await context.read<ConnectionService>().sendFile(File(dest), messageId: m.id, targetThreadId: targetTid);
  }

  /// เลือกวิดีโอ -> copy ไป temp -> บันทึก message -> ส่งไฟล์ (หรือ syncNow ใน Demo)
  Future<void> _pickVideo() async {
    final connection = context.read<ConnectionService>();
    final messageService = context.read<MessageService>();

    final x = await _picker.pickVideo(source: ImageSource.gallery, maxDuration: const Duration(minutes: 2));
    if (x == null) return;

    // สำเนาไฟล์ไป temp เสมอ
    final tmp = await getTemporaryDirectory();
    final dest = p.join(tmp.path, 'vid_${DateTime.now().millisecondsSinceEpoch}${p.extension(x.path)}');
    await x.saveTo(dest);

    final activeTid = context.read<MessageService>().activeThreadId ?? context.read<ConnectionService>().primaryThreadId;
    final targetTid = _broadcast ? null : activeTid;

    final m = Message(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      senderId: connection.primarySelfId ?? _userId,
      senderName: 'ฉัน',
      content: '',
      type: MessageType.media,
      timestamp: DateTime.now(),
      filePath: dest,
      mimeType: 'video/*',
      status: MessageStatus.pending,
    );
    messageService.addMessage(m, threadId: activeTid);
    await context.read<ConnectionService>().sendFile(File(dest), messageId: m.id, targetThreadId: targetTid);
  }

  /// อัดเสียง 5 วินาที:
  /// 1) ขอสิทธิ์ไมค์ -> เริ่มอัด -> รอครบเวลา -> หยุดอัดได้ไฟล์
  /// 2) สร้างข้อความ media -> addMessage -> ส่งไฟล์/หรือ syncNow
  Future<void> _recordAudio() async {
    final connection = context.read<ConnectionService>();
    final messageService = context.read<MessageService>();
    try {
      // API ใหม่ของ record v5
      if (await _recorder.hasPermission()) {
        final path = '${Directory.systemTemp.path}/sos_${DateTime.now().millisecondsSinceEpoch}.m4a';
        await _recorder.start(
          const RecordConfig(
            encoder: AudioEncoder.aacLc,
            bitRate: 128000,
            sampleRate: 44100,
          ),
          path: path,
        );

        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('เริ่มอัดเสียง 5 วินาที...')));

        await Future.delayed(const Duration(seconds: 5));
        final filePath = await _recorder.stop();
        if (filePath == null) return;

        final activeTid = context.read<MessageService>().activeThreadId ?? context.read<ConnectionService>().primaryThreadId;
        final targetTid = _broadcast ? null : activeTid;

        final m = Message(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          senderId: connection.primarySelfId ?? _userId,
          senderName: 'ฉัน',
          content: '',
          type: MessageType.media,
          timestamp: DateTime.now(),
          filePath: filePath,
          mimeType: 'audio/*',
          status: MessageStatus.pending,
        );
        messageService.addMessage(m, threadId: activeTid);
        await context.read<ConnectionService>().sendFile(File(filePath), messageId: m.id, targetThreadId: targetTid);
      } else {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('ไม่ได้อนุญาตไมโครโฟน')));
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('อัดเสียงล้มเหลว: $e')));
    }
  }

  // UI build:
  /// ส่วนหัว:
  /// - แสดงสถานะเชื่อมต่อ/โหมดเดโม
  /// - ปุ่มด่วน: ส่งตำแหน่ง, ส่ง SMS, สัญญาณเตือน, สลับ Demo
  /// รายการข้อความ:
  /// - กรองการ์ดสื่อว่าง
  /// ช่องพิมพ์:
  /// - กด Enter หรือปุ่มส่งเพื่อเรียก _sendMessage
  @override
  Widget build(BuildContext context) {
    /// โครงหลัก UI:
    /// - แถบสถานะการเชื่อมต่อ/ปุ่มด่วน
    /// - ตัวเลือก thread (ถ้ามีหลาย)
    /// - ปุ่มส่งสื่อ (รูป/วิดีโอ/เสียง)
    /// - รายการข้อความ (รองรับพรีวิวสื่อ/แผนที่ย่อ)
    /// - ช่องพิมพ์และปุ่มส่ง
    final conn = context.watch<ConnectionService>();
    final isConnected = conn.hasConnection;
    // เพิ่ม: ธงควบคุมการโต้ตอบ (ใช้แทนตัวแปรที่หายไป)
    final bool canInteract = isConnected;
    // เพิ่ม: สีตามโหมดกู้ภัย (น้ำเงินเมื่อกู้ภัย / แดงเมื่อ SOS)
    final Color modeColor = conn.rescueModePreferred ? Colors.blue : Colors.red;

    // สถานะปลายทาง/เธรดปัจจุบัน
    final currentThread = conn.primaryThreadId;
    final peerPresence = (currentThread == null) ? null : conn.presenceForThread(currentThread);
    final myPresence = conn.myPresence;

    // helper: ฟอร์แมตระยะทาง
    String _fmtMeters(double m) => m < 1000 ? '${m.toStringAsFixed(0)} ม.' : '${(m / 1000).toStringAsFixed(1)} กม.';

    // ชิปเล็ก (ย้ายขึ้นมาก่อน presenceChip เพื่อแก้ referenced_before_declaration)
    Widget _miniChip({required Color color, required IconData icon, required String label}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: color.withOpacity(0.12),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: color.withOpacity(0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 14),
            const SizedBox(width: 6),
            Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12)),
          ],
        ),
      );
    }

    // helper: ชิปสถานะ (ฉัน/ปลายทาง)
    Widget presenceChip(PresenceMode mode, {bool mine = false}) {
      switch (mode) {
        case PresenceMode.rescue:
          return _miniChip(
            color: Colors.blue,
            icon: Icons.volunteer_activism,
            label: mine ? 'ฉัน: กู้ภัย' : 'ปลายทาง: กู้ภัย',
          );
        case PresenceMode.sos:
          return _miniChip(
            color: Colors.red,
            icon: Icons.warning_amber_rounded,
            label: mine ? 'ฉัน: SOS' : 'ปลายทาง: SOS',
          );
        case PresenceMode.idle:
        default:
          return _miniChip(
            color: Colors.grey,
            icon: Icons.person_outline,
            label: mine ? 'ฉัน: ปกติ' : 'ปลายทาง: ปกติ',
          );
      }
    }

    // เนื้อหาหลักของหน้าแชท (เดิม return Column(...))
    final Widget content = Column(
      children: [
        // แถบสถานะการเชื่อมต่อ
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          color: Colors.grey.shade100,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  // แก้: ใช้สีตามโหมดเมื่อเชื่อมต่อ
                  Icon(
                    isConnected ? Icons.link : Icons.link_off,
                    color: isConnected ? modeColor : Colors.grey,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isConnected
                          ? 'เชื่อมต่อแล้ว (${conn.connectedCount} อุปกรณ์)'
                          : 'รอการเชื่อมต่ออุปกรณ์เพื่อเริ่มแชท',
                      style: TextStyle(
                        color: isConnected ? Colors.black87 : Colors.black54,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  IconButton.filled(
                    onPressed: canInteract ? _sendLocation : null,
                    icon: const Icon(Icons.location_on),
                    tooltip: 'ส่งตำแหน่ง',
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: canInteract ? _sendSMSAlert : null,
                    icon: const Icon(Icons.sms),
                    tooltip: 'ส่ง SMS ถึงเบอร์ติดต่อฉุกเฉิน',
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    onPressed: _toggleAlarm,
                    icon: Icon(_alarmOn ? Icons.volume_off : Icons.notification_important),
                    tooltip: _alarmOn ? 'หยุดสัญญาณเตือน' : 'เล่นสัญญาณเตือน',
                  ),
                ],
              ),
              // ปุ่มสลับ “เพิ่มเติม/ย่อ” เพื่อลดพื้นที่ส่วนหัวของแชท (เริ่มต้น: ย่อ)
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    onPressed: () => setState(() => _showMore = !_showMore),
                    icon: Icon(_showMore ? Icons.expand_less : Icons.expand_more),
                    label: Text(_showMore ? 'ย่อ' : 'เพิ่มเติม'),
                  ),
                ],
              ),
              // เนื้อหารายละเอียด (สวิตช์ broadcast / ข้อความอธิบาย / ชิปสถานะ/ระยะ/ดีเลย์)
              AnimatedCrossFade(
                duration: const Duration(milliseconds: 180),
                crossFadeState: _showMore ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                firstChild: const SizedBox.shrink(),
                // แสดงแค่ 1 ชิป: สถานะ Multi-hop + จำนวนเครื่องที่เข้าถึงได้ตอนนี้
                secondChild: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _miniChip(
                      color: conn.isRelayOn() ? Colors.green : Colors.grey,
                      icon: Icons.route,
                      label: 'Multi-hop: ${conn.isRelayOn() ? 'เปิด' : 'ปิด'}',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        // ถ้ามีหลาย thread ให้โชว์ dropdown เฉพาะตอน “แสดงเพิ่มเติม”
        if (_showMore)
          Builder(
            builder: (_) {
              final threads = context.watch<MessageService>().threadIds;
              final active = context.watch<MessageService>().activeThreadId;
              if (threads.length <= 1) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Row(
                  children: [
                    const Icon(Icons.forum, size: 16, color: Colors.black54),
                    const SizedBox(width: 8),
                    const Text('บทสนทนา: ', style: TextStyle(fontSize: 12, color: Colors.black54)),
                    const SizedBox(width: 8),
                    DropdownButton<String>(
                      value: active,
                      items: threads
                          .map((t) => DropdownMenuItem(value: t, child: Text(t, overflow: TextOverflow.ellipsis)))
                          .toList(),
                      onChanged: (tid) {
                        context.read<MessageService>().setActiveThread(tid);
                      },
                    ),
                  ],
                ),
              );
            },
          ),

        Expanded(
          child: isConnected
              ? RefreshIndicator(
                  onRefresh: () async {
                    final tid = context.read<MessageService>().activeThreadId ?? currentThread;
                    if (tid != null) {
                      await context.read<MessageService>().loadThread(tid); // โหลดซ้ำจาก Cloud
                    }
                  },
                  child: Consumer<MessageService>(
                    builder: (context, service, child) {
                      // กรอง: ซ่อน media ที่ไม่มีทั้ง path และ url เพื่อไม่ให้ขึ้นการ์ดเปล่า
                      final raw = service.messages;
                      final list = raw.where((m) {
                        if (m.type != MessageType.media) return true;
                        final hasPath = (m.filePath?.isNotEmpty ?? false);
                        final hasUrl = (m.fileUrl?.isNotEmpty ?? false);
                        return hasPath || hasUrl;
                      }).toList();

                      if (list.isEmpty) {
                        return const Center(
                          child: Text(
                            'ยังไม่มีข้อความ\nเริ่มแชทได้เลย',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey),
                          ),
                        );
                      }
                      return ListView.builder(
                        reverse: true,
                        itemCount: list.length,
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemBuilder: (context, index) {
                          final message = list[list.length - 1 - index];
                          return _MessageBubble(message: message);
                        },
                      );
                    },
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () async {
                    // ยังไม่เชื่อมต่อ: พยายามรีเฟรช Nearby แบบเบาๆ (ถ้าต้องการ)
                    await context.read<ConnectionService>().refreshNearby();
                  },
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: const [
                      SizedBox(height: 80),
                      Center(child: Text('รอการเชื่อมต่อ', style: TextStyle(color: Colors.grey))),
                      SizedBox(height: 80),
                    ],
                  ),
                ),
        ),

        // ช่องพิมพ์ข้อความ + ไอคอนสื่อ (สไตล์ Messenger/IG)
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: Colors.white,
            boxShadow: [
              BoxShadow(
                color: Colors.grey.shade300,
                blurRadius: 4,
                offset: const Offset(0, -2),
              ),
            ],
          ),
          child: Row(
            children: [
              // สื่อ: รูป/วิดีโอ/เสียง
              IconButton.filledTonal(
                onPressed: canInteract ? _pickImage : null,
                tooltip: 'รูปภาพ',
                icon: const Icon(Icons.image),
                style: IconButton.styleFrom(
                  minimumSize: const Size(40, 40),
                  padding: const EdgeInsets.all(8),
                ),
              ),
              const SizedBox(width: 4),
              IconButton.filledTonal(
                onPressed: canInteract ? _pickVideo : null,
                tooltip: 'วิดีโอ',
                icon: const Icon(Icons.videocam),
                style: IconButton.styleFrom(
                  minimumSize: const Size(40, 40),
                  padding: const EdgeInsets.all(8),
                ),
              ),
              const SizedBox(width: 4),
              IconButton.filledTonal(
                onPressed: canInteract ? _recordAudio : null,
                tooltip: 'เสียง',
                icon: const Icon(Icons.mic),
                style: IconButton.styleFrom(
                  minimumSize: const Size(40, 40),
                  padding: const EdgeInsets.all(8),
                ),
              ),
              const SizedBox(width: 8),

              // ช่องพิมพ์
              Expanded(
                child: TextField(
                  controller: _messageController,
                  focusNode: _inputFocus,
                  enabled: canInteract,
                  decoration: const InputDecoration(
                    hintText: 'พิมพ์ข้อความ...',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  ),
                  onSubmitted: (_) => _sendMessage(),
                ),
              ),
              const SizedBox(width: 8),

              // ส่งข้อความ
              IconButton(
                onPressed: canInteract ? _sendMessage : null,
                icon: const Icon(Icons.send),
                color: Colors.blue,
              ),
            ],
          ),
        ),
      ],
    );

    // ถ้าเป็นแท็บใน HomeScreen ให้คืน content ตรงๆ
    if (widget.embedded) {
      return content;
    }

    // ถ้าเปิดเป็นหน้าเดี่ยว (ถูก push มาจาก DevicesScreen) ให้มี Scaffold ครอบ
    return Scaffold(
      appBar: AppBar(
        title: const Text('แชท'),
        backgroundColor: Colors.red,        // พื้นหลังแถบหัว: สีแดง (สื่อถึงเหตุฉุกเฉิน ให้สังเกตง่าย)
        foregroundColor: Colors.white,      // สีตัวหนังสือ/ไอคอนบนแถบหัว: สีขาว (ตัดกับพื้นหลังให้อ่านง่าย)
      ),
      resizeToAvoidBottomInset: true,
      body: SafeArea(child: content),
    );
  }
}

/// ฟองข้อความ 1 รายการ:
/// - แสดงเนื้อหา + เวลา + สถานะ (pending/sent/synced)
/// - ถ้าเป็น location โชว์พรีวิวแผนที่ย่อเด่นชัด
class _MessageBubble extends StatelessWidget {
  final Message message;

  const _MessageBubble({required this.message});

  Future<void> _openMedia(BuildContext context) async {
    final path = message.filePath;
    final url = message.fileUrl;
    Uri? uri;
    if (path != null && path.isNotEmpty) {
      if (path.startsWith('content://') || path.startsWith('file://')) {
        uri = Uri.parse(path);
      } else {
        uri = Uri.file(path);
      }
    } else if (url != null && url.isNotEmpty) {
      uri = Uri.parse(url);
    }
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('ไม่พบไฟล์สื่อ')));
    }
  }

  @override
  Widget build(BuildContext context) {
    // แก้: ใช้ชุด selfIds เพื่อระบุ “ฝั่งฉัน” ให้ถูกต้องทั้งก่อน/หลังได้ myDeviceId
    final selfIds = context.read<ConnectionService>().selfIds;
    final isMe = selfIds.contains(message.senderId);
    final isLocation = message.type == MessageType.location; // เพิ่ม: ตรวจชนิดตำแหน่ง
    final bgColor = message.type == MessageType.sos
        ? Colors.red.shade100
        : (isLocation
            ? Colors.teal.shade50
            : (isMe ? Colors.blue.shade100 : Colors.grey.shade200)); // แก้: โทนสีตำแหน่ง

    // helper แสดงสถานะเป็นข้อความสั้น
    String _statusLabel() {
      final st = message.status ?? MessageStatus.synced;
      switch (st) {
        case MessageStatus.pending:
          return 'ค้างส่ง';
        case MessageStatus.sent:
          return 'ส่งแล้ว';
        case MessageStatus.synced:
          return 'ซิงก์แล้ว';
      }
    }

    Color _statusColor() {
      final st = message.status ?? MessageStatus.synced;
      switch (st) {
        case MessageStatus.pending:
          return Colors.orange;
        case MessageStatus.sent:
          return Colors.blue;
        case MessageStatus.synced:
          return Colors.green;
      }
    }

    Widget buildMedia() {
      // ถ้าไม่มีทั้ง path และ url ไม่ต้องเรนเดอร์อะไรเลย (กันการ์ดเปล่า)
      final hasPath = (message.filePath?.isNotEmpty ?? false);
      final hasUrl = (message.fileUrl?.isNotEmpty ?? false);
      if (!hasPath && !hasUrl) {
        return const SizedBox.shrink();
      }

      final isImage = (message.mimeType ?? '').startsWith('image/');
      final isVideo = (message.mimeType ?? '').startsWith('video/');
      final radius = BorderRadius.circular(12);

      if (isImage) {
        ImageProvider? provider;
        final path = message.filePath;
        if (path != null && path.isNotEmpty && (path.startsWith('/') || path.startsWith('file://'))) {
          provider = FileImage(File(path.startsWith('file://') ? Uri.parse(path).toFilePath() : path));
        } else if ((message.fileUrl ?? '').isNotEmpty) {
          provider = NetworkImage(message.fileUrl!);
        }

        if (provider != null) {
          return ClipRRect(
            borderRadius: radius,
            child: AspectRatio(
              aspectRatio: 4 / 3,
              child: InkWell(
                onTap: () => _openMedia(context),
                child: Image(image: provider, fit: BoxFit.cover),
              ),
            ),
          );
        }
        // ถ้ามีไฟล์แต่พรีวิวไม่ได้ ให้คงปุ่มเปิดด้วยแอปภายนอกแบบเรียบง่าย
        return _MediaPlaceholder(
          icon: Icons.image,
          label: 'รูปภาพ',
          onTap: () => _openMedia(context),
        );
      }

      if (isVideo) {
        return ClipRRect(
          borderRadius: radius,
          child: _VideoBubble(path: message.filePath, url: message.fileUrl),
        );
      }

      // ชนิดอื่น (เสียง/ไฟล์) แสดงเฉพาะเมื่อมี path/url เท่านั้น (ผ่านการกรองด้านบนแล้ว)
      return _MediaPlaceholder(
        icon: Icons.audiotrack,
        label: 'เสียง/ไฟล์',
        onTap: () => _openMedia(context),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Align(
        alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
        child: InkWell(
          onTap: () {
            if (message.latitude != null && message.longitude != null) {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => LocationMapScreen(
                    lat: message.latitude!,
                    lon: message.longitude!,
                    title: message.content,
                  ),
                ),
              );
            }
          },
          borderRadius: BorderRadius.circular(12),
          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.7,
            ),
            padding: message.type == MessageType.media ? const EdgeInsets.all(4) : const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: message.type == MessageType.media ? Colors.transparent : bgColor,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(12),
                topRight: const Radius.circular(12),
                bottomLeft: Radius.circular(isMe ? 12 : 2),
                bottomRight: Radius.circular(isMe ? 2 : 12),
              ),
              boxShadow: message.type == MessageType.media
                  ? []
                  : [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.04),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
              border: message.type == MessageType.sos
                  ? Border.all(color: Colors.red.shade300, width: 1)
                  : (isLocation
                      ? Border.all(color: Colors.teal.shade300, width: 1) // แก้: กรอบตำแหน่ง
                      : Border.all(color: Colors.black12, width: 0.5)),
            ),
            child: message.type == MessageType.media
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      buildMedia(),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            DateFormat('HH:mm').format(message.timestamp),
                            style: const TextStyle(fontSize: 10, color: Colors.black54),
                          ),
                          if (isMe) ...[
                            const SizedBox(width: 8),
                            Icon(Icons.circle, size: 8, color: _statusColor()),
                            const SizedBox(width: 4),
                            Text(
                              _statusLabel(),
                              style: TextStyle(fontSize: 10, color: _statusColor()),
                            ),
                          ],
                        ],
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (message.type == MessageType.sos)
                        const Icon(Icons.warning, color: Colors.red, size: 20),

                      // หัวเรื่อง/คำอธิบาย
                      Text(
                        message.content,
                        style: TextStyle(
                          fontWeight: (message.type == MessageType.sos || isLocation)
                              ? FontWeight.bold
                              : FontWeight.normal,
                        ),
                      ),

                      // พรีวิวแผนที่เด่นสำหรับข้อความตำแหน่ง
                      if (isLocation && message.latitude != null && message.longitude != null) ...[
                        const SizedBox(height: 8),
                        _LocationPreview(
                          lat: message.latitude!,
                          lon: message.longitude!,
                          title: message.content,
                        ),
                      ],

                      // ...ลบแถว "เปิดแผนที่" เดิม...
                      // ...existing time/status row...
                      const SizedBox(height: 4),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            DateFormat('HH:mm').format(message.timestamp),
                            style: const TextStyle(fontSize: 10, color: Colors.black54),
                          ),
                          if (isMe) ...[
                            const SizedBox(width: 8),
                            Icon(Icons.circle, size: 8, color: _statusColor()),
                            const SizedBox(width: 4),
                            Text(
                              _statusLabel(),
                              style: TextStyle(fontSize: 10, color: _statusColor()),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

// วิดีโอเล่นในแชท (รองรับไฟล์ในเครื่อง/URL)
class _VideoBubble extends StatefulWidget {
  final String? path;
  final String? url;
  const _VideoBubble({required this.path, required this.url});

  @override
  State<_VideoBubble> createState() => _VideoBubbleState();
}

class _VideoBubbleState extends State<_VideoBubble> {
  VideoPlayerController? _ctrl;
  bool _ready = false;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final p = widget.path;
      if (p != null && p.isNotEmpty) {
        final filePath = p.startsWith('file://') ? Uri.parse(p).toFilePath() : p;
        _ctrl = VideoPlayerController.file(File(filePath));
      } else if ((widget.url ?? '').isNotEmpty) {
        _ctrl = VideoPlayerController.networkUrl(Uri.parse(widget.url!));
      }

      if (_ctrl == null) {
        setState(() => _error = true);
        return;
      }

      await _ctrl!.initialize();
      _ctrl!.setVolume(1.0);
      setState(() => _ready = true);
    } catch (_) {
      setState(() => _error = true);
    }
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  void _toggle() {
    if (_ctrl == null) return;
    if (_ctrl!.value.isPlaying) {
      _ctrl!.pause();
    } else {
      _ctrl!.play();
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (_error) {
      return _MediaPlaceholder(
        icon: Icons.play_circle_fill,
        label: 'วิดีโอ',
        onTap: () {}, // ไม่ทำอะไรเมื่อ error
      );
    }

    if (!_ready) {
      return AspectRatio(
        aspectRatio: 16 / 9,
        child: Container(
          color: Colors.black12,
          child: const Center(
            child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2)),
          ),
        ),
      );
    }

    final aspect = _ctrl!.value.aspectRatio == 0 ? 16 / 9 : _ctrl!.value.aspectRatio;
    final playing = _ctrl!.value.isPlaying;

    return AspectRatio(
      aspectRatio: aspect,
      child: Stack(
        fit: StackFit.expand,
        children: [
          VideoPlayer(_ctrl!),
          Positioned.fill(
            child: Material(
              color: Colors.transparent,
              child: InkWell(onTap: _toggle),
            ),
          ),
          // ปุ่มเล่น/หยุดตรงกลาง
          if (!playing)
            Center(
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.black45,
                  shape: BoxShape.circle,
                ),
                child: IconButton(
                  icon: const Icon(Icons.play_arrow, color: Colors.white),
                  onPressed: _toggle,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Placeholder สำหรับสื่อที่พรีวิวไม่ได้ (กดเปิดด้วยแอปภายนอก)
class _MediaPlaceholder extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _MediaPlaceholder({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 4 / 3,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            color: Colors.black12,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 48, color: Colors.black54),
                const SizedBox(height: 6),
                Text(label, style: const TextStyle(color: Colors.black54)),
              ],
            ),
          ),
        ),
      ),
    ); // ปิดวิดเจ็ต AspectRatio ให้ถูกต้อง
  } // ปิดเมธอด build()
} // ปิดคลาส _MediaPlaceholder

/// พรีวิวแผนที่ย่อในฟองข้อความตำแหน่ง (กดเพื่อเปิดแผนที่เต็ม)
class _LocationPreview extends StatelessWidget {
  final double lat;
  final double lon;
  final String? title;
  const _LocationPreview({required this.lat, required this.lon, this.title});

  @override
  Widget build(BuildContext context) {
    final center = LatLng(lat, lon);
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Stack(
        children: [
          SizedBox(
            height: 160,
            width: MediaQuery.of(context).size.width * 0.7 - 8, // ให้พอดีกับ maxWidth ของฟอง
            child: FlutterMap(
              options: MapOptions(
                initialCenter: center,
                initialZoom: 15,
                interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.none, // ปิด gesture ในพรีวิว
                ),
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'off_grid_sos',
                ),
                MarkerLayer(
                  markers: [
                    Marker(
                      point: center,
                      width: 40,
                      height: 40,
                      child: const Icon(Icons.location_on, color: Colors.red, size: 36),
                    ),
                  ],
                ),
              ],
            ),
          ),
          // ป้ายหัวมุม
          Positioned(
            top: 8,
            left: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.black.withOpacity(0.55),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                children: const [
                  Icon(Icons.map, size: 14, color: Colors.white),
                  SizedBox(width: 6),
                  Text('ตำแหน่งที่แชร์', style: TextStyle(color: Colors.white, fontSize: 12)),
                ],
              ),
            ),
          ),
          // ปุ่มเปิดแผนที่
          Positioned(
            bottom: 8,
            right: 8,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.teal,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => LocationMapScreen(
                      lat: lat,
                      lon: lon,
                      title: title,
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.open_in_new, size: 16),
              label: const Text('เปิดแผนที่', style: TextStyle(fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }
}