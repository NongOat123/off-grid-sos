/// ข้อมูลอุปกรณ์ที่พบ/เชื่อมต่อผ่าน Nearby
/// - ใช้แสดงบนหน้าจออุปกรณ์ใกล้เคียง
class Device {
  /// ไอดีภายในระบบ (เชื่อมโยงกับ endpointId ของ Nearby)
  final String id;
  /// ชื่อที่แสดงของอุปกรณ์
  final String name;
  /// true = เชื่อมต่อแล้ว, false = เห็นเฉยๆ ยังไม่เชื่อม
  final bool isConnected;
  /// เวลาเห็นครั้งล่าสุด (ช่วยเรียง/บอกผู้ใช้ว่าเพิ่งเห็นเมื่อไร)
  final DateTime lastSeen;

  Device({
    required this.id,
    required this.name,
    required this.isConnected,
    required this.lastSeen,
  });

  /// สร้างสำเนาที่แก้บางฟิลด์ได้ (immutable pattern)
  Device copyWith({
    String? id,
    String? name,
    bool? isConnected,
    DateTime? lastSeen,
  }) {
    return Device(
      id: id ?? this.id,
      name: name ?? this.name,
      isConnected: isConnected ?? this.isConnected,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }
}
