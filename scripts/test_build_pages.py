"""build_pages 单测（prerelease 过滤 / 只推电视版 / 密码门）：
python3 -m unittest scripts.test_build_pages
"""

import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from scripts import build_pages
from scripts.build_pages import (
    PAGE_GATE_MARKER,
    _aes256_encrypt_block,
    _aes256_round_keys,
    encrypt_page,
    is_prerelease,
    latest_phone_release,
    latest_tv_release,
    render_download,
    render_hero,
    render_history,
)


def _release(tag, name, prerelease=False):
    return {
        "tag_name": tag,
        "name": name,
        "prerelease": prerelease,
        "body": "更新内容\n- 修了点东西\n",
        "published_at": "2026-12-15T00:00:00Z",
        "html_url": f"https://example.com/{tag}",
        "assets": [
            {
                "name": "guoapp-2.5.59-arm64-v8a.apk",
                "size": 100 * 1024 * 1024,
                "browser_download_url": "https://example.com/a.apk",
            }
        ],
    }


class PrereleaseFilterTest(unittest.TestCase):
    def test_is_prerelease(self):
        self.assertTrue(is_prerelease(_release("app-pre-release", "每夜测试版", True)))
        # 标记漏设时 tag 也能认出滚动测试版。
        self.assertTrue(is_prerelease(_release("app-pre-release", "每夜测试版")))
        self.assertTrue(is_prerelease(_release("app-v2.5.59", "糖果 2.5.59", True)))
        self.assertFalse(is_prerelease(_release("app-v2.5.59", "糖果 2.5.59")))

    def test_history_excludes_prerelease(self):
        html = render_history(
            [
                _release("app-pre-release", "小果影视 2.5.60 每夜测试版", True),
                _release("app-v2.5.59", "糖果 2.5.59"),
            ]
        )
        self.assertIn("2.5.59", html)
        self.assertNotIn("2.5.60", html)
        self.assertNotIn("app-pre-release", html)


def _asset(name):
    return {
        "name": name,
        "size": 100 * 1024 * 1024,
        "browser_download_url": f"https://example.com/dl/{name}",
        "digest": "sha256:" + "a" * 64,
    }


def _full_release(version, build):
    """全端正式版：手机 3 + 电视 2 + 桌面/iOS。"""
    names = [
        f"guoapp-{version}-arm64-v8a.apk",
        f"guoapp-{version}-armeabi-v7a.apk",
        f"guoapp-{version}-x86_64.apk",
        f"guoapp-tv-{version}-arm64-v8a.apk",
        f"guoapp-tv-{version}-armeabi-v7a.apk",
        f"guoapp-{version}-windows-x64-setup.exe",
        f"guoapp-{version}-windows-x64.zip",
        f"guoapp-{version}-macos-universal.dmg",
        f"guoapp-{version}-linux-x86_64.AppImage",
        f"guoapp-{version}-ios-unsigned.ipa",
    ]
    return {
        "tag_name": f"app-v{version}-{build}",
        "name": f"糖果 {version}",
        "prerelease": False,
        "body": (
            f"更新内容\n\n- 全端更新 {version}\n\n"
            f"版本 {version}+{build}。\n"
            f"Android 签名证书 SHA-256：{'b' * 64}\n"
        ),
        "published_at": "2026-12-18T00:00:00Z",
        "html_url": f"https://example.com/releases/{version}",
        "assets": [_asset(name) for name in names],
    }


def _tv_only_release(version, build):
    """只推电视版：只有 guoapp-tv arm64 + armeabi 两个包。"""
    release = _full_release(version, build)
    release["assets"] = [
        _asset(f"guoapp-tv-{version}-arm64-v8a.apk"),
        _asset(f"guoapp-tv-{version}-armeabi-v7a.apk"),
    ]
    release["body"] = (
        f"更新内容\n\n- 电视焦点修复 {version}\n\n"
        f"版本 {version}+{build}。本次仅发布电视版。\n"
    )
    release["published_at"] = "2026-12-19T00:00:00Z"
    return release


