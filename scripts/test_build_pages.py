"""build_pages 历史表 prerelease 过滤单测：python3 -m unittest scripts.test_build_pages"""

import unittest

from scripts.build_pages import (
    PAGE_GATE_MARKER,
    _aes256_encrypt_block,
    _aes256_round_keys,
    encrypt_page,
    is_prerelease,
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
