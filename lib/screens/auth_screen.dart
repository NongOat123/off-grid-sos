import 'package:flutter/material.dart'; // วิดเจ็ต UI ฟอร์มล็อกอิน/โปรไฟล์
import 'package:provider/provider.dart'; // ใช้เรียก AuthService ผ่าน context (read/watch)
import '../services/auth_service.dart'; // ฟังก์ชันสมัคร/ล็อกอิน/บันทึกโปรไฟล์
import 'package:url_launcher/url_launcher.dart'; // เปิดแอปโทร/ลิงก์จากปุ่มในหน้า
import 'package:firebase_auth/firebase_auth.dart'; // ใช้อ่าน error code ของ FirebaseAuth เพื่อแสดงข้อความไทย
import 'package:shared_preferences/shared_preferences.dart'; // เก็บค่าสวิตช์/แบบฟอร์มที่เครื่อง (ไม่ต้องต่อเน็ต)
import '../services/connection_service.dart'; // เชื่อมต่อ Bluetooth/Internet

/// หน้าตั้งค่า + เข้าสู่ระบบ/สมัครสมาชิก + โปรไฟล์ และ Multi-hop settings
/// - โหมดฟอร์ม: ล็อกอิน/สมัคร -> เมื่อสำเร็จจะโหลดโปรไฟล์จาก Firestore
/// - โปรไฟล์: ชื่อ, กรุ๊ปเลือด, โรคประจำตัว, เบอร์ฉุกเฉินบ้าน
/// - Multi-hop: ตัวเลือกส่งต่อข้อความ/ไฟล์หลายทอด (เก็บค่าสวิตช์ใน SharedPreferences)
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  // กลุ่มตัวแปรสำหรับฟอร์ม auth
  // โหมดล็อกอินเดิม
  bool isLogin = true;
  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _name = TextEditingController();
  bool _loading = false;
  String? _error;

  // กลุ่มตัวแปรสำหรับฟอร์มโปรไฟล์และ Multi-hop
  // ฟอร์มโปรไฟล์
  final _pName = TextEditingController();
  final _pBlood = ValueNotifier<String>('');
  final _pConditions = TextEditingController();
  final _pHomePhone = TextEditingController();
  bool _profileLoading = false;
  bool _loadedOnce = false;

  @override
  void initState() {
    super.initState();
    // ลบ: การโหลดค่าตั้งค่า Multi-hop จาก SharedPreferences
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _name.dispose();
    _pName.dispose();
    _pConditions.dispose();
    _pHomePhone.dispose();
    super.dispose();
  }

  String _mapAuthError(Object e) {
    if (e is FirebaseAuthException) {
      switch (e.code) {
        case 'invalid-email':
          return 'อีเมลไม่ถูกต้อง';
        case 'user-not-found':
          return 'ไม่พบบัญชีผู้ใช้นี้';
        case 'wrong-password':
          return 'รหัสผ่านไม่ถูกต้อง';
        case 'email-already-in-use':
          return 'อีเมลนี้ถูกใช้สมัครแล้ว';
        case 'too-many-requests':
          return 'พยายามมากเกินไป กรุณาลองใหม่ภายหลัง';
        case 'network-request-failed':
          return 'เชื่อมต่อเครือข่ายล้มเหลว ตรวจสอบอินเทอร์เน็ต';
        default:
          return 'ไม่สามารถเข้าสู่ระบบได้ (${e.code})';
      }
    }
    return e.toString();
  }

  /// ส่งฟอร์มล็อกอิน/สมัคร:
  /// - ก่อนส่ง: ตรวจความถูกต้องฟอร์ม -> ตั้งสถานะ _loading = true
  /// - กำลังบันทึก: เรียก service (login/register)
  /// - หลังบันทึก: โหลดโปรไฟล์ และคืนสถานะปุ่ม
  Future<void> _submitAuth() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() { _loading = true; _error = null; });
    final auth = context.read<AuthService>();
    try {
      if (isLogin) {
        await auth.login(_email.text.trim(), _password.text.trim());
      } else {
        await auth.register(_email.text.trim(), _password.text.trim(), _name.text.trim());
      }
      // หลังสำเร็จ: โหลดโปรไฟล์แล้วสลับเป็นหน้าโปรไฟล์
      await _loadProfileIntoForm();
      if (mounted) setState(() {});
    } catch (e) {
      setState(() => _error = _mapAuthError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// โหลดโปรไฟล์จาก Firestore แล้วกรอกลงฟอร์มแก้ไข
  /// ดึงโปรไฟล์จาก Firestore แล้วกรอกลง TextField/ValueNotifier ให้ UI แสดง
  Future<void> _loadProfileIntoForm() async {
    final auth = context.read<AuthService>();
    if (!auth.isLoggedIn || auth.user!.isAnonymous) return;
    setState(() => _profileLoading = true);
    try {
      final data = await auth.loadProfile() ?? {};
      _pName.text = (data['displayName'] as String?) ?? auth.displayName;
      _pBlood.value = (data['bloodType'] as String?) ?? '';
      _pConditions.text = (data['conditions'] as String?) ?? '';
      _pHomePhone.text = (data['homeEmergencyPhone'] as String?) ?? '';
      _loadedOnce = true;
    } finally {
      if (mounted) setState(() => _profileLoading = false);
    }
  }

  /// บันทึกข้อมูลโปรไฟล์กลับขึ้น Firestore (และชื่อไป Firebase Auth)
  /// บันทึกโปรไฟล์ (ชื่อ/กรุ๊ปเลือด/โรคประจำตัว/เบอร์ฉุกเฉินที่บ้าน)
  /// - ก่อนบันทึก: _profileLoading = true (ปุ่มแสดงโหลด)
  /// - กำลังบันทึก: เรียก saveProfile()
  /// - หลังบันทึก: แจ้ง SnackBar และคืนสถานะปุ่ม
  Future<void> _saveProfile() async {
    final auth = context.read<AuthService>();
    setState(() => _profileLoading = true);
    try {
      await auth.saveProfile(
        displayName: _pName.text,
        bloodType: _pBlood.value,
        conditions: _pConditions.text,
        homeEmergencyPhone: _pHomePhone.text,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('บันทึกโปรไฟล์แล้ว')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('บันทึกล้มเหลว: $e')));
    } finally {
      if (mounted) setState(() => _profileLoading = false);
    }
  }

  /// ฟอร์มล็อกอิน/สมัครสมาชิก:
  /// - อีเมล/รหัสผ่าน
  /// - สลับโหมดด้วยปุ่มด้านล่าง
  /// - ใต้ฟอร์ม: แสดงส่วน “ตั้งค่าที่ใช้ได้ทันที (ไม่ต้องล็อกอิน)"
  Widget _buildAuthForm() {
    final title = isLogin ? 'เข้าสู่ระบบ' : 'สมัครสมาชิก';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Form(
          key: _formKey,
          child: Column(
            children: [
              if (_error != null)
                Container(
                  padding: const EdgeInsets.all(12),
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(color: Colors.red.shade50, borderRadius: BorderRadius.circular(8)),
                  child: Text(_error!, style: const TextStyle(color: Colors.red)),
                ),
              if (!isLogin)
                TextFormField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: 'ชื่อที่แสดง', border: OutlineInputBorder()),
                  validator: (v) => (v == null || v.trim().isEmpty) ? 'กรอกชื่อที่แสดง' : null,
                ),
              if (!isLogin) const SizedBox(height: 12),
              TextFormField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'อีเมล', border: OutlineInputBorder()),
                validator: (v) {
                  if (v == null || v.trim().isEmpty) return 'กรอกอีเมล';
                  if (!v.contains('@')) return 'อีเมลไม่ถูกต้อง';
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _password,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'รหัสผ่าน', border: OutlineInputBorder()),
                validator: (v) => (v == null || v.length < 6) ? 'รหัสผ่านอย่างน้อย 6 ตัวอักษร' : null,
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _loading ? null : _submitAuth,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: Text(_loading ? 'กำลังดำเนินการ...' : title),
                ),
              ),
              const SizedBox(height: 8),
              if (isLogin)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: _loading
                        ? null
                        : () async {
                            if (_email.text.trim().isEmpty) {
                              setState(() => _error = 'กรอกอีเมลก่อนเพื่อรีเซ็ตรหัสผ่าน');
                              return;
                            }
                            try {
                              await context.read<AuthService>().resetPassword(_email.text.trim());
                              if (!mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('ส่งอีเมลรีเซ็ตรหัสผ่านแล้ว')));
                            } catch (e) {
                              setState(() => _error = e.toString());
                            }
                          },
                    child: const Text('ลืมรหัสผ่าน?'),
                  ),
                ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: _loading
                    ? null
                    : () => setState(() {
                          isLogin = !isLogin;
                          _error = null;
                        }),
                child: Text(isLogin ? 'ยังไม่มีบัญชี? สมัครสมาชิก' : 'มีบัญชีแล้ว? เข้าสู่ระบบ'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // เพิ่ม: ส่วนที่ให้ใช้งานได้ทันที โดยไม่ต้องล็อกอิน
        _publicSections(),
      ],
    );
  }

  // ใหม่: ส่วน “ตั้งค่าที่ใช้ได้ทันที” ใช้ซ้ำได้ทั้งโหมดไม่ล็อกอินและหน้าโปรไฟล์
  Widget _publicSections() {
    final name = context.read<AuthService>().displayName;
    final rescuePref = context.watch<ConnectionService>().rescueModePreferred;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // สวิตช์ "โหมดกู้ภัย"
        Card(
          child: SwitchListTile(
            title: const Text('เปิดโหมดกู้ภัย'),
            subtitle: const Text('เมื่อเปิด ระบบจะแสดงสถานะเป็น “กู้ภัย” เมื่อเชื่อมต่อ ถ้าปิดจะแสดงเป็น “SOS”'),
            value: rescuePref,
            onChanged: (v) async {
              await context.read<ConnectionService>().setRescueModePreferred(v, myName: name);
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(v ? 'เปิดโหมดกู้ภัย' : 'ปิดโหมดกู้ภัย')),
              );
            },
            secondary: const Icon(Icons.volunteer_activism),
          ),
        ),
        const SizedBox(height: 10),

        // วิธีใช้ Wi‑Fi Direct/Hotspot
        Card(
          child: ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('วิธีใช้ Wi‑Fi Direct/Hotspot'),
            subtitle: const Text('Nearby จะเลือกให้เองอัตโนมัติ'),
            trailing: TextButton.icon(
              onPressed: _showNearbyLinkHelp,
              icon: const Icon(Icons.help_outline),
              label: const Text('ดูวิธีใช้'),
            ),
            onTap: _showNearbyLinkHelp,
          ),
        ),
        const SizedBox(height: 10),

        // เบอร์ฉุกเฉินมาตรฐาน
        Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const ListTile(
                title: Text('เบอร์ติดต่อฉุกเฉิน'),
                subtitle: Text('กดเพื่อโทรออก'),
              ),
              const Divider(height: 1),
              _emergencyTile('โรงพยาบาลฉุกเฉิน (EMS)', '1669'),
              _emergencyTile('ตำรวจ', '191'),
              _emergencyTile('ดับเพลิง', '199'),
            ],
          ),
        ),
      ],
    );
  }

  /// ฟอร์มโปรไฟล์ + Multi-hop:
  /// - แตะสวิตช์/เปลี่ยนตัวเลข -> “กำลังบันทึกค่า” ลง SharedPreferences ทันที
  Widget _buildProfileForm() {
    final bloodOptions = const ['A', 'B', 'AB', 'O', 'A+', 'B+', 'AB+', 'O+'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // บัญชีผู้ใช้
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                TextField(
                  controller: _pName,
                  decoration: const InputDecoration(
                    labelText: 'ชื่อที่แสดง',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                ValueListenableBuilder<String>(
                  valueListenable: _pBlood,
                  builder: (_, v, __) => DropdownButtonFormField<String>(
                    value: v.isEmpty ? null : v,
                    decoration: const InputDecoration(
                      labelText: 'กรุ๊ปเลือด',
                      border: OutlineInputBorder(),
                    ),
                    items: bloodOptions
                        .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                        .toList(),
                    onChanged: (x) => _pBlood.value = x ?? '',
                    isExpanded: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _pConditions,
                  keyboardType: TextInputType.multiline,           // รองรับพิมพ์หลายบรรทัด
                  textInputAction: TextInputAction.newline,
                  textCapitalization: TextCapitalization.sentences,
                  enableSuggestions: true,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'โรคประจำตัว',
                    hintText: 'เช่น เบาหวาน, ความดันโลหิตสูง, หอบหืด',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _pHomePhone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'เบอร์ติดต่อฉุกเฉิน (ที่บ้าน)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _profileLoading ? null : _saveProfile,
                    icon: _profileLoading
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.save),
                    label: Text(_profileLoading ? 'กำลังบันทึก...' : 'บันทึกโปรไฟล์'),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),

        // สวิตช์ "โหมดกู้ภัย"
        Card(
          child: SwitchListTile(
            title: const Text('เปิดโหมดกู้ภัย'),
            subtitle: const Text('เมื่อเปิด ระบบจะแสดงสถานะเป็น “กู้ภัย” เมื่อเชื่อมต่อ ถ้าปิดจะแสดงเป็น “SOS”'),
            value: context.watch<ConnectionService>().rescueModePreferred,
            onChanged: (v) async {
              final name = context.read<AuthService>().displayName;
              await context.read<ConnectionService>().setRescueModePreferred(v, myName: name);
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(v ? 'เปิดโหมดกู้ภัย' : 'ปิดโหมดกู้ภัย')),
              );
            },
            secondary: const Icon(Icons.volunteer_activism),
          ),
        ),

        const SizedBox(height: 10),
        // เพิ่ม: โน้ตแจ้งว่าระบบส่งต่อทำงานอัตโนมัติ (ไม่มีสวิตช์ให้ตั้งค่า)
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.grey.shade100,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: const [
              Icon(Icons.sync, color: Colors.black54, size: 18),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'การส่งต่อหลายทอดทำงานอัตโนมัติเมื่ออยู่ในโหมด SOS/หน่วยกู้ภัย ไม่ต้องตั้งค่าเอง',
                  style: TextStyle(fontSize: 12.5, color: Colors.black87),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 10),
        // การ์ดวิธีใช้ Wi‑Fi Direct/Hotspot (ย้ายมาที่หน้า Settings)
        Card(
          child: ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('วิธีใช้ Wi‑Fi Direct/Hotspot'),
            subtitle: const Text('Nearby จะเลือกให้เองอัตโนมัติ'),
            trailing: TextButton.icon(
              onPressed: _showNearbyLinkHelp,
              icon: const Icon(Icons.help_outline),
              label: const Text('ดูวิธีใช้'),
            ),
            onTap: _showNearbyLinkHelp,
          ),
        ),

        const SizedBox(height: 10),
        // เบอร์ฉุกเฉินมาตรฐาน
        Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const ListTile(
                title: Text('เบอร์ติดต่อฉุกเฉิน'),
                subtitle: Text('กดเพื่อโทรออก'),
              ),
              const Divider(height: 1),
              _emergencyTile('โรงพยาบาลฉุกเฉิน (EMS)', '1669'),
              _emergencyTile('ตำรวจ', '191'),
              _emergencyTile('ดับเพลิง', '199'),
            ],
          ),
        ),
        const SizedBox(height: 10),
        // การจัดการบัญชี
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () async {
              await context.read<AuthService>().signOut();
              if (!mounted) return;
              setState(() {
                // กลับสู่โหมดฟอร์มล็อกอิน
                isLogin = true;
                _loadedOnce = false;
                _pName.clear();
                _pConditions.clear();
                _pHomePhone.clear();
                _pBlood.value = '';
              });
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('ออกจากระบบแล้ว')));
            },
            icon: const Icon(Icons.logout),
            label: const Text('ออกจากระบบ'),
          ),
        ),
      ],
    );
  }

  // Dialog อธิบายการทำงาน Wi‑Fi Direct/Hotspot ผ่าน Nearby
  void _showNearbyLinkHelp() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('วิธีใช้ Wi‑Fi Direct / Hotspot'),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('แอพใช้ Google Nearby Connections เลือกเส้นทางลิงก์ให้อัตโนมัติ:\n'
                  '• ค้นหาด้วย Bluetooth/BLE ก่อน\n'
                  '• เมื่อเชื่อมต่อจะ “อัปเกรดลิงก์” เป็น Wi‑Fi (Wi‑Fi Direct หรือ Hotspot) ตามที่เครื่อง/OS รองรับ'),
              SizedBox(height: 8),
              Text('วิธีใช้งาน', style: TextStyle(fontWeight: FontWeight.bold)),
              SizedBox(height: 4),
              Text('1) เปิด Wi‑Fi และ Location บนทั้งสองเครื่อง'),
              Text('2) หน้า “อุปกรณ์” เปิดอย่างน้อยหนึ่งฝั่ง: กระจายสัญญาณ (Advertising) และอีกฝั่ง “ค้นหาอุปกรณ์” (Discovery)'),
              Text('3) แตะเชื่อมต่อจากรายการอุปกรณ์ที่พบ'),
              Text('4) เมื่อขึ้นว่า “เชื่อมต่อแล้ว” การส่งข้อมูลจะวิ่งผ่าน Wi‑Fi Direct/Hotspot โดยอัตโนมัติ (ไม่ต้องตั้ง SSID/รหัสผ่านเอง)'),
              SizedBox(height: 8),
              Text('หมายเหตุ', style: TextStyle(fontWeight: FontWeight.bold)),
              SizedBox(height: 4),
              Text('• ไม่สามารถ “บังคับ” เลือก Wi‑Fi Direct หรือ Hotspot ได้ ระบบจะเลือกให้ตามชิปเซ็ต/เวอร์ชัน Android'),
              Text('• ถ้าเชื่อมต่อยาก: เอาเครื่องมาใกล้กัน, เปิดหน้าจอระหว่างจับคู่ครั้งแรก, ปิดโหมดประหยัดพลังงาน/แบตเตอรี่, เปิด Wi‑Fi/Location ให้ครบ'),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('ปิด')),
        ],
      ),
    );
  }

  Widget _emergencyTile(String label, String phone) {
    return ListTile(
      leading: const Icon(Icons.call),
      title: Text(label),
      trailing: Text(phone, style: const TextStyle(fontWeight: FontWeight.bold)),
      onTap: () => launchUrl(Uri(scheme: 'tel', path: phone)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthService>();
    final loggedIn = auth.isLoggedIn && auth.user?.isAnonymous == false;

    // โหลดครั้งแรกเมื่อเข้าสู่หน้าโปรไฟล์
    if (loggedIn && !_loadedOnce && !_profileLoading) {
      // ignore: discarded_futures
      _loadProfileIntoForm();
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('ตั้งค่า'),
        backgroundColor: Colors.red,
        foregroundColor: Colors.white,
      ),
      body: Center(
        child: RefreshIndicator(
          onRefresh: () async {
            if (loggedIn) {
              await _loadProfileIntoForm(); // โหลดโปรไฟล์ใหม่
            }
            if (mounted) setState(() {}); // รีเพนท์
          },
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: loggedIn ? _buildProfileForm() : _buildAuthForm(),
            ),
          ),
        ),
      ),
    );
  }
}