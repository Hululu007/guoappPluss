#!/usr/bin/env python3
"""生成 PC 内置离线 Python 运行时包 python-runtime/。

机制参考 webhtv-pc 的离线包思路（学机制不用其代码）：随包带
独立解释器 + 预装依赖，App 运行时不联网、不依赖系统 Python。

来源：python-build-standalone（astral-sh）install_only_stripped 构建（已去调试符号），
版本/校验和固定在下方，升级时同步改。依赖与安卓 Chaquopy
pip 清单对齐：requests/beautifulsoup4/pycryptodome/pyquery/
json5（pyquery 连带 lxml/cssselect）。

产物：
  <out>/python-runtime/
    python.exe | bin/python3 ...   解释器与标准库
    lib/.../site-packages          预装依赖
    host/desktop_host.py           子进程宿主
    host/spider_runner.py          与安卓共享同一份
    host/base/spider.py            与安卓共享同一份
    host/jsonpath.py
    runtime-manifest.json          版本/平台/依赖清单

用法：
  python3 scripts/build_python_runtime.py --platform windows-x64 --out dist
  python3 scripts/build_python_runtime.py --platform macos-arm64 --out dist
  python3 scripts/build_python_runtime.py --platform linux-x64 --out dist
  # 仅组装 host 源码 + 用当前解释器装依赖（本地验证）：
  python3 scripts/build_python_runtime.py --platform host-only --out /tmp/rt

打包脚本把 <out>/python-runtime 放到 App 可执行文件旁
（macOS 放 .app/Contents/Resources/），Dart 侧
lib/python_spider_host.dart 按此定位。
"""

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tarfile
import urllib.request

# python-build-standalone 固定版本（升级时同步更新 PBS_SHA256，
# 从其 GitHub release 的 SHA256SUMS 取值；下载后强制比对）。
PBS_RELEASE = "20251202"
PBS_PYTHON = "3.12.12"
PBS_SHA256 = {
    "windows-x64": "e9a580c6b351dc2dcd01637fbf5ea3a2a0822d3e640104ae09f62f132f744a32",
    "macos-arm64": "8a6b1f121f6a1d1f00f449eeed048a96a052d75c901737403026976c6561f60a",
    "macos-x64": "5713cad240056294d1c0307b501889d9eebd63ff4afde990ca88b05c276c1056",
    "linux-x64": "0c4fea94c5ab7d0c3cc34fced0449310c01cb063de6018413984bf7283afe479",
    "linux-arm64": "b4a9e20da633166c48f44ce0215702aea33cb4f78b7246611a7ddd2191f06199",
}
PLATFORMS = {
    "windows-x64": "x86_64-pc-windows-msvc",
    "macos-arm64": "aarch64-apple-darwin",
    "macos-x64": "x86_64-apple-darwin",
    "linux-x64": "x86_64-unknown-linux-gnu",
    "linux-arm64": "aarch64-unknown-linux-gnu",
}
# 与 android/app/build.gradle.kts chaquopy pip 清单对齐，改一处同步另一处。
DEPENDENCIES = [
    "requests",
    "beautifulsoup4",
    "pycryptodome",
    "pyquery",
    "json5",
]

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHARED = os.path.join(REPO, "android", "shared", "python-spider")


def download(url, dest):
    print("download", url)
    request = urllib.request.Request(url, headers={"User-Agent": "candy-build"})
    with urllib.request.urlopen(request) as response, open(dest, "wb") as out:
        shutil.copyfileobj(response, out)


def copy_host(runtime_dir):
    host_dir = os.path.join(runtime_dir, "host")
    os.makedirs(os.path.join(host_dir, "base"), exist_ok=True)
    for name in ("desktop_host.py", "spider_runner.py", "jsonpath.py"):
        shutil.copy2(os.path.join(SHARED, name), os.path.join(host_dir, name))
    shutil.copy2(
        os.path.join(SHARED, "base", "spider.py"),
        os.path.join(host_dir, "base", "spider.py"),
    )
    init = os.path.join(host_dir, "base", "__init__.py")
    if not os.path.exists(init):
        open(init, "w").close()


def interpreter_in(runtime_dir):
    for candidate in (
        os.path.join(runtime_dir, "python.exe"),
        os.path.join(runtime_dir, "bin", "python3"),
        os.path.join(runtime_dir, "python3"),
    ):
        if os.path.exists(candidate):
            return candidate
    return None


def install_dependencies(python_exe):
    subprocess.run(
        [python_exe, "-m", "pip", "install", "--no-cache-dir",
         "--disable-pip-version-check", *DEPENDENCIES],
        check=True,
    )


