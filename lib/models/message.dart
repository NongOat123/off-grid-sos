/// ประเภทของข้อความในระบบ
/// - text: ข้อความปกติ
/// - sos: ข้อความแจ้ง SOS (เน้น/ใช้สี)
/// - location: แชร์พิกัด (มี lat/lon)
/// - media: สื่อ (ภาพ/วิดีโอ/เสียง)
enum MessageType { text, sos, location, media }

/// สถานะการส่ง/ซิงก์ของข้อความ
/// - pending: เพิ่งเพิ่ม เข้าคิวออฟไลน์
/// - sent: ส่งผ่าน Nearby แล้ว (ยังไม่เขียน Cloud)
/// - synced: เขียนขึ้น Firestore แล้ว (และ/หรืออัปโหลดสื่อเสร็จ)
enum MessageStatus { pending, sent, synced }

/// โครงสร้างข้อความ 1 รายการ
/// - ถ้าเป็นสื่อ: filePath (local) + fileUrl (Supabase)
/// - ถ้าเป็นตำแหน่ง: latitude/longitude
class Message {
  /// รหัสข้อความ (ไทม์สแตมป์เป็นสตริง)
  final String id;
  /// รหัส/ชื่อผู้ส่ง (ฝั่งเครื่อง)
  final String senderId;
  final String senderName;
  /// เนื้อหา/คำอธิบาย
  final String content;
  /// ชนิดข้อความ
  final MessageType type;
  /// เวลาสร้างข้อความ
  final DateTime timestamp;
  /// พิกัด (สำหรับ SOS/ตำแหน่ง)
  final double? latitude;
  final double? longitude;
  /// ที่อยู่ไฟล์ในเครื่องนี้ (อาจเป็น content:// หรือ file://)
  final String? filePath;
  /// MIME type (เช่น image/jpeg, video/mp4) หรือ image/* ขณะสร้าง
  final String? mimeType;
  /// threadId ที่ใช้จัดเก็บ/โหลดบทสนทนา
  final String? peerId;
  /// URL ไฟล์บน Cloud (Supabase)
  final String? fileUrl;
  /// สถานะการส่ง/ซิงก์
  final MessageStatus? status;

  Message({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.content,
    required this.type,
    required this.timestamp,
    this.latitude,
    this.longitude,
    this.filePath,
    this.mimeType,
    this.peerId,
    this.fileUrl,
    this.status, // ถ้าเป็น null (ประวัติเก่า) ให้ถือว่า synced
  });

  /// แปลงเป็น Map สำหรับเก็บลง Hive/Firestore
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'senderId': senderId,
      'senderName': senderName,
      'content': content,
      'type': type.toString(),
      'timestamp': timestamp.toIso8601String(),
      'latitude': latitude,
      'longitude': longitude,
      'filePath': filePath,
      'mimeType': mimeType,
      'peerId': peerId,
      'fileUrl': fileUrl,
      'status': status?.toString(),
    };
  }

  /// สร้างจาก Map: รองรับ status ทั้งรูปแบบ e.toString() และ e.name
  factory Message.fromJson(Map<String, dynamic> json) {
    MessageStatus? status;
    final rawStatus = json['status'];
    if (rawStatus is String) {
      // รองรับทั้ง 'MessageStatus.sent' และ 'sent'
      status = MessageStatus.values.firstWhere(
        (e) => e.toString() == rawStatus || e.name == rawStatus,
        orElse: () => MessageStatus.synced,
      );
    }
    return Message(
      id: json['id'],
      senderId: json['senderId'],
      senderName: json['senderName'],
      content: json['content'],
      type: MessageType.values.firstWhere(
        (e) => e.toString() == json['type'],
      ),
      timestamp: DateTime.parse(json['timestamp']),
      latitude: json['latitude'],
      longitude: json['longitude'],
      filePath: json['filePath'],
      mimeType: json['mimeType'],
      peerId: json['peerId'],
      fileUrl: json['fileUrl'],
      status: status ?? MessageStatus.synced, // ค่าเริ่มต้นสำหรับประวัติเก่า
    );
  }

  /// สร้างสำเนาแก้ไขบางฟิลด์ (immutable pattern)
  Message copyWith({
    String? id,
    String? senderId,
    String? senderName,
    String? content,
    MessageType? type,
    DateTime? timestamp,
    double? latitude,
    double? longitude,
    String? filePath,
    String? mimeType,
    String? peerId,
    String? fileUrl,
    MessageStatus? status,
  }) {
    return Message(
      id: id ?? this.id,
      senderId: senderId ?? this.senderId,
      senderName: senderName ?? this.senderName,
      content: content ?? this.content,
      type: type ?? this.type,
      timestamp: timestamp ?? this.timestamp,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      filePath: filePath ?? this.filePath,
      mimeType: mimeType ?? this.mimeType,
      peerId: peerId ?? this.peerId,
      fileUrl: fileUrl ?? this.fileUrl,
      status: status ?? this.status,
    );
  }
}
