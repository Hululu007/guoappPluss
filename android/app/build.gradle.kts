import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
    // Python 爬虫运行时，版本在 settings.gradle.kts 声明。
    id("com.chaquo.python")
}

val appPackageName = System.getenv("PACKAGE_NAME")?.trim()?.takeIf { it.isNotEmpty() } ?: "com.guoapp.app"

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

// Chaquopy 要求显式 ndk.abiFilters 决定打包哪些 ABI 的 Python 运行时；
// 而 Flutter 的 --split-per-abi 会注入 splits abi filters，与 abiFilters
// 同时存在会被 AGP 判冲突。故构建脚本改为逐 ABI 构建：每次构建前把
// 本次目标 ABI 写到 build/guoapp-abi-filters.txt，这里读它收窄
// abiFilters 到单个 ABI；文件不存在（本地直接 flutter build/run）时
// 用各 flavor 的默认全集。脚本构建结束会删掉该文件，避免残留影响本地构建。
//
// 注意 Flutter 3.35+ 的 Gradle 插件会在本文件执行前往 defaultConfig
// 预置全部三个 ABI（armeabi-v7a/arm64-v8a/x86_64），flavor 的 abiFilters
// 与 defaultConfig 取并集，只在 flavor 里 += 单个 ABI 收窄不生效，
// 产物会混入其他 ABI。故 defaultConfig 里必须先 clear() 再写入本次
// 请求的 ABI（官方 breaking-change 文档的 Option 2）；请求为空时
// defaultConfig 保持空集，由 flavor 的默认全集决定。
val knownAbis = listOf("arm64-v8a", "armeabi-v7a", "x86_64")
val knownFlavors = listOf("mobile", "tv")
val abiFilterFile = rootProject.file("../build/guoapp-abi-filters.txt")
// 请求文件格式：<flavor>:<abi>[,<abi>...]，如 mobile:x86_64。带 flavor
// 是因为配置期两个 flavor 都会执行：只写 ABI 时，mobile 请求 x86_64
// 会让 tv 的 abiFilters 交集为空，以前靠 ifEmpty 静默兜底成默认全集，
// 拼错 ABI、空文件也一并被静默吞掉，构建脚本却以为只打了单个 ABI。
// 现在文件存在就必须自证有效，无效内容配置期直接失败；裸 ABI 旧格式
// 不再接受，避免又回到分不清目标 flavor 的静默兜底。
val abiRequest: Pair<String, List<String>>? = if (abiFilterFile.isFile) {
    val raw = abiFilterFile.readText().trim()
    val parts = raw.split(":", limit = 2)
    val flavor = parts.getOrNull(0)?.trim().orEmpty()
    val entries = parts.getOrNull(1)?.split(",")?.map { it.trim() }
        ?.filter { it.isNotEmpty() }?.distinct().orEmpty()
    if (parts.size != 2 || flavor !in knownFlavors || entries.isEmpty() ||
        entries.any { it !in knownAbis }
    ) {
        throw GradleException(
            "guoapp-abi-filters.txt 内容无效：'$raw'" +
                "（应为 <${knownFlavors.joinToString("/")}>:" +
                "<${knownAbis.joinToString("/")}>，如 mobile:arm64-v8a）"
        )
    }
    flavor to entries
} else {
    null
}
val requestedAbiFilters = abiRequest?.second ?: emptyList()

fun abiFiltersFor(flavor: String, defaults: List<String>): List<String> {
    val request = abiRequest
    val resolved = if (request == null || request.first != flavor) {
        defaults
    } else {
        // 目标 flavor 请求了自己不支持的 ABI（如 tv:x86_64）明确失败，
        // 不再静默兜底成默认全集打错包。
        val unsupported = request.second.filter { it !in defaults }
        if (unsupported.isNotEmpty()) {
            throw GradleException(
                "$flavor 不支持请求的 ABI ${unsupported.joinToString(",")}" +
                    "（该 flavor 支持 ${defaults.joinToString(",")}）"
            )
        }
        request.second
    }
    // 配置期自证：构建日志里能直接核对每个 flavor 实际打哪些 ABI。
    val note = when {
        request == null -> "（无请求文件，flavor 默认全集）"
        request.first == flavor -> "（来自 guoapp-abi-filters.txt）"
        else -> "（请求文件目标是 ${request.first}，本 flavor 用默认全集）"
    }
    println("[guoapp] $flavor abiFilters=${resolved.joinToString(",")}$note")
    return resolved
}

// 请求文件只收窄目标 flavor；若本次任务实际要打的是另一个 flavor
//（或两个都打），defaultConfig 里的请求 ABI 会并进产物混包，
// 在任务图就绪时明确失败，而不是打完才发现。
val abiRequestSnapshot = abiRequest
if (abiRequestSnapshot != null) {
    gradle.taskGraph.whenReady {
        val targeted = knownFlavors.filter { flavor ->
            val marker = flavor.replaceFirstChar { it.uppercase() }
            allTasks.any { task ->
                task.project == project &&
                    Regex("$marker(Release|Debug|Profile)").containsMatchIn(task.name)
            }
        }
        if (targeted.isNotEmpty() && targeted != listOf(abiRequestSnapshot.first)) {
            throw GradleException(
                "guoapp-abi-filters.txt 目标是 ${abiRequestSnapshot.first}:" +
                    abiRequestSnapshot.second.joinToString(",") +
                    "，但本次任务要打 ${targeted.joinToString("/")}；" +
                    "请逐 flavor 构建，或删掉该文件用默认全集"
            )
        }
    }
}

