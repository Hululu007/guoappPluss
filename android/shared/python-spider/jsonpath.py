# -*- coding: utf-8 -*-
"""jsonpath 常用子集（自写）。

PyPI 上的 jsonpath 包没有 wheel，Chaquopy 的 pip 装不了，社区 .py
爬虫 `from jsonpath import jsonpath` 会整站加载失败，故在共享源码里
自带一份。API 与原包一致：jsonpath(obj, expr) 命中返回 list，
未命中返回 False。

支持：$ 根、.key、['key']/["key"]、[0]/[-1]、[*]/.*、..key 递归、
..* 递归全部、[start:end] 切片、['a','b'] 并集、
[?(@.key)] 存在、[?(@.key=='v')] 等比较过滤。
"""
import re

__all__ = ["jsonpath"]


def _children(node):
    if isinstance(node, dict):
        return list(node.values())
    if isinstance(node, (list, tuple)):
        return list(node)
    return []


def _descendants(node, out):
    for child in _children(node):
        out.append(child)
        _descendants(child, out)
    return out


def _parse(expr):
    """把表达式拆成 (recursive, token) 列表。token 为 str/int/slice/
    ('*',)/('union', [...])/('filter', text)。"""
    if not isinstance(expr, str):
        return None
    expr = expr.strip()
    if expr.startswith("$"):
        expr = expr[1:]
    steps = []
    i, n = 0, len(expr)
    recursive = False
    while i < n:
        if expr.startswith("..", i):
            recursive = True
            i += 2
            continue
        ch = expr[i]
        if ch == ".":
            i += 1
            if i < n and expr[i] == "*":
                steps.append((recursive, ("*",)))
                i += 1
            else:
                m = re.match(r"[^\.\[]+", expr[i:])
                if not m:
                    return None
                steps.append((recursive, m.group(0)))
                i += m.end()
            recursive = False
        elif ch == "[":
            # 找配对 ]（考虑引号内）
            depth, j, quote = 0, i, None
            while j < n:
                c = expr[j]
                if quote:
                    if c == quote:
                        quote = None
                elif c in "'\"":
                    quote = c
                elif c == "[":
                    depth += 1
                elif c == "]":
                    depth -= 1
                    if depth == 0:
                        break
                j += 1
            if j >= n:
                return None
            inner = expr[i + 1:j].strip()
            i = j + 1
            if inner == "*":
                steps.append((recursive, ("*",)))
            elif inner.startswith("?(") and inner.endswith(")"):
                steps.append((recursive, ("filter", inner[2:-1].strip())))
            elif ":" in inner and not inner.startswith(("'", '"')):
                parts = [p.strip() for p in inner.split(":")]
                try:
                    nums = [int(p) if p else None for p in parts[:3]]
                except ValueError:
                    return None
                while len(nums) < 3:
                    nums.append(None)
                steps.append((recursive, slice(*nums)))
            elif re.fullmatch(r"-?\d+", inner):
                steps.append((recursive, int(inner)))
            else:
                keys = [k.strip().strip("'\"")
                        for k in re.split(r",(?=(?:[^'\"]*['\"][^'\"]*['\"])*[^'\"]*$)", inner)
                        if k.strip()]
                if len(keys) == 1:
                    steps.append((recursive, keys[0]))
                else:
                    steps.append((recursive, ("union", keys)))
            recursive = False
        else:
            m = re.match(r"[^\.\[]+", expr[i:])
            if not m:
                return None
            steps.append((recursive, m.group(0)))
            i += m.end()
            recursive = False
    return steps


def _filter_match(node, text):
    m = re.fullmatch(
        r"@((?:\.[^\.\s=!<>]+|\[['\"][^'\"]+['\"]\])*)"
        r"\s*(==|!=|>=|<=|>|<)?\s*(.*)", text)
    if not m:
        return False
    path, op, raw = m.group(1), m.group(2), m.group(3).strip()
    value = node
    for key in re.findall(r"\.([^\.\[]+)|\[['\"]([^'\"]+)['\"]\]", path):
        k = key[0] or key[1]
        if isinstance(value, dict) and k in value:
            value = value[k]
        else:
            return False
    if not op:
        return value not in (None, False, "", [], {})
    if len(raw) >= 2 and raw[0] in "'\"" and raw[-1] == raw[0]:
        target = raw[1:-1]
    else:
        try:
            target = int(raw)
        except ValueError:
            try:
                target = float(raw)
            except ValueError:
                target = {"true": True, "false": False,
                          "null": None}.get(raw.lower(), raw)
    try:
        return {"==": value == target, "!=": value != target,
                ">": value > target, "<": value < target,
                ">=": value >= target, "<=": value <= target}[op]
    except TypeError:
        return str(value) == str(target) if op == "==" else False


def _apply(nodes, token):
    out = []
    for node in nodes:
        if token == ("*",):
            out.extend(_children(node))
        elif isinstance(token, tuple) and token[0] == "union":
            for key in token[1]:
                if isinstance(node, dict) and key in node:
                    out.append(node[key])
        elif isinstance(token, tuple) and token[0] == "filter":
            for child in _children(node):
                if _filter_match(child, token[1]):
                    out.append(child)
        elif isinstance(token, slice):
            if isinstance(node, (list, tuple)):
                out.extend(node[token])
        elif isinstance(token, int):
            if isinstance(node, (list, tuple)) and -len(node) <= token < len(node):
                out.append(node[token])
        elif isinstance(node, dict) and token in node:
            out.append(node[token])
    return out


def jsonpath(obj, expr, result_type="VALUE"):
    steps = _parse(expr)
    if steps is None:
        return False
    nodes = [obj]
    for recursive, token in steps:
        if recursive:
            expanded = []
            for node in nodes:
                expanded.append(node)
                expanded.extend(_descendants(node, []))
            nodes = expanded
        nodes = _apply(nodes, token)
        if not nodes:
            return False
    return nodes if nodes else False
