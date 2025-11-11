# Off-Grid SOS 🆘 (Android/Flutter)

แอพช่วยสื่อสารยามฉุกเฉินเมื่อไม่มีโครงสร้างอินเทอร์เน็ต โดยใช้การเชื่อมต่อระยะใกล้ (Bluetooth/Wi‑Fi Nearby) เพื่อส่งข้อความ/ไฟล์/ตำแหน่งแบบหลายทอด (Multi‑hop) พร้อมบันทึกข้อมูลในเครื่องและซิงก์ขึ้น Cloud อัตโนมัติเมื่อออนไลน์อีกครั้ง

หมายเหตุ
- เน้นใช้งานบน Android เท่านั้น (Nearby บางส่วนรองรับเฉพาะ Android)
- ไอคอนแอปเป็นสไตล์ SOS เพื่อสังเกตง่าย
- อินเทอร์เน็ตใช้เฉพาะซิงก์ข้อมูล/อัปโหลดไฟล์/เรียก AI/โหลดแผนที่

หัวข้อ
- ภาพรวมสถาปัตยกรรม
- ฟีเจอร์หลัก
- การทำงานเบื้องหลัง (Services) แบบละเอียด
- หน้าจอในแอป (UI Flow)
- ประเภทข้อความและสถานะ
- การขอสิทธิ์ (Permissions)
- การตั้งค่า/ความลับ (.env และ dart-define)
- วิธีติดตั้ง/รัน
- วิธีใช้งานอย่างย่อ
- ข้อจำกัดที่ทราบ
- ความเป็นส่วนตัวและความปลอดภัย
- แก้ปัญหาเบื้องต้น (Troubleshooting)
- โครงสร้างโปรเจกต์ (ย่อ)
- ไอคอนไม่ขึ้น/วิธีทำโลโก้

## ภาพรวมสถาปัตยกรรม
- Flutter + Provider สำหรับจัดการ state
- Nearby (plugin: nearby_connections) เพื่อโฆษณา/ค้นหา/เชื่อมต่ออุปกรณ์ในระยะใกล้
- Foreground Service (flutter_foreground_task) คงการทำงานต่อเนื่องพร้อมการแจ้งเตือน
- Local-first:
  - ข้อความบันทึกลง Hive (offline cache)
  - คิวงานรอซิงก์เก็บลง SharedPreferences (ทนต่อการปิดแอป)
- Cloud:
  - ข้อความ/เมตาดาต้า -> Firestore
  - ไฟล์สื่อ -> Supabase Storage (ได้ URL สาธารณะ)
- AI ช่วยเหลือเหตุฉุกเฉิน (Gemini) เปิดใช้เฉพาะเมื่อเชื่อมต่อ Wi‑Fi พร้อม fallback ออฟไลน์
- แผนที่ (flutter_map + OpenStreetMap) แสดงพิกัด/เส้นทางพื้นฐาน

## ฟีเจอร์หลัก
- สื่อสารใกล้เคียงแบบหลายทอด (Multi‑hop):
  - โหมดกระจายสัญญาณ (Advertising) และโหมดค้นหา (Discovery)
  - ป้องกัน “วนลูป/ส่งซ้ำ” ด้วย messageId และ “ลายเซ็นไฟล์” (ขนาด+SHA‑1 ส่วนหัว)
  - TTL สำหรับข้อความ/ไฟล์กำหนดจำนวนทอดสูงสุด
  - Relay อัตโนมัติเมื่ออยู่ในโหมด SOS/หน่วยกู้ภัย
- ประเภทข้อความ: ข้อความ, SOS, ตำแหน่ง, สื่อ (รูป/วิดีโอ/เสียง) พร้อมพรีวิว
- สถานะข้อความ: pending (ค้างส่ง) -> sent (ถึงเพื่อนบ้าน/รอซิงก์) -> synced (ขึ้น Cloud แล้ว)
- โหมดออฟไลน์เต็มรูปแบบ:
  - อ่าน/เพิ่มข้อความได้ทันที (local-first)
  - คิวซิงก์อัตโนมัติเมื่อมีเน็ต (exponential backoff + jitter)
