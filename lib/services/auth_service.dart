import 'package:flutter/foundation.dart'; // ทำให้ service แจ้งเตือน UI ด้วย ChangeNotifier ได้
import 'package:firebase_auth/firebase_auth.dart'; // จัดการผู้ใช้ ล็อกอิน สมัคร ลืมรหัสผ่าน
import 'package:shared_preferences/shared_preferences.dart'; // เก็บ displayName และค่าบางอย่างลงเครื่อง
import 'package:cloud_firestore/cloud_firestore.dart'; // เก็บ/โหลดโปรไฟล์ผู้ใช้บน Cloud Firestore

/// Service การยืนยันตัวตน/โปรไฟล์ผู้ใช้
/// - รองรับ anonymous sign-in เพื่อใช้งานทันที (เข้าระบบโดยไม่ผูกอีเมล)
/// - สมัคร/ล็อกอินด้วยอีเมล-รหัสผ่าน (กรณีเคย anonymous จะ link บัญชีเดิมไม่ให้ข้อมูลหาย)
/// - เก็บ/โหลดโปรไฟล์ใน Firestore: collection('users').doc(uid)
class AuthService extends ChangeNotifier {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  String? _displayName;

  AuthService() {
    // แสดงอีเมลรีเซ็ต/ข้อผิดพลาดเป็นภาษาไทย
    _auth.setLanguageCode('th');
  }

  User? get user => _auth.currentUser;
  String get uid => _auth.currentUser?.uid ?? '';
  String get email => _auth.currentUser?.email ?? '';
  String get displayName => _displayName ?? 'ฉัน';
  bool get isLoggedIn => _auth.currentUser != null;
  Stream<User?> get onAuthStateChanged => _auth.authStateChanges();

  /// ลงชื่อเข้าใช้นิรนามถ้าจำเป็น และโหลด displayName จาก SharedPreferences
  Future<void> signInAnonymouslyIfNeeded() async {
    if (_auth.currentUser == null) {
      await _auth.signInAnonymously();
    }
    final prefs = await SharedPreferences.getInstance();
    _displayName = prefs.getString('display_name') ?? _auth.currentUser?.displayName ?? 'ฉัน';
    notifyListeners();
  }

  /// ตั้งค่า displayName ทั้งใน Firebase Auth และบันทึกลงเครื่อง
  Future<void> setDisplayName(String name) async {
    _displayName = name.trim().isEmpty ? 'ฉัน' : name.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('display_name', _displayName!);
    try {
      await _auth.currentUser?.updateDisplayName(_displayName);
    } catch (_) {}
    notifyListeners();
  }

  /// สมัครสมาชิก (ขั้นตอน):
  /// 1) สร้าง credential อีเมล/รหัสผ่าน
  /// 2) ถ้ายังเป็น anonymous -> link บัญชีเดิม (ข้อมูลไม่หาย)
  ///    ถ้าไม่ใช่ -> สร้างผู้ใช้ใหม่
  /// 3) อัปเดต displayName ทั้งใน FirebaseAuth และ SharedPreferences
  /// 4) “กำลังบันทึกโปรไฟล์เริ่มต้นขึ้น Firestore” (users/{uid})
  /// 5) แจ้ง UI ผ่าน notifyListeners
  Future<void> register(String email, String password, String name) async {
    final credential = EmailAuthProvider.credential(email: email, password: password);

    if (_auth.currentUser?.isAnonymous == true) {
      try {
        final result = await _auth.currentUser!.linkWithCredential(credential);
        await result.user?.updateDisplayName(name.trim());
      } on FirebaseAuthException catch (e) {
        // ถ้าอีเมลถูกใช้ไปแล้ว ให้แจ้งเตือน
        if (e.code == 'credential-already-in-use' || e.code == 'email-already-in-use') {
          rethrow;
        }
        rethrow;
      }
    } else {
      final cred = await _auth.createUserWithEmailAndPassword(email: email, password: password);
      await cred.user?.updateDisplayName(name.trim());
    }

    _displayName = name.trim().isEmpty ? 'ฉัน' : name.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('display_name', _displayName!);

    // สร้าง/อัปเดตเอกสารโปรไฟล์เริ่มต้นใน Firestore
    try {
      final u = _auth.currentUser!;
      await FirebaseFirestore.instance.collection('users').doc(u.uid).set({
        'displayName': _displayName,
        'bloodType': '',
        'conditions': '',
        'homeEmergencyPhone': '',
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {}
    notifyListeners();
  }

  /// ล็อกอิน:
  /// - ถ้าเคย anonymous อยู่ให้ signOut ก่อน -> signIn ด้วยอีเมล/รหัส
  /// - เซฟ displayName ลง SharedPreferences
  Future<void> login(String email, String password) async {
    if (_auth.currentUser?.isAnonymous == true) {
      try {
        await _auth.signOut();
      } catch (_) {}
    }
    final cred = await _auth.signInWithEmailAndPassword(email: email, password: password);
    _displayName = cred.user?.displayName ?? 'ฉัน';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('display_name', _displayName!);
    notifyListeners();
  }

  /// ส่งอีเมลลิงก์รีเซ็ตรหัสผ่าน (ภาษาไทยถูกตั้งใน constructor)
  Future<void> resetPassword(String email) async {
    await _auth.sendPasswordResetEmail(email: email);
  }

  /// ออกจากระบบ: เคลียร์สถานะชื่อในแอปให้เป็นค่าเริ่มต้น
  Future<void> signOut() async {
    await _auth.signOut();
    _displayName = 'ฉัน';
    notifyListeners();
  }

  /// โหลด/บันทึกโปรไฟล์จาก/ไปยัง Firestore
  Future<Map<String, dynamic>?> loadProfile() async {
    final u = _auth.currentUser;
    if (u == null) return null;
    final snap = await FirebaseFirestore.instance.collection('users').doc(u.uid).get();
    return snap.data();
  }

  /// บันทึกโปรไฟล์ลง Firestore + อัปเดต displayName ใน Firebase Auth
  /// 1) อัปเดต displayName ใน Auth (ถ้าเปลี่ยน)
  /// 2) “กำลังบันทึกเอกสารโปรไฟล์” ขึ้น Firestore (merge)
  /// 3) เซฟชื่อไว้ในเครื่อง และ notify UI
  Future<void> saveProfile({
    required String displayName,
    required String bloodType,
    required String conditions,
    required String homeEmergencyPhone,
  }) async {
    final u = _auth.currentUser;
    if (u == null) return;
    _displayName = displayName.trim().isEmpty ? 'ฉัน' : displayName.trim();
    try {
      await u.updateDisplayName(_displayName);
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('display_name', _displayName!);

    await FirebaseFirestore.instance.collection('users').doc(u.uid).set({
      'displayName': _displayName,
      'bloodType': bloodType.trim(),
      'conditions': conditions.trim(),
      'homeEmergencyPhone': homeEmergencyPhone.trim(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    notifyListeners();
  }
}
