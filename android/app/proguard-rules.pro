-keep class com.google_mlkit_translation.** { *; }
-keep class com.google_mlkit_commons.** { *; }
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_translate.** { *; }
-keep class com.google.android.gms.internal.mlkit_common.** { *; }

# Java 爬虫（csp_* jar）：jar 在运行时按全限定名反射宿主 API，
# 宿主类与成员绝不能被混淆/裁剪，否则 DexClassLoader 加载即缺类。
-keep class com.github.catvod.** { *; }
-keep class com.guoapp.SpiderBridge { *; }
# 爬虫 jar 直接 import 的第三方面同样保留原名。
-keep class okhttp3.** { *; }
-keep class okio.** { *; }
-keep class com.google.gson.** { *; }
-keep class org.jsoup.** { *; }
# Gson 序列化 bean 字段与泛型签名。
-keepattributes Signature
-keepattributes *Annotation*
# Chaquopy Python 运行时（JNI 反射）。
-keep class com.chaquo.python.** { *; }
-dontwarn com.chaquo.python.**
-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn org.jsoup.**