def slim(runtime_dir):
    """瘦身：删头文件、测试套件、tk/idle 等爬虫用不到的大块，
    stripped 包约 140MB -> 约 90MB。保留 ssl/sqlite/ctypes 等标准库扩展。"""
    import glob
    patterns = [
        "include", "share",
        "lib/python*/test", "lib/python*/idlelib", "lib/python*/tkinter",
        "lib/python*/turtledemo", "lib/python*/ensurepip",
        "lib/python*/site-packages/pip", "lib/python*/site-packages/setuptools",
        "lib/python*/site-packages/lxml/tests",
        "lib/python*/site-packages/Crypto/SelfTest",
    ]
    for pattern in patterns:
        for path in glob.glob(os.path.join(runtime_dir, pattern)):
            shutil.rmtree(path, ignore_errors=True)
    for pattern in ("lib/libtk*", "lib/libtcl*", "lib/tcl*", "lib/tk*",
                    "lib/itcl*", "lib/thread*"):
        for path in glob.glob(os.path.join(runtime_dir, pattern)):
            if os.path.isdir(path):
                shutil.rmtree(path, ignore_errors=True)
            else:
                os.remove(path)
    for root, dirs, _ in os.walk(runtime_dir):
        if "__pycache__" in dirs:
            shutil.rmtree(os.path.join(root, "__pycache__"), ignore_errors=True)
            dirs.remove("__pycache__")


def build(platform, out_dir, keep_archive=False):
    runtime_dir = os.path.join(out_dir, "python-runtime")
    if os.path.exists(runtime_dir):
        shutil.rmtree(runtime_dir)
    os.makedirs(runtime_dir)

    if platform == "host-only":
        # 本地验证：不带解释器，host 源码 + 当前解释器装依赖到
        # runtime_dir/site-packages，Dart 侧走 CANDY_PYTHON_HOST。
        copy_host(runtime_dir)
        target = os.path.join(runtime_dir, "site-packages")
        subprocess.run(
            [sys.executable, "-m", "pip", "install", "--no-cache-dir",
             "--target", target, *DEPENDENCIES],
            check=True,
        )
    else:
        triple = PLATFORMS[platform]
        archive_name = (
            f"cpython-{PBS_PYTHON}+{PBS_RELEASE}-{triple}-install_only_stripped.tar.gz"
        )
        url = (
            "https://github.com/astral-sh/python-build-standalone/releases/"
            f"download/{PBS_RELEASE}/{archive_name}"
        )
        archive = os.path.join(out_dir, archive_name)
        if not os.path.exists(archive):
            download(url, archive)
        with open(archive, "rb") as fh:
            digest = hashlib.file_digest(fh, "sha256").hexdigest()
        expected = PBS_SHA256[platform]
        if digest != expected:
            raise SystemExit(
                f"sha256 不符，拒绝解包：{archive_name} 期望 {expected} 实际 {digest}"
            )
        print("sha256 ok", digest)
        with tarfile.open(archive) as tar:
            for member in tar.getmembers():
                # 只接受包内顶层 python/ 下的成员，剥掉一层；
                # filter='data' 拒绝绝对路径/.. 与危险链接。
                if not member.name.startswith("python/"):
                    continue
                member.name = member.name[len("python/"):]
                if not member.name:
                    continue
                tar.extract(member, runtime_dir, filter="data")
        if not keep_archive:
            os.remove(archive)
        copy_host(runtime_dir)
        python_exe = interpreter_in(runtime_dir)
        if python_exe is None:
            raise SystemExit(f"解包后未找到解释器：{runtime_dir}")
        # 交叉平台包在构建机上跑不了目标解释器时，依赖需在对应
        # 平台 CI 上装（workflow 分平台构建即满足）；同平台直接装。
        try:
            install_dependencies(python_exe)
        except (OSError, subprocess.CalledProcessError) as exc:
            raise SystemExit(
                f"依赖安装失败（{exc}）：请在 {platform} 构建机上运行本脚本"
            )

    slim(runtime_dir)
    manifest = {
        "python": PBS_PYTHON if platform != "host-only" else sys.version.split()[0],
        "platform": platform,
        "dependencies": DEPENDENCIES,
        "host": "host/desktop_host.py",
    }
    with open(os.path.join(runtime_dir, "runtime-manifest.json"), "w") as fh:
        json.dump(manifest, fh, ensure_ascii=False, indent=2)
    print("done", runtime_dir)
    return runtime_dir


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--platform", required=True,
                        choices=[*PLATFORMS, "host-only"])
    parser.add_argument("--out", required=True)
    parser.add_argument("--keep-archive", action="store_true")
    args = parser.parse_args()
    os.makedirs(args.out, exist_ok=True)
    build(args.platform, args.out, keep_archive=args.keep_archive)


if __name__ == "__main__":
    main()
