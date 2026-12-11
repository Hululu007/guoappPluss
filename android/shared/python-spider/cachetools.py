"""cachetools 常用子集垫片（TTLCache/LRUCache/cached）。

社区 .py 爬虫偶有 `from cachetools import TTLCache, cached`，
Chaquopy/PC 离线包不带该包；这里给够用的 dict 子类实现，
过期/淘汰语义与原包一致到脚本可感知程度。
"""

import time
from functools import wraps


class _BaseCache(dict):
    def __init__(self, maxsize=128, ttl=None, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.maxsize = maxsize
        self.ttl = ttl
        self._expires = {}

    def _purge(self):
        if self.ttl is None:
            return
        now = time.time()
        for key in [k for k, exp in self._expires.items() if exp <= now]:
            super().pop(key, None)
            self._expires.pop(key, None)

    def __setitem__(self, key, value):
        self._purge()
        super().__setitem__(key, value)
        if self.ttl is not None:
            self._expires[key] = time.time() + self.ttl
        while self.maxsize and len(self) > self.maxsize:
            oldest = next(iter(self))
            super().pop(oldest, None)
            self._expires.pop(oldest, None)

    def __getitem__(self, key):
        self._purge()
        return super().__getitem__(key)

    def __contains__(self, key):
        self._purge()
        return super().__contains__(key)

    def get(self, key, default=None):
        self._purge()
        return super().get(key, default)


class TTLCache(_BaseCache):
    def __init__(self, maxsize=128, ttl=600, *args, **kwargs):
        super().__init__(maxsize=maxsize, ttl=ttl, *args, **kwargs)


class LRUCache(_BaseCache):
    def __init__(self, maxsize=128, *args, **kwargs):
        super().__init__(maxsize=maxsize, ttl=None, *args, **kwargs)


class LFUCache(LRUCache):
    pass


class RRCache(LRUCache):
    pass


class FIFOCache(LRUCache):
    pass


def cached(cache, key=None):
    def decorator(func):
        @wraps(func)
        def wrapper(*args, **kwargs):
            cache_key = key(*args, **kwargs) if key else (args, tuple(
                sorted(kwargs.items())))
            if cache_key in cache:
                return cache[cache_key]
            value = func(*args, **kwargs)
            cache[cache_key] = value
            return value
        wrapper.cache = cache
        return wrapper
    return decorator
