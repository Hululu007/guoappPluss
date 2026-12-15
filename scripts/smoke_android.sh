#!/usr/bin/env bash
# 启动冒烟（CI smoke-android job 调用，模拟器已就绪时执行）。
#
# 为什么单独成文件：android-emulator-runner 的 script 是逐行
# 分开执行的，每行一个新 shell，变量不跨行保留——原来内联多行
# 脚本里 apk=$(...) 赋值下一行就丢了，adb install -r "" 直接
# exit 1，冒烟从没真正跑起来过。落成文件后单行调用，变量、
# set -e、管道都按正常 shell 语义走。
#
# 判定口径（真验，不假绿）：安装成功、am start 拉起
# MainActivity、30 秒内进程存活且前台 Activity 是本应用、
# logcat 无 FATAL。进程死了立即失败并把崩溃栈打进 job 日志
# （不必下载 artifact 才看得到），截图/logcat 仍留档。
set -euo pipefail

apk=$(ls smoke-apk/*-x86_64.apk | head -n 1)
echo "安装 $apk"
adb install -r "$apk"
pkg="${PACKAGE_NAME:-com.guoapp.app}"
# 预授权通知权限，避免首启权限弹窗抢前台 Activity 误判。
adb shell pm grant "$pkg" android.permission.POST_NOTIFICATIONS || true
# 清 logcat 后再启动，崩溃判定只看本次启动的日志，不被模拟器
# 开机噪声和历史崩溃污染。
adb logcat -c || true
echo "启动 $pkg/com.guoapp.MainActivity"
adb shell am start -W -n "$pkg/com.guoapp.MainActivity"

fail_with_crash() {
  echo "::error::$1"
  adb exec-out screencap -p > smoke.png || true
  adb logcat -d > smoke-logcat.txt || true
  echo "---- logcat 崩溃栈（节选）----"
  grep -A 30 -E 'FATAL EXCEPTION' smoke-logcat.txt | head -n 40 || true
  grep -E "Process: $pkg|Process $pkg .* has died" smoke-logcat.txt | head -n 5 || true
  echo "---- 节选完，完整日志见 smoke-android artifact ----"
  exit 1
}

# 轮询等进程+前台就绪（首启要解压/初始化，固定 sleep 要么
# 白等要么误判）；进程出现后又消失或 logcat 出 FATAL 立即失败，
# 不等满窗口。2.5.58 实证：启动即 NPE 闪退，1 秒内进程就没了。
pid=""
resumed=""
for _ in $(seq 1 30); do
  sleep 1
  if adb logcat -d 2>/dev/null | grep -q 'FATAL EXCEPTION'; then
    fail_with_crash "启动后 logcat 出现 FATAL EXCEPTION，app 真崩"
  fi
  pid=$(adb shell pidof "$pkg" | tr -d '\r' || true)
  resumed=$(adb shell dumpsys activity activities | grep -E 'mResumedActivity|topResumedActivity' | head -n 1 || true)
  if [ -n "$pid" ]; then
    case "$resumed" in
      *"$pkg"*) break ;;
    esac
  fi
done

adb exec-out screencap -p > smoke.png || true
adb logcat -d > smoke-logcat.txt || true
if [ -z "$pid" ]; then
  fail_with_crash "启动后进程不存活，见 smoke-logcat.txt"
fi
echo "进程存活 pid=$pid"
echo "前台 Activity：$resumed"
case "$resumed" in
  *"$pkg"*) ;;
  *) echo "::error::前台 Activity 不是本应用：$resumed"; exit 1 ;;
esac
if grep -E 'FATAL EXCEPTION|Process: '"$pkg"'.*has died' smoke-logcat.txt >/dev/null; then
  fail_with_crash "logcat 出现崩溃记录，见 smoke-logcat.txt"
fi
echo "启动冒烟通过。"
