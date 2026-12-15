#!/usr/bin/env python3
"""推前自查：本地有工具链时跑真 analyze，没有时跑静态清单并如实报告。

用法：
    python3 scripts/precheck.py            # 静态清单 + 有 dart 则 analyze
    python3 scripts/precheck.py --strict   # warning 也判失败
    python3 scripts/precheck.py --no-analyze

背景：开发机/子任务环境常无 Flutter/Dart 工具链，改完只能推 CI
才发现 analyze 红或测试挂死。本脚本把能在无工具链时查的先查掉：
flaky 名单精确匹配、testWidgets 缺 90 秒超时封顶（默认挂 10 分钟
拖死 CI 步）、日历信号量无截止 acquire 回归、touchscreen 上报
口径回归、workflow YAML 可解析。查不了的（analyze/测试真跑）
明确打印「未运行」，不冒充通过；CI 的 analyze job 与 checks
分片是最终门禁（与 checks 并行，release needs 两者）。
"""
from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
import ci_checks  # noqa: E402

failures: list[str] = []
warnings: list[str] = []


def fail(msg: str) -> None:
    failures.append(msg)
    print(f"FAIL {msg}")


def warn(msg: str) -> None:
    warnings.append(msg)
    print(f"WARN {msg}")


def ok(msg: str) -> None:
    print(f"OK   {msg}")


def check_flaky() -> None:
    entries, errors = ci_checks.parse_flaky()
    if errors:
        for e in errors:
            fail(f"flaky 名单：{e}")
    else:
        ok(f"flaky 名单精确匹配校验通过（{len(entries)} 条）")


def _invocation_spans(text: str, name: str):
    for m in re.finditer(rf"\b{name}\s*\(", text):
        j, depth, n = m.end(), 1, len(text)
        while j < n and depth > 0:
            c = text[j]
            if text.startswith("//", j):
                k = text.find("\n", j)
                j = n if k < 0 else k
                continue
            if text.startswith("/*", j):
                k = text.find("*/", j)
                j = n if k < 0 else k + 2
                continue
            if c in "'\"" or (c == "r" and j + 1 < n and text[j + 1] in "'\""):
                raw = c == "r"
                q = text[j + 1] if raw else c
                triple = text.startswith(q * 3, j + (1 if raw else 0))
                j += (1 if raw else 0) + (3 if triple else 1)
                while j < n:
                    if not raw and text[j] == "\\":
                        j += 2
                        continue
                    if triple and text.startswith(q * 3, j):
                        j += 3
                        break
                    if not triple and text[j] == q:
                        j += 1
                        break
                    if not triple and text[j] == "\n":
                        break
                    j += 1
                continue
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        yield m.start(), j


def check_widget_timeouts() -> None:
    missing = []
    for path in sorted((ROOT / "test").glob("*_test.dart")):
        text = path.read_text(encoding="utf-8")
        for start, end in _invocation_spans(text, "testWidgets"):
            if "timeout:" not in text[start:end]:
                line = text.count("\n", 0, start) + 1
                missing.append(f"{path.relative_to(ROOT)}:{line}")
    if missing:
        warn(
            "testWidgets 缺显式 90 秒 timeout 封顶（默认挂 10 分钟拖 CI 步）："
            + ", ".join(missing)
        )
    else:
        ok("全部 testWidgets 有显式 timeout 封顶")


def check_calendar_limiter() -> None:
    text = (ROOT / "lib/ui/calendar/calendar_page.dart").read_text(
        encoding="utf-8"
    )
    if "await _limiter.acquire();" in text:
        fail("calendar_page 出现无截止 acquire()，占槽挂死会让刷新永久排队")
    elif "dropQueued" in text and "timeout: _remaining(deadline)" in text:
        ok("calendar 信号量带截止/代次取消")
    else:
        warn("calendar 信号量截止保护未确认，请人工核对")


def check_touchscreen() -> None:
    kt = (
        ROOT
        / "android/app/src/main/kotlin/com/guoapp/MainActivity.kt"
    ).read_text(encoding="utf-8")
    device_info = kt[kt.find('"deviceInfo"'):]
    device_info = device_info[: device_info.find('"setTelevisionMode"')]
    # 注释里会提误报特性名，只查代码行。
    device_info = "\n".join(
        line for line in device_info.splitlines()
        if not line.strip().startswith("//")
    )
    if "FEATURE_TOUCHSCREEN" in device_info:
        fail(
            "MainActivity deviceInfo 上报 touchscreen 采信误报的 "
            "FEATURE_TOUCHSCREEN，与 isTelevisionDevice 口径相反，"
            "会堵死遥控自救方向键判据"
        )
    else:
        ok("touchscreen 上报只认 configuration，与电视判定同口径")
    for rel in ("lib/app_device.dart", "lib/ui/app.dart"):
        text = (ROOT / rel).read_text(encoding="utf-8")
        if "touchscreen = true" in text:
            fail(f"{rel} touchscreen 默认 true，未知时堵死方向键自救")
    ok("touchscreen 默认值检查完成")


def check_workflow() -> None:
    try:
        import yaml
    except ImportError:
        warn("无 PyYAML，workflow YAML 未解析（CI 会验）")
        return
    try:
        doc = yaml.safe_load(
            (ROOT / ".github/workflows/build.yml").read_text(encoding="utf-8")
        )
    except Exception as e:  # noqa: BLE001
        fail(f"build.yml YAML 解析失败：{e}")
        return
    needs = doc["jobs"]["release"]["needs"]
    for job in ("checks", "checks-go", "analyze"):
        if job not in needs:
            fail(f"release needs 缺 {job}，门禁被绕过")
    matrix = doc["jobs"]["checks"].get("strategy", {})
    if matrix.get("fail-fast") is not False:
        warn("checks matrix fail-fast 未关，一分片红会取消其余分片")
    ok(f"build.yml 可解析，release needs={needs}")


def check_diff_whitespace() -> None:
    if not shutil.which("git"):
        warn("无 git，diff 空白检查未运行")
        return
    r = subprocess.run(
        ["git", "diff", "--check"], cwd=ROOT, capture_output=True, text=True
    )
    if r.returncode:
        fail("git diff --check 有空白错误：\n" + r.stdout[:2000])
    else:
        ok("git diff --check 无空白错误")


def run_analyze() -> None:
    dart = shutil.which("dart")
    flutter = shutil.which("flutter")
    if not dart and not flutter:
        warn(
            "本地无 Dart/Flutter 工具链：dart analyze 与 flutter test "
            "未运行（不是通过）。推后靠 CI analyze job（与 checks "
            "并行、release needs）+ checks 四分片门禁；推前请逐项"
            "人工核对改动文件的语法/类型/导入。"
        )
        return
    cmd = [dart or flutter, "analyze", "lib", "test"] if dart else [
        flutter,
        "analyze",
        "lib",
        "test",
    ]
    print("+ " + " ".join(cmd))
    r = subprocess.run(cmd, cwd=ROOT)
    if r.returncode:
        fail("dart analyze 未通过")
    else:
        ok("dart analyze 通过")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--strict", action="store_true", help="warning 也判失败")
    parser.add_argument("--no-analyze", action="store_true")
    args = parser.parse_args()
    check_flaky()
    check_widget_timeouts()
    check_calendar_limiter()
    check_touchscreen()
    check_workflow()
    check_diff_whitespace()
    if not args.no_analyze:
        run_analyze()
    print(
        f"\n预检汇总：FAIL {len(failures)} / WARN {len(warnings)}"
        + ("（--strict：warning 判失败）" if args.strict else "")
    )
    if failures or (args.strict and warnings):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