class TvOnlyReleaseTest(unittest.TestCase):
    """只推电视版后：基准/清单保持含手机包的上一正式版，
    电视卡取 TV-only 新版并标版本，历史表保留 TV-only 行。"""

    def setUp(self):
        self.full = _full_release("2.5.85", 279)
        self.tv_only = _tv_only_release("2.5.86", 280)
        # releases() 输出口径：正式版按版本降序，TV-only 在最前。
        self.items = [self.tv_only, self.full]

    def test_baseline_skips_tv_only(self):
        self.assertIs(latest_phone_release(self.items), self.full)
        self.assertIs(latest_tv_release(self.items), self.tv_only)

    def test_no_tv_only_baseline_unchanged(self):
        items = [self.full]
        self.assertIs(latest_phone_release(items), self.full)
        self.assertIs(latest_tv_release(items), self.full)

    def test_prerelease_never_baseline(self):
        pre = _full_release("2.5.87", 281)
        pre["prerelease"] = True
        self.assertIs(latest_phone_release([pre, self.full]), self.full)
        self.assertIs(latest_tv_release([pre, self.full]), self.full)

    def test_download_tv_cards_from_tv_only(self):
        html = render_download(self.full, self.tv_only)
        # 电视卡是新版电视包并标明版本；旧版电视包不再出现。
        self.assertIn("guoapp-tv-2.5.86-arm64-v8a.apk", html)
        self.assertIn("guoapp-tv-2.5.86-armeabi-v7a.apk", html)
        self.assertNotIn("guoapp-tv-2.5.85", html)
        self.assertIn("2.5.86 电视版", html)
        self.assertIn("本次仅电视版", html)
        # 手机/桌面保持基准版。
        self.assertIn("guoapp-2.5.85-arm64-v8a.apk", html)
        self.assertIn("guoapp-2.5.85-windows-x64-setup.exe", html)
        self.assertNotIn("guoapp-2.5.86-arm64-v8a.apk", html)

    def test_download_without_tv_only_unchanged(self):
        html = render_download(self.full, self.full)
        self.assertIn("guoapp-tv-2.5.85-arm64-v8a.apk", html)
        self.assertNotIn("本次仅电视版", html)
        self.assertIn("安卓电视 / 盒子 · 加速下载", html)

    def test_download_tv_older_than_baseline_wording(self):
        # 基准是更新的仅手机版时电视卡取最近电视包（版本较旧），
        # 如实标注，不说成「本次仅电视版」新版。
        mobile_only = _full_release("2.5.87", 281)
        mobile_only["assets"] = [
            a for a in mobile_only["assets"] if not a["name"].startswith("guoapp-tv-")
        ]
        html = render_download(mobile_only, self.tv_only)
        self.assertIn("guoapp-tv-2.5.86-arm64-v8a.apk", html)
        self.assertIn("电视版为 2.5.86", html)
        self.assertNotIn("本次仅电视版", html)

    def test_hero_tv_url_and_version_from_tv_only(self):
        html = render_hero(self.full, self.tv_only)
        self.assertIn("guoapp-tv-2.5.86-arm64-v8a.apk", html)
        self.assertIn("电视版 <strong>2.5.86</strong>", html)
        # 主版本仍是基准版，手机包不变。
        self.assertIn("糖果 2.5.85", html)
        self.assertIn("guoapp-2.5.85-arm64-v8a.apk", html)

    def test_history_shows_tv_only_row(self):
        html = render_history(self.items)
        self.assertIn("2.5.86 · 电视版", html)
        self.assertIn("电视焦点修复 2.5.86", html)
        self.assertIn("电视版加速下载", html)
        self.assertIn("guoapp-tv-2.5.86-arm64-v8a.apk", html)
        self.assertIn("guoapp-tv-2.5.86-armeabi-v7a.apk", html)
        # 全端版行照旧给手机包链接。
        self.assertIn("2.5.85", html)
        self.assertIn("guoapp-2.5.85-arm64-v8a.apk", html)

    def _run_main(self, items):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        out = Path(tmp.name)
        env = {k: v for k, v in os.environ.items() if k != "DOWNLOAD_PAGE_PASSWORD"}
        with (
            mock.patch.object(build_pages, "OUT", out),
            mock.patch.object(build_pages, "releases", lambda: items),
            mock.patch.dict(os.environ, env, clear=True),
        ):
            build_pages.main()
        return out

    def test_main_manifest_stays_on_phone_baseline(self):
        out = self._run_main(self.items)
        manifest = json.loads((out / "update.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest, json.loads((out / "v1" / "latest").read_text(encoding="utf-8")))
        # 清单版本/手机包/资产表全部是基准版，不指向 TV-only 版，
        # 手机端不会构造不存在的 2.5.86 手机包。
        self.assertEqual(manifest["version"], "2.5.85+279")
        self.assertIn("guoapp-2.5.85-arm64-v8a.apk", manifest["downloadUrl"])
        self.assertTrue(all("2.5.86" not in name for name in manifest["assets"]))
        self.assertIn("guoapp-tv-2.5.85-arm64-v8a.apk", manifest["assets"])
        # 下载页电视卡与历史表能拿到 TV-only 新版。
        page = (out / "index.html").read_text(encoding="utf-8")
        self.assertIn("guoapp-tv-2.5.86-arm64-v8a.apk", page)
        self.assertIn("2.5.86 · 电视版", page)
        self.assertIn("guoapp-2.5.85-arm64-v8a.apk", page)

    def test_main_without_tv_only_unchanged(self):
        out = self._run_main([self.full])
        manifest = json.loads((out / "update.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["version"], "2.5.85+279")
        page = (out / "index.html").read_text(encoding="utf-8")
        self.assertIn("guoapp-tv-2.5.85-arm64-v8a.apk", page)
        self.assertNotIn("本次仅电视版", page)

    def test_main_only_tv_releases_fails_loudly(self):
        # 没有任何含手机包的正式版时宁可报错，也不生成指向
        # TV-only 版的坏清单。
        with self.assertRaises(SystemExit):
            self._run_main([self.tv_only])


class PageGateTest(unittest.TestCase):
    def test_aes256_known_vector(self):
        # FIPS-197 附录 C.3 的 AES-256 向量，防自实现 AES 写错。
        key = bytes(range(32))
        block = bytes.fromhex("00112233445566778899aabbccddeeff")
        self.assertEqual(
            _aes256_encrypt_block(_aes256_round_keys(key), block).hex(),
            "8ea2b7ca516745bfeafc49904b496089",
        )

    def test_gate_hides_plaintext(self):
        gate = encrypt_page(
            "<html>https://example.com/secret.apk</html>", "pw-for-test"
        )
        self.assertIn(PAGE_GATE_MARKER, gate)
        self.assertNotIn("example.com", gate)
        self.assertNotIn("secret.apk", gate)
        # 每次盐和计数器都随机，同一页面两次加密密文不同。
        self.assertNotEqual(gate, encrypt_page("<html>x</html>", "pw-for-test"))


if __name__ == "__main__":
    unittest.main()
