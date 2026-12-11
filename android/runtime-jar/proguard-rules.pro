# 入口类名是宿主写死的契约，不能改名；JsHost 被 Rhino 反射调用，
# 方法名是 shim 的调用契约，同样不能改名（模块当前不混淆，此为保险）。
-keep class com.jiaguoliang.candy.runtime.js.RuntimeEntry { *; }
-keep class com.jiaguoliang.candy.runtime.js.JsHost { *; }
-keep class com.jiaguoliang.candy.runtime.api.** { *; }
-keep class org.mozilla.javascript.** { *; }
