import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'screens/home_screen.dart';
import 'services/connection_service.dart';
import 'services/message_service.dart';
import 'package:firebase_core/firebase_core.dart';
import 'services/auth_service.dart';
import 'screens/auth_screen.dart';
import 'services/ai_assistant_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_localizations/flutter_localizations.dart'; // เพิ่ม
import 'package:google_fonts/google_fonts.dart'; // เพิ่ม
import 'package:flutter_foreground_task/flutter_foreground_task.dart'; // เพิ่ม
import 'dart:isolate'; // เพิ่ม: ใช้กับ TaskHandler
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // โหลด .env (ถ้าไม่มีไฟล์จะข้าม)
  await dotenv.load(fileName: ".env", isOptional: true);

  // Init Supabase: ใช้ dart-define ถ้ามี ไม่งั้น fallback ไป .env
  final sbUrlDefine = const String.fromEnvironment('SUPABASE_URL', defaultValue: '');
  final sbKeyDefine = const String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: '');
  final sbUrl = sbUrlDefine.isNotEmpty ? sbUrlDefine : (dotenv.env['SUPABASE_URL'] ?? '');
  final sbKey = sbKeyDefine.isNotEmpty ? sbKeyDefine : (dotenv.env['SUPABASE_ANON_KEY'] ?? '');

  if (sbUrl.isNotEmpty && sbKey.isNotEmpty) {
    await Supabase.initialize(url: sbUrl, anonKey: sbKey);
  } else {
    debugPrint('[Supabase] Skipped initialize: missing SUPABASE_URL/ANON_KEY');
  }

  await Firebase.initializeApp(); // เริ่มต้น Firebase ด้วย google-services.json

  // ตั้งค่า Foreground Task (แสดงการแจ้งเตือนคงอยู่)
  // หมายเหตุ: init() ใน v6.x เป็น void -> ไม่ต้อง await
  FlutterForegroundTask.init(
    androidNotificationOptions: AndroidNotificationOptions(
      channelId: 'offgrid_sos_ch',
      channelName: 'Off-Grid SOS',
      channelDescription: 'ทำงานใกล้เคียงในพื้นหลัง',
      channelImportance: NotificationChannelImportance.LOW,
      priority: NotificationPriority.LOW,
      iconData: const NotificationIconData(
        resType: ResourceType.mipmap,
        resPrefix: ResourcePrefix.ic,
        name: 'launcher',
      ),
      buttons: [],
    ),
    iosNotificationOptions: const IOSNotificationOptions(showNotification: false),
    // ต้องส่ง foregroundTaskOptions ตาม API ใหม่
    foregroundTaskOptions: const ForegroundTaskOptions(
      interval: 15000,        // เรียก onRepeatEvent ทุก 15 วิ
      isOnceEvent: false,     // ทำซ้ำเรื่อยๆ
      autoRunOnBoot: false,   // ไม่ auto-run ตอนบูต
      allowWakeLock: true,    // กันเครื่องหลับระหว่างงาน
      allowWifiLock: true,    // ล็อก Wi‑Fi
    ),
  );

  runApp(const MyApp());
}

// callback ระดับ top-level สำหรับ service
@pragma('vm:entry-point')
void startFgCallback() {
  FlutterForegroundTask.setTaskHandler(_FgTaskHandler());
}

