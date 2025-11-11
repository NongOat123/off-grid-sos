import 'dart:convert'; // เข้ารหัส/ถอดรหัสคิวซิงก์เป็น JSON
import 'dart:async'; // ใช้ StreamSubscription/Timer สำหรับเฝ้าสถานะและ backoff
import 'package:flutter/foundation.dart'; // ChangeNotifier + debugPrint
import 'package:geolocator/geolocator.dart'; // อ่านตำแหน่ง/ขอสิทธิ์ GPS
import '../models/message.dart'; // โครงสร้างข้อมูลข้อความ (Message/Enum)
import 'package:cloud_firestore/cloud_firestore.dart'; // เก็บข้อความขึ้น Cloud Firestore
import 'package:connectivity_plus/connectivity_plus.dart'; // ตรวจสถานะเครือข่าย (ออนไลน์/ออฟไลน์)
import 'package:firebase_auth/firebase_auth.dart'; // อ่าน uid ผู้ใช้ปัจจุบันสำหรับ path ข้อมูล
import 'dart:io'; // จัดการไฟล์แนบ (อ่าน/อัปโหลด)
import 'package:supabase_flutter/supabase_flutter.dart'; // ลูกค้า Supabase (อัปโหลดไฟล์ไป Storage)
import 'package:shared_preferences/shared_preferences.dart'; // เก็บคิวงานค้างลงเครื่องให้รอดจากการปิดแอป
import 'package:hive_flutter/hive_flutter.dart'; // ฐานข้อมูลในเครื่องแบบเบาๆ (แคชบทสนทนา)
import 'dart:math' as math; // สุ่ม jitter สำหรับ exponential backoff
import 'package:mime/mime.dart'; // เดา MIME type จากไฟล์/ส่วนหัวไฟล์
import 'package:flutter_dotenv/flutter_dotenv.dart'; // โหลดค่า config จาก .env (เช่น ชื่อบัคเก็ต)
import 'package:storage_client/src/types.dart' show StorageException; // จับ error เฉพาะของ Supabase Storage (เช่น 403 RLS)

/// Service จัดการข้อความแบบ local-first + offline queue
/// - โครงสร้างหลายบทสนทนา (thread) เช่น ต่ออุปกรณ์หลายเครื่อง
/// - บันทึกข้อความลง local ทันที -> เข้าคิวดันขึ้น Cloud
/// - ถ้ามีไฟล์แนบ: อัปโหลดไป Supabase Storage แล้วเขียน fileUrl ไว้ใน Firestore
class MessageService extends ChangeNotifier {
  /// แผนที่: threadId -> รายการข้อความ
  final Map<String, List<Message>> _threads = {}; // threadId -> messages
  String? _activeThreadId; // thread ปัจจุบันบนหน้าจอ

  /// รายการข้อความของ thread ปัจจุบัน (อ่านอย่างเดียว)
  List<Message> get messages => _activeThreadId == null ? const [] : (_threads[_activeThreadId] ?? const []);
  String? get activeThreadId => _activeThreadId;

  /// thread ทั้งหมด (ใช้โชว์ dropdown สลับบทสนทนา)
  List<String> get threadIds => _threads.keys.toList(growable: false);

  bool _inited = false;

  // คิวซิงก์ออฟไลน์: เก็บ payload ข้อความรอส่งขึ้น Cloud (persist ด้วย SharedPreferences)
  final List<_PendingItem> _queue = [];

  // ตัวช่วย listen สถานะเน็ต/Firestore และตั้ง backoff เวลา error
  StreamSubscription<dynamic>? _connSub;
  Box<dynamic>? _box; // Hive box สำหรับ local-first
  // เพิ่ม: ฟัง snapshot ต่อ thread + ตัวจัดการ backoff
  StreamSubscription<dynamic>? _threadSub;
  Timer? _retryTimer;
  bool _syncRunning = false;
  int _retryAttempt = 0;
  static const String _boxName = 'og_messages';
  String _keyThread(String threadId) => 't:$threadId';

  /// เลือกบัคเก็ต Supabase สำหรับเก็บไฟล์ (ค่าเริ่มต้น 'media')
  final String _sbBucket = (() {
    final byDefine = const String.fromEnvironment('SUPABASE_BUCKET', defaultValue: '');
    if (byDefine.isNotEmpty) return byDefine;
    return dotenv.env['SUPABASE_BUCKET'] ?? 'media';
  })();

