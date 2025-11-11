plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.off_grid_sos"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // กำหนดเวอร์ชัน Java ที่ใช้คอมไพล์
        sourceCompatibility = JavaVersion.VERSION_1_8
        targetCompatibility = JavaVersion.VERSION_1_8
    }

    kotlinOptions {
        jvmTarget = "1.8" // กำหนด JVM target ให้ Kotlin
    }

    defaultConfig {
        applicationId = "com.example.off_grid_sos"
        minSdk = flutter.minSdkVersion     // ใช้ค่าตาม Flutter
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // เดโฟลต์ใช้คีย์ debug เซ็นแอป (ควรเปลี่ยนเป็นคีย์จริงเมื่อลงผลิต)
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.." // ชี้ไปยังรหัส Flutter (โฟลเดอร์ root ของโปรเจกต์)
}

// ใช้ปลั๊กอิน Google Services เฉพาะเมื่อมีไฟล์ google-services.json (ป้องกัน build ล้ม)
val hasGoogleServices = file("google-services.json").exists()
if (hasGoogleServices) {
    apply(plugin = "com.google.gms.google-services")
    println("Applied Google Services plugin")
} else {
    println("Skipping Google Services plugin (google-services.json not found)")
}

dependencies {
    // ไลบรารี Google Play Services Nearby (โฆษณา/ค้นหา/เชื่อมต่อ/ส่งข้อมูลใกล้เคียง)
    implementation("com.google.android.gms:play-services-nearby:19.3.0")
}
