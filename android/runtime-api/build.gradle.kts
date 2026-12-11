// 壳内爬虫引擎接口库：JS/Python 引擎写死内置进 :app，
// 本库只定义引擎接口与异常，不再有可下载的运行时模块 APK。
plugins {
    id("com.android.library")
}

android {
    namespace = "com.jiaguoliang.candy.runtime.api"
    compileSdk = 36

    defaultConfig {
        minSdk = 24
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