- Foreground Service:
  - คงการทำงาน Nearby ต่อเนื่อง พร้อมการแจ้งเตือนถาวร
- Presence/สถานะ:
  - กระจายสถานะฉัน: idle | sos | rescue พร้อมชื่อ และ deviceId (ให้ผูก thread ถาวร)
- AI ผู้ช่วย (Gemini):
  - ตอบคำถามปฐมพยาบาล (ไทย) เมื่อเชื่อมต่อ Wi‑Fi
  - ไม่มี Wi‑Fi -> โหมดออฟไลน์ให้คำแนะนำพื้นฐาน
- แผนที่:
  - พรีวิวในฟองข้อความ และหน้าแผนที่เต็ม
  - ออฟไลน์จะแสดงหมุด/เส้นทางโดยไม่โหลดพื้นแผนที่

## สิ่งที่เพิ่มล่าสุด (อัปเดตง่ายๆ สำหรับคนไม่เข้าใจเทคนิค)
- คุยไกลขึ้นผ่าน “เครื่องกลาง” (multi-hop): ถ้า A ไกล C แต่มี B อยู่ตรงกลาง ข้อความ/ไฟล์จะไหล A→B→C (A ไม่เห็น C ตรงๆ แต่ส่งถึงได้)
- รู้จัก “เพื่อนของเพื่อน”: ระบบส่งบัตรแนะนำตัว (presence) ต่อ 1 ทอด ทำให้ A รู้ deviceId ของ C แล้วส่งหา C แบบเจาะจงได้
- ส่งแบบสองโหมด:
  - กระจาย (broadcast): ทุกเครื่องใกล้ๆ ได้รับ (ใช้ตอนประกาศ SOS)
  - เจาะจง (target): เลือกเครื่องปลายทาง หากยังไม่เชื่อมตรง ระบบจะส่งผ่านตัวกลางอัตโนมัติ
- กันวน/กันซ้ำ: มีรหัสข้อความ และ “ลายเซ็นไฟล์” (ดูขนาด + แฮชหัวไฟล์) ป้องกันการส่งกลับไปกลับมาไม่รู้จบ
- SOS อัตโนมัติเมื่อหลุดเน็ต: ถ้าอยู่โหมด SOS แล้วเน็ตหาย ระบบจะส่งข้อความ SOS เอง (อย่างน้อยทุก 10 นาที)
- เห็น “ระยะห่าง” และ “ดีเลย์” ของอีกเครื่อง: แอพคำนวณเมตร + เวลาหน่วงถึง (ms) จากสัญญาณ presence
- สลับโหมด “กู้ภัย / SOS” ด้วยสวิตช์เดียว: สีและป้ายจะเปลี่ยน (น้ำเงิน = กู้ภัย, แดง = SOS)
- สี UI เด่นขึ้น (กรอบการ์ด, ปุ่ม) เพื่อมองเห็นชัดในสถานการณ์เร่งด่วน
- แผนที่ปรับปรุง: บอกระยะ, ถ้าออฟไลน์ยังเห็นหมุดกับเส้นเชื่อม (ไม่มีพื้นแผนที่ก็ยังพอใช้)
- ผู้ช่วย AI:
  - ออนไลน์ (Wi‑Fi) → ตอบละเอียด
  - ออฟไลน์ → ให้คำแนะนำปฐมพยาบาลพื้นฐานปลอดภัย
