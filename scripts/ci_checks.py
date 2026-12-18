#!/usr/bin/env python3
"""CI 门禁辅助：flaky 隔离名单解析/校验、flutter test 分片与超时兜底。

隔离名单格式（.github/workflows/flaky-tests.txt，管道分隔，名称可含空格）：
    flutter | test/<file>_test.dart | <精确完整测试名> | <YYYY-MM-DD> | <原因>
    go      | <顶层 Test 名>          | <YYYY-MM-DD> | <原因>

精确匹配口径：名单里写完整测试名，脚本用 re.escape + ^...$ 锚定生成
正则。旧格式用 '.' 代替空格拼正则片段，未锚定子串匹配会误排同名
前缀/含相同片段的测试，也会因名称改动漏排（隔离失效还看不见）。
校验步还会核对名称原文确实存在于所列文件，改名未同步名单直接红。

flutter test 分片：test/*_test.dart 排序后轮转分到 N 个 matrix job
并行跑，单步挂死只拖一个分片且超时后打印最后启动的测试名，
不再三步串行各挂 12 分钟、job 超时 cancelled 看不出哪步红。
"""
from __future__ import annotations

import argparse
import datetime
import os
import re
import signal
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FLAKY = ROOT / ".github" / "workflows" / "flaky-tests.txt"


@dataclass
class Flaky:
    kind: str  # flutter | go
    file: str  # flutter: test/x_test.dart；go: ''
    name: str
    date: datetime.date
    reason: str
    lineno: int


def parse_flaky(path: Path = FLAKY) -> tuple[list[Flaky], list[str]]:
    entries: list[Flaky] = []
    errors: list[str] = []
    seen: set[tuple[str, str, str]] = set()
    for lineno, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = [p.strip() for p in line.split("|")]
        kind = parts[0] if parts else ""
        if kind == "flutter" and len(parts) == 5:
            _, file, name, date_text, reason = parts
        elif kind == "go" and len(parts) == 4:
            _, name, date_text, reason = parts
            file = ""
        else:
            errors.append(
                f"第 {lineno} 行格式不对（须为 "
                f"flutter | 文件 | 精确测试名 | 日期 | 原因 或 "
                f"go | Test 名 | 日期 | 原因）：{line}"
            )
            continue
        try:
            date = datetime.date.fromisoformat(date_text)
        except ValueError:
            errors.append(f"第 {lineno} 行日期无效：{date_text}")
            continue
        if not name or not reason:
            errors.append(f"第 {lineno} 行测试名/原因不能为空：{line}")
            continue
        if kind == "flutter":
            if not re.fullmatch(r"test/[\w./-]+_test\.dart", file):
                errors.append(f"第 {lineno} 行文件路径不对：{file}")
                continue
            # 焦点用例禁止进隔离名单：换轨回归必须当场红，
            # 不能被 flaky 隔离自动放行。
            if "focus" in file or "television_remote" in file or "焦点" in name:
                errors.append(
                    f"第 {lineno} 行焦点用例禁止隔离，必须修好再发版：{name}"
                )
                continue
            target = ROOT / file
            if not target.is_file():
                errors.append(f"第 {lineno} 行文件不存在：{file}")
                continue
            if name not in target.read_text(encoding="utf-8"):
                errors.append(
                    f"第 {lineno} 行测试名在 {file} 里找不到（改名未同步名单，"
                    f"隔离会漏排）：{name}"
                )
                continue
        else:
            if not re.fullmatch(r"Test\w+", name):
                errors.append(f"第 {lineno} 行 go 测试名须为顶层 Test 名：{name}")
                continue
            if not _go_test_exists(name):
                errors.append(f"第 {lineno} 行 go 测试不存在（改名未同步名单）：{name}")
                continue
        key = (kind, file, name)
        if key in seen:
            errors.append(f"第 {lineno} 行与前面重复隔离：{name}")
            continue
        seen.add(key)
        entries.append(Flaky(kind, file, name, date, reason, lineno))
    return entries, errors


def _go_test_exists(name: str) -> bool:
    pattern = re.compile(rf"^func {re.escape(name)}\(", re.M)
    for path in (ROOT / "native").rglob("*_test.go"):
        if pattern.search(path.read_text(encoding="utf-8", errors="ignore")):
            return True
    return False


def validate() -> int:
    entries, errors = parse_flaky()
    today = datetime.date.today()
    for entry in entries:
        age = (today - entry.date).days
        if age > 30:
            print(
                f"::warning::flaky 隔离已 {age} 天未修（第 {entry.lineno} 行）："
                f"{entry.kind} {entry.name}"
            )
        if age < 0:
            errors.append(f"第 {entry.lineno} 行隔离日期在未来：{entry.date}")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"flaky 隔离名单校验通过（{len(entries)} 条，精确全名匹配）。")
    for entry in entries:
        print(f"  {entry.kind} {entry.file} {entry.name}（{entry.date}）")
    return 0


def exact_regex(names: list[str]) -> str:
    """只匹配完整测试名本身，不匹配含相同片段的其他测试。"""
    return "^(" + "|".join(re.escape(n) for n in names) + ")$"