  /// เตรียมใช้งาน:
  /// 1) เปิด Hive ไว้เก็บแชทในเครื่อง (เปิดแอปมาให้เห็นทันที)
  /// 2) โหลดคิวงานค้างจาก SharedPreferences (กันข้อมูลหายเวลาแอปปิด)
  /// 3) Subscribe สถานะเน็ต (พอมีเน็ตให้ลองซิงก์เอง)
  Future<void> ensureInitialized() async {
    if (_inited) return;
    _inited = true;

    // เปิด Hive สำหรับ local-first
    await Hive.initFlutter();
    _box ??= await Hive.openBox<dynamic>(_boxName);

    await _restoreQueue();
    // ตามดูการเปลี่ยนแปลงเน็ต -> retry คิว
    _connSub = Connectivity().onConnectivityChanged.listen((_) {
      _trySyncNow();
    });
    // พยายามซิงก์ทันทีรอบแรก
    _trySyncNow();
  }

  @override
  void dispose() {
    // ปิด stream/timer ป้องกัน memory leak
    _connSub?.cancel();
    _threadSub?.cancel();      // เพิ่ม
    _retryTimer?.cancel();     // เพิ่ม
    super.dispose();
  }

  /// โหลด thread จาก Hive -> อัปเดต UI ทันที (แสดงแม้ออฟไลน์)
  Future<void> _loadLocalThread(String threadId) async {
    if (_box == null) return;
    final raw = _box!.get(_keyThread(threadId));
    if (raw is List) {
      try {
        final msgs = raw
            .whereType<Map>()
            .map((e) => Message.fromJson(Map<String, dynamic>.from(e)))
            .toList()
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
        _threads[threadId] = msgs;
        _activeThreadId ??= threadId;
        notifyListeners();
      } catch (e) {
        debugPrint('อ่านข้อมูลแชทในเครื่องผิดพลาด: $e');
      }
    }
  }

  /// บันทึกทั้ง thread ลง Hive (ช่วยเปิดแอปครั้งต่อไปได้เร็ว/ออฟไลน์ได้)
  Future<void> _saveLocalThread(String threadId, List<Message> list) async {
    if (_box == null) return;
    final json = list.map((m) => m.toJson()).toList();
    await _box!.put(_keyThread(threadId), json);
  }

  /// upsert 1 ข้อความลง Hive (แก้ไข/เพิ่มใหม่) + sort ตามเวลา
  Future<void> _upsertLocalMessage(String threadId, Message m) async {
    if (_box == null) return;
    final raw = _box!.get(_keyThread(threadId));
    List<Map<String, dynamic>> list = [];
    if (raw is List) {
      list = raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    }
    final idx = list.indexWhere((e) => e['id'] == m.id);
    final json = m.toJson();
    if (idx >= 0) {
      list[idx] = json;
    } else {
      list.add(json);
    }
    // sort asc by timestamp
    list.sort((a, b) => DateTime.parse(a['timestamp']).compareTo(DateTime.parse(b['timestamp'])));
    await _box!.put(_keyThread(threadId), list);
  }

  /// สลับ thread ปัจจุบัน:
  /// - ยกเลิก snapshot เดิม -> โหลด local -> โหลด Cloud -> subscribe สด
  Future<void> setActiveThread(String? threadId) async {
    if (_activeThreadId == threadId) return;
    _activeThreadId = threadId;

    // เปลี่ยน thread: ยกเลิก snapshot เดิม แล้ว subscribe ใหม่
    _threadSub?.cancel();
    if (threadId != null) {
      // โหลดจาก local ก่อน (แสดงทันที)
      await _loadLocalThread(threadId);
      // จากนั้นค่อยพยายามโหลดจาก Cloud แล้ว merge
      await loadThread(threadId);
      _subscribeThread(threadId); // เพิ่ม: ฟังอัปเดตสดจาก Firestore
    } else {
      notifyListeners();
    }
  }

