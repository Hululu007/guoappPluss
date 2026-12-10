# 入口类名与 catvod 宿主 API 类名是爬虫 jar 的链接契约，不能改名。
-keep class com.jiaguoliang.candy.runtime.jar.RuntimeEntry { *; }
-keep class com.jiaguoliang.candy.runtime.api.** { *; }
-keep class com.github.catvod.** { *; }
