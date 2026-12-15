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


class _FakeInstance:
    def __init__(self, name):
        self.name = name
        self.destroyed = False

    def destroy(self):
        self.destroyed = True


class InstanceLruTest(unittest.TestCase):
    def setUp(self):
        self._saved_instances = spider_runner._instances
        self._saved_locks = spider_runner._locks
        self._saved_max = spider_runner._MAX_INSTANCES
        spider_runner._instances = spider_runner.OrderedDict()
        spider_runner._locks = {}
        spider_runner._MAX_INSTANCES = 2

    def tearDown(self):
        spider_runner._instances = self._saved_instances
        spider_runner._locks = self._saved_locks
        spider_runner._MAX_INSTANCES = self._saved_max

    def _add(self, key):
        instance = _FakeInstance(key)
        spider_runner._instances[key] = instance
        spider_runner._locks[key] = threading.Lock()
        return instance

    def test_evicts_oldest_idle_and_destroys(self):
        oldest = self._add("a")
        self._add("b")
        keep = self._add("c")
        with spider_runner._guard:
            evicted = spider_runner._collect_evicted_locked(keep="c")
        self.assertEqual([item.name for item, _ in evicted], ["a"])
        self.assertNotIn("a", spider_runner._instances)
        self.assertIn("c", spider_runner._instances)
        # 锁条目保留：并发 call 与 destroy 靠同一把锁串行。
        self.assertIn("a", spider_runner._locks)
        spider_runner._destroy_evicted(evicted)
        self.assertTrue(oldest.destroyed)
        self.assertFalse(keep.destroyed)
        self.assertFalse(spider_runner._locks["a"].locked())

    def test_busy_instance_is_skipped_not_killed(self):
        self._add("a")
        self._add("b")
        self._add("c")
        spider_runner._locks["a"].acquire()
        try:
            with spider_runner._guard:
                evicted = spider_runner._collect_evicted_locked(keep="c")
            # a 在途跳过，淘汰次旧的 b；在途调用不被杀。
            self.assertEqual([item.name for item, _ in evicted], ["b"])
            self.assertIn("a", spider_runner._instances)
        finally:
            spider_runner._locks["a"].release()
            spider_runner._destroy_evicted(evicted)


class ProxyConcurrencyTest(unittest.TestCase):
    def test_proxy_concurrency_capped_with_503(self):
        import urllib.error
        import urllib.request

        from base.spider import Spider

        entered = []
        release = threading.Event()

        class BlockingSpider(Spider):
            _PROXY_MAX_CONCURRENT = 2
            _PROXY_WAIT_SECONDS = 0.3

            def proxy(self, params):
                entered.append(1)
                release.wait(5)
                return [200, "text/plain", b"ok"]

        spider = BlockingSpider()
        url = spider.getProxyUrl({"do": "py"})
        results = []

        def fetch():
            try:
                with urllib.request.urlopen(url, timeout=5) as response:
                    results.append(response.status)
            except urllib.error.HTTPError as error:
                results.append(error.code)
            except Exception:
                results.append(0)

        threads = [threading.Thread(target=fetch) for _ in range(4)]
        try:
            for thread in threads:
                thread.start()
            # 等两个在途 + 两个等满 503 落定，再放行在途请求。
            deadline = time.monotonic() + 4
            while len(results) < 2 and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertEqual(len(entered), 2)
            release.set()
            for thread in threads:
                thread.join(5)
        finally:
            release.set()
            spider.destroy()
        self.assertEqual(sorted(results), [200, 200, 503, 503])