  /// subscribe อัปเดตสดของ Firestore -> merge กับ local แล้วบันทึก Hive
  void _subscribeThread(String threadId) {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final query = FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('threads')
        .doc(threadId)
        .collection('messages')
        .orderBy('timestamp');

    _threadSub = query.snapshots().listen((snap) async {
      try {
        final cloud = <Message>[];
        for (final d in snap.docs) {
          final data = d.data();
          cloud.add(Message.fromJson(Map<String, dynamic>.from(data)));
        }
        // merge cloud -> local
        final local = _threads[threadId] ?? [];
        final map = {for (final m in local) m.id: m};
        for (final m in cloud) {
          map[m.id] = m;
        }
        final merged = map.values.toList()
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
        _threads[threadId] = merged;
        notifyListeners();
        await _saveLocalThread(threadId, merged);
      } catch (e) {
        debugPrint('อัปเดตสดของ thread ล้มเหลว: $e');
      }
    });
  }

  /// โหลดทั้ง thread จาก Cloud 1 ครั้ง -> merge -> save local
  Future<void> loadThread(String threadId) async {
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;
      final snap = await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .collection('threads')
          .doc(threadId)
          .collection('messages')
          .orderBy('timestamp') // ISO string sortable
          .get();

      final cloud = <Message>[];
      for (final d in snap.docs) {
        final data = d.data();
        try {
          cloud.add(Message.fromJson(data));
        } catch (_) {}
      }

      // merge กับ local ตาม id (cloud ทับ field เดิม, เช่น fileUrl/status)
      final local = _threads[threadId] ?? [];
      final map = {for (final m in local) m.id: m};
      for (final m in cloud) {
        map[m.id] = m;
      }
      final merged = map.values.toList()
        ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

      _threads[threadId] = merged;
      _activeThreadId ??= threadId;
      notifyListeners();

      // บันทึกลง local
      await _saveLocalThread(threadId, merged);
    } catch (e) {
      debugPrint('โหลดบทสนทนาจากคลาวด์ผิดพลาด: $e');
    }
  }

  /// เพิ่มข้อความใหม่ลง UI/Local -> เข้าคิวซิงก์ -> เริ่มพยายามซิงก์ทันที
  /// ขั้นตอน:
  /// - (A) สร้างรายการในหน่วยความจำและแจ้ง UI ให้แสดงก่อน (ประสบการณ์ลื่น)
  /// - (B) เข้าคิวสำหรับซิงก์ขึ้น Cloud (บันทึกคิวลงเครื่องเผื่อปิดแอป)
  /// - (C) สั่งเริ่มซิงก์ทันทีถ้าเงื่อนไขพร้อม
  void addMessage(Message message, {String? threadId}) {
    final tid = threadId ?? message.peerId ?? message.senderId;
    // ถ้าไม่มีสถานะ ให้เริ่มที่ pending
    final base = (message.status == null) ? message.copyWith(status: MessageStatus.pending) : message;
    final m = base.peerId == null ? base.copyWith(peerId: tid) : base;

    final list = _threads.putIfAbsent(tid, () => []);
    list.add(m);
    if (_activeThreadId == null) _activeThreadId = tid;
    notifyListeners();

    // เข้าคิว/บันทึก local
    _enqueueForSync(m, tid);
    _upsertLocalMessage(tid, m);
    _trySyncNow();
  }

  /// เข้าคิว: เก็บ payload + threadId
  /// - จุดนี้คือ “ก่อนบันทึกขึ้น Cloud” เราจะเอา JSON ไปต่อคิวไว้ก่อน
  /// - จากนั้น _persistQueue() = “กำลังบันทึกคิวลงเครื่อง”
  void _enqueueForSync(Message m, String threadId) {
    _queue.add(
      _PendingItem(
        threadId: threadId,
        json: m.copyWith(peerId: threadId).toJson(),
      ),
    );
    _persistQueue();
  }

  /// persist คิวซิงก์ลง SharedPreferences
  /// - ใช้เป็น “สมุดจดงานค้าง” เผื่อแอปปิด/เครื่องดับ
  Future<void> _persistQueue() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final data = _queue.map((e) => e.toJson()).toList();
      await prefs.setString('msg_sync_queue', jsonEncode(data));
    } catch (e) {
      debugPrint('บันทึกคิวซิงก์ลงเครื่องผิดพลาด: $e');
    }
  }

  /// กู้คืนคิวซิงก์
  /// - ตอนเปิดแอปใหม่ “โหลดงานค้างทั้งหมด” กลับมาในหน่วยความจำ
  Future<void> _restoreQueue() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('msg_sync_queue');
      if (raw == null || raw.isEmpty) return;
      final list = (jsonDecode(raw) as List).cast<Map>().toList();
      _queue
        ..clear()
        ..addAll(list.map((e) => _PendingItem.fromJson(Map<String, dynamic>.from(e))));
    } catch (e) {
      debugPrint('ดึงคิวซิงก์จากเครื่องผิดพลาด: $e');
    }
  }

  /// ทำเครื่องหมาย “ส่งแล้ว” ใน local (ช่องทาง Nearby)
  void markSent(String threadId, String messageId) {
    _setLocalStatus(threadId, messageId, MessageStatus.sent);
  }

  /// แก้สถานะในแคช + บันทึก Hive + แจ้ง UI
  void _setLocalStatus(String threadId, String messageId, MessageStatus status) {
    final list = _threads[threadId];
    if (list == null) return;
    final i = list.indexWhere((e) => e.id == messageId);
    if (i < 0) return;
    final updated = list[i].copyWith(status: status);
    list[i] = updated;
    notifyListeners();
    // persist สถานะใหม่
    _upsertLocalMessage(threadId, updated);
  }

  /// ข้อผิดพลาดล่าสุดของการซิงก์ (แสดงบน UI ได้), จำนวนคิวที่รอโพสต์
  String? _lastSyncError;
  String? get lastSyncError => _lastSyncError;
  int get pendingQueue => _queue.length;

  /// ให้ UI กด “ซิงก์ตอนนี้” บังคับดันคิวขึ้น Cloud
  Future<void> syncNow() async {
    await _trySyncNow();
  }

  /// ดันคิวขึ้น Cloud:
  /// 1) ตรวจเน็ต (ถ้าไม่มี -> ตั้งเวลา retry)
  /// 2) ล็อกกันซิงก์ซ้อน (_syncRunning)
  /// 3) ขณะ “กำลังบันทึกขึ้น Cloud” วนหยิบงานคิวทีละตัว
  /// 4) สำเร็จ -> ลบออกจากคิวแล้ว “อัปเดตคิวลงเครื่อง”
  /// 5) ล้มเหลว -> เก็บ error ล่าสุด + ตั้ง backoff แล้วหยุดรอบนี้
  Future<void> _trySyncNow() async {
    // ถ้าไม่มีเน็ตเลย: ตั้ง retry แล้วหยุด
    final conn = await Connectivity().checkConnectivity();
    if (conn == ConnectivityResult.none) {
      _scheduleRetry();
      return;
    }
    if (_syncRunning) return; // กันซิงก์ซ้อน
    _syncRunning = true;

    try {
      // drain คิวแบบเป็นลำดับ พร้อม reset attempt เมื่อสำเร็จ
      while (_queue.isNotEmpty) {
        final item = _queue.first;
        try {
          final msg = Message.fromJson(item.json);
          await _syncToCloud(msg, item.threadId);
          _queue.removeAt(0);
          await _persistQueue();
          _retryAttempt = 0; // สำเร็จ -> รีเซ็ต backoff
          _lastSyncError = null; // สำเร็จ เคลียร์ error
        } catch (e) {
          debugPrint('ซิงก์ไม่สำเร็จ จะลองใหม่ภายหลัง: $e');
          _lastSyncError = e.toString(); // เก็บ error ล่าสุด
          _scheduleRetry();
          break; // หยุดรอบนี้ แล้วค่อย retry
        }
      }

      if (_queue.isEmpty) {
        _retryAttempt = 0;
        _retryTimer?.cancel();
      }
    } finally {
      _syncRunning = false;
    }
  }

  /// สูตร backoff:
  /// - เพิ่มเวลารอแบบยกกำลัง + สุ่ม jitter นิดหน่อยเพื่อไม่ชนกัน
  void _scheduleRetry() {
    // base = 2s, max = 60s, clamp attempt <= 5
    const baseMs = 2000;
    const maxMs = 60000;
    final exp = baseMs * (1 << (_retryAttempt.clamp(0, 5)));
    int delay = exp > maxMs ? maxMs : exp;
    // jitter ±20%
    final jitter = (delay * 0.2).toInt();
    final r = math.Random();
    delay = delay - jitter + r.nextInt(jitter * 2 + 1);

    _retryAttempt++;
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(milliseconds: delay), () {
      _trySyncNow();
    });
  }

  /// ดันข้อความ 1 รายการขึ้น Cloud:
  /// ขั้นตอนละเอียด:
  /// - (1) ตรวจเน็ตอีกครั้งกันกรณีเน็ตหลุดระหว่างทาง
  /// - (2) เตรียม uid และแผนที่ข้อมูล (map)
  /// - (3) ถ้ามีไฟล์แนบ:
  ///       3.1 ตรวจ MIME ให้ตรงประเภท
  ///       3.2 อัปโหลดไฟล์ขึ้น Supabase Storage (สถานะ: “กำลังบันทึกไฟล์”)
  ///       3.3 ได้ URL สาธารณะ -> ใส่ลง map เพื่อให้ Firestore อ้างอิงได้
  /// - (4) ตั้งสถานะข้อความเป็น synced ใน payload
  /// - (5) เขียนเอกสารลง Firestore (สถานะ: “กำลังบันทึกข้อความ”)
  /// - (6) สำเร็จ -> อัปเดตสถานะใน local เป็น synced
  /// หมายเหตุ: ถ้าโดน RLS 403 จะขึ้นข้อความ supabase-403 เพื่อง่ายต่อการแก้ policy
  Future<void> _syncToCloud(Message m, String threadId) async {
    try {
      final conn = await Connectivity().checkConnectivity();
      if (conn == ConnectivityResult.none) throw 'offline';

      final uid = FirebaseAuth.instance.currentUser?.uid ?? 'guest';
      final map = m.copyWith(peerId: threadId).toJson();

      // อัปโหลดไฟล์เฉพาะที่ Supabase เท่านั้น
      if (m.filePath != null) {
        final file = File(m.filePath!);
        final fileName = '${DateTime.now().millisecondsSinceEpoch}_${file.uri.pathSegments.last}';
        final ct = await _detectContentType(m, file); // แก้: ตรวจ MIME แบบฉลาดขึ้น
        try {
          final supabase = Supabase.instance.client; // ถ้าไม่ init จะ throw
          final path = 'uploads/$uid/$threadId/$fileName';
          await supabase.storage.from(_sbBucket).upload(
            path,
            file,
            fileOptions: FileOptions(
              upsert: true,
              contentType: ct, // ถ้า null จะไม่ส่ง header นี้ (เลี่ยง octet-stream)
            ),
          );
          final url = supabase.storage.from(_sbBucket).getPublicUrl(path);
          map['storageProvider'] = 'supabase';
          map['fileUrl'] = url;
        } on StorageException catch (e) {
          // ชี้เป้าชัดว่าโดน RLS 403 ของ Storage
          _lastSyncError = e.statusCode == 403
              ? 'supabase-403: storage RLS blocked insert (bucket=$_sbBucket, path=uploads/$uid/$threadId/...)'
              : 'supabase-upload-failed: ${e.message ?? e.toString()}';
          rethrow;
        } catch (e) {
          _lastSyncError = 'supabase-upload-failed: $e';
          rethrow;
        }
      }

      // เขียนสถานะขึ้นคลาวด์เป็น synced
      map['status'] = MessageStatus.synced.toString();

      await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .collection('threads')
          .doc(threadId)
          .collection('messages')
          .doc(m.id)
          .set(map, SetOptions(merge: true));

      _setLocalStatus(threadId, m.id, MessageStatus.synced);
      _lastSyncError = null;
    } catch (e) {
      _lastSyncError = e.toString();
      rethrow;
    }
  }

  /// ตรวจ MIME แบบจริงจัง (headerBytes/จาก message/ext) หาไม่ได้ให้ไม่ส่ง contentType
  Future<String?> _detectContentType(Message m, File file) async {
    // 1) ลองอ่านจาก headerBytes + path
    try {
      final header = await file.openRead(0, 20).first;
      final mt = lookupMimeType(file.path, headerBytes: header);
      if (mt != null && mt.contains('/')) return mt;
    } catch (_) {}

    // 2) ถ้ามี mimeType ใน message และไม่ใช่ wildcard (*)
    final fromMsg = m.mimeType;
    if (fromMsg != null && fromMsg.contains('/') && !fromMsg.endsWith('/*')) {
      return fromMsg;
    }

    // 3) ตกผลึกจากนามสกุลไฟล์
    final ext = file.path.split('.').last.toLowerCase();
    switch (ext) {
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'gif':
        return 'image/gif';
      case 'webp':
        return 'image/webp';
      case 'mp4':
        return 'video/mp4';
      case 'mov':
        return 'video/quicktime';
      case 'mkv':
        return 'video/x-matroska';
      case 'm4a':
        return 'audio/mp4';
      case 'aac':
        return 'audio/aac';
      case 'wav':
        return 'audio/wav';
      case 'mp3':
        return 'audio/mpeg';
      case 'pdf':
        return 'application/pdf';
    }
    // 4) หาไม่ได้ -> คืน null (ไม่ส่ง contentType)
    return null;
  }

  /// ขอพิกัด:
  /// - “กำลังขอสิทธิ์/ตรวจบริการ” -> ถ้าโอเคค่อยอ่านตำแหน่ง
  Future<Position?> getCurrentLocation() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return null;

      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
        if (perm == LocationPermission.denied) return null;
      }
      if (perm == LocationPermission.deniedForever) return null;

      return await Geolocator.getCurrentPosition();
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดขณะขอพิกัด: $e');
      return null;
    }
  }

  /// สร้างข้อความตัวอักษร (สถานะเริ่มต้น pending)
  Future<Message> createTextMessage(String content, String senderId, String senderName) async {
    return Message(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      senderId: senderId,
      senderName: senderName,
      content: content,
      type: MessageType.text,
      timestamp: DateTime.now(),
      status: MessageStatus.pending,
    );
  }

  /// สร้างข้อความ SOS พร้อมแนบพิกัด (ถ้าอนุญาต/เปิดบริการ)
  Future<Message> createSOSMessage(String senderId, String senderName) async {
    final position = await getCurrentLocation();
    return Message(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      senderId: senderId,
      senderName: senderName,
      content: '🆘 SOS - ต้องการความช่วยเหลือเร่งด่วน!',
      type: MessageType.sos,
      timestamp: DateTime.now(),
      latitude: position?.latitude,
      longitude: position?.longitude,
      status: MessageStatus.pending,
    );
  }

  /// สร้างข้อความแชร์ตำแหน่งปัจจุบัน
  Future<Message> createLocationMessage(String senderId, String senderName) async {
    final position = await getCurrentLocation();
    return Message(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      senderId: senderId,
      senderName: senderName,
      content: 'แชร์ตำแหน่งที่อยู่',
      type: MessageType.location,
      timestamp: DateTime.now(),
      latitude: position?.latitude,
      longitude: position?.longitude,
      status: MessageStatus.pending,
    );
  }

  /// ล้างข้อความเฉพาะ thread ปัจจุบัน (รวม Hive)
  void clearMessages() {
    if (_activeThreadId == null) return;
    _threads[_activeThreadId!] = [];
    notifyListeners();
    if (_box != null) {
      _box!.put(_keyThread(_activeThreadId!), const <Map<String, dynamic>>[]);
    }
  }

  // สร้างห้องว่างล่วงหน้า (โชว์ใน dropdown ได้แม้ยังไม่มีข้อความ)
  Future<void> ensureThreadExists(String threadId) async {
    if (threadId.isEmpty) return;
    _threads.putIfAbsent(threadId, () => <Message>[]);
    _activeThreadId ??= threadId;
    notifyListeners();
    // persist ห้องว่าง (ให้เปิดแอปครั้งหน้าเห็นชื่อห้อง)
    await _saveLocalThread(threadId, _threads[threadId]!);
  }
} // <-- ปิดคลาส MessageService ให้จบตรงนี้เท่านั้น

/// รูปแบบข้อมูลคิวรอซิงก์ (เก็บ json + threadId) เพื่อดันขึ้น Cloud ภายหลัง
class _PendingItem {
  final String threadId;
  final Map<String, dynamic> json;
  _PendingItem({required this.threadId, required this.json});

  Map<String, dynamic> toJson() => {'threadId': threadId, 'json': json};
  factory _PendingItem.fromJson(Map<String, dynamic> m) =>
      _PendingItem(threadId: m['threadId'] as String, json: Map<String, dynamic>.from(m['json'] as Map));
}
