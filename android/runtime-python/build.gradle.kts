import java.util.Properties

// Python 运行时模块 APK：Chaquopy 解释器 + spider_runner/base.spider
// 打成独立安装的 APK（走系统 PackageInstaller），无启动图标；
// 宿主 DexClassLoader 加载入口类 RuntimeEntry，native 库目录指向
// 模块已安装的 lib 目录，Context 传模块包 Context 读模块 assets。
// 必须与宿主同签名（正式签名 key.properties / CI 环境变量），
// 宿主安装前校验签名一致，不一致拒绝。
plugins {
    id("com.android.application")
    // Python 爬虫运行时，版本在 settings.gradle.kts 声明（17.0.0）。
    id("com.chaquo.python")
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
    namespace = "com.jiaguoliang.candy.runtime.python"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.jiaguoliang.candy.runtime.python"
        minSdk = 24
        targetSdk = 35
        // 模块版本独立于宿主：catalog 按 versionCode 判断更新，
        // compatibilityId（runtime.json）判断宿主能不能用。
        // 三个 ABI 包同 versionCode，catalog 按 abi 选包。
        versionCode = 100
        versionName = "1.0.0"
        // 注意：这里不写 ndk.abiFilters。Chaquopy 要求显式
        // abiFilters 决定打包哪些 ABI 的 Python 运行时，但 AGP
        // 禁止 abiFilters 与 splits.abi 同时存在（宿主 app 的
        // 逐 ABI 构建注释同因），且 Chaquopy 的 native 组件以
        // assets 形式打包、splits 切不掉。故按 Chaquopy 官方
        // FAQ 的做法用 product flavor dimension 按 ABI 出包：
        // 每个 flavor 只写自己一个 abiFilter，一次 assemble
        // 出三个单 ABI APK，catalog 登记三个 artifact。
    }

    flavorDimensions += "abi"
    productFlavors {
        create("arm64V8a") {
            dimension = "abi"
            ndk { abiFilters += "arm64-v8a" }
        }
        create("armeabiV7a") {
            dimension = "abi"
            // 32 位电视盒子：Python 3.11 是最后一个支持
            // armeabi-v7a 的版本，与宿主内置兜底一致。
            ndk { abiFilters += "armeabi-v7a" }
        }
        create("x86_64") {
            dimension = "abi"
            ndk { abiFilters += "x86_64" }
        }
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
            // 入口类名是宿主写死的契约，混淆会断加载；模块包不混淆。
            isMinifyEnabled = false
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    packaging {
        jniLibs {
            // .so 必须解压到模块 nativeLibraryDir，宿主
            // DexClassLoader 的 librarySearchPath 指那里加载。
            useLegacyPackaging = true
        }
    }

    sourceSets {
        getByName("main") {
            java {
                // Python 引擎实现：与宿主内置兜底同一份源码。
                srcDir("../shared/python-engine/src/main/java")
            }
        }
    }
}

// 与宿主 app/build.gradle.kts 的 chaquopy 块保持一致（版本/pip 包/
// Python 源码目录），改一边必须改另一边，否则模块与兜底行为漂移。
chaquopy {
    defaultConfig {
        version = "3.11"
        pip {
            install("requests")
            install("beautifulsoup4")
            install("pycryptodome")
            install("pyquery")
            // jsonpath 在 PyPI 无 wheel，Chaquopy pip 装不了，
            // 改用共享源码里自带的 jsonpath.py（常用子集）。
            install("json5")
        }
    }
    sourceSets {
        getByName("main") {
            // Python 源码共享目录：spider_runner.py + base/。
            // setSrcDirs 替换默认 src/main/python（srcDir 只是
            // 追加），保证只打共享那一份。
            setSrcDirs(listOf("../shared/python-spider"))
        }
    }
}

dependencies {
    implementation(project(":runtime-api"))
    // Chaquopy Java API 由 com.chaquo.python 插件自动加入依赖，
    // 引擎的 com.chaquo.python.* 引用走它，不另写坐标。
}
