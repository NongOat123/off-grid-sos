import 'package:flutter/material.dart'; // UI หน้าดูแผนที่เต็ม
import 'package:flutter_map/flutter_map.dart'; // วิดเจ็ตแผนที่จาก OpenStreetMap (ไม่ต้องใช้ Google Maps)
import 'package:geolocator/geolocator.dart'; // ขอสิทธิ์และอ่านพิกัดปัจจุบันของเครื่อง
import 'package:latlong2/latlong.dart'; // โครงสร้าง LatLng สำหรับใช้งานกับ flutter_map
import 'package:connectivity_plus/connectivity_plus.dart'; // ตรวจสถานะเครือข่าย (มีเน็ต/ไม่มีเน็ต)

/// หน้าดูแผนที่เต็มของตำแหน่งที่แชร์
/// - ใช้ OpenStreetMap ผ่าน flutter_map (ไม่พึ่ง Google Maps)
/// - ปักหมุดปลายทาง และถ้ารู้พิกัด “ฉัน” จะวาดเส้นเชื่อมให้
class LocationMapScreen extends StatefulWidget {
  final double lat;
  final double lon;
  final String? title;

  const LocationMapScreen({
    super.key,
    required this.lat,
    required this.lon,
    this.title,
  });

  @override
  State<LocationMapScreen> createState() => _LocationMapScreenState();
}

class _LocationMapScreenState extends State<LocationMapScreen> {
  /// _me = ตำแหน่งปัจจุบัน (อาจเป็น null ถ้าไม่ได้สิทธิ์/ไม่เปิด GPS)
  /// _map = คอนโทรลเลอร์ไว้เลื่อนกล้องไปจุดต่างๆ
  Position? _me;
  final MapController _map = MapController();
  bool _onlineTiles = true; // true = โหลดแผนที่พื้น (OSM) ได้, false = โหมดออฟไลน์

  @override
  void initState() {
    super.initState();
    _getMyLocation();
    _checkConnectivity(); // เช็กครั้งแรกว่าโหลด Tile ได้ไหม
  }

  /// ขอสิทธิ์/อ่านพิกัดฉัน แล้วอัปเดต UI (มีผลกับเส้นทางและปุ่ม “ไปที่ฉัน”)
  Future<void> _getMyLocation() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return;
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
        if (perm == LocationPermission.denied) return;
      }
      final pos = await Geolocator.getCurrentPosition();
      if (!mounted) return;
      setState(() => _me = pos);
    } catch (_) {}
  }

  Future<void> _checkConnectivity() async {
    final conn = await Connectivity().checkConnectivity();
    final hasNetwork = conn != ConnectivityResult.none;
    if (!mounted) return;
    setState(() => _onlineTiles = hasNetwork);
  }

  @override
  Widget build(BuildContext context) {
    // สร้าง LatLng สำหรับปลายทาง/ตำแหน่งของฉัน
    final dest = LatLng(widget.lat, widget.lon);
    final me = _me != null ? LatLng(_me!.latitude, _me!.longitude) : null;

    return Scaffold(
      appBar: AppBar(
        // ชื่อหัวข้อ = title ที่แนบมากับข้อความ (ถ้ามี)
        title: Text(widget.title?.isNotEmpty == true ? widget.title! : 'ตำแหน่งที่แชร์'),
      ),
      body: Column(
        children: [
          if (!_onlineTiles)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: Colors.amber.shade100,
              child: Row(
                children: const [
                  Icon(Icons.wifi_off, size: 16, color: Colors.black54),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'ออฟไลน์: ไม่สามารถโหลดแผนที่พื้นได้ จะแสดงเฉพาะหมุดและเส้นทาง',
                      style: TextStyle(fontSize: 12.5, color: Colors.black87),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Container(
              color: Colors.grey.shade200, // พื้นหลังเทาเมื่อไม่มี Tile
              child: FlutterMap(
                mapController: _map,
                options: MapOptions(
                  // initialCenter = เริ่มที่จุดปลายทาง
                  initialCenter: dest,
                  initialZoom: 15,
                ),
                children: [
                  // แสดง TileLayer เฉพาะเมื่อออนไลน์
                  if (_onlineTiles)
                    TileLayer(
                      urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'off_grid_sos',
                    ),
                  // วาดเส้นทางระหว่าง “ฉัน” -> “จุดปลายทาง” (ถ้ารู้ตำแหน่งฉัน)
                  if (me != null)
                    PolylineLayer(
                      polylines: [
                        Polyline(points: [me, dest], color: Colors.blue, strokeWidth: 4),
                      ],
                    ),
                  // หมุดปลายทาง (แดง) และหมุดฉัน (น้ำเงิน)
                  MarkerLayer(
                    markers: [
                      // จุดปลายทาง
                      Marker(
                        point: dest,
                        width: 44,
                        height: 44,
                        child: const Icon(Icons.place, color: Colors.red, size: 36),
                      ),
                      // จุดของฉัน
                      if (me != null)
                        Marker(
                          point: me,
                          width: 44,
                          height: 44,
                          child: const Icon(Icons.my_location, color: Colors.blue, size: 30),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      // ปุ่มลัดเลื่อนกล้องไป “ฉัน” และ “ปลายทาง”
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (me != null)
            FloatingActionButton.small(
              heroTag: 'me',
              onPressed: () => _map.move(me, 16),
              child: const Icon(Icons.my_location),
            ),
          const SizedBox(height: 8),
          FloatingActionButton(
            heroTag: 'dest',
            onPressed: () => _map.move(dest, 16),
            backgroundColor: Colors.red,
            child: const Icon(Icons.place),
          ),
        ],
      ),
    );
  }
}