android {
    namespace = "com.guoapp"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = appPackageName
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["appLabel"] = "糖果"
        manifestPlaceholders["appBanner"] = "@drawable/tv_banner"
        ndk {
            // 清掉 Flutter 插件预置的全部 ABI，否则与 flavor 取并集后
            // 逐 ABI 收窄失效（见上方 requestedAbiFilters 注释）。
            abiFilters.clear()
            abiFilters.addAll(requestedAbiFilters)
        }
    }

    // 电视版与手机版拆成两个安装包：同一套 Dart 代码，电视包编译期注入
    // GUOAPP_FLAVOR=tv，固定走电视界面与电视端焦点交互。
    flavorDimensions += "device"
    productFlavors {
        create("mobile") {
            dimension = "device"
            manifestPlaceholders["appLabel"] = "糖果"
            // mobile 含 x86_64 模拟器包。
            ndk { abiFilters += abiFiltersFor("mobile", listOf("arm64-v8a", "armeabi-v7a", "x86_64")) }
        }
        create("tv") {
            dimension = "device"
            manifestPlaceholders["appLabel"] = "糖果TV"
            // 电视包不发 x86_64；armeabi-v7a 保 32 位老盒子（Python 3.11）。
            ndk { abiFilters += abiFiltersFor("tv", listOf("arm64-v8a", "armeabi-v7a")) }
        }
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                val rawStore = requireNotNull(releaseProperties.getProperty("storeFile"))
                storeFile = if (file(rawStore).exists()) file(rawStore) else rootProject.file(rawStore)
                storePassword = requireNotNull(releaseProperties.getProperty("storePassword"))
                keyAlias = requireNotNull(releaseProperties.getProperty("keyAlias"))
                keyPassword = requireNotNull(releaseProperties.getProperty("keyPassword"))
                // V1 必须开启：CI 校验以 --min-sdk-version 21 验 V1+V2+V3
                // 三签名齐全（上游 528ae30 关 V1 后未同步校验，导致
                // apksigner 报 Missing META-INF/MANIFEST.MF）。且部分
                // 老电视盒子/侧载安装器只认 V1，保留兼容。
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
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        getByName("profile") {
            signingConfig = signingConfigs.getByName(if (hasReleaseKey) "release" else "debug")
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    sourceSets {
        getByName("main") {
            java {
                // Python/JS 引擎写死内置进壳子：共享源码直接编进 APK，
                // 不再单独下载运行时模块。JS 的 catvod shim 在下方 assets。
                srcDir("../shared/python-engine/src/main/java")
                srcDir("../shared/js-engine/src/main/java")
            }
            assets {
                // JS 引擎的 catvod shim（js/catvod_shim.js），随 APK 内置。
                srcDir("../shared/js-engine/src/main/assets")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter { source = "../.." }

// Python 爬虫（.py 站点脚本）：3.11 是最后一个支持 armeabi-v7a 的版本，
// 32 位电视盒子靠它。构建机需要同小版本的 Python 3.11（buildPython），
// CI 已在 android job 单独装 3.11。
// 包体积：每个 ABI 的 split 包约 +12~18MB（解释器+标准库+requests/bs4/pycryptodome/pyquery），
// 未实测，见交付汇报。
chaquopy {
    defaultConfig {
        version = "3.11"
        pip {
            install("requests")
            install("beautifulsoup4")
            // 社区 .py 爬虫高频依赖：Crypto（pycryptodome 提供 Crypto 包）、
            // pyquery（连带 lxml/cssselect）。缺了整站加载失败（真机已实测）。
            install("pycryptodome")
            install("pyquery")
            // jsonpath 在 PyPI 无 wheel，Chaquopy pip 装不了，
            // 改用共享源码里自带的 jsonpath.py（常用子集）。
            install("json5")
        }
    }
    sourceSets {
        getByName("main") {
            // Python 源码在共享目录 android/shared/python-spider
            // （spider_runner.py + base/），随 APK 内置，PC 离线包
            // 也用同一份。Chaquopy 17 文档：
            // srcDir(...) 是在默认 src/main/python 之外追加，
            // setSrcDirs(...) 才是替换默认目录，故用后者。
            // 改 pip 包/版本时 PC 离线包（scripts/build_python_runtime.py）
            // 的依赖清单要同步改。
            setSrcDirs(listOf("../shared/python-spider"))
        }
    }
}

dependencies {
    // 壳内引擎接口（Python/JsSpiderRuntime），实现随 APK 内置。
    implementation(project(":runtime-api"))
    val media3Version = "1.9.2"
    implementation("androidx.media3:media3-exoplayer:$media3Version")
    implementation("androidx.media3:media3-exoplayer-hls:$media3Version")
    // SpiderBridge 与内置 JS 引擎（JsHost）的 JSON 序列化。
    implementation("com.google.code.gson:gson:2.11.0")
    // 内置 JS 引擎的 req 网络面（JsHost）。
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    // 内置 JS 引擎解释器：纯 Java/dex、无 native 库，universal，
    // 不分 ABI；体积为 dex 增量（见交付汇报，未实测）。
    implementation("org.mozilla:rhino:1.7.15")
}

tasks.withType<JavaCompile>().configureEach {
    if (name.contains("Release")) {
        doFirst {
            val registrant = file("src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java")
            if (registrant.exists()) {
                val generated = registrant.readText()
                val integrationPlugin = Regex(
                    """(?s)    try \{\s*flutterEngine\.getPlugins\(\)\.add\(new dev\.flutter\.plugins\.integration_test\.IntegrationTestPlugin\(\)\);\s*\} catch \(Exception e\) \{[^}]*\}\s*"""
                )
                val release = generated.replace(integrationPlugin, "")
                if (release != generated) registrant.writeText(release)
            }
        }
    }
}
