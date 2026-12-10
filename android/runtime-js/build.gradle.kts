import java.util.Properties

// JS 运行时模块 APK：catvod .js 爬虫引擎（Rhino 纯 Java 解释器）。
// 糖果全平台另有 Go 核心 JS 引擎，本模块供安卓宿主（含上游小果）
// 单独补装/更新 JS 引擎；universal 包（无 native 库）。
// 独立安装的 APK（走系统 PackageInstaller），无启动图标；
// 宿主 DexClassLoader 加载入口类 RuntimeEntry。
// 必须与宿主同签名（正式签名 key.properties / CI 环境变量），
// 宿主安装前校验签名一致，不一致拒绝。
plugins {
    id("com.android.application")
}

val releaseKey = rootProject.file("key.properties")
val releaseProperties = Properties()
if (releaseKey.exists()) {
    releaseKey.inputStream().use { releaseProperties.load(it) }
} else {
    mapOf(
        "storeFile" to "ANDROID_KEYSTORE_PATH",
        "storePassword" to "ANDROID_KEYSTORE_PASSWORD",
        "keyAlias" to "ANDROID_KEY_ALIAS",
        "keyPassword" to "ANDROID_KEY_PASSWORD",
    ).forEach { (key, name) -> System.getenv(name)?.let { releaseProperties[key] = it } }
}
val hasReleaseKey = releaseProperties.getProperty("storeFile") != null

android {
    namespace = "com.jiaguoliang.candy.runtime.js"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.jiaguoliang.candy.runtime.js"
        minSdk = 24
        targetSdk = 35
        // 模块版本独立于宿主：catalog 按 versionCode 判断更新，
        // compatibilityId（runtime.json）判断宿主能不能用。
        versionCode = 100
        versionName = "1.0.0"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                val rawStore = requireNotNull(releaseProperties.getProperty("storeFile"))
                storeFile = if (file(rawStore).exists()) file(rawStore) else rootProject.file(rawStore)
                storePassword = requireNotNull(releaseProperties.getProperty("storePassword"))
                keyAlias = requireNotNull(releaseProperties.getProperty("keyAlias"))
                keyPassword = requireNotNull(releaseProperties.getProperty("keyPassword"))
                // 与宿主一致 V1+V2+V3，老电视盒子/侧载安装器兼容。
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        debug {
            signingConfig = signingConfigs.getByName(if (hasReleaseKey) "release" else "debug")
        }
        release {
            signingConfig = signingConfigs.getByName(if (hasReleaseKey) "release" else "debug")
            // 入口类名是宿主写死的契约，混淆会断加载；模块包小，不混淆。
            isMinifyEnabled = false
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    sourceSets {
        getByName("main") {
            java {
                // JS 引擎实现：与宿主内置兜底（若启用）同一份源码。
                srcDir("../shared/js-engine/src/main/java")
            }
            assets {
                // catvod shim：引擎 init 时从模块 assets 读。
                srcDir("../shared/js-engine/src/main/assets")
            }
        }
    }
}

dependencies {
    implementation(project(":runtime-api"))
    // 纯 Java JS 解释器（解释模式跑安卓），universal 包。
    implementation("org.mozilla:rhino:1.7.15")
    // 与宿主 app/build.gradle.kts 同版本：req 网络与 JSON。
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("com.google.code.gson:gson:2.11.0")
}
