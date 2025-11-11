// ไฟล์ Gradle หลักระดับ root ของโปรเจกต์ Android (ตั้งคลัง/ปลั๊กอิน/งาน clean ฯลฯ)
import com.android.build.api.dsl.LibraryExtension

plugins {
    id("com.google.gms.google-services") version "4.4.2" apply false // ปลั๊กอิน Google Services (ใช้เฉพาะโมดูลแอป)
}

allprojects {
    repositories {
        google()        // คลังของ Google (Android/Play services)
        mavenCentral()  // คลัง Maven กลาง
    }
}

// ปรับตำแหน่งโฟลเดอร์ build ส่วนกลางให้อยู่นอกโมดูลย่อย (ลดซ้ำ/จัดระเบียบไฟล์)
val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

// ตั้งค่า buildDir ให้ทุกโมดูลย่อยชี้ไปที่โฟลเดอร์รวมด้านบน
subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app") // ให้แน่ใจว่าประเมินโมดูลแอปก่อน (ลำดับพึ่งพา)
}

// ตั้ง namespace ปลอดภัยให้โมดูล library ที่อาจไม่มีการกำหนด namespace
subprojects {
    plugins.withId("com.android.library") {
        extensions.configure<LibraryExtension>("android") {
            val safeNs = "fix.${rootProject.name}.${project.name}"
                .replace("-", "_")
                .replace(".", "_")
                .lowercase()
            namespace = safeNs
        }
    }
}

// งานล้างโฟลเดอร์ build ทั้งโปรเจกต์
tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