def exclude_regex(names: list[str]) -> str:
    """匹配所有「不是名单内精确全名」的测试名。

    负向预查只在起始处做一次并锚定到结尾：逐字符预查的旧写法
    会把「任意前缀 + 名单名」也排除（误排），这里只有整串
    与名单名完全相等才被排除。
    """
    return "^(?!(" + "|".join(re.escape(n) for n in names) + ")$).*$"


def shard_files(shard: int, shards: int) -> list[str]:
    files = sorted(
        str(p.relative_to(ROOT)) for p in (ROOT / "test").glob("*_test.dart")
    )
    return [f for i, f in enumerate(files) if i % shards == shard]


def run_with_timeout(cmd: list[str], timeout: int, cwd: Path = ROOT) -> int:
    print("+ " + " ".join(cmd), flush=True)
    proc = subprocess.Popen(
        cmd,
        cwd=cwd,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors="replace",
        start_new_session=True,
    )
    tail: list[str] = []
    last_test_line = ""
    assert proc.stdout is not None
    try:
        # 逐行转发，挂死时日志里最后启动的测试就是嫌疑项；
        # communicate(timeout) 在超时前不输出任何东西，看不出挂在哪。
        import threading

        def pump() -> None:
            nonlocal last_test_line
            for line in proc.stdout:  # type: ignore[union-attr]
                print(line, end="", flush=True)
                tail.append(line.rstrip())
                del tail[:-200]
                if re.search(r"\+\d+.*: ", line) or "Test" in line:
                    last_test_line = line.rstrip()

        thread = threading.Thread(target=pump, daemon=True)
        thread.start()
        proc.wait(timeout=timeout)
        thread.join(timeout=5)
        return proc.returncode
    except subprocess.TimeoutExpired:
        print(
            f"::error::命令超时 {timeout}s 被终止（挂死兜底，非 job cancelled）："
            f"{' '.join(cmd[:3])}…",
            flush=True,
        )
        if last_test_line:
            print(f"最后输出的测试行（挂死嫌疑）：{last_test_line}", flush=True)
        print("--- 超时前最后 50 行 ---", flush=True)
        print("\n".join(tail[-50:]), flush=True)
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.wait()
        return 124


def run_flutter(args: argparse.Namespace) -> int:
    entries, errors = parse_flaky()
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    flutter_entries = [e for e in entries if e.kind == "flutter"]
    files = shard_files(args.shard, args.shards)
    if not files:
        print(f"分片 {args.shard}/{args.shards} 没有测试文件", file=sys.stderr)
        return 1
    cmd = [
        "flutter",
        "test",
        "--timeout=90s",
        "--reporter=expanded",
        "--dart-define=DISABLE_REMOTE_IMAGES=true",
    ]
    if args.mode == "only-hongguo":
        cmd.append("--dart-define=ONLY_HONGGUO=true")
    if args.mode == "isolated":
        names = [e.name for e in flutter_entries if e.file in files]
        if not names:
            print(f"分片 {args.shard} 无隔离测试，跳过。")
            return 0
        cmd += ["--name", exact_regex(names)]
        print(f"隔离测试（精确匹配，不阻塞）：{names}")
    else:
        names = [e.name for e in flutter_entries]
        if names:
            cmd += ["--name", exclude_regex(names)]
            print(f"主集排除隔离测试（精确全名）：{names}")
    cmd += files
    print(f"分片 {args.shard + 1}/{args.shards}，{len(files)} 个测试文件：{files}")
    return run_with_timeout(cmd, args.timeout_seconds)


def run_go(args: argparse.Namespace) -> int:
    entries, errors = parse_flaky()
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    names = [e.name for e in entries if e.kind == "go"]
    # -timeout 让挂死包 panic 打栈并报包名，先于 step 超时，
    # 不出现整步 cancelled 看不出哪个包挂。
    cmd = ["go", "test", "-race", f"-timeout={args.timeout_seconds}s"]
    if args.mode == "isolated":
        if not names:
            print("隔离名单无 go 测试，跳过。")
            return 0
        cmd += ["-run", exact_regex(names), "-count=1"]
    elif names:
        cmd += ["-skip", exact_regex(names)]
    cmd.append("./...")
    return run_with_timeout(
        cmd, args.timeout_seconds + 60, cwd=ROOT / "native"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("validate")
    p = sub.add_parser("shard-files")
    p.add_argument("--shard", type=int, required=True)
    p.add_argument("--shards", type=int, required=True)
    p = sub.add_parser("run-flutter")
    p.add_argument("--shard", type=int, required=True)
    p.add_argument("--shards", type=int, required=True)
    p.add_argument(
        "--mode", choices=["main", "only-hongguo", "isolated"], required=True
    )
    p.add_argument("--timeout-seconds", type=int, default=480)
    p = sub.add_parser("run-go")
    p.add_argument("--mode", choices=["main", "isolated"], required=True)
    p.add_argument("--timeout-seconds", type=int, default=360)
    args = parser.parse_args()
    if args.command == "validate":
        return validate()
    if args.command == "shard-files":
        print("\n".join(shard_files(args.shard, args.shards)))
        return 0
    if args.command == "run-flutter":
        return run_flutter(args)
    return run_go(args)


if __name__ == "__main__":
    sys.exit(main())
