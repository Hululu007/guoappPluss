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
# Rhino JS 引擎反射调用宿主 API，宿主类名/方法名不能混淆。
-keep class com.jiaguoliang.candy.runtime.js.** { *; }
# java.beans/awt/swing 是桌面 JDK 类，Android 无此包；Rhino 的
# JavaToJSONConverters 与 tools.debugger 仅可选引用，不会运行。
-dontwarn java.beans.**
-dontwarn java.awt.**
-dontwarn javax.swing.**
