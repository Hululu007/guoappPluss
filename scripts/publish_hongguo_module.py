#!/usr/bin/env python3
"""把内置红果模块发布到 docs/v1/modules/hongguo/，供应用自动热更新。

打包 bundled-modules/hongguo（已含真1080本地补丁），生成
latest.json（format/apis 结构与 native/core/module_cloud_update.go 一致，
sha256 校验，无签名时应用只信任本仓库官方源）。
sync_hongguo_module.py 同步新版后会自动调用本脚本；也可手动运行。
"""
from __future__ import annotations

import hashlib
import json
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "bundled-modules" / "hongguo"
TARGET = ROOT / "docs" / "v1" / "modules" / "hongguo"


def publish() -> str:
    manifest = json.loads((SOURCE / "manifest.json").read_text(encoding="utf-8"))
    version = str(manifest["version"])
    api = str(manifest.get("api", 1))
    TARGET.mkdir(parents=True, exist_ok=True)
    package_name = f"hongguo-{version}.zip"
    package = TARGET / package_name
    # 固定时间戳保证同内容同哈希，避免无谓变更。
    with zipfile.ZipFile(package, "w", zipfile.ZIP_DEFLATED) as archive:
        for name in ("manifest.json", "main.js"):
            info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, (SOURCE / name).read_bytes())
    digest = hashlib.sha256(package.read_bytes()).hexdigest()
    latest = {
        "format": 1,
        "apis": {api: {"version": version, "sha256": digest, "path": package_name}},
    }
    (TARGET / "latest.json").write_text(
        json.dumps(latest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    # 清理旧版本包，只保留当前版。
    for old in TARGET.glob("hongguo-*.zip"):
        if old.name != package_name:
            old.unlink()
    print(f"已发布红果模块 {version} -> {TARGET} (sha256 {digest[:16]}…)")
    return version


if __name__ == "__main__":
    publish()
