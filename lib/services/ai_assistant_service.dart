import 'package:flutter/foundation.dart'; // ใช้ ChangeNotifier ให้ UI อัปเดตเมื่อข้อมูลเปลี่ยน
import 'package:google_generative_ai/google_generative_ai.dart'; // SDK เรียกใช้งานโมเดล Gemini (ถาม-ตอบ)
import 'package:connectivity_plus/connectivity_plus.dart'; // ตรวจสถานะเครือข่าย (เช็กว่าเป็น Wi‑Fi หรือไม่)
import 'package:flutter_dotenv/flutter_dotenv.dart'; // โหลดตัวแปรแวดล้อมจากไฟล์ .env (ใช้คีย์ API ตอนพัฒนา

/// Service ผู้ช่วย AI (Gemini)
/// - เลือก API key จาก --dart-define หรือ .env (fallback)
/// - อนุญาตถามออนไลน์เฉพาะเมื่อเชื่อมต่อ Wi‑Fi
/// - มีคำแนะนำออฟไลน์เป็น fallback เมื่อใช้โมเดลไม่ได้
class AiAssistantService extends ChangeNotifier {
  /// ประวัติแชต (Q&A) ที่จะแสดงบนหน้าจอ
  final List<AiEntry> _history = [];
  List<AiEntry> get history => List.unmodifiable(_history);

  /// ดึงคีย์จาก --dart-define (ใช้ตอน build/run) ถ้าไม่เจอค่อยไปอ่าน .env ใน _initModel()
  final String _apiKey = const String.fromEnvironment('GEMINI_API_KEY', defaultValue: '');

  /// ตัวโมเดล/เซสชันของ Gemini (null = โหมดออฟไลน์)
  GenerativeModel? _model;
  ChatSession? _chat;

  /// true เมื่อพร้อมใช้ออนไลน์ (มีโมเดล/คีย์)
  bool get onlineEnabled => _model != null;

  /// เก็บ error ล่าสุด (ช่วย debug/แจ้งผู้ใช้)
  String? _lastError;
  String? get lastError => _lastError;

  AiAssistantService() {
    _initModel();
  }

  /// เตรียมโมเดล Gemini:
  /// - ถ้าไม่มีคีย์ ให้ทำงานโหมดออฟไลน์ (ใช้คำแนะนำสำรองแทน)
  void _initModel() {
    // ใช้ dart-define ก่อน ถ้าไม่มีค่อยอ่านจาก .env (สะดวกตอน dev)
    final key = _apiKey.isNotEmpty ? _apiKey : (dotenv.env['GEMINI_API_KEY'] ?? '');
    if (key.isEmpty) return; // ไม่มีคีย์ -> ทำออฟไลน์อย่างเดียว

    _model = GenerativeModel(
      model: 'gemini-1.5-flash', // เลือกโมเดลเร็ว/เบา
      apiKey: key,
      // systemInstruction = โทน/บริบทการตอบของบอต
      systemInstruction: Content.system(
        'คุณเป็นผู้ช่วยด้านเหตุฉุกเฉินและปฐมพยาบาลเบื้องต้น ให้คำแนะนำที่ปลอดภัย กระชับ ทำตามขั้นตอน '
        'เตือนให้โทร 1669 เมื่อมีอาการรุนแรง ไม่ให้คำวินิจฉัยโรคหรือใบสั่งยา',
      ),
    );
    _chat = _model!.startChat(history: []); // เริ่มเซสชันแชตใหม่
  }

  /// ถามคำถาม (ลำดับเหตุการณ์):
  /// 1) เก็บคำถามผู้ใช้ลง history เพื่อแสดงทันที
  /// 2) ตรวจว่า “อยู่บน Wi‑Fi และมีโมเดล” ไหม
  ///    - ถ้าใช่: “กำลังติดต่อโมเดล” แล้วนำคำตอบที่ได้มาเติม + แนบคำเตือน 1669
  ///    - ถ้าไม่ใช่/ผิดพลาด: ใช้ “คำแนะนำออฟไลน์” เป็นคำตอบสำรอง
  /// 3) อัปเดต history และแจ้ง UI
  Future<String> ask(String text) async {
    final q = text.trim();
    if (q.isEmpty) return 'พิมพ์คำถามเกี่ยวกับเหตุฉุกเฉินได้เลย เช่น เลือดออกมาก ทำอย่างไร';

    _history.add(AiEntry(role: AiRole.user, text: q));
    notifyListeners();

    try {
      // บังคับใช้งานเฉพาะ Wi‑Fi เพื่อลดค่าบริการ/เสถียรภาพ
      final conn = await Connectivity().checkConnectivity();
      final onWifi = conn == ConnectivityResult.wifi;
      if (!onWifi || _chat == null) {
        // โหมดออฟไลน์: สรุปแนวปฐมพยาบาล + ย้ำเบอร์ติดต่อฉุกเฉิน
        final reply = _offlineAdvice(q.toLowerCase()) + '\n\nหากอาการรุนแรง โทร 1669 ทันที';
        _history.add(AiEntry(role: AiRole.bot, text: reply));
        notifyListeners();
        return reply;
      }

      // ออนไลน์: ส่งข้อความไปหาโมเดล (แชตรูปแบบต่อเนื่อง)
      final resp = await _chat!.sendMessage(Content.text(q));
      final txt = resp.text?.trim();
      final reply = (txt == null || txt.isEmpty)
          ? (_offlineAdvice(q.toLowerCase()) + '\n\nหากอาการรุนแรง โทร 1669 ทันที')
          : ('$txt\n\nหากอาการรุนแรง โทร 1669 ทันที');

      _history.add(AiEntry(role: AiRole.bot, text: reply));
      _lastError = null;
      notifyListeners();
      return reply;
    } catch (e) {
      // ถ้าเรียกโมเดลล้มเหลว -> ตอบออฟไลน์พร้อมเก็บ error ไว้ดู
      _lastError = e.toString();
      final reply = _offlineAdvice(q.toLowerCase()) + '\n\nหากอาการรุนแรง โทร 1669 ทันที';
      _history.add(AiEntry(role: AiRole.bot, text: reply));
      notifyListeners();
      return reply;
    }
  }

