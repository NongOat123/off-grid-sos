import 'dart:convert'; // แปลงข้อมูลเป็น/จาก JSON (เช่น payload presence และข้อความ)
import 'package:flutter/foundation.dart'; // ChangeNotifier ให้ UI อัปเดตได้ + debugPrint สำหรับ log
import 'package:nearby_connections/nearby_connections.dart'; // API Nearby (โฆษณา/ค้นหา/เชื่อม/ส่งข้อมูลระยะใกล้ แบบ BYTES/FILE)
import 'package:permission_handler/permission_handler.dart'; // ขอสิทธิ์ใช้งาน (Bluetooth, ที่ตั้ง, สื่อ, การแจ้งเตือน) และพาไปหน้า Settings ได้
import 'package:device_info_plus/device_info_plus.dart'; // อ่านข้อมูลอุปกรณ์/Android SDK ใช้สร้างหรืออ้างอิง deviceId
import 'package:mime/mime.dart'; // เดา MIME ของไฟล์จากนามสกุล/ไบต์ส่วนหัว เพื่อรู้ว่าเป็นภาพ/วิดีโอ/เสียง
import 'package:path_provider/path_provider.dart'; // หาโฟลเดอร์ชั่วคราวในเครื่อง (ไว้คัดลอกไฟล์ที่รับจาก content://)
import 'package:crypto/crypto.dart' as crypto; // สำหรับทำแฮช (SHA‑1) ใช้สร้าง “ลายเซ็นไฟล์” กันส่งซ้ำ/วนลูป
import 'package:shared_preferences/shared_preferences.dart'; // เก็บคิวส่ง D2D (outbox) และค่าตั้งค่า multi‑hop ไว้ในเครื่อง
import '../models/device.dart'; // โครงสร้างข้อมูล “อุปกรณ์” (ใช้แสดงในรายการและเก็บสถานะ)
import '../models/message.dart'; // โครงสร้าง “ข้อความ” และ enum ประเภท/สถานะ
import 'dart:async'; // Timer และ StreamSubscription (จับเวลา ack, presence beacon, retry)
import 'dart:io'; // File/Platform ใช้ตรวจแพลตฟอร์มและจัดการไฟล์ที่จะส่ง/รับ
import 'dart:typed_data'; // Uint8List สำหรับสร้าง/รับ payload แบบ BYTES

enum PresenceMode { idle, sos, rescue }

class PresenceInfo {
  final String name;
  final PresenceMode mode;
  final DateTime lastSeen;
  PresenceInfo({required this.name, required this.mode, required this.lastSeen});

  PresenceInfo copyWith({String? name, PresenceMode? mode, DateTime? lastSeen}) => PresenceInfo(
        name: name ?? this.name,
        mode: mode ?? this.mode,
        lastSeen: lastSeen ?? this.lastSeen,
      );
}

// ย้ายมาประกาศระดับไฟล์ (top-level)
class _PendingFile {
  final String path;
  final String? messageId;
  _PendingFile(this.path, this.messageId);

  // serialize สำหรับ persist outbox
  Map<String, dynamic> toJson() => {'path': path, 'messageId': messageId};
  factory _PendingFile.fromJson(Map<String, dynamic> m) =>
      _PendingFile(m['path'] as String, (m['messageId'] as String?));
}

class ConnectionService extends ChangeNotifier {
  final Nearby _nearby = Nearby();
  final List<Device> _devices = [];
  bool _isAdvertising = false;
  bool _isBrowsing = false;
  String? _myDeviceId;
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

  // ตั้งค่า Multi-hop (โหลดจาก SharedPreferences)
  bool _relayEnabled = true;   // โหมดแมนนวล (ใช้เมื่อปิดโหมดอัจฉริยะ)
  int _relayTtlBytes = 3;
  int _relayTtlFiles = 2;
  bool _relaySmart = true;     // โหมดอัจฉริยะ: เปิดตามสถานะ SOS/หน่วยกู้ภัย (ค่าเริ่มต้นเปิด)

  // helper: สถานะรีเลย์ที่ใช้งานจริง (อัจฉริยะ > แมนนวล)
  bool _isRelayOn() => _relaySmart ? (_myPresence != PresenceMode.idle) : _relayEnabled;

  // callback ให้ MessageService markSent เมื่อส่งสำเร็จ (ทันที/จากคิว)
  void Function(String threadId, String messageId)? _onMarkSent;
  void setOnMarkSent(void Function(String threadId, String messageId) handler) {
    _onMarkSent = handler;
  }

  // Presence state
  PresenceMode _myPresence = PresenceMode.idle;
  String _myDisplayName = 'ฉัน';
  Timer? _presenceTimer;
  final Map<String, PresenceInfo> _peerPresence = {}; // endpointId -> presence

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

  // ช่วยให้ UI เช็คสถานะการเชื่อมต่อได้ง่าย
  bool get hasConnection => _connectedDevices.isNotEmpty;
  int get connectedCount => _connectedDevices.length;

