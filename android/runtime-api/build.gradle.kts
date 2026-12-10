// 运行时模块宿主接口：接口在宿主、实现 在模块 APK。
// 本库同时打进宿主与模块包；DexClassLoader 父优先委托保证
// 接口类只有宿主一份，模块入口类才能 cast 到宿主接口。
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
