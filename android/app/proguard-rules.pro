-keep class com.google_mlkit_translation.** { *; }
-keep class com.google_mlkit_commons.** { *; }
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_translate.** { *; }
-keep class com.google.android.gms.internal.mlkit_common.** { *; }

# Gson 序列化 bean 字段与泛型签名。
-keepattributes Signature
-keepattributes *Annotation*
# Chaquopy Python 运行时（JNI 反射）。
-keep class com.chaquo.python.** { *; }
-dontwarn com.chaquo.python.**