- ส่งสื่อ (รูป/วิดีโอ/เสียง) ได้หลายทอด: ตัวกลางช่วยส่งต่อเมื่ออยู่โหมด SOS/กู้ภัย
- คิวข้อความ/ไฟล์ไม่หาย: ส่งไม่ทัน/ยังไม่เชื่อมต่อ → เก็บคิวไว้ พอเชื่อมจะส่งให้เอง
- ป้องกันการหลงทางของห้องแชท: มี deviceId ถาวร แม้ endpoint เปลี่ยน ยังอยู่ห้องเดิม
- เห็นสถานะส่ง: ค้างส่ง → ส่งแล้ว (ถึงเพื่อนบ้าน) → ซิงก์แล้ว (ขึ้นคลาวด์)
- ทำงานต่อเนื่องพื้นหลัง: มี Foreground Service พร้อมแจ้งเตือนคงอยู่
- ไม่ต้องตั้งค่าเยอะ: ระบบรีเลย์/หลายทอดทำเองเมื่อเปิดโหมด SOS หรือกู้ภัย

## อธิบายแบบภาพรวม (ง่ายมาก)
คิดว่าแต่ละเครื่องเป็น “คนส่งโพย”:
1. คุณส่งให้คนกลาง (ถ้าปลายทางไกล)
2. คนกลางส่งต่อให้คนถัดไป
3. มีตัวนับ (TTL) กันส่งไกลเกิน / กันวน
4. ทุกข้อความมี “บัตรประจำตัว” กันซ้ำ
5. หลุดเน็ตแล้วยังส่ง SOS ได้ (ข้อความจะออกเมื่อมีลิงก์ใกล้เคียง)

## การทำงานเบื้องหลัง (Services)

### ConnectionService (Nearby)
- ควบคุมโหมดโฆษณา/ค้นหา/เชื่อมต่ออุปกรณ์, รายการอุปกรณ์, สถานะเชื่อมต่อ
- Binding payload handlers หนึ่งครั้งต่อ endpoint เพื่อรับ/ส่ง:
  - BYTES: ข้อความ JSON + presence + ACK
  - FILE: รับไฟล์ผ่าน content:// -> สำเนาไป temp -> เดา MIME จาก header
- ป้องกันวนซ้ำ:
  - ข้อความ: ชุด set ของ messageId ที่เคยเห็น
  - ไฟล์: ลายเซ็นไฟล์ (ขนาด + SHA‑1 ส่วนหัว) + TTL รีเลย์
- ACK/Fallback:
  - ส่ง ACK ยืนยัน “ถึงเพื่อนบ้าน” ให้ผู้ส่ง
  - ไม่มี ACK ภายใน 4s จะ markSent แบบ fallback เพื่อไม่ติด pending
- Outbox ออฟไลน์:
  - เก็บข้อความ/ไฟล์รอเชื่อมต่อ -> flush เมื่อมี endpoint ใหม่
  - Persist ลง SharedPreferences
- Presence:
  - ส่ง beacon ทุก 10s เมื่อเชื่อมต่อ โดยแนบ mode/name/deviceId (ใช้ map thread ถาวร)
- Thread mapping:
  - endpointId -> peer persistent id (deviceId) เพื่อให้แชทลิงก์กับเครื่องเดิมได้

### MessageService (Local-first + Cloud sync)
- แคชข้อความต่อ thread ด้วย Hive (เปิดแอปเห็นประวัติทันที)
- คิวงานรอซิงก์ (SharedPreferences) + ตัวจัด backoff แบบ exponential + jitter
- สื่อ:
  - อัปโหลด Supabase Storage -> ได้ public URL -> อัปเดต Firestore
  - ตรวจ MIME จริงจัง (header + path + สำรองจากนามสกุล)
- Firestore:
  - โครงสร้าง: users/{uid}/threads/{threadId}/messages/{id}
  - subscribe ไดนามิกต่อ thread และ merge กับ local
- สถานะข้อความ:
  - pending (เพิ่มใหม่) -> sent (ACK/หรือ fallback) -> synced (ขึ้น Cloud แล้ว)

### AiAssistantService (Gemini)
- ใช้คีย์จาก --dart-define ก่อน ถ้าไม่มีค่อยอ่าน .env
- เปิดใช้งานเฉพาะ Wi‑Fi; ถ้าไม่พร้อมจะตอบด้วยคำแนะนำออฟไลน์
- มี clear history และ keep context ต่อเนื่องต่อเซสชัน

