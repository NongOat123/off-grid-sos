import 'dart:convert'; // แปลงข้อมูลเป็น/จาก JSON (เช่น payload presence และข้อความ)
import 'package:flutter/foundation.dart'; // ChangeNotifier ให้ UI อัปเดตได้ + debugPrint สำหรับ log
import 'package:nearby_connections/nearby_connections.dart'; // API Nearby (โฆษณา/ค้นหา/เชื่อม/ส่งข้อมูลระยะใกล้ แบบ BYTES/FILE)
import 'package:permission_handler/permission_handler.dart'; // ขอสิทธิ์ใช้งาน (Bluetooth, ที่ตั้ง, สื่อ, การแจ้งเตือน) และพาไปหน้า Settings ได้
import 'package:device_info_plus/device_info_plus.dart'; // อ่านข้อมูลอุปกรณ์/Android SDK ใช้สร้างหรืออ้างอิง deviceId
import 'package:mime/mime.dart'; // เดา MIME ของไฟล์จากนามสกุล/ไบต์ส่วนหัว เพื่อรู้ว่าเป็นภาพ/วิดีโอ/เสียง
import 'package:path_provider/path_provider.dart'; // หาโฟลเดอร์ชั่วคราวในเครื่อง (ไว้คัดลอกไฟล์ที่รับจาก content://)
import 'package:crypto/crypto.dart' as crypto; // สำหรับทำแฮช (SHA‑1) ใช้สร้าง “ลายเซ็นไฟล์” กันส่งซ้ำ/วนลูป
import 'package:shared_preferences/shared_preferences.dart'; // เก็บคิวส่ง D2D (outbox) และค่าตั้งค่า multi‑hop ไว้ในเครื่อง
import 'package:geolocator/geolocator.dart'; // เพิ่ม: ใช้สตรีมตำแหน่งแบบ real-time
import '../models/device.dart'; // โครงสร้างข้อมูล “อุปกรณ์” (ใช้แสดงในรายการและเก็บสถานะ)
import '../models/message.dart'; // โครงสร้าง “ข้อความ” และ enum ประเภท/สถานะ
import 'dart:async'; // Timer และ StreamSubscription (จับเวลา ack, presence beacon, retry)
import 'dart:io'; // File/Platform ใช้ตรวจแพลตฟอร์มและจัดการไฟล์ที่จะส่ง/รับ
import 'dart:typed_data'; // Uint8List สำหรับสร้าง/รับ payload แบบ BYTES
import 'dart:math' show sin, cos, sqrt, atan2; // ใช้สูตร Haversine คำนวณระยะทาง

enum PresenceMode { idle, sos, rescue }

class PresenceInfo {
  final String name;
  final PresenceMode mode;
  final DateTime lastSeen;
  final double? lat;
  final double? lon;
  // เพิ่ม: เวลา ณ ฝั่งผู้ส่ง และดีเลย์โดยประมาณ (มิลลิวินาที)
  final DateTime? remoteTs;
  final int? transportMs;

  PresenceInfo({
    required this.name,
    required this.mode,
    required this.lastSeen,
    this.lat,
    this.lon,
    this.remoteTs,
    this.transportMs,
  });

  PresenceInfo copyWith({
    String? name,
    PresenceMode? mode,
    DateTime? lastSeen,
    double? lat,
    double? lon,
    DateTime? remoteTs,
    int? transportMs,
  }) =>
      PresenceInfo(
        name: name ?? this.name,
        mode: mode ?? this.mode,
        lastSeen: lastSeen ?? this.lastSeen,
        lat: lat ?? this.lat,
        lon: lon ?? this.lon,
        remoteTs: remoteTs ?? this.remoteTs,
        transportMs: transportMs ?? this.transportMs,
      );
}

// ย้ายมาประกาศระดับไฟล์ (top-level)
class _PendingFile {
  final String path;
  final String? messageId;
  // เพิ่ม: เก็บ thread ปลายทาง (อาจเป็น endpointId หรือ deviceId)
  final String? threadId;
  _PendingFile(this.path, this.messageId, {this.threadId});

  // serialize สำหรับ persist outbox
  Map<String, dynamic> toJson() => {
    'path': path,
    'messageId': messageId,
    if (threadId != null) 'threadId': threadId,
  };
  factory _PendingFile.fromJson(Map<String, dynamic> m) =>
      _PendingFile(
        m['path'] as String,
        (m['messageId'] as String?),
        threadId: m['threadId'] as String?,
      );
}

class ConnectionService extends ChangeNotifier {
  final Nearby _nearby = Nearby();
  final List<Device> _devices = [];
  bool _isAdvertising = false;
  bool _isBrowsing = false;
  String? _myDeviceId;
  // เพิ่ม: ไอดีสำรองระหว่างรอ myDeviceId (คงอยู่ตลอดเซสชัน)
  String? _runtimeId;

  final Map<String, String> _connectedDevices = {};
  // Map payloadId -> uri string (เก็บชั่วคราวจนโอนเสร็จ)
  final Map<int, String?> _incomingFileUris = {};
  final Set<String> _boundEndpoints = {}; // ป้องกันการ bind handlers ซ้ำ
  // กันลูป/ซ้ำของข้อความ (multi-hop)
  final Set<String> _seenMessageIds = {};
  // กันลูป/ซ้ำของไฟล์ (multi-hop)
  final Set<String> _seenFileSigs = {};
  final Map<String, int> _fileRelayBudget = {};
  final int _defaultFileRelayTtl = 2;

  // คิวส่ง D2D ออฟไลน์
  final List<Map<String, dynamic>> _outboxBytes = []; // เก็บ body JSON ของข้อความ
  final List<_PendingFile> _outboxFiles = [];

  // สตรีมตำแหน่ง: subscription และพิกัดล่าสุด (ใช้สำหรับ presence)
  StreamSubscription<Position>? _posSub;
  double? _myLat;
  double? _myLon;

  // ตั้งค่า Multi-hop (โหลดจาก SharedPreferences)
  bool _relayEnabled = true;   // โหมดแมนนวล (ใช้เมื่อปิดโหมดอัจฉริยะ)
  int _relayTtlBytes = 3;
  int _relayTtlFiles = 2;
  bool _relaySmart = true;     // โหมดอัจฉริยะ: เปิดตามสถานะ SOS/หน่วยกู้ภัย (ค่าเริ่มต้นเปิด)

  // เพิ่ม: ค่าตั้งค่าโหมดกู้ภัย (persist) ใช้ตัดสินใจว่าจะแสดงสถานะเป็น "กู้ภัย" หรือ "SOS"
  bool _rescueModePref = false;

  // helper: สถานะรีเลย์ที่ใช้งานจริง (อัจฉริยะ > แมนนวล)
  bool _isRelayOn() => _relaySmart ? (_myPresence != PresenceMode.idle) : _relayEnabled;

  // callback ให้ MessageService markSent เมื่อส่งสำเร็จ (ทันที/จากคิว)
  void Function(String threadId, String messageId)? _onMarkSent;
  void setOnMarkSent(void Function(String threadId, String messageId) handler) {
    _onMarkSent = handler;
  }

  // ใหม่: callback แจ้งให้สร้างห้อง (thread) ล่วงหน้า เมื่อเชื่อมต่อ/ทราบ deviceId
  void Function(String threadId)? _onEnsureThread;
  void setOnEnsureThread(void Function(String threadId) handler) {
    _onEnsureThread = handler;
  }

  // Presence state
  PresenceMode _myPresence = PresenceMode.idle;
  String _myDisplayName = 'ฉัน';
  Timer? _presenceTimer;
  final Map<String, PresenceInfo> _peerPresence = {}; // endpointId -> presence