  void Function(Message)? _onIncomingMessage;

  void setOnIncomingMessage(void Function(Message) handler) {
    _onIncomingMessage = handler;
  }

  // แผนที่รอรับ ack และตัวจับเวลา (ใช้สำหรับ BYTES เท่านั้น)
  final Map<String, String> _pendingAck = {};   // messageId -> threadId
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

      final perms = <Permission>[
        Permission.bluetooth,
        Permission.bluetoothConnect,
        Permission.bluetoothScan,
        Permission.bluetoothAdvertise,
        Permission.locationWhenInUse,
        Permission.location,
        Permission.nearbyWifiDevices,
      ];

      // Android 13+ ต้องขอสิทธิ์สื่อแยกประเภท + การแจ้งเตือน
      if (sdkInt >= 33) {
        perms.addAll([
          Permission.photos, // READ_MEDIA_IMAGES
          Permission.videos, // READ_MEDIA_VIDEO
          Permission.audio,  // READ_MEDIA_AUDIO
          Permission.notification, // สำหรับ foreground notification
        ]);
      } else {
        // Android 12- ลงไป ใช้สิทธิ์ storage เดิม
        perms.add(Permission.storage);
      }

      final statuses = await perms.request();

      // ถ้าผู้ใช้บล็อกถาวร ให้พาไปหน้า Settings
      final permanentlyDenied = statuses.values.any((s) => s.isPermanentlyDenied);
      if (permanentlyDenied) {
        await openAppSettings();
      }
      return statuses.values.every((s) => s.isGranted);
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
        _myDeviceId = androidInfo.id;
      } else {
        // นอก Android: กำหนดชั่วคราวเพื่อให้ส่วนอื่นใช้งานได้
        _myDeviceId = DateTime.now().millisecondsSinceEpoch.toString();
      }
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดระหว่างเริ่มต้น: $e');
      _myDeviceId = DateTime.now().millisecondsSinceEpoch.toString();
    }
    // โหลด outbox และตั้งค่า Multi-hop เมื่อเริ่มต้น
    await _restoreOutbox();         // กู้คิว D2D ที่ยังค้างจากรอบก่อน
    await reloadRelaySettings();    // โหลดค่าการตั้งค่า Multi-hop
  }

  // โหลดการตั้งค่า Multi-hop จาก SharedPreferences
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

  // ตั้งค่าโหมดและกระจาย presence
  void setPresenceMode(PresenceMode mode, {required String myName}) {
    _myPresence = mode;
    _myDisplayName = myName;
    _startOrStopPresenceBeacon();
    _sendPresenceNow();
    notifyListeners();
  }

  void _startOrStopPresenceBeacon() {
    _presenceTimer?.cancel();
    if (_myPresence != PresenceMode.idle && _connectedDevices.isNotEmpty && _isAndroid) {
      _presenceTimer = Timer.periodic(const Duration(seconds: 10), (_) => _sendPresenceNow());
    } else {
      _presenceTimer = null;
    }
  }

  void _sendPresenceNow() {
    if (!_isAndroid) return;
    if (_connectedDevices.isEmpty) return;
    final payload = jsonEncode({
      'kind': 'presence',
      'mode': _myPresence.name,
      'name': _myDisplayName,
      'deviceId': _myDeviceId ?? 'unknown',
      'ts': DateTime.now().toIso8601String(),
    });
    for (var endpointId in _connectedDevices.keys) {
      _nearby.sendBytesPayload(endpointId, Uint8List.fromList(utf8.encode(payload)));
    }
  }

  Future<void> startAdvertising() async {
    if (!_isAndroid) {
      debugPrint('Nearby ใช้งานได้เฉพาะ Android');
      return;
    }
    try {
      bool result = await _nearby.startAdvertising(
        _myDeviceId ?? 'User',
        Strategy.P2P_CLUSTER,
        onConnectionInitiated: _onConnectionInitiated,
        onConnectionResult: _onConnectionResult,
        onDisconnected: _onDisconnected,
      );
      if (result) {
        _isAdvertising = true;
        notifyListeners();
        // ส่ง presence ครั้งแรกทันทีหลังเริ่มโหมด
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
      bool result = await _nearby.startDiscovery(
        _myDeviceId ?? 'User',
        Strategy.P2P_CLUSTER,
        onEndpointFound: _onEndpointFound,
        onEndpointLost: _onEndpointLost,
      );
      if (result) {
        _isBrowsing = true;
        notifyListeners();
        _sendPresenceNow();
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
      name: name,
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
                  final tmp = await getTemporaryDirectory();
                  final dest = '${tmp.path}/nearby_${update.id}';
                  final Object? result = await Nearby().copyFileAndDeleteOriginal(uriStr, dest);
                  if (result is bool) {
                    if (result) localPath = dest;
                  } else if (result is String) {
                    final String str = result;
                    localPath = str.isNotEmpty ? str : dest;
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
                final header = await f.openRead(0, 20).first; // อ่านไม่กี่ไบต์พอเดา MIME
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
              content: '', // แสดง preview แทน
              type: MessageType.media,
              timestamp: DateTime.now(),
              filePath: localPath ?? uriStr, // ถ้า copy ไม่สำเร็จ เก็บ uri เดิมไว้
              mimeType: mime,
              peerId: tid,
            );
            _onIncomingMessage?.call(incoming);

            // Multi-hop สำหรับไฟล์: relay ต่อก็ต่อเมื่อ 'เปิดใช้งานจริง' (_isRelayOn) และยังมีงบ TTL
            if (_isRelayOn() && (localPath ?? '').isNotEmpty && _connectedDevices.isNotEmpty) {
              try {
                final sig = await _signatureForFile(localPath!);
                // กันลูปและตั้งงบ TTL เริ่มต้น (จากค่าตั้งค่า)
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
                      await _nearby.sendFilePayload(ep, localPath!);
                    } catch (e) {
                      debugPrint('relay ไฟล์ไป $ep ล้มเหลว: $e');
                    }
                  }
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

  void _onPayloadReceived(String endpointId, Payload payload) {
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
          _peerPresence[endpointId] = PresenceInfo(
            name: (name == null || name.isEmpty) ? 'คู่สนทนา' : name,
            mode: mode,
            lastSeen: DateTime.now(),
          );
          final peerDeviceId = (map['deviceId'] as String?)?.trim();
          if (peerDeviceId != null && peerDeviceId.isNotEmpty) {
            _peerIdByEndpoint[endpointId] = peerDeviceId;
          }
          notifyListeners();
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

          // แนบ peerId แบบ persistent ให้ข้อความขาเข้า แล้วส่งให้ UI
          final tid = _peerIdByEndpoint[endpointId] ?? endpointId;
          _onIncomingMessage?.call(incoming.copyWith(peerId: tid));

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
                _nearby.sendBytesPayload(ep, bytes);
              } catch (e) {
                debugPrint('relay ไป $ep ล้มเหลว: $e');
              }
            }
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
        // ...existing code... (เก็บ URI แล้วรอ SUCCESS เพื่อสร้าง Message media)
        final uri = payload.uri?.toString();
        _incomingFileUris[payload.id] = uri;
        debugPrint('เริ่มรับไฟล์ payloadId=${payload.id} uri=$uri');
      }
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดขณะแปลงข้อมูล: $e');
    }
  }

  Future<void> sendFile(File file, {String? messageId}) async {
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
        _outboxFiles.add(_PendingFile(file.path, messageId));
        debugPrint('คิวไฟล์รอส่งเมื่อเชื่อมต่อ: ${file.path}');
        return;
      }
      for (var endpointId in _connectedDevices.keys) {
        await _nearby.sendFilePayload(endpointId, file.path);
      }
      // แจ้งให้ MessageService ปรับสถานะเป็น "ส่งแล้ว"
      final tid = primaryThreadId;
      if (messageId != null && tid != null) {
        _onMarkSent?.call(tid, messageId);
      }
    } catch (e) {
      debugPrint('เกิดข้อผิดพลาดขณะส่งไฟล์: $e');
    }
  }

  Future<void> sendMessageJson(Message message) async {
    if (!_isAndroid) {
      debugPrint('ส่งข้อความ JSON ได้เฉพาะบน Android');
      return;
    }
    try {
      final Map<String, dynamic> body = message.toJson();
      // ใช้ TTL จากการตั้งค่า หาก 'เปิดใช้งานจริง' (_isRelayOn) มิฉะนั้นเป็น 0
      body['relayTtl'] = _isRelayOn() ? _relayTtlBytes : 0;
      body['originId'] = body['originId'] ?? (_myDeviceId ?? 'unknown');
      body['via'] = body['via'] ?? <String>[(_myDeviceId ?? 'unknown')];
      body['ackRequired'] = true;

      if (_connectedDevices.isEmpty) {
        _outboxBytes.add(body);
        await _persistOutbox();
        debugPrint('คิวข้อความรอส่งเมื่อเชื่อมต่อ: ${body['id']}');
        return;
      }

      final jsonStr = jsonEncode(body);
      final bytes = Uint8List.fromList(utf8.encode(jsonStr));
      for (var endpointId in _connectedDevices.keys) {
        await _nearby.sendBytesPayload(endpointId, bytes);
      }
      // รอ ack แทนการ markSent ทันที (มี fallback timeout)
      final tid = primaryThreadId;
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
          for (var endpointId in _connectedDevices.keys) {
            await _nearby.sendBytesPayload(endpointId, bytes);
          }
          // รอ ack หลัง flush เช่นกัน
          final tid = primaryThreadId;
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
          for (var endpointId in _connectedDevices.keys) {
            await _nearby.sendFilePayload(endpointId, pf.path);
          }
          final tid = primaryThreadId;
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
    super.dispose();
  }
}

