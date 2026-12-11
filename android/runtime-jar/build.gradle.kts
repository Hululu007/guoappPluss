import java.util.Properties

// Java jar 运行时模块 APK：csp_ 爬虫引擎（DexClassLoader +
// 宿主 API 面 com.github.catvod.*）。universal 包（无 native 库），
// 供安卓宿主（含上游小果）单独补装/更新 jar 引擎。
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
    namespace = "com.jiaguoliang.candy.runtime.jar"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.jiaguoliang.candy.runtime.jar"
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
                // jar 引擎实现 + 宿主 API 面：与宿主内置兜底同一份源码。
                srcDir("../shared/jar-engine/src/main/java")
            }
        }
    }
}

dependencies {
    implementation(project(":runtime-api"))
    // jar 爬虫宿主面依赖：okhttp（Spider.client/net.OkHttp）与
    // jsoup（社区 jar 高频引用），与宿主 app 同版本。
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("org.jsoup:jsoup:1.17.2")
    implementation("com.google.code.gson:gson:2.11.0")
}
