# 入口类名与接口类名是宿主加载契约，不能改名。
# Chaquopy 的 Java 类被 Python 侧反射/JNI 引用，同样不能动。
-keep class com.jiaguoliang.candy.runtime.python.RuntimeEntry { *; }
-keep class com.jiaguoliang.candy.runtime.python.** { *; }
-keep class com.jiaguoliang.candy.runtime.api.** { *; }
-keep class com.chaquo.python.** { *; }