  /// ล้างประวัติ และรีเซ็ตเซสชัน (ทำให้บอตลืมบริบทเดิม)
  void clear() {
    _history.clear();
    if (_model != null) {
      _chat = _model!.startChat(history: []);
    }
    notifyListeners();
  }

  /// คำแนะนำออฟไลน์: ตอบแบบ “แนวทางปฐมพยาบาลเบื้องต้น” ไม่ใช่การวินิจฉัย
  String _offlineAdvice(String lc) {
    bool hasAny(List<String> keys) => keys.any((k) => lc.contains(k));
    if (hasAny(['เลือด', 'bleed', 'blood'])) {
      return '- กดห้ามเลือดด้วยผ้าสะอาด 10–15 นาที\n- ยกส่วนที่เลือดออกให้สูง\n- ห้ามดึงวัตถุที่ปักออก ปิดทับรอบๆ และรีบนำส่ง รพ.';
    }
    if (hasAny(['หมดสติ', 'ไม่หายใจ', 'cpr', 'หัวใจหยุด'])) {
      return '- ตรวจการหายใจ ถ้าไม่หายใจ เริ่มกดหน้าอก 100–120 ครั้ง/นาที ลึก ~5 ซม.\n- ผ่านการฝึกให้ทำ 30:2 และใช้ AED ถ้ามี';
    }
    if (hasAny(['ไฟไหม้', 'น้ำร้อนลวก', 'ลวก', 'burn'])) {
      return '- ลดความร้อนด้วยน้ำไหล 20 นาที ห้ามใช้น้ำแข็ง\n- ปิดด้วยผ้าก๊อซ/ผ้าสะอาด ห้ามเจาะตุ่มพอง/ทายาสีฟัน';
    }
    if (hasAny(['สำลัก', 'ติดคอ', 'choke'])) {
      return '- ให้ไอแรงๆ หากยังมีสติ\n- ผู้ใหญ่: ตบหลัง 5 ครั้ง สลับกดท้อง 5 ครั้ง\n- ทารก: ตบหลัง 5 ครั้ง สลับกดหน้าอก 5 ครั้ง';
    }
    if (hasAny(['กระดูกหัก', 'หัก', 'แพลง', 'ข้อเคลื่อน', 'fracture', 'sprain'])) {
      return '- ดามอวัยวะในท่าที่สบาย ไม่ขยับ\n- ประคบเย็น 15–20 นาที และยกให้สูง';
    }
    if (hasAny(['งูกัด', 'snake'])) {
      return '- ให้นอนนิ่ง ตรึงอวัยวะ ไม่กรีด/ดูดพิษ/ขันชะเนาะ\n- เอาเครื่องประดับใกล้แผลออก รีบนำส่ง รพ.';
    }
    if (hasAny(['ช็อก', 'shock'])) {
      return '- นอนราบ ยกขาเล็กน้อย (ถ้าไม่มีบาดเจ็บคอ/หลัง)\n- รักษาความอุ่น เฝ้าระวังทางเดินหายใจ';
    }
    if (hasAny(['อุบัติเหตุ', 'รถชน', 'accident', 'crash'])) {
      return '- ประเมินความปลอดภัยก่อนช่วยเหลือ\n- เรียกขอความช่วยเหลือ/แจ้งตำแหน่ง ควบคุมเลือดออก\n- สงสัยคอ/หลังบาดเจ็บ ห้ามขยับ';
    }
    if (hasAny(['ฮีทสโตรก', 'ลมแดด', 'heat'])) {
      return '- ย้ายเข้าที่ร่ม ระบายความร้อนด้วยผ้าเปียก/พัดลม\n- จิบน้ำถ้ารู้สึกตัวดี ไม่มีอาเจียน';
    }
    return '- ตั้งสติ ตรวจความปลอดภัย อากาศหายใจ เลือดออก\n- ให้การช่วยเหลือพื้นฐาน และเรียกความช่วยเหลือเมื่อจำเป็น';
  }
}

class AiEntry {
  final AiRole role; // ผู้ใช้/บอต
  final String text; // เนื้อความ
  AiEntry({required this.role, required this.text});
}

enum AiRole { user, bot }
