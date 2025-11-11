import 'dart:async';             // ใช้ StreamSubscription
import 'dart:math' show sin, cos, sqrt, atan2; // ใช้ในสูตร Haversine
import 'package:flutter/material.dart'; // UI หน้าดูแผนที่เต็ม
import 'package:flutter_map/flutter_map.dart'; // วิดเจ็ตแผนที่จาก OpenStreetMap (ไม่ต้องใช้ Google Maps)
import 'package:geolocator/geolocator.dart'; // ขอสิทธิ์และอ่านพิกัดปัจจุบันของเครื่อง
import 'package:latlong2/latlong.dart'; // โครงสร้าง LatLng สำหรับใช้งานกับ flutter_map
import 'package:connectivity_plus/connectivity_plus.dart'; // ตรวจสถานะเครือข่าย (มีเน็ต/ไม่มีเน็ต)
import 'package:permission_handler/permission_handler.dart'; // ขอสิทธิ์แบบ runtime ด้วย UI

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

  StreamSubscription<Position>? _posSub; // เพิ่ม: สายสตรีมตำแหน่ง
  double? _distM;                        // เพิ่ม: ระยะห่างล่าสุด (เมตร)
  bool _locDenied = false; // เพิ่ม: ธงบอกว่าผู้ใช้ปฏิเสธสิทธิ์

  @override
  void initState() {
    super.initState();
    _ensureLocationPermission().then((ok) {
      if (ok) {
        _getMyLocation();
        _checkConnectivity();
        _subscribePosStream();
      }
    });
  }

  @override
  void dispose() {
    _posSub?.cancel(); // เพิ่ม: ปิดสตรีมเมื่อออกจากหน้า
    super.dispose();
  }

  /// ขอสิทธิ์ Location ชัดเจนก่อนเรียก Geolocator (release-safe)
  Future<bool> _ensureLocationPermission() async {
    try {
      final status = await Permission.locationWhenInUse.status;
      if (status.isGranted || status.isLimited) {
        setState(() => _locDenied = false);
        return true;
      }
      final req = await Permission.locationWhenInUse.request();
      if (req.isGranted || req.isLimited) {
        setState(() => _locDenied = false);
        return true;
      }
      if (req.isPermanentlyDenied) {
        setState(() => _locDenied = true);
        return false;
      }
      setState(() => _locDenied = true);
      return false;
    } catch (_) {
      // ถ้าขอสิทธิ์ผ่าน permission_handler ไม่ได้ ให้ปล่อยให้ Geolocator ลองต่อ
      return true;
    }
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
      if (perm == LocationPermission.deniedForever) return;

      // 1) แสดงผลเร็วด้วยตำแหน่งล่าสุดที่เครื่องจำ (อาจเก่าเล็กน้อย)
      final last = await Geolocator.getLastKnownPosition();
      if (last != null) {
        _me = last;
        _recomputeDistance();         // คำนวณทันที ไม่ต้องรอขยับ
        if (mounted) setState(() {}); // อัปเดต UI ให้เห็นระยะอย่างรวดเร็ว
      }

      // 2) ขอพิกัดสด พร้อมกำหนด timeLimit กันรอนานเกิน
      Position? fresh;
      try {
        fresh = await Geolocator.getCurrentPosition(timeLimit: const Duration(seconds: 6));
      } catch (_) {
        fresh = null; // เงียบหาก timeout/ล้มเหลว จะคงค่า last ไว้
      }
      if (fresh != null) {
        _me = fresh;
        _recomputeDistance();         // คำนวณใหม่ด้วยค่าที่แม่นขึ้น
        if (mounted) setState(() {});
      }
    } catch (_) {}
  }

  Future<void> _checkConnectivity() async {
    final conn = await Connectivity().checkConnectivity();
    final hasNetwork = conn != ConnectivityResult.none;
    if (!mounted) return;
    setState(() => _onlineTiles = hasNetwork);
  }

  void _subscribePosStream() {
    try {
      _posSub?.cancel();
      _posSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.best,   // เด่นขึ้น
          distanceFilter: 1,                 // อัปเดตละเอียดขึ้น (ใกล้ real-time)
        ),
      ).listen((pos) {
        _me = pos;
        _recomputeDistance();
        if (mounted) setState(() {});
      });
    } catch (_) {}
  }

  void _recomputeDistance() {
    if (_me == null) { _distM = null; return; }
    _distM = _haversineMeters(_me!.latitude, _me!.longitude, widget.lat, widget.lon);
  }

  double _haversineMeters(double lat1, double lon1, double lat2, double lon2) {
    const R = 6371000.0;
    double dLat = (lat2 - lat1) * (3.141592653589793 / 180.0);
    double dLon = (lon2 - lon1) * (3.141592653589793 / 180.0);
    double a =
        (sin(dLat / 2) * sin(dLat / 2)) +
        cos(lat1 * (3.141592653589793 / 180.0)) *
        cos(lat2 * (3.141592653589793 / 180.0)) *
        (sin(dLon / 2) * sin(dLon / 2));
    double c = 2 * atan2(sqrt(a), sqrt(1 - a));
    return R * c;
  }

  String _fmtMeters(double m) => m < 1000 ? '${m.toStringAsFixed(0)} ม.' : '${(m / 1000).toStringAsFixed(1)} กม.';

  @override
  Widget build(BuildContext context) {
    // สร้าง LatLng สำหรับปลายทาง/ตำแหน่งของฉัน
    final dest = LatLng(widget.lat, widget.lon);
    final me = _me != null ? LatLng(_me!.latitude, _me!.longitude) : null;

    return Scaffold(
      appBar: AppBar(
        // ชื่อหัวข้อ = title ที่แนบมากับข้อความ (ถ้ามี)
        title: Text(widget.title?.isNotEmpty == true ? widget.title! : 'ตำแหน่งที่แชร์'),
        // หมายเหตุ: สีพื้นหลัง/สีตัวอักษรของหัวแอป ใช้ค่าจากธีมหลัก (กำหนดใน main.dart)
        // - พื้นหลัง: สีหลัก (แดง)
        // - ตัวหนังสือ/ไอคอน: สีตัด (ขาว) เพื่อให้คอนทราสต์สูง
      ),
      body: Column(
        children: [
          if (_locDenied)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: Colors.red.shade100,
              child: Row(
                children: [
                  const Icon(Icons.location_off, size: 16, color: Colors.black54),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'ไม่ได้อนุญาตตำแหน่ง: แสดงระยะห่าง/พิกัดไม่ได้',
                      style: TextStyle(fontSize: 12.5, color: Colors.black87),
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      await openAppSettings();
                    },
                    child: const Text('ไปตั้งค่า'),
                  ),
                ],
              ),
            ),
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
              // เปลี่ยนมาใช้ Stack ซ้อน FlutterMap + overlay (อย่าวาง Positioned ใน children ของ FlutterMap)
              child: Stack(
                children: [
                  FlutterMap(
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
                  // ย้าย overlay มาซ้อนทับ “นอก” FlutterMap
                  Positioned(
                    top: 12,
                    left: 12,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // ระยะห่าง
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.6),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.social_distance, color: Colors.white, size: 16),
                              const SizedBox(width: 8),
                              Text(
                                _me == null
                                    ? (_locDenied ? 'ไม่ได้รับสิทธิ์ตำแหน่ง' : 'กำลังคำนวณระยะทาง…')
                                    : 'ระยะห่าง: ${_fmtMeters(_distM ?? 0)}',
                                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                        // พิกัดฉัน
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.6),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.my_location, color: Colors.white, size: 16),
                              const SizedBox(width: 8),
                              Text(
                                _me != null
                                    ? 'ฉัน: ${_me!.latitude.toStringAsFixed(5)}, ${_me!.longitude.toStringAsFixed(5)}'
                                    : (_locDenied ? 'ไม่ได้รับสิทธิ์ตำแหน่ง' : 'ตำแหน่งฉันไม่พร้อม'),
                                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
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