### AuthService (Firebase Auth + Profile)
- เข้านิรนามอัตโนมัติ (ใช้งานได้ทันที)
- สมัคร/ล็อกอินอีเมล‑รหัสผ่าน; หากเริ่มด้วยนิรนาม จะ link บัญชีเดิม
- บันทึกโปรไฟล์ใน Firestore: displayName, bloodType, conditions, homeEmergencyPhone
- displayName เก็บซ้ำใน SharedPreferences เพื่อแสดงทันที

### Foreground Service (flutter_foreground_task)
- แจ้งเตือนคงอยู่ “🆘 Off‑Grid SOS”
- onRepeatEvent ทำงานเบาๆ เพื่อรักษาบริการ/ช่องสื่อสารไว้
- กดแจ้งเตือน -> เปิดแอป

## หน้าจอในแอป (UI Flow)
- Devices
  - สวิตช์ใหญ่ 2 ใบ: โหมดกระจายสัญญาณ/โหมดค้นหา
  - รายการอุปกรณ์ที่พบ/เชื่อมต่อ + ป้ายสถานะเพื่อน (SOS/หน่วยกู้ภัย)
  - ปุ่มเชื่อมต่อ/ยกเลิก + ปุ่ม “แชท” ไปห้องปลายทาง
- Chat
  - แถบสถานะการเชื่อมต่อ + ปุ่มด่วน: ส่งตำแหน่ง, ส่ง SMS ฉุกเฉิน, สัญญาณเตือน (สั่น), โหมดเดโม (เฉพาะ debug)
  - ประเภทข้อความครบ พร้อมพรีวิวสื่อ/วิดีโอ/ตำแหน่ง
  - เลือก thread ได้เมื่อมีหลายปลายทาง
- AI ช่วยเหลือ
  - ชิป “คำถามด่วน”
  - ใช้งานได้เมื่อ Wi‑Fi; มิฉะนั้นตอบออฟไลน์
- Settings
  - ล็อกอิน/สมัครสมาชิก
  - โปรไฟล์ (ชื่อ/กรุ๊ปเลือด/โรคประจำตัว/เบอร์ที่บ้าน)
  - โน้ต: Multi‑hop ทำงานอัตโนมัติ (ไม่ต้องตั้งค่าสวิตช์เอง)

## ประเภทข้อความและสถานะ
- MessageType: text | sos | location | media
- MessageStatus: pending -> sent -> synced
- ความหมาย:
  - pending: เพิ่งบันทึกลงเครื่องและ/หรือเข้าคิวส่ง
  - sent: ส่งถึงเพื่อนบ้าน/ปลายทางแล้ว (หรือ fallback เมื่อไม่มี ACK)
  - synced: เขียนขึ้น Firestore แล้ว และ media ได้ URL (ถ้ามี)

## การขอสิทธิ์ (Permissions) โดยสรุป
- Bluetooth (สแกน/เชื่อม/โฆษณา), Wi‑Fi state, Location (สแกน BLE/แนบพิกัด)
- MEDIA read (Android 13+), Storage read (Android 12-)
- Foreground Service + Post Notifications (Android 13+)
- Camera/Audio (เลือก/อัดสื่อ)
- อธิบายละเอียดใน AndroidManifest พร้อมคอมเมนต์ภาษาไทย

## การตั้งค่า/ความลับ (.env และ dart-define)
- ใช้ .env ในระหว่างพัฒนา (โหลดแบบ optional)
  - SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_BUCKET
  - GEMINI_API_KEY
- ผลิตจริงแนะนำใช้ --dart-define แทนการบันเดิลคีย์ลงแอป
- .gitignore กันคอมมิต .env/keystore/local.properties/google-services.json แล้ว

ตัวอย่าง run ด้วย dart-define (แนะนำ)
```
flutter run \
  --dart-define=SUPABASE_URL=... \
  --dart-define=SUPABASE_ANON_KEY=... \
  --dart-define=SUPABASE_BUCKET=media \
  --dart-define=GEMINI_API_KEY=...
```

