#!/usr/bin/env bash
# 启动冒烟（CI smoke-android job 调用，模拟器已就绪时执行）。
#
# 为什么单独成文件：android-emulator-runner 的 script 是逐行
# 分开执行的，每行一个新 shell，变量不跨行保留——原来内联多行
# 脚本里 apk=$(...) 赋值下一行就丢了，adb install -r "" 直接
# exit 1，冒烟从没真正跑起来过。落成文件后单行调用，变量、
# set -e、管道都按正常 shell 语义走。
set -euo pipefail

apk=$(ls smoke-apk/*-x86_64.apk | head -n 1)
echo "安装 $apk"
adb install -r "$apk"
pkg="${PACKAGE_NAME:-com.guoapp.app}"
# 预授权通知权限，避免首启权限弹窗抢前台 Activity 误判。
adb shell pm grant "$pkg" android.permission.POST_NOTIFICATIONS || true
echo "启动 $pkg/com.guoapp.MainActivity"
adb shell am start -W -n "$pkg/com.guoapp.MainActivity"
sleep 20
adb exec-out screencap -p > smoke.png || true
adb logcat -d > smoke-logcat.txt || true
pid=$(adb shell pidof "$pkg" | tr -d '\r' || true)
if [ -z "$pid" ]; then
  echo "::error::启动后进程不存活，见 smoke-logcat.txt"
  exit 1
fi
echo "进程存活 pid=$pid"
resumed=$(adb shell dumpsys activity activities | grep -E 'mResumedActivity|topResumedActivity' | head -n 1 || true)
echo "前台 Activity：$resumed"
case "$resumed" in
  *"$pkg"*) ;;
  *) echo "::error::前台 Activity 不是本应用：$resumed"; exit 1 ;;
esac
if grep -E 'FATAL EXCEPTION|Process: '"$pkg"'.*has died' smoke-logcat.txt >/dev/null; then
  echo "::error::logcat 出现崩溃记录，见 smoke-logcat.txt"
  grep -E 'FATAL EXCEPTION|AndroidRuntime' smoke-logcat.txt | head -n 30 || true
  exit 1
fi
echo "启动冒烟通过。"
