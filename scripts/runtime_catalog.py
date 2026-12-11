#!/usr/bin/env python3
"""生成运行时模块 catalog.json（照 FongMi schema 1 形态）。

用法（单个模块）：
  python3 scripts/runtime_catalog.py --module js \
      --apk build/runtime-js/outputs/apk/release/runtime-js-release.apk \
      --version-code 100 --version-name 1.0.0 \
      --base-url https://github.com/jiaguoliang2022/guoapp/releases/download/runtime \
      --out catalog.json

用法（两个模块合并一份 catalog，python 多 ABI 多 --apk）：
  python3 scripts/runtime_catalog.py \
      --entry python:100:1.0.0:path/to/python-arm64.apk \
      --entry python:100:1.0.0:path/to/python-v7a.apk \
      --entry js:100:1.0.0:path/to/runtime-js.apk \
      --base-url ... --out catalog.json --copy-to runtime-dist

APK 文件名规范：runtime-<id>-<versionName>.apk（universal 包不带 ABI 后缀；
带 .so 的 python 按 runtime-python-<versionName>-<abi>.apk 出多 artifact，
ABI 从 APK 文件名尾部识别 arm64-v8a/armeabi-v7a/x86_64）。
catalog 是通用格式（照 FongMi schema 1）：任意宿主按
id/packageName/compatibilityId/ABI/minSdk 选包、校验 sha256 后安装。
脚本只算 size/sha256 并组清单，不签名、不上传。
"""
import argparse
import hashlib
import json
import pathlib
import shutil
import sys

MODULES = {
    "python": {
        "packageName": "com.jiaguoliang.candy.runtime.python",
        "compatibilityId": "candy-python-spider-v1",
        # 带 .so 按 ABI 出包，artifact abi 从文件名尾部识别。
        "abi": None,
        "minSdk": 24,
    },
    "js": {
        "packageName": "com.jiaguoliang.candy.runtime.js",
        "compatibilityId": "candy-js-spider-v1",
        "abi": "universal",
        "minSdk": 24,
    },
    "jar": {
        "packageName": "com.jiaguoliang.candy.runtime.jar",
        "compatibilityId": "candy-jar-spider-v1",
        # 纯 Java/dex、无 native 库，universal 单包通吃所有 ABI。
        "abi": "universal",
        "minSdk": 24,
    },
}

KNOWN_ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64")

# GitHub 加速前缀（前缀 + 完整原始地址）：国内/电视盒子直连 GitHub
# 常超时，catalog 每个 artifact 自带 mirrors，宿主逐个试、失败换源、
# 直连兜底。顺序即尝试顺序，与宿主 RuntimeModuleManager.MIRROR_PREFIXES
# 及 Dart runtimeMirrorPrefixes 同表（实测速度排序，gh-proxy.com 偏慢靠后）。
MIRROR_PREFIXES = (
    "https://ghproxy.imciel.com/",
    "https://gh-proxy.org/",
    "https://gh.nny.de5.net/",
    "https://gh.llkk.cc/",
    "https://edgeone.gh-proxy.org/",
    "https://ghfast.top/",
    "https://gh-proxy.com/",
)
# python 模块用 productFlavors 按 ABI 出包，产物名带 flavor 名。
FLAVOR_ABIS = {"arm64V8a": "arm64-v8a", "armeabiV7a": "armeabi-v7a", "x86_64": "x86_64"}


def artifact_for(module_id, version_name, apk_path, base_url):
    """算一个 APK 的 artifact 与规范文件名。"""
    apk = pathlib.Path(apk_path)
    if not apk.is_file():
        raise SystemExit(f"APK 不存在：{apk}")
    spec = MODULES[module_id]
    abi = spec["abi"]
    if abi is None:
        abi = next((a for a in KNOWN_ABIS if a in apk.name), None) or next(
            (v for k, v in FLAVOR_ABIS.items() if k in apk.name), None
        )
        if abi is None:
            raise SystemExit(
                f"{module_id} 模块 APK 文件名须带 ABI（{'/'.join(KNOWN_ABIS)}）：{apk.name}"
            )
        file_name = f"runtime-{module_id}-{version_name}-{abi}.apk"
    else:
        file_name = f"runtime-{module_id}-{version_name}.apk"
    digest = hashlib.sha256(apk.read_bytes()).hexdigest()
    url = f"{base_url.rstrip('/')}/{file_name}"
    artifact = {
        "abi": abi,
        "minSdk": spec["minSdk"],
        "size": apk.stat().st_size,
        "sha256": digest,
        "url": url,
    }
    # 只有 GitHub 地址才派生加速 mirrors；自建/内网 base-url 不加。
    host = base_url.split("://", 1)[-1].split("/", 1)[0].lower()
    if host == "github.com" or host.endswith(".github.com") or host.endswith(
        "githubusercontent.com"
    ):
        artifact["mirrors"] = [prefix + url for prefix in MIRROR_PREFIXES]
    return artifact, file_name, apk


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--module", default="python", choices=sorted(MODULES))
    parser.add_argument("--apk")
    parser.add_argument("--version-code", type=int)
    parser.add_argument("--version-name")
    parser.add_argument(
        "--entry",
        action="append",
        default=[],
        metavar="ID:VERSION_CODE:VERSION_NAME:APK",
        help="合并模式：可重复，同一 id 多条为多 ABI artifact",
    )
    parser.add_argument("--base-url", required=True)
    parser.add_argument("--out", default="catalog.json")
    parser.add_argument(
        "--copy-to",
        help="把 APK 按规范名复制到该目录（发布时与 catalog 一起上传）",
    )
    args = parser.parse_args()

    entries = []
    if args.entry:
        for raw in args.entry:
            parts = raw.split(":", 3)
            if len(parts) != 4 or parts[0] not in MODULES:
                raise SystemExit(f"--entry 形态应为 id:versionCode:versionName:apk：{raw}")
            entries.append((parts[0], int(parts[1]), parts[2], parts[3]))
    else:
        if not (args.apk and args.version_code and args.version_name):
            parser.error("单模块模式须给 --apk/--version-code/--version-name")
        entries.append(
            (args.module, args.version_code, args.version_name, args.apk)
        )

    modules = {}
    copies = []
    for module_id, version_code, version_name, apk_path in entries:
        artifact, file_name, apk = artifact_for(
            module_id, version_name, apk_path, args.base_url
        )
        module = modules.setdefault(
            module_id,
            {
                "id": module_id,
                "packageName": MODULES[module_id]["packageName"],
                "compatibilityId": MODULES[module_id]["compatibilityId"],
                "versionCode": version_code,
                "versionName": version_name,
                "artifacts": [],
            },
        )
        if (module["versionCode"], module["versionName"]) != (
            version_code,
            version_name,
        ):
            raise SystemExit(f"{module_id} 多条 entry 版本不一致")
        module["artifacts"].append(artifact)
        copies.append((apk, file_name))
        print(f"{file_name} size={artifact['size']} sha256={artifact['sha256']}")

    # 模块顺序固定 python/js/jar，清单 diff 稳定。
    order = [m for m in ("python", "js", "jar") if m in modules]
    catalog = {"schema": 1, "modules": [modules[m] for m in order]}
    pathlib.Path(args.out).write_text(
        json.dumps(catalog, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    if args.copy_to:
        target_dir = pathlib.Path(args.copy_to)
        target_dir.mkdir(parents=True, exist_ok=True)
        for apk, file_name in copies:
            shutil.copyfile(apk, target_dir / file_name)
    print(f"{args.out}: {len(order)} 个模块")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