// TaskHandler: ไม่ทำงานหนัก แค่คง service ไว้
class _FgTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, SendPort? sendPort) async {}

  // API ใหม่: ใช้ onRepeatEvent แทน onEvent
  @override
  Future<void> onRepeatEvent(DateTime timestamp, SendPort? sendPort) async {
    // ไม่ต้องทำอะไร ปล่อยให้ Nearby จัดการการเชื่อมต่อใน process หลัก
    await Future<void>.delayed(const Duration(seconds: 15));
  }

  @override
  Future<void> onDestroy(DateTime timestamp, SendPort? sendPort) async {}

  @override
  void onButtonPressed(String id) {}

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp('/');
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final base = ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.red, brightness: Brightness.light),
      useMaterial3: true,
    );

    final cs = base.colorScheme;

    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ConnectionService()),
        ChangeNotifierProvider(create: (_) => MessageService()),
        ChangeNotifierProvider(create: (_) => AuthService()..signInAnonymouslyIfNeeded()),
        ChangeNotifierProvider(create: (_) => AiAssistantService()), // เพิ่มโปรไวเดอร์
      ],
      child: MaterialApp(
        title: 'Off-Grid SOS',
        debugShowCheckedModeBanner: false,
        theme: base.copyWith(
          // ฟอนต์ไทยเดิม (ใช้ GoogleFonts เพื่อกำหนด TextTheme)
          textTheme: GoogleFonts.notoSansThaiTextTheme(base.textTheme),

          scaffoldBackgroundColor: cs.surface,
          appBarTheme: AppBarTheme(
            backgroundColor: cs.primary,   // กำหนดสีพื้นหลังหัวแอป "ทุกหน้า" เป็นสีหลัก (แดง SOS)
            foregroundColor: cs.onPrimary, // กำหนดสีตัวหนังสือ/ไอคอนบนหัวแอปเป็น "สีตัดกับพื้น" (ขาว) ให้อ่านง่าย
            elevation: 0,
            centerTitle: true,             // จัดกึ่งกลางหัวเรื่อง (ดูเรียบร้อย)
            systemOverlayStyle: SystemUiOverlayStyle.light,
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(12)), // มุมโค้งเล็กน้อย ดูเป็นมิตร
            ),
          ),
          inputDecorationTheme: base.inputDecorationTheme.copyWith(
            filled: true,
            fillColor: cs.surfaceVariant.withOpacity(0.45),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: cs.outlineVariant),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: cs.outlineVariant),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: cs.primary, width: 1.2),
            ),
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          ),
          elevatedButtonTheme: ElevatedButtonThemeData(
            style: ElevatedButton.styleFrom(
              backgroundColor: cs.primary,
              foregroundColor: cs.onPrimary,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              elevation: 0,
            ),
          ),
          filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            ),
          ),
          outlinedButtonTheme: OutlinedButtonThemeData(
            style: OutlinedButton.styleFrom(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
          cardTheme: base.cardTheme.copyWith(
            elevation: 0,
            margin: const EdgeInsets.symmetric(vertical: 6),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            surfaceTintColor: Colors.transparent,
          ),
          chipTheme: base.chipTheme.copyWith(
            shape: const StadiumBorder(),
            side: BorderSide(color: cs.outlineVariant),
            selectedColor: cs.secondaryContainer,
            disabledColor: cs.surfaceVariant,
            labelStyle: TextStyle(color: cs.onSurface),
          ),
          snackBarTheme: SnackBarThemeData(
            behavior: SnackBarBehavior.floating,
            backgroundColor: cs.inverseSurface,
            contentTextStyle: TextStyle(color: cs.onInverseSurface),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          dividerColor: cs.outlineVariant,
        ),
        // เปิดใช้ localization (ตั้งค่าเริ่มเป็นไทย)
        locale: const Locale('th'),
        supportedLocales: const [
          Locale('th'),
          Locale('en'),
        ],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: const AuthGate(),
      ),
    );
  }
}

// วิดเจ็ตตัดสินใจว่าจะไปหน้าไหน
class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthService>();
    return StreamBuilder(
      stream: auth.onAuthStateChanged,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.active) {
          // เข้าหน้าหลักได้เลย ไม่บังคับล็อกอิน
          return const HomeScreen();
        }
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      },
    );
  }
}

// หน้าหลัก (Landing) มีปุ่มไปหน้าเข้าสู่ระบบ
class LandingScreen extends StatelessWidget {
  const LandingScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Off-Grid SOS'),
        backgroundColor: Colors.red,
        foregroundColor: Colors.white,
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.health_and_safety, size: 80, color: Colors.red),
                const SizedBox(height: 12),
                const Text(
                  'ยินดีต้อนรับ',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                const Text(
                  'เริ่มใช้งานระบบช่วยเหลือฉุกเฉินได้ที่นี่',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.black54),
                ),
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.login),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const SettingsScreen()), // เปลี่ยนเป็น SettingsScreen
                      );
                    },
                    label: const Text('เข้าสู่ระบบ / สมัครสมาชิก'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}