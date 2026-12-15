"""爬虫执行隔离：锁等待有上限，坏脚本挂死不连坐等待者。"""

import threading
import time
import unittest

import spider_runner


class LockWaitTest(unittest.TestCase):
    def setUp(self):
        self._saved = spider_runner._LOCK_WAIT_SECONDS
        spider_runner._LOCK_WAIT_SECONDS = 0.2

    def tearDown(self):
        spider_runner._LOCK_WAIT_SECONDS = self._saved

    def test_acquire_free_lock(self):
        lock = threading.Lock()
        with spider_runner._acquire(lock, "执行"):
            self.assertTrue(lock.locked())
        self.assertFalse(lock.locked())

    def test_acquire_held_lock_times_out(self):
        lock = threading.Lock()
        lock.acquire()
        started = time.monotonic()
        with self.assertRaises(spider_runner.SpiderError) as caught:
            with spider_runner._acquire(lock, "执行"):
                pass
        self.assertIn("等待超时", str(caught.exception))
        self.assertLess(time.monotonic() - started, 2.0)
        lock.release()
        # 释放后可正常获取，不留坏状态。
        with spider_runner._acquire(lock, "执行"):
            pass


if __name__ == "__main__":
    unittest.main()
