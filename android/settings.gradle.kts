pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.1.0" apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
    // Python 爬虫运行时（.py 站点脚本）：17.0.0 支持 AGP 9.1，
    // Python 3.11 保留 armeabi-v7a（32 位电视盒子）。
    id("com.chaquo.python") version "17.0.0" apply false
    id("org.gradle.toolchains.foojay-resolver-convention") version "1.0.0"
}

// JS/Python 引擎写死内置进 :app（shared/js-engine、shared/python-engine），
// 不再有可下载的运行时模块 APK 工程；:runtime-api 只是壳内引擎接口库。
include(":app", ":runtime-api")