  // เพิ่ม: ตัวแปร throttle การส่ง presence ให้ไม่บ่อยเกินไป
  static const int _presenceMinMs = 1000; // อย่างน้อยทุก ~1 วินาที
  DateTime? _lastPresenceSentAt;

  // เพิ่ม: TTL รีเลย์ presence และเซ็ตกันวนโทเค็น presence
  final int _presenceRelayTtl = 1; // รีเลย์ต่อสูงสุด 1 ทอด
  final Set<String> _seenPresenceTokens = {}; // token = "<deviceId>#<ts>"

  final Map<String, String> _peerIdByEndpoint = {}; // endpointId -> persistent peerId (deviceId จากคู่สนทนา)

  // เพิ่ม: thread ปลายทางที่ผู้ใช้เลือกโฟกัส (ใช้ใน primaryThreadId)
  String? _preferredThreadId;

  // threadId ปัจจุบัน (ใช้ endpoint ตัวแรกที่เชื่อมต่อได้ หากยังไม่ทราบ deviceId จะใช้ endpointId ไปก่อน)
  String? get primaryThreadId {
    // ถ้าผู้ใช้เพิ่งเลือกปลายทางผ่าน DevicesScreen ให้ใช้ thread นี้ก่อน
    if (_preferredThreadId != null && _preferredThreadId!.isNotEmpty) {
      return _preferredThreadId;
    }
    if (_connectedDevices.isEmpty) return null;
    final ep = _connectedDevices.keys.first;
    return _peerIdByEndpoint[ep] ?? ep;
  }

  // ให้ UI/หน้ารายการอุปกรณ์ตั้งค่าห้องปลายทางที่ต้องการโฟกัส
  void setPreferredThreadId(String? tid) {
    _preferredThreadId = tid;
    notifyListeners();
  }

  // แปลง endpointId -> threadId แบบ persistent (deviceId) ถ้ามี ไม่งั้นคืน endpointId
  String threadIdForEndpoint(String endpointId) {
    return _peerIdByEndpoint[endpointId] ?? endpointId;
  }

  List<Device> get devices => _devices;
  bool get isAdvertising => _isAdvertising;
  bool get isBrowsing => _isBrowsing;
  String? get myDeviceId => _myDeviceId;
  PresenceMode get myPresence => _myPresence;
  Map<String, PresenceInfo> get peerPresence => Map.unmodifiable(_peerPresence);

  // เพิ่ม: พิกัดล่าสุดของเครื่องฉัน (ให้ UI อ่านไปแสดงผล)
  double? get myLat => _myLat;
  double? get myLon => _myLon;

  // ช่วยให้ UI เช็คสถานะการเชื่อมต่อได้ง่าย
  bool get hasConnection => _connectedDevices.isNotEmpty;
  int get connectedCount => _connectedDevices.length;

  void Function(Message)? _onIncomingMessage;

  void setOnIncomingMessage(void Function(Message) handler) {
    _onIncomingMessage = handler;
  }

  // แผนที่รอรับ ack และตัวจับเวลา (ใช้สำหรับ BYTES เท่านั้น)
  final Map<String, String> _pendingAck =  {};   // messageId -> threadId
  final Map<String, Timer> _ackTimers = {};     // messageId -> timer
  static const int _ackTimeoutMs = 4000;        // ถ้าไม่มาในเวลานี้ จะ markSent แบบ fallback

  Future<bool> requestPermissions() async {
    if (Platform.isAndroid) {
      // ตรวจเวอร์ชัน Android เพื่อขอสิทธิ์สื่อให้ถูกต้อง
      int sdkInt = 33;
      try {
        final info = await DeviceInfoPlugin().androidInfo;
        sdkInt = info.version.sdkInt;
      } catch (_) {}

      // แก้: สร้างรายการสิทธิ์ตาม SDK (กันเคส Android 11 โดนขอ NEARBY_WIFI_DEVICES แล้วรวมผลเป็น "ไม่ผ่าน")
      final perms = <Permission>[];

      if (sdkInt >= 31) {
        // Android 12+ ใช้กลุ่ม Bluetooth runtime ใหม่
        perms.addAll([
          Permission.bluetoothScan,
          Permission.bluetoothConnect,
          Permission.bluetoothAdvertise,
        ]);
      } else {
        // Android 11- ใช้ Bluetooth แบบ legacy (manifest-based)
        perms.add(Permission.bluetooth);
      }

      // ต้องการ Location while-in-use สำหรับการสแกน/ลิงก์ใกล้เคียง (โดยเฉพาะ Android 10–11)
      perms.add(Permission.locationWhenInUse);

      if (sdkInt >= 33) {
        // Android 13+: สิทธิ์สื่อแบบแยก และ Wi‑Fi Nearby + แจ้งเตือน
        perms.addAll([
          Permission.nearbyWifiDevices,
          Permission.photos,
          Permission.videos,
          Permission.audio,
          Permission.notification,
        ]);
      } else {
        // Android 12-: ใช้ storage เดิมสำหรับอ่านสื่อ
        perms.add(Permission.storage);
      }

      final statuses = await perms.request();

      // ถ้า Location ถูกปฏิเสธถาวร ให้พาไป Settings
      final permanentlyDenied = statuses.values.any((s) => s.isPermanentlyDenied);
      if (permanentlyDenied) {
        await openAppSettings();
      }
      final granted = statuses.values.every((s) => s.isGranted || s.isLimited);
      debugPrint('[perm] sdk=$sdkInt granted=$granted -> ${statuses.map((k, v) => MapEntry(k.value, v))}');
      return granted;
    }
    return true;
  }

  bool get _isAndroid => Platform.isAndroid;