## วิธีติดตั้ง/รัน
- ติดตั้ง Flutter SDK และ Android SDK
- ตั้งค่าไฟล์ google-services.json (ถ้าใช้ Firebase เต็มระบบ) วาง android/app/
- รันคำสั่ง
```
flutter pub get
flutter run
```
- เปิดสิทธิ์ Bluetooth/Location/สื่อ/การแจ้งเตือน เมื่อระบบถาม
- แนะนำทดสอบด้วยเครื่องจริง (Nearby ชัดเจนกว่าอีมูเลเตอร์)

## วิธีใช้งานอย่างย่อ
1) เปิดแอป -> หน้า Devices เปิด “โหมดกระจายสัญญาณ/โหมดค้นหา” ตามต้องการ
2) เมื่อเชื่อมต่อแล้ว -> ไปหน้า Chat ส่งข้อความ/สื่อ/ตำแหน่ง
3) ปุ่ม SOS จะส่งข้อความแบบเน้น (แนบพิกัดถ้าอนุญาต)
4) หน้า AI ใช้ได้เมื่อ Wi‑Fi หรือจะได้คำแนะนำออฟไลน์
5) หน้า Settings จัดโปรไฟล์และดูเบอร์ฉุกเฉินมาตรฐาน

## ข้อจำกัดที่ทราบ
- iOS ยังไม่รองรับ (โค้ด Nearby ในโปรเจกต์นี้เน้น Android)
- การส่งต่อหลายทอดขึ้นกับความหนาแน่นของโหนดและ TTL
- แผนที่ออฟไลน์จะแสดงเฉพาะหมุด/เส้นทาง (ไม่โหลดพื้นแผนที่)

## ความเป็นส่วนตัวและความปลอดภัย
- ข้อความเก็บในเครื่องก่อนและจะซิงก์ขึ้น Cloud เมื่อมีเน็ต
- ไฟล์สื่ออัปโหลด Supabase Storage และได้ URL สาธารณะ (ปรับนโยบาย RLS ตามต้องการ)
- ผู้ช่วย AI เป็นคำแนะนำเบื้องต้น ไม่ใช่คำวินิจฉัยหรือคำสั่งแพทย์
- กรณีคีย์รั่ว ควรเปลี่ยนคีย์ใหม่ทันที

## แก้ปัญหาเบื้องต้น
- ไม่เจออุปกรณ์:
  - ตรวจสิทธิ์ Bluetooth/Location และเปิด Location Service
  - บน Android 12+: ต้องให้สิทธิ์ SCAN/CONNECT/ADVERTISE
- ไม่เห็นการแจ้งเตือน Foreground:
  - Android 13+ ต้องอนุญาต Notification
  - ตรวจ Battery Optimization/MIUI ที่อาจปิดการทำงานเบื้องหลัง
- ไฟล์ไม่พรีวิว:
  - บางไฟล์จาก content:// ต้องสำเนาไป temp (ระบบทำให้โดยอัตโนมัติขณะรับ)
- ซิงก์ Cloud ไม่ขึ้น:
  - ตรวจเน็ต/สิทธิ์ Firebase/Supabase, ข้อผิดพลาด 403 (RLS) จะแจ้งใน last error

## โครงสร้างโปรเจกต์ (ย่อ)
- lib/
  - main.dart: ตั้งค่า Theme/Provider/Foreground task init และ AuthGate
  - screens/
    - devices_screen.dart: ควบคุมโหมด Nearby + รายการอุปกรณ์
    - chat_screen.dart: แชทหลัก + ส่งสื่อ/ตำแหน่ง + เดโมโหมด
    - ai_chat_screen.dart: UI ถาม‑ตอบกับ AI
    - auth_screen.dart: Settings + Auth + โปรไฟล์
    - location_map_screen.dart: แผนที่เต็ม
    - home_screen.dart: โครงหน้าหลัก + start foreground service
  - services/
    - connection_service.dart: Nearby + multi‑hop + outbox + presence
    - message_service.dart: Local‑first + คิวซิงก์ + Supabase + Firestore
    - ai_assistant_service.dart: Gemini + offline fallback
    - auth_service.dart: Firebase Auth + Firestore โปรไฟล์
  - models/
    - device.dart, message.dart
