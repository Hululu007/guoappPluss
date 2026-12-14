"""本地 py 脚本编码兜底：UTF-16/GBK 无 cookie 也能校验与加载。"""

import os
import tempfile
import unittest

import spider_runner

SOURCE = (
    "from base.spider import Spider as BaseSpider\n"
    "\n"
    "class Spider(BaseSpider):\n"
    "    def homeContent(self, filter):\n"
    "        return {'class': [{'type_id': 'movie', 'type_name': '中文站'}]}\n"
)


class EncodingTest(unittest.TestCase):
    def _write(self, data):
        handle = tempfile.NamedTemporaryFile(
            "wb", suffix=".py", delete=False)
        handle.write(data)
        handle.close()
        self.addCleanup(os.unlink, handle.name)
        return handle.name

    def test_legacy_encodings_validate_and_load(self):
        variants = {
            "utf8": SOURCE.encode("utf-8"),
            "utf8-bom": b"\xef\xbb\xbf" + SOURCE.encode("utf-8"),
            "utf16": SOURCE.encode("utf-16"),
            "utf16le-nobom": SOURCE.encode("utf-16-le"),
            "utf16be-nobom": SOURCE.encode("utf-16-be"),
            "gbk": SOURCE.encode("gbk"),
            "gbk-cookie": ("# coding: gbk\n" + SOURCE).encode("gbk"),
        }
        for name, data in variants.items():
            with self.subTest(name=name):
                path = self._write(data)
                self.assertTrue(spider_runner.validate(path))
                clazz = spider_runner._load_class(path)
                result = clazz().homeContent(False)
                self.assertEqual(
                    result["class"][0]["type_name"], "中文站")

    def test_real_syntax_error_not_masked(self):
        path = self._write("class Spider(:\n".encode("utf-8"))
        with self.assertRaises(spider_runner.SpiderError):
            spider_runner.validate(path)


if __name__ == "__main__":
    unittest.main()
