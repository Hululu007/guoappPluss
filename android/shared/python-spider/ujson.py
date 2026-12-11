"""ujson 垫片：社区 .py 爬虫 `import ujson as json` 高频写法。

Chaquopy/PC 离线包不带 ujson（原生扩展），用标准库 json 同面
转发：dumps/loads/dump/load 接口一致，脚本无感知。
"""

import json as _json

dumps = _json.dumps
loads = _json.loads
dump = _json.dump
load = _json.load
JSONDecodeError = _json.JSONDecodeError