- android/
  - สิทธิ์ครบใน AndroidManifest (มีคอมเมนต์ไทย)
  - ใช้ google‑services (ถ้าติดตั้ง Firebase)
- pubspec.yaml: รายการ dependency ทั้งหมด

## ไอคอนไม่ขึ้น/วิธีทำโลโก้
หมายเหตุอัปเดต
- ได้สลับกลับมาใช้ Adaptive icon เริ่มต้นของโปรเจกต์ (@mipmap/ic_launcher) เพื่อให้แสดงผลแน่นอนบน Android 8+ ทุก Launcher

วิธีแก้ด่วน (ไม่ต้องเพิ่มไฟล์)
- ถอนการติดตั้งแอปเดิมจากเครื่อง
- รัน `flutter clean` แล้ว `flutter run` ใหม่
- ลองปิด “Themed icons/ไอคอนตามธีม” บนเครื่องถ้ายังไม่เปลี่ยน

วิธีที่ถูกต้องและแนะนำ (ต้องเตรียมภาพโลโก้ก่อน)
- เตรียมภาพโลโก้ 1024x1024 พื้นหลังโปร่ง (PNG)
- ใช้แพ็กเกจ flutter_launcher_icons เพื่อสร้าง adaptive mipmap ให้ครบทุกความละเอียด
- ตัวอย่างคอนฟิกใน pubspec.yaml (เพิ่มแล้วค่อยรันตอนมีไฟล์ภาพ):
  # flutter_launcher_icons:
  #   android: true
  #   image_path: assets/icon.png
  #   adaptive_icon_background: "#FFFFFF"
  #   adaptive_icon_foreground: assets/icon_foreground.png
  #
  # dev_dependencies:
  #   flutter_launcher_icons: ^0.13.1
  #
  # คำสั่งรัน: flutter pub get && flutter pub run flutter_launcher_icons

## ใช้ Wi‑Fi Direct/Hotspot อย่างไร
แอพใช้ Google Nearby Connections เพื่อเลือก “เส้นทางลิงก์” ให้อัตโนมัติ
- ค้นหา peer ด้วย Bluetooth/BLE ก่อน แล้ว “อัปเกรดลิงก์” เป็น Wi‑Fi (อาจเป็น Wi‑Fi Direct หรือ Hotspot) ตามความสามารถของเครื่อง/OS
- ผู้ใช้ไม่ต้องตั้งค่า SSID/รหัสผ่าน ไม่ต้องกดเปิด Hotspot เอง

วิธีใช้งาน
1) เปิด Wi‑Fi และ Location บนทั้งสองเครื่อง
2) เปิดหน้า “อุปกรณ์” ในแอพ: อย่างน้อยหนึ่งฝั่งเปิด “โหมดกระจายสัญญาณ (Advertising)” และอีกฝั่งเปิด “โหมดค้นหา (Discovery)”
3) แตะเชื่อมต่อจากรายการอุปกรณ์ที่พบ
4) เมื่อขึ้นว่า “เชื่อมต่อแล้ว” การส่งข้อมูลจะวิ่งผ่าน Wi‑Fi Direct/Hotspot โดยอัตโนมัติ

หมายเหตุ
- ไม่สามารถบังคับเลือกว่าจะใช้ Wi‑Fi Direct หรือ Hotspot ไลบรารีจะตัดสินใจเองตามสภาพแวดล้อม/ฮาร์ดแวร์
- ถ้าเชื่อมต่อยาก: เอาเครื่องมาใกล้กัน, เปิดหน้าจอระหว่างจับคู่ครั้งแรก, ปิดโหมดประหยัดพลังงาน, เปิด Wi‑Fi/Location ให้ครบ