  Future<void> initialize() async {
    try {
      // อ่านข้อมูลอุปกรณ์
      final deviceInfo = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final androidInfo = await deviceInfo.androidInfo;
        _myDeviceId = androidInfo.id; // คงเดิม
      } else {
        _myDeviceId = DateTime.now().millisecondsSinceEpoch.toString();
      }
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดระหว่างเริ่มต้น: $e');
      _myDeviceId = DateTime.now().millisecondsSinceEpoch.toString();
    }
    // โหลด outbox และตั้งค่า Multi-hop เมื่อเริ่มต้น
    await _restoreOutbox();         // กู้คิว D2D ที่ยังค้างจากรอบก่อน
    await reloadRelaySettings();    // โหลดค่าการตั้งค่า Multi-hop
    // โหลดค่าตั้งค่าโหมดกู้ภัย
    await _loadRescuePref();
    // เพิ่ม: เริ่มสตรีมตำแหน่งฉันแบบ real-time (ถ้ามีสิทธิ์/เปิดบริการที่ตั้ง)
    _startLocationStream(); // อัปเดต _myLat/_myLon และแจ้ง presence ไปเพื่อนบ้าน
  }

  // สตรีมตำแหน่งฉันแบบ real-time แล้วส่ง presence ทันที (เพื่อให้เพื่อนเห็น "ระยะห่าง" สดๆ)
  Future<void> _startLocationStream() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return;
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return;

      _posSub?.cancel();
      _posSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.best,  // เด่นขึ้น
          distanceFilter: 1,                // อัปเดตละเอียดขึ้น
        ),
      ).listen((pos) {
        _myLat = pos.latitude;
        _myLon = pos.longitude;
        // ส่ง presence แบบ throttle (~1s) เมื่อมีอัปเดตตำแหน่ง เพื่อเร่ง "ระยะห่าง" ฝั่งคู่สนทนา
        _sendPresenceNow(); // not forced -> เคารพ throttle
        notifyListeners();  // อัปเดตระยะห่างฝั่งฉันทันที
      });

      // อ่านครั้งแรกทันทีเพื่อให้มีค่าเริ่มต้น
      final p = await Geolocator.getCurrentPosition();
      _myLat = p.latitude;
      _myLon = p.longitude;
    } catch (_) {
      // เงียบ: ไม่มีสิทธิ์/บริการปิด -> ข้ามการอัปเดตระยะห่างแบบสด
    }
  }

  // โหลดโหมดกู้ภัยจาก SharedPreferences
  Future<void> _loadRescuePref() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _rescueModePref = prefs.getBool('pref_rescue_mode') ?? false;
    } catch (_) {}
    notifyListeners();
  }

  // ให้ UI อ่านค่าสวิตช์โหมดกู้ภัย
  bool get rescueModePreferred => _rescueModePref;

  // ตั้งค่าโหมดกู้ภัย + บันทึก + ปรับ Presence ทันทีตามสถานะโหมดโฆษณา/ค้นหา
  Future<void> setRescueModePreferred(bool value, {required String myName}) async {
    _rescueModePref = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pref_rescue_mode', value);
    } catch (_) {}
    // ถ้าเปิดโหมดโฆษณาหรือค้นหาอยู่ ให้ประกาศสถานะตามสวิตช์; ถ้าไม่เปิดทั้งคู่ -> idle
    final anyActive = _isAdvertising || _isBrowsing || hasConnection;
    final PresenceMode mode = anyActive
        ? (value ? PresenceMode.rescue : PresenceMode.sos)
        : PresenceMode.idle;
    setPresenceMode(mode, myName: myName);
    notifyListeners();
  }

  // ตั้งค่า Multi-hop (โหลดจาก SharedPreferences)
  Future<void> reloadRelaySettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // ใช้เฉพาะค่า TTL ถ้ามีบันทึกไว้; ถ้าไม่มีคงค่าเริ่มต้น
      _relayTtlBytes = prefs.getInt('relay_ttl_bytes') ?? _relayTtlBytes;
      _relayTtlFiles = prefs.getInt('relay_ttl_files') ?? _relayTtlFiles;
    } catch (_) {}
    // บังคับใช้โหมดอัตโนมัติเท่านั้น (ไม่สนใจสวิตช์แมนนวล)
    _relaySmart = true;
  }

  // สร้างชื่อ endpoint ที่โฆษณา: "<deviceId>#<mode>"
  String _advertisedName() {
    final id = _myDeviceId ?? 'unknown';
    final modeStr = _myPresence.name; // idle|sos|rescue
    return '$id#$modeStr';
  }

  // ตั้งค่าโหมดและกระจาย presence
  void setPresenceMode(PresenceMode mode, {required String myName}) {
    _myPresence = mode;
    _myDisplayName = myName;
    _startOrStopPresenceBeacon();
    _sendPresenceNow();
    // เพิ่ม: รีสตาร์ท advertising/discovery เพื่ออัปเดต endpoint name ที่ฝังโหมด
    _restartDiscoveryAdvertisingIfNeeded();
    notifyListeners();
  }

  void _restartDiscoveryAdvertisingIfNeeded() {
    // รีสตาร์ทให้ endpoint name ใหม่สะท้อนโหมดปัจจุบันทันที
    // ทำแบบเบาๆ: stop เฉพาะที่เปิดอยู่ แล้ว start ใหม่
    () async {
      if (_isAndroid) {
        if (_isAdvertising) {
          try { await _nearby.stopAdvertising(); } catch (_) {}
          try {
            await _nearby.startAdvertising(
              _advertisedName(),
              Strategy.P2P_CLUSTER,
              onConnectionInitiated: _onConnectionInitiated,
              onConnectionResult: _onConnectionResult,
              onDisconnected: _onDisconnected,
            );
          } catch (_) {}
        }
        if (_isBrowsing) {
          try { await _nearby.stopDiscovery(); } catch (_) {}
          try {
            await _nearby.startDiscovery(
              _advertisedName(),
              Strategy.P2P_CLUSTER,
              onEndpointFound: _onEndpointFound,
              onEndpointLost: _onEndpointLost,
            );
          } catch (_) {}
        }
      }
    }();
  }

  // เพิ่ม: ตัวจับเวลาสำหรับ "Discovery Pulse" + ธงกันเรียกซ้อน
  Timer? _discoveryPulseTimer;
  bool _pulseBusy = false;

  // แก้: ตรวจและพาไปเปิด Location services (Nearby ไม่มีเมธอดเปิด BT/Location โดยตรง)
  Future<void> ensureRadiosReady() async {
    if (!_isAndroid) return;
    try {
      final locOn = await Geolocator.isLocationServiceEnabled();
      if (!locOn) {
        // พาไปหน้า Location settings ให้ผู้ใช้เปิดเอง
        await Geolocator.openLocationSettings();
      }
    } catch (_) {
      // เงียบ: บางเครื่อง/รอมอาจไม่รองรับการเปิดหน้าตั้งค่าโดยตรง
    }
    // หมายเหตุ:
    // - เปิด Bluetooth/Location แบบโปรแกรมทำไม่ได้ผ่านปลั๊กอินนี้
    // - เราได้ขอสิทธิ์ทั้งหมดใน requestPermissions() แล้ว
    // - ผู้ใช้ต้องเปิด BT/Wi‑Fi/Location เองหากปิดอยู่
  }

  // เริ่ม pulse: รีสตาร์ท discovery เป็นระยะ เพื่อเร่งหาเพียร์ในบางรุ่น
  void _startDiscoveryPulse() {
    _stopDiscoveryPulse();
    // ยิง burst เร็วๆ 2-3 ครั้งแรกหลังเปิด เพื่อ warm-up
    Future<void>.delayed(const Duration(milliseconds: 0), _pulseDiscovery);
    Future<void>.delayed(const Duration(milliseconds: 1500), _pulseDiscovery);
    Future<void>.delayed(const Duration(milliseconds: 3000), _pulseDiscovery);

    // จากนั้นคงจังหวะทุก ~7 วินาที
    _discoveryPulseTimer = Timer.periodic(const Duration(seconds: 7), (_) => _pulseDiscovery());
  }

  void _stopDiscoveryPulse() {
    _discoveryPulseTimer?.cancel();
    _discoveryPulseTimer = null;
  }

  // รีสตาร์ท discovery แบบปลอดภัย (กันเรียกซ้อน/กัน state ชน)
  Future<void> _pulseDiscovery() async {
    if (!_isAndroid || !_isBrowsing || _pulseBusy) return;
    _pulseBusy = true;
    try {
      try { await _nearby.stopDiscovery(); } catch (_) {}
      // ใช้ service/name เดิม (เหมือน startBrowsing)
      await _nearby.startDiscovery(
        _advertisedName(),
        Strategy.P2P_CLUSTER,
        onEndpointFound: _onEndpointFound,
        onEndpointLost: _onEndpointLost,
      );
    } catch (_) {
      // เงียบ: บางครั้ง stop/start ซ้อนจะ throw เล็กน้อย ให้รอบถัดไปจัดการ
    } finally {
      _pulseBusy = false;
    }
  }

  Future<void> startAdvertising() async {
    if (!_isAndroid) {
      debugPrint('Nearby ใช้งานได้เฉพาะ Android');
      return;
    }
    try {
      // สำคัญ: ให้แน่ใจว่า Bluetooth/Location เปิดอยู่จริง
      await ensureRadiosReady();
      bool result = await _nearby.startAdvertising(
        _advertisedName(), // โฆษณาชื่อที่มีแท็กโหมด
        Strategy.P2P_CLUSTER,
        onConnectionInitiated: _onConnectionInitiated,
        onConnectionResult: _onConnectionResult,
        onDisconnected: _onDisconnected,
      );
      if (result) {
        _isAdvertising = true;
        notifyListeners();
        _sendPresenceNow();
      }
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดขณะเริ่มการกระจายสัญญาณ: $e');
    }
  }

  Future<void> stopAdvertising() async {
    if (!_isAndroid) return;
    try {
      await _nearby.stopAdvertising();
      _isAdvertising = false;
      notifyListeners();
      debugPrint('หยุดการกระจายสัญญาณแล้ว');
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดขณะหยุดการกระจายสัญญาณ: $e');
    }
  }

  Future<void> startBrowsing() async {
    if (!_isAndroid) {
      debugPrint('Nearby ใช้งานได้เฉพาะ Android');
      return;
    }
    try {
      // สำคัญ: ให้แน่ใจว่า Bluetooth/Location เปิดอยู่จริง
      await ensureRadiosReady();
      bool result = await _nearby.startDiscovery(
        _advertisedName(), // ส่งชื่อฉันพร้อมแท็กโหมด (plugin ใช้ประกอบใน endpointName)
        Strategy.P2P_CLUSTER,
        onEndpointFound: _onEndpointFound,
        onEndpointLost: _onEndpointLost,
      );
      if (result) {
        _isBrowsing = true;
        notifyListeners();
        _sendPresenceNow();
        // เริ่ม "Discovery Pulse" ให้สแกนไวขึ้น
        _startDiscoveryPulse();
      }
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดขณะเริ่มค้นหา: $e');
    }
  }

  Future<void> stopBrowsing() async {
    if (!_isAndroid) return;
    try {
      await _nearby.stopDiscovery();
      _isBrowsing = false;
      // หยุด pulse เมื่อปิดโหมดค้นหา
      _stopDiscoveryPulse();
      notifyListeners();
      debugPrint('หยุดการค้นหาแล้ว');
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดขณะหยุดการค้นหา: $e');
    }
  }

  void _onEndpointFound(String endpointId, String name, String serviceId) {
    debugPrint('พบอุปกรณ์: $name');
    final device = Device(
      id: endpointId,
      name: name, // อาจเป็น "<deviceId>#rescue" หรือ "#sos"
      isConnected: false,
      lastSeen: DateTime.now(),
    );
    _addOrUpdateDevice(device);
  }

  void _onEndpointLost(String? endpointId) {
    debugPrint('อุปกรณ์หายไป: $endpointId');
    if (endpointId != null) {
      _removeDevice(endpointId);
    }
  }

  // รวมจุดติดตั้ง payload handlers ไว้ที่เดียว แล้วเรียกใช้ทั้งสองจุด
  void _bindPayloadHandlers(String endpointId) {
    if (!_isAndroid) return;
    if (_boundEndpoints.contains(endpointId)) return;
    _boundEndpoints.add(endpointId);

    _nearby.acceptConnection(
      endpointId,
      onPayLoadRecieved: (epId, payload) {
        // wrapper แบบ void -> เรียกเมธอด async ได้โดยไม่รอผล
        _onPayloadReceived(epId, payload);
      },
      onPayloadTransferUpdate: (epId, update) async {
        switch (update.status) {
          case PayloadStatus.IN_PROGRESS:
            return;
          case PayloadStatus.SUCCESS: {
            final uriStr = _incomingFileUris.remove(update.id);
            String? localPath;
            if (uriStr != null && uriStr.isNotEmpty) {
              try {
                if (uriStr.startsWith('content://')) {
                  // คัดลอกจาก content:// ไป temp เพื่อให้ได้ path ปกติใช้งานได้แน่นอน
                  final tmp = await getTemporaryDirectory();
                  final dest = '${tmp.path}/nearby_${update.id}';
                  final Object? result = await Nearby().copyFileAndDeleteOriginal(uriStr, dest);
                  if (result is bool) {
                    if (result) localPath = dest;
                  } else if (result is String) {
                    final s = result;
                    localPath = s.isNotEmpty ? s : dest;
                  } else {
                    localPath = dest;
                  }
                } else if (uriStr.startsWith('file://')) {
                  localPath = Uri.parse(uriStr).toFilePath();
                } else if (uriStr.startsWith('/')) {
                  localPath = uriStr;
                }
              } catch (e) {
                debugPrint('copy content uri failed: $e');
              }
            }

            // ตรวจ MIME จาก header bytes ของไฟล์จริง (กันกรณีไฟล์ไม่มีนามสกุล)
            String mime = 'application/octet-stream';
            try {
              final name = (localPath ?? uriStr ?? 'media').split('/').last;
              if (localPath != null) {
                final f = File(localPath);
                final header = await f.openRead(0, 20).first;
                mime = lookupMimeType(localPath, headerBytes: header) ??
                       lookupMimeType(name) ??
                       'application/octet-stream';
              } else if (uriStr != null) {
                mime = lookupMimeType(uriStr) ?? 'application/octet-stream';
              }
            } catch (_) {}

            final tid = _peerIdByEndpoint[epId] ?? epId;
            final incoming = Message(
              id: DateTime.now().millisecondsSinceEpoch.toString(),
              senderId: epId,
              senderName: 'คู่สนทนา',
              content: '',
              type: MessageType.media,
              timestamp: DateTime.now(),
              filePath: localPath ?? uriStr,
              mimeType: mime,
              peerId: tid,
            );
            _onIncomingMessage?.call(incoming);

            // รีเลย์ไฟล์ต่อเมื่อเปิดใช้งานและยังมี TTL เหลือ
            if (_isRelayOn() && (localPath ?? '').isNotEmpty && _connectedDevices.isNotEmpty) {
              try {
                final path = localPath!;
                final sig = await _signatureForFile(path);
                if (!_seenFileSigs.contains(sig)) {
                  _seenFileSigs.add(sig);
                  _fileRelayBudget.putIfAbsent(sig, () => _relayTtlFiles);
                }
                final remain = _fileRelayBudget[sig] ?? 0;
                if (remain > 0) {
                  _fileRelayBudget[sig] = remain - 1;
                  for (final ep in _connectedDevices.keys) {
                    if (ep == epId) continue; // ไม่ส่งกลับต้นทาง
                    try {
                      await _nearby.sendFilePayload(ep, path);
                      _relayFileCount++;
                    } catch (e) {
                      debugPrint('relay ไฟล์ไป $ep ล้มเหลว: $e');
                    }
                  }
                  debugPrint('[relay-file] sig=$sig forwarded remain=${_fileRelayBudget[sig]} count=$_relayFileCount');
                  notifyListeners();
                }
              } catch (e) {
                debugPrint('คำนวณลายเซ็นไฟล์ล้มเหลว: $e');
              }
            }
            return;
          }
          case PayloadStatus.FAILURE:
          case PayloadStatus.CANCELED:
            _incomingFileUris.remove(update.id);
            debugPrint('ยกเลิก/ล้มเหลว payloadId=${update.id}');
            return;
          default:
            return;
        }
      },
    );
  }

  void _onConnectionInitiated(String endpointId, ConnectionInfo info) {
    if (!_isAndroid) return;
    debugPrint('เริ่มเชื่อมต่อกับ: ${info.endpointName}');
    // ติดตั้ง handlers ทันทีที่มีการ initiate (ฝ่ายที่ "รับ" การเชื่อมต่อ)
    _bindPayloadHandlers(endpointId);
  }

  void _onConnectionResult(String endpointId, Status status) {
    if (!_isAndroid) return;
    debugPrint('ผลการเชื่อมต่อ: ${status.toString()}');
    if (status == Status.CONNECTED) {
      _connectedDevices[endpointId] = endpointId;
      _updateDeviceConnection(endpointId, true);

      // กันพลาด: ถ้าเป็นฝ่าย "ขอเชื่อมต่อ" (initiator) บางครั้ง onConnectionInitiated อาจไม่ถูกเรียก
      // จึง bind handlers ซ้ำที่นี่อีกรอบให้แน่ใจว่ารับ payload ได้
      _bindPayloadHandlers(endpointId);

      // แจ้ง presence ไปยังปลายทางทันที
      _sendPresenceNow();
      _startOrStopPresenceBeacon();

      // flush คิว D2D เมื่อมีการเชื่อมต่อใหม่
      _flushOutbox();

      // สร้างห้องล่วงหน้าโดยใช้ endpointId (ชั่วคราวระหว่างรอ map เป็น deviceId)
      _onEnsureThread?.call(endpointId);
    } else {
      _connectedDevices.remove(endpointId);
      _updateDeviceConnection(endpointId, false);
      _peerPresence.remove(endpointId);
      _boundEndpoints.remove(endpointId); // cleanup
      notifyListeners();
      _startOrStopPresenceBeacon();
    }
  }

  void _onDisconnected(String endpointId) {
    if (!_isAndroid) return;
    debugPrint('ยุติการเชื่อมต่อกับ: $endpointId');
    _connectedDevices.remove(endpointId);
    _updateDeviceConnection(endpointId, false);
    _peerPresence.remove(endpointId);
    _boundEndpoints.remove(endpointId); // cleanup
    notifyListeners();
    _startOrStopPresenceBeacon();
    // ยกเลิกตัวจับเวลา ack ทั้งหมดเมื่อหลุดการเชื่อมต่อยาวๆ
    if (_connectedDevices.isEmpty) {
      _ackTimers.values.forEach((t) => t.cancel());
      _ackTimers.clear();
      _pendingAck.clear();
    }
  }

  // แก้: ทำให้เมธอดนี้เป็น async เพื่อให้ใช้ await ได้ถูกต้อง
  Future<void> _onPayloadReceived(String endpointId, Payload payload) async {
    if (!_isAndroid) return;
    debugPrint('ได้รับข้อมูลจาก: $endpointId');
    try {
      if (payload.type == PayloadType.BYTES && payload.bytes != null) {
        final text = utf8.decode(payload.bytes!);
        Map<String, dynamic>? map;
        try {
          final tmp = jsonDecode(text);
          if (tmp is Map<String, dynamic>) map = tmp;
        } catch (_) {
          map = null;
        }

        // ack จากปลายทาง: ยืนยันว่าข้อความไปถึงอย่างน้อย "เพื่อนบ้าน" แล้ว
        if (map != null && map['kind'] == 'ack') {
          final mid = map['id'] as String?;
          if (mid != null && _pendingAck.containsKey(mid)) {
            final tid = _pendingAck.remove(mid);
            final timer = _ackTimers.remove(mid);
            timer?.cancel();
            if (tid != null) {
              _onMarkSent?.call(tid, mid); // แจ้ง MessageService ให้เปลี่ยนเป็น "ส่งแล้ว"
            }
          }
          return;
        }

        // presence
        if (map != null && map['kind'] == 'presence') {
          // เพิ่ม: กันวน presence ด้วยโทเค็น deviceId+timestamp
          final String tsStr = (map['ts'] as String?) ?? '';
          final String devStr = ((map['deviceId'] as String?) ?? '').trim();
          final String token = '${devStr.isEmpty ? endpointId : devStr}#$tsStr';
          if (_seenPresenceTokens.contains(token)) {
            return;
          }
          _seenPresenceTokens.add(token);
          if (_seenPresenceTokens.length > 2000) {
            _seenPresenceTokens.remove(_seenPresenceTokens.first);
          }

          // ...existing mode/name/lat/lon parsing...
          final modeStr = (map['mode'] as String?) ?? 'idle';
          PresenceMode mode;
          switch (modeStr) {
            case 'sos':
              mode = PresenceMode.sos;
              break;
            case 'rescue':
              mode = PresenceMode.rescue;
              break;
            default:
              mode = PresenceMode.idle;
          }
          final name = (map['name'] as String?)?.trim();
          final lat = (map['lat'] as num?)?.toDouble();
          final lon = (map['lon'] as num?)?.toDouble();
          DateTime? remoteTs;
          try {
            if (tsStr.isNotEmpty) remoteTs = DateTime.parse(tsStr);
          } catch (_) {}
          final now = DateTime.now();
          final delayMs = remoteTs != null ? now.difference(remoteTs).inMilliseconds : null;

          _peerPresence[endpointId] = PresenceInfo(
            name: (name == null || name.isEmpty) ? 'คู่สนทนา' : name,
            mode: mode,
            lastSeen: now,
            lat: lat,
            lon: lon,
            remoteTs: remoteTs,
            transportMs: delayMs,
          );
          // map endpoint -> peer deviceId (ถ้ามี)
          final peerDeviceId = devStr.isNotEmpty ? devStr : (map['deviceId'] as String?)?.trim();
          if (peerDeviceId != null && peerDeviceId.isNotEmpty) {
            _peerIdByEndpoint[endpointId] = peerDeviceId;
            _onEnsureThread?.call(peerDeviceId);
          }
          notifyListeners();

          // เพิ่ม: รีเลย์ presence ต่อ (ลด pttl) เพื่อให้ "เพื่อนของเพื่อน" รู้จักกัน
          final int pttl = (map['pttl'] is int) ? (map['pttl'] as int) : 0;
          if (_isRelayOn() && pttl > 0) {
            map['pttl'] = pttl - 1;
            final bytes = Uint8List.fromList(utf8.encode(jsonEncode(map)));
            for (final ep in _connectedDevices.keys) {
              if (ep == endpointId) continue; // ไม่ย้อนกลับ
              try {
                _nearby.sendBytesPayload(ep, bytes);
              } catch (_) {}
            }
          }
          return;
        }

        // ข้อความ (BYTES): รองรับ multi-hop + ส่ง ack กลับผู้ส่ง
        if (map != null && map.containsKey('id') && map.containsKey('senderId')) {
          final mid = map['id'] as String?;
          if (mid != null) {
            if (_seenMessageIds.contains(mid)) {
              // เคยเห็นแล้ว -> ไม่ต้องประมวลผลซ้ำ (กันลูป)
              // แต่ยังคงตอบ ack กลับให้ปลายทางต้นทาง เพื่อลดการ resend
              final ack = jsonEncode({'kind': 'ack', 'id': mid});
              _nearby.sendBytesPayload(endpointId, Uint8List.fromList(utf8.encode(ack)));
              return;
            }
            _seenMessageIds.add(mid);
            if (_seenMessageIds.length > 2000) {
              _seenMessageIds.remove(_seenMessageIds.first);
            }
          }

          // แปลง Message
          Message incoming;
          try {
            incoming = Message.fromJson(map);
          } catch (_) {
            incoming = Message(
              id: DateTime.now().millisecondsSinceEpoch.toString(),
              senderId: endpointId,
              senderName: 'peer',
              content: text,
              type: MessageType.text,
              timestamp: DateTime.now(),
            );
          }

          // ส่ง ack กลับให้ต้นทางเสมอ เพื่อยืนยัน "ถึงเพื่อนบ้านแล้ว"
          if (mid != null) {
            final ack = jsonEncode({'kind': 'ack', 'id': mid});
            _nearby.sendBytesPayload(endpointId, Uint8List.fromList(utf8.encode(ack)));
          }

          // กรองการ “แสดงผล” ตามปลายทาง (ยัง ACK/relay ต่อได้)
          final myId = _myDeviceId ?? 'unknown';
          final target = (map['targetPeerId'] as String?)?.trim();
          final shouldDisplay = (target == null || target.isEmpty || target == myId);

          if (shouldDisplay) {
            // แนบ peerId แบบ persistent ให้ข้อความขาเข้า แล้วส่งให้ UI
            final tid = _peerIdByEndpoint[endpointId] ?? endpointId;
            _onIncomingMessage?.call(incoming.copyWith(peerId: tid));
          }

          // Relay ต่อ (เฉพาะเมื่อเปิดใช้งาน Multi-hop)
          final int ttl = (map['relayTtl'] is int) ? map['relayTtl'] as int : 0;
          if (_isRelayOn() && ttl > 0) {
            final myId = _myDeviceId ?? 'unknown';
            final List<dynamic> via = (map['via'] is List) ? List<dynamic>.from(map['via']) : <dynamic>[];
            if (!via.contains(myId)) via.add(myId);
            map['relayTtl'] = ttl - 1;
            map['via'] = via;
            final bytes = Uint8List.fromList(utf8.encode(jsonEncode(map)));
            for (final ep in _connectedDevices.keys) {
              if (ep == endpointId) continue; // ไม่ส่งกลับต้นทาง
              try {
                await _nearby.sendBytesPayload(ep, bytes);
                _relayMsgCount++;
              } catch (e) {
                debugPrint('relay ไป $ep ล้มเหลว: $e');
              }
            }
            debugPrint('[relay-msg] forwarded mid=${map['id']} remain=${map['relayTtl']} count=$_relayMsgCount');
            notifyListeners();
          }
          return;
        }

        // ไม่ใช่ map/หรือ map ไม่ครบคีย์ -> แปลงข้อความธรรมดา
        final incoming = Message(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          senderId: endpointId,
          senderName: 'peer',
          content: text,
          type: MessageType.text,
          timestamp: DateTime.now(),
        );
        final tid = _peerIdByEndpoint[endpointId] ?? endpointId;
        _onIncomingMessage?.call(incoming.copyWith(peerId: tid));
      } else if (payload.type == PayloadType.FILE) {
        final uri = payload.uri?.toString();
        _incomingFileUris[payload.id] = uri;
        debugPrint('เริ่มรับไฟล์ payloadId=${payload.id} uri=$uri');
        return;
      }
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดขณะแปลงข้อมูล: $e');
    }
  }

  Future<void> sendFile(File file, {String? messageId, String? targetThreadId}) async {
    if (!_isAndroid) {
      debugPrint('ส่งไฟล์ได้เฉพาะบน Android');
      return;
    }
    try {
      // กันเคส content:// หรือไฟล์ไม่อยู่จริง ส่งไม่ได้โดยตรง
      if (!file.existsSync()) {
        final p = file.path;
        if (p.startsWith('content://')) {
          debugPrint('ไม่สามารถส่งไฟล์จาก content URI ได้โดยตรง: $p (แนะนำให้สำเนาไป temp ก่อนส่ง)');
        } else {
          debugPrint('ไม่พบไฟล์ที่จะส่ง: $p');
        }
        return;
      }

      if (_connectedDevices.isEmpty) {
        // เก็บปลายทางไว้ในคิว (ถ้ามี)
        _outboxFiles.add(_PendingFile(file.path, messageId, threadId: targetThreadId));
        debugPrint('คิวไฟล์รอส่งเมื่อเชื่อมต่อ: ${file.path}');
        return;
      }
      for (final ep in _endpointsForThread(targetThreadId)) {
        await _nearby.sendFilePayload(ep, file.path);
      }
      final tid = targetThreadId ?? primaryThreadId;
      if (messageId != null && tid != null) {
        _onMarkSent?.call(tid, messageId);
      }
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดขณะส่งไฟล์: $e');
    }
  }

  Future<void> sendMessageJson(Message message, {String? targetThreadId}) async {
    if (!_isAndroid) {
      debugPrint('ส่งข้อความ JSON ได้เฉพาะบน Android');
      return;
    }
    try {
      final Map<String, dynamic> body = message.toJson();
      // ปรับ: ถ้าเจาะจงปลายทาง แต่ยังไม่เชื่อมตรง ให้ใส่ TTL เพื่อวิ่งหลายทอด
      bool hasDirect = false;
      if (targetThreadId != null && targetThreadId.isNotEmpty) {
        hasDirect = _connectedDevices.containsKey(targetThreadId) ||
                    _peerIdByEndpoint.values.any((v) => v == targetThreadId);
      }
      body['relayTtl'] = (targetThreadId == null)
          ? (_isRelayOn() ? _relayTtlBytes : 0) // broadcast ปกติ
          : (hasDirect ? 0 : (_isRelayOn() ? _relayTtlBytes : 0)); // เจาะจงแต่ยังไม่ตรง -> ใส่ TTL
      body['originId'] = body['originId'] ?? (_myDeviceId ?? 'unknown');
      body['via'] = body['via'] ?? <String>[(_myDeviceId ?? 'unknown')];
      body['ackRequired'] = true;
      if (targetThreadId != null) body['targetPeerId'] = targetThreadId;

      if (_connectedDevices.isEmpty) {
        _outboxBytes.add(body);
        await _persistOutbox();
        debugPrint('คิวข้อความรอส่งเมื่อเชื่อมต่อ: ${body['id']}');
        return;
      }

      final jsonStr = jsonEncode(body);
      final bytes = Uint8List.fromList(utf8.encode(jsonStr));
      for (final ep in _endpointsForThread(targetThreadId)) {
        await _nearby.sendBytesPayload(ep, bytes);
      }
      final tid = targetThreadId ?? primaryThreadId;
      if (tid != null) {
        _registerPendingAck(message.id, tid);
      }
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดขณะส่งข้อความ (JSON): $e');
    }
  }

  Future<void> _flushOutbox() async {
    // ส่งข้อความที่ค้าง
    if (_outboxBytes.isNotEmpty && _connectedDevices.isNotEmpty) {
      final copy = List<Map<String, dynamic>>.from(_outboxBytes);
      _outboxBytes.clear();
      for (final body in copy) {
        try {
          final jsonStr = jsonEncode(body);
          final bytes = Uint8List.fromList(utf8.encode(jsonStr));
          final targetTid = body['targetPeerId'] as String?;
          for (final ep in _endpointsForThread(targetTid)) {
            await _nearby.sendBytesPayload(ep, bytes);
          }
          final tid = targetTid ?? primaryThreadId;
          final mid = (body['id'] as String?) ?? '';
          if (tid != null && mid.isNotEmpty) {
            _registerPendingAck(mid, tid);
          }
        } catch (e) {
          debugPrint('ส่งคิวข้อความล้มเหลว: $e');
        }
      }
    }

    // ส่งไฟล์ที่ค้าง
    if (_outboxFiles.isNotEmpty && _connectedDevices.isNotEmpty) {
      final copy = List<_PendingFile>.from(_outboxFiles);
      _outboxFiles.clear();
      for (final pf in copy) {
        try {
          for (final ep in _endpointsForThread(pf.threadId)) {
            await _nearby.sendFilePayload(ep, pf.path);
          }
          final tid = pf.threadId ?? primaryThreadId;
          if (pf.messageId != null && tid != null) {
            _onMarkSent?.call(tid, pf.messageId!);
          }
        } catch (e) {
          debugPrint('ส่งคิวไฟล์ล้มเหลว: $e');
        }
      }
    }

    // บันทึกคิวใหม่ (หลัง flush แล้ว จะเป็นสถานะล่าสุด)
    await _persistOutbox();
  }

  // Persist outbox D2D ลง SharedPreferences
  Future<void> _persistOutbox() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('d2d_outbox_bytes', jsonEncode(_outboxBytes));
      await prefs.setString(
        'd2d_outbox_files',
        jsonEncode(_outboxFiles.map((e) => e.toJson()).toList()),
      );
    } catch (e) {
      debugPrint('บันทึก outbox D2D ล้มเหลว: $e');
    }
  }

  // Restore outbox D2D จาก SharedPreferences เมื่อเปิดแอป
  Future<void> _restoreOutbox() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawBytes = prefs.getString('d2d_outbox_bytes');
      final rawFiles = prefs.getString('d2d_outbox_files');
      _outboxBytes
        ..clear()
        ..addAll(rawBytes == null || rawBytes.isEmpty ? const [] : (jsonDecode(rawBytes) as List).cast<Map>().map((e) => Map<String, dynamic>.from(e)));
      _outboxFiles
        ..clear()
        ..addAll(rawFiles == null || rawFiles.isEmpty ? const [] : (jsonDecode(rawFiles) as List).cast<Map>().map((e) => _PendingFile.fromJson(Map<String, dynamic>.from(e))));
    } catch (e) {
      debugPrint('กู้คืน outbox D2D ล้มเหลว: $e');
    }
  }

  // ลายเซ็นไฟล์: ใช้ขนาด + sha1 ของส่วนหัวไฟล์ (สูงสุด 64KB) เพื่อกันลูป/ซ้ำ
  Future<String> _signatureForFile(String path) async {
    try {
      final f = File(path);
      final len = await f.length();
      final cap = len < 64 * 1024 ? len : 64 * 1024;
      final head = await f.openRead(0, cap).fold<List<int>>(<int>[], (prev, chunk) {
        prev.addAll(chunk);
        return prev;
      });
      final digest = crypto.sha1.convert(head);
      return '$len:${digest.toString()}';
    } catch (e) {
      // กรณีอ่านไฟล์ไม่ได้ ให้ fallback เป็น path+timestamp เพื่อลดโอกาสชนกัน
      return 'err:${path}_${DateTime.now().millisecondsSinceEpoch}';
    }
  }

  Future<void> connectToDevice(String deviceId) async {
    if (!_isAndroid) {
      debugPrint('การเชื่อมต่อ Nearby ใช้ได้เฉพาะ Android');
      return;
    }
    try {
      await _nearby.requestConnection(
        _myDeviceId ?? 'User',
        deviceId,
        onConnectionInitiated: _onConnectionInitiated,
        onConnectionResult: _onConnectionResult,
        onDisconnected: _onDisconnected,
      );
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดในการเชื่อมต่ออุปกรณ์: $e');
      rethrow;
    }
  }

  Future<void> disconnectFromDevice(String deviceId) async {
    if (!_isAndroid) return;
    try {
      await _nearby.disconnectFromEndpoint(deviceId);
      _connectedDevices.remove(deviceId);
      _updateDeviceConnection(deviceId, false);
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดในการตัดการเชื่อมต่ออุปกรณ์: $e');
      rethrow;
    }
  }

  Future<void> setAdvertising(bool enable) async {
    if (enable && !_isAdvertising) {
      await startAdvertising();
    } else if (!enable && _isAdvertising) {
      await stopAdvertising();
    }
  }

  Future<void> setBrowsing(bool enable) async {
    if (enable && !_isBrowsing) {
      await startBrowsing();
    } else if (!enable && _isBrowsing) {
      await stopBrowsing();
    }
  }

  // เพิ่ม: ให้ UI ใช้เช็ค "ฉัน" ได้ทั้งสองแบบเสมอ (กันข้อความช่วงก่อนรู้ myDeviceId ขึ้นผิดด้าน)
  Set<String> get selfIds {
    final s = <String>{};
    if (_myDeviceId != null && _myDeviceId!.isNotEmpty) s.add(_myDeviceId!);
    if (_runtimeId != null && _runtimeId!.isNotEmpty) s.add(_runtimeId!);
    return s;
  }

  // เพิ่ม: ไอดีหลักสำหรับ “ใส่ลง senderId ตอนส่งข้อความ”
  String? get primarySelfId => (_myDeviceId != null && _myDeviceId!.isNotEmpty) ? _myDeviceId : _runtimeId;

  // เพิ่ม: ตั้ง runtime fallback id หนึ่งครั้ง (เรียกตั้งแต่เปิดหน้าแชท)
  void setRuntimeFallbackId(String id) {
    if ((_runtimeId == null || _runtimeId!.isEmpty) && id.isNotEmpty) {
      _runtimeId = id;
      notifyListeners();
    }
  }

  void _addOrUpdateDevice(Device device) {
    final index = _devices.indexWhere((d) => d.id == device.id);
    if (index >= 0) {
      _devices[index] = device;
    } else {
      _devices.add(device);
    }
    notifyListeners();
  }

  void _removeDevice(String deviceId) {
    _devices.removeWhere((d) => d.id == deviceId);
    notifyListeners();
  }

  void _updateDeviceConnection(String deviceId, bool isConnected) {
    final index = _devices.indexWhere((d) => d.id == deviceId);
    if (index >= 0) {
      _devices[index] = _devices[index].copyWith(
        isConnected: isConnected,
        lastSeen: DateTime.now(),
      );
      notifyListeners();
    }
  }

  // อ่าน presence ตาม endpointId (ตรงๆ)
  PresenceInfo? presenceForEndpoint(String endpointId) => _peerPresence[endpointId];

  // อ่าน presence ตาม threadId:
  // - ถ้า threadId คือ endpointId -> คืนค่าได้ทันที
  // - ถ้าเป็น persistent id (deviceId) -> ไล่หา endpoint ที่ map ถึง id นั้น
  PresenceInfo? presenceForThread(String threadId) {
    // กรณี threadId เป็น endpointId
    final direct = _peerPresence[threadId];
    if (direct != null) return direct;
    // กรณี threadId เป็น persistent id (deviceId)
    try {
      final ep = _peerIdByEndpoint.entries
          .firstWhere((e) => e.value == threadId, orElse: () => const MapEntry('', ''))
          .key;
      if (ep.isNotEmpty) return _peerPresence[ep];
    } catch (_) {}
    return null;
  }

  // คืนชุด endpointId สำหรับ thread ที่ระบุ:
  // - ถ้าเป็น endpointId และเชื่อมอยู่ -> ส่งกลับ endpoint นั้น
  // - ถ้าเป็น deviceId -> map หา endpoint ที่จับคู่
  // - ไม่พบ/ไม่ระบุ -> ส่งทุก endpoint (fallback)
  Iterable<String> _endpointsForThread(String? threadId) {
    // ถ้าไม่ได้ระบุ threadId -> ถือว่าส่ง "กระจายถึงทุก endpoint ที่เชื่อมอยู่"
    if (threadId == null || threadId.isEmpty) return _connectedDevices.keys;
    if (_connectedDevices.containsKey(threadId)) return <String>[threadId];
    final eps = _peerIdByEndpoint.entries
        .where((e) => e.value == threadId)
        .map((e) => e.key)
        .toList(growable: false);
    return eps.isNotEmpty ? eps : _connectedDevices.keys;
  }

  // ลงทะเบียนรอ ack ของข้อความ พร้อมตัวจับเวลา fallback
  void _registerPendingAck(String messageId, String threadId) {
    // ยกเลิกตัวเก่าถ้ามี
    _ackTimers.remove(messageId)?.cancel();
    _pendingAck[messageId] = threadId;
    _ackTimers[messageId] = Timer(const Duration(milliseconds: _ackTimeoutMs), () {
      final tid = _pendingAck.remove(messageId);
      _ackTimers.remove(messageId);
      if (tid != null) {
        // fallback: ไม่มี ack ภายในเวลา -> ถือว่าส่งออกแล้วอย่างน้อยจากเครื่องเรา
        _onMarkSent?.call(tid, messageId);
      }
    });
  }

  // ช่วยเช็คว่า endpoint นี้เชื่อมต่ออยู่แล้วหรือไม่ (กันกดเชื่อมซ้ำ)
  bool isEndpointConnected(String endpointId) => _connectedDevices.containsKey(endpointId);

  Future<void> refreshNearby() async {
    // รีเฟรชแบบ hard reset: เหมือนปิด-เปิดแอปใหม่
    if (!_isAndroid) return;
    try {
      final wasAd = _isAdvertising;
      final wasDisc = _isBrowsing;

      // 1) หยุดทุกอย่าง
      try { await _nearby.stopAllEndpoints(); } catch (_) {}
      try { if (_isBrowsing) await _nearby.stopDiscovery(); } catch (_) {}
      try { if (_isAdvertising) await _nearby.stopAdvertising(); } catch (_) {}

      // 2) ล้างสถานะการเชื่อมต่อ/แผนที่/ตัวจับเวลา
      _connectedDevices.clear();
      _boundEndpoints.clear();
      _peerPresence.clear();
      _peerIdByEndpoint.clear();
      _presenceTimer?.cancel();
      _ackTimers.values.forEach((t) => t.cancel());
      _ackTimers.clear();
      _pendingAck.clear();

      // 3) ล้าง/รีเซ็ตอุปกรณ์ให้สแกนใหม่สะอาด
      _devices.clear();
      notifyListeners();

      // เว้นจังหวะสั้นๆ ให้ระบบปิด session เก่าแทบจริงๆ
      await Future<void>.delayed(const Duration(milliseconds: 300));

      // 4) เริ่มโหมดเดิมกลับมา
      if (wasAd) await startAdvertising();
      if (wasDisc) await startBrowsing(); // จะเรียก _startDiscoveryPulse ภายในเอง

      // 5) ส่ง presence ทันที และตั้ง beacon ใหม่
      _sendPresenceNow();
      _startOrStopPresenceBeacon();
    } catch (e) {
      debugPrint('refreshNearby (hard reset) ล้มเหลว: $e');
    }
  }

  // ===== ยูทิล “ระยะห่าง” (เมตร) แบบเรียลไทม์จาก presence.lat/lon =====
  double? distanceMetersToEndpoint(String endpointId) {
    final meLat = _myLat, meLon = _myLon;
    final info = _peerPresence[endpointId];
    if (meLat == null || meLon == null || info == null || info.lat == null || info.lon == null) return null;
    return _haversineMeters(meLat, meLon, info.lat!, info.lon!);
  }

  double? distanceMetersToThread(String threadId) {
    final meLat = _myLat, meLon = _myLon;
    final info = presenceForThread(threadId);
    if (meLat == null || meLon == null || info == null || info.lat == null || info.lon == null) return null;
    return _haversineMeters(meLat, meLon, info.lat!, info.lon!);
  }

  // เพิ่ม: คืนค่าดีเลย์ของ presence สำหรับ thread ปัจจุบัน (ms)
  int? presenceDelayMsForThread(String threadId) {
    final info = presenceForThread(threadId);
    return info?.transportMs;
  }

  double _haversineMeters(double lat1, double lon1, double lat2, double lon2) {
    const R = 6371000.0;
    final dLat = (lat2 - lat1) * (3.141592653589793 / 180.0);
    final dLon = (lon2 - lon1) * (3.141592653589793 / 180.0);
    final a = (sin(dLat / 2) * sin(dLat / 2)) +
        cos(lat1 * (3.141592653589793 / 180.0)) *
        cos(lat2 * (3.141592653589793 / 180.0)) *
        (sin(dLon / 2) * sin(dLon / 2));
    final c = 2 * atan2(sqrt(a), sqrt(1 - a));
    return R * c;
  }

  @override
  void dispose() {
    if (_isAndroid) {
      stopAdvertising();
      stopBrowsing();
      _nearby.stopAllEndpoints();
    }
    // ยกเลิกตัวจับเวลา ack ทั้งหมด
    _ackTimers.values.forEach((t) => t.cancel());
    _ackTimers.clear();
    _pendingAck.clear();
    _presenceTimer?.cancel();
    _boundEndpoints.clear();
    _peerIdByEndpoint.clear();
    _preferredThreadId = null; // เคลียร์ค่าเป้าหมาย
    _posSub?.cancel(); // ปิดสตรีมตำแหน่ง
    _stopDiscoveryPulse(); // ปิดตัวจับเวลา pulse
    super.dispose();
  }

  // ส่ง presence ปัจจุบันไปยัง peer ที่เชื่อมอยู่ (มี throttle)
  Future<void> _sendPresenceNow({bool force = false}) async {
    if (!_isAndroid) return;
    if (_connectedDevices.isEmpty) return;

    final now = DateTime.now();
    if (!force && _lastPresenceSentAt != null) {
      final diff = now.difference(_lastPresenceSentAt!).inMilliseconds;
      if (diff < _presenceMinMs) return;
    }
    _lastPresenceSentAt = now;

    final payload = jsonEncode({
      'kind': 'presence',
      'mode': _myPresence.name,            // idle | sos | rescue
      'name': _myDisplayName,
      'deviceId': _myDeviceId ?? _runtimeId ?? '',
      if (_myLat != null && _myLon != null) 'lat': _myLat,
      if (_myLat != null && _myLon != null) 'lon': _myLon,
      'ts': now.toIso8601String(),
      // เพิ่ม: TTL สำหรับรีเลย์ presence
      'pttl': _presenceRelayTtl,
    });
    final bytes = Uint8List.fromList(utf8.encode(payload));

    for (final ep in _connectedDevices.keys) {
      try {
        await _nearby.sendBytesPayload(ep, bytes);
      } catch (_) {}
    }
  }

  // จัดการตัวจับเวลา presence beacon (ส่งซ้ำทุกระยะเมื่อโหมดทำงาน)
  void _startOrStopPresenceBeacon() {
    if (!_isAndroid) return;
    _presenceTimer?.cancel();

    final shouldRun = _isAdvertising || _isBrowsing || _connectedDevices.isNotEmpty;
    if (shouldRun && _myPresence != PresenceMode.idle) {
      // ส่งครั้งแรก แล้วตั้ง periodic (ตัวส่งเองยังเคารพ throttle)
      try {
        _sendPresenceNow();
      } catch (_) {}
      _presenceTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        _sendPresenceNow();
      });
    } else {
      _presenceTimer = null;
    }
  }

  // ตัวนับจำนวนที่ forward ต่อ (มีอยู่แล้วแต่ยังไม่มี public getter/summary)
  int _relayMsgCount = 0;
  int _relayFileCount = 0;

  // public getters
  int get relayMessageCount => _relayMsgCount;
  int get relayFileCount => _relayFileCount;
  int get relayTtlBytes => _relayTtlBytes;
  int get relayTtlFiles => _relayTtlFiles;

  // สรุปสถานะรีเลย์ (ปรับให้เข้าใจง่าย)
  String relaySummary() {
    if (!isRelayOn()) return 'ปิด (ยังไม่ส่งต่อ)';
    return 'ทำงาน ส่งต่อข้อความแล้ว: $_relayMsgCount | ไฟล์: $_relayFileCount (สูงสุด ${_relayTtlBytes} ทอดข้อความ, ${_relayTtlFiles} ทอดไฟล์)';
  }

  // public wrapper สำหรับ UI/จุดอื่นๆ ที่เรียกใช้งาน
  bool isRelayOn() => _isRelayOn();

  // ...existing code (ภายใน _onPayloadReceived ส่วน relay ข้อความ เพิ่ม _relayMsgCount แล้ว notifyListeners)...
  // ...existing code (ภายใน onPayloadTransferUpdate SUCCESS ส่วนไฟล์ เพิ่ม _relayFileCount แล้ว notifyListeners)...
}