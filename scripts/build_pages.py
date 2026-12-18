"""生成糖果的下载站（GitHub Pages）与内置更新清单。

产物：
  dist-pages/index.html   下载页（设了 DOWNLOAD_PAGE_PASSWORD 时整页加密，
                          打开先输密码；密码只从环境变量/Secret 读，永不进仓库）
  dist-pages/v1/latest    客户端 `GET {UPDATE_SERVER_URL}/v1/latest` 读的静态清单
  dist-pages/update.json  同一份清单的别名，便于人工查看与别处引用

更新清单与 remote-switch.json 等机器读的文件永远不加密，软件内更新不受影响；
密码只锁给人看的下载页。Release 安装包本身仍在公开仓库，知道仓库地址的人
仍能直接下载，页面密码挡的是下载页入口，不是文件本身。

只推电视版（TV-only Release，只有 guoapp-tv 两个包）时：页面与更新清单以
最新含手机包的正式 Release 为基准，手机/桌面更新保持该版——清单版本若指向
TV-only 版，手机端会按版本号构造不存在的手机包；电视下载卡则跨 Release
取最新电视包并标明其版本，历史表也保留 TV-only 版的电视下载链接。
没有 TV-only 版时行为与从前一致。
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import html
import json
import os
import re
import secrets
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

REPO = os.environ.get("GITHUB_REPOSITORY", "jiaguoliang2022/guoapp")
TOKEN = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN") or ""
OUT = Path(os.environ.get("PAGES_OUT", "docs"))

MIRRORS = [
    ("gh-proxy 加速", "推荐，速度较快", "https://gh-proxy.org/"),
    ("GitHub 直连", "官方 Release 原始地址", ""),
    ("ghfast 加速", "备用加速线路", "https://ghfast.top/"),
    ("ghproxy 备用", "较慢，最后兜底", "https://gh-proxy.com/"),
]

ARCH_LABELS = {
    "arm64-v8a": "安卓手机 · arm64（新机型）",
    "armeabi-v7a": "安卓手机 · armeabi（旧机型）",
    "x86_64": "模拟器 · x86_64",
}
TV_LABELS = {
    "arm64-v8a": "电视 · arm64（电视首选）",
    "armeabi-v7a": "电视 · armeabi（老电视）",
}
DESKTOP_LABELS = [
    ("windows-x64-setup.exe", "Windows 安装包"),
    ("windows-x64.zip", "Windows 便携版"),
    ("macos-universal.dmg", "macOS 通用 DMG"),
    ("linux-x86_64.AppImage", "Linux AppImage"),
    ("ios-unsigned.ipa", "iOS 未签名 IPA"),
]


def api(path: str) -> object:
    request = urllib.request.Request(
        f"https://api.github.com/repos/{REPO}{path}",
        headers={
            "Authorization": f"Bearer {TOKEN}",
            "Accept": "application/vnd.github+json",
            "User-Agent": "guoapp-pages",
        },
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def is_prerelease(release: dict) -> bool:
    """预发布（滚动测试版 app-pre-release）不算正式版：
    不进版本记录表，也不能冒充最新版进下载页/更新清单
    （其标题带同版号，排序可能压过正式版）。"""
    return bool(release.get("prerelease")) or release.get("tag_name") == "app-pre-release"


def releases() -> list[dict]:
    data = api("/releases?per_page=40")
    items = [item for item in data if not item.get("draft") and not is_prerelease(item)]
    # GitHub 的列表顺序偶发把新 Release 排到中间，按语义版本自己排序，避免清单回落旧版。
    return sorted(items, key=release_key, reverse=True)


def release_key(release: dict) -> tuple[int, ...]:
    text = f"{release.get('name') or ''} {release.get('tag_name') or ''}"
    match = re.search(r"\d+\.\d+\.\d+(?:\+\d+)?", text)
    if not match:
        return (0,)
    parts = re.split(r"[.+]", match.group(0))
    return tuple(int(part) for part in parts if part.isdigit())


def display(tag: str, name: str) -> str:
    match = re.search(r"\d+\.\d+\.\d+", name or "") or re.search(r"\d+\.\d+\.\d+", tag or "")
    return match.group(0) if match else (name or tag)


def size_label(size: int) -> str:
    return f"{size / 1024 / 1024:.1f} MB"


def changelog(body: str) -> list[str]:
    lines = []
    started = False
    for raw in (body or "").splitlines():
        line = raw.strip()
        if line.startswith("更新内容"):
            started = True
            continue
        if not started:
            continue
        if line.startswith("-"):
            lines.append(line[1:].strip())
        elif line and lines:
            # 条目之后的非条目行是下一节（安装说明等），到此为止；
            # 条目之前的前言（如「开发快照：…」）跳过，不中断提取。
            break
    return [line for line in lines if line]


def pick(assets: list[dict], suffix: str, flavor: str = "") -> dict | None:
    for asset in assets:
        name = asset.get("name", "")
        if suffix not in name:
            continue
        if flavor == "tv" and not name.startswith("guoapp-tv-"):
            continue
        if flavor == "mobile" and name.startswith("guoapp-tv-"):
            continue
        return asset
    return None


def phone_asset(release: dict) -> dict | None:
    """该 Release 的手机包（arm64 优先，armeabi 兜底），没有返回 None。"""
    assets = release.get("assets", [])
    return pick(assets, "-arm64-v8a.apk", "mobile") or pick(
        assets, "-armeabi-v7a.apk", "mobile"
    )


def tv_asset(release: dict, abi: str = "arm64-v8a") -> dict | None:
    return pick(release.get("assets", []), f"-{abi}.apk", "tv")


def latest_phone_release(items: list[dict]) -> dict | None:
    """最新含手机包的正式 Release：下载页与更新清单的基准。

    只推电视版的新 Release 没有手机包，不能当基准——清单版本指向它时，
    手机/桌面端会按版本号构造该版不存在的安装包。items 须已按版本
    降序（releases() 的输出）；预发布防御性跳过。
    """
    for release in items:
        if not is_prerelease(release) and phone_asset(release):
            return release
    return None


def latest_tv_release(items: list[dict]) -> dict | None:
    """跨 Release 最新含电视包的正式 Release：电视下载卡的来源。

    TV-only 版比基准新时电视卡取它；没有 TV-only 版时就是基准本身，
    电视卡与从前一致。items 须已按版本降序。
    """
    for release in items:
        if not is_prerelease(release) and (
            tv_asset(release) or tv_asset(release, "armeabi-v7a")
        ):
            return release
    return None


def mirror_urls(url: str) -> list[tuple[str, str, str]]:
    return [(title, note, (prefix + url) if prefix else url) for title, note, prefix in MIRRORS]


# 备选线路小链接的短标签（与 MIRRORS 同序，首选线路作主链接不重复出现）
MIRROR_SHORT = ["加速", "直连", "ghfast", "备用"]


def accelerated(url: str) -> str:
    """首选加速线路地址，所有资产主下载链接统一走它。"""
    return MIRRORS[0][2] + url


def alt_links(url: str) -> str:
    """主链接之外的备选线路小链接：直连明确标注，其余加速线路兜底。"""
    return "".join(
        f'<a href="{html.escape(mirror_url)}">{MIRROR_SHORT[i]}</a>'
        for i, (_, _, mirror_url) in enumerate(mirror_urls(url))
        if i > 0
    )


def asset_chip(asset: dict, label: str) -> str:
    url = asset["browser_download_url"]
    return (
        f'<span class="chip"><a class="chip-main" href="{html.escape(accelerated(url))}">'
        f'{html.escape(label)}<em>{size_label(asset["size"])}</em></a>'
        f'<span class="chip-alt">{alt_links(url)}</span></span>'
    )


def _cst_date(iso: str) -> str:
    """Release 发布时间是 UTC，页面按北京时间显示日期，避免凌晨发版差一天。"""
    try:
        moment = datetime.fromisoformat(iso.replace("Z", "+00:00"))
    except ValueError:
        return iso[:10]
    return (moment + timedelta(hours=8)).strftime("%Y-%m-%d")


def _latest_data(release: dict) -> dict:
    assets = release.get("assets", [])
    phone = phone_asset(release)
    match = re.search(r"SHA-256：([0-9a-fA-F]{64})", release.get("body") or "")
    return {
        "assets": assets,
        "phone": phone,
        "version": release.get("name") or release.get("tag_name", ""),
        "digest": match.group(1) if match else "",
        "date": _cst_date(release.get("published_at") or release.get("created_at") or ""),
        "notes": changelog(release.get("body") or ""),
        "size": size_label(phone["size"]) if phone else "",
    }


def render_hero(release: dict, tv_release: dict | None = None) -> str:
    # release 是含手机包的基准版；tv_release 是跨 Release 最新电视包
    # 所在版（只推电视版时比基准新），主按钮的电视地址与版本标注取它。
    data = _latest_data(release)
    phone = data["phone"]
    tv_release = tv_release or release
    tv_version = display(tv_release.get("tag_name", ""), tv_release.get("name", ""))
    base_version = display(release.get("tag_name", ""), release.get("name", ""))
    tv_meta = (
        f'<span>电视版 <strong>{html.escape(tv_version)}</strong></span>'
        if tv_version != base_version
        else ""
    )
    primary = ""
    if phone:
        title, note, url = mirror_urls(phone["browser_download_url"])[0]
        # 主按钮带上各平台加速地址，页面脚本按访客设备自动换成对应包。
        # 电视地址取最新电视包（可能是 TV-only 新版），其余平台取基准版。
        platform_urls = {}
        for key, needle, flavor in (
            ("win", "windows-x64-setup.exe", ""), ("mac", "macos-universal.dmg", ""),
            ("linux", "linux-x86_64.AppImage", ""), ("ios", "ios-unsigned.ipa", ""),
        ):
            asset = pick(data["assets"], needle, flavor)
            if asset:
                platform_urls[key] = accelerated(asset["browser_download_url"])
        tv = tv_asset(tv_release) or tv_asset(tv_release, "armeabi-v7a")
        if tv:
            platform_urls["tv"] = accelerated(tv["browser_download_url"])
        data_attrs = "".join(
            f' data-{key}="{html.escape(value)}"' for key, value in platform_urls.items()
        )
        primary = (
            f'<a class="btn primary" id="primaryDl" href="{html.escape(url)}"{data_attrs}>下载安卓版'
            f'<span>{html.escape(title)} · {data["size"]}</span></a>'
        )
    return f"""
<section class="hero">
  <p class="eyebrow">手机 · 电视 · 电脑 · 同一个糖果</p>
  <h1>让生活<br>多一点<em>甜</em></h1>
  <p class="lead">糖果是全端短剧应用：安卓手机、电视盒子、Windows、macOS、Linux、iOS，一套全端。
  内置红果开箱即看，无缝连播不转圈；进阶还能导入 FongMi / TVBox 影视接口与 Python、JS 站源，
  内容自己说了算。界面干净，打开就是剧。</p>
  <div class="trust">
    <span><b>全端</b> 6 个平台</span><span><b>红果</b> 开箱即看</span>
    <span><b>无缝</b> 连播预载</span><span><b>站源</b> 自由扩展</span>
    <span><b>开源</b> GPL-3.0</span>
  </div>
  <div class="meta">
    <span>版本 <strong>{html.escape(data["version"])}</strong></span>{tv_meta}
    <span>安卓包 <strong>{data["size"]}</strong></span>
    <span>支持 <strong>Android 7.0 及以上 · 电视 · 桌面</strong></span>
  </div>
  <div class="cta">{primary}<a class="btn ghost" href="#download">全部平台下载</a></div>
</section>
"""


def render_download(release: dict, tv_release: dict | None = None) -> str:
    # release 是含手机包的基准版（手机/桌面卡与本次更新取它）；
    # 电视卡跨 Release 取最新电视包，只推电视版时取 TV-only 新版
    # 并在组标题与说明里标明电视版本，手机/桌面版本不变。
    data = _latest_data(release)
    assets, phone = data["assets"], data["phone"]
    tv_release = tv_release or release
    tv_version = display(tv_release.get("tag_name", ""), tv_release.get("name", ""))
    base_version = display(release.get("tag_name", ""), release.get("name", ""))
    tv_differs = tv_version != base_version
    tv_date = _cst_date(
        tv_release.get("published_at") or tv_release.get("created_at") or ""
    )
    if tv_differs and release_key(tv_release) > release_key(release):
        tv_note = (
            f"电视版已更新到 {html.escape(tv_version)}（{html.escape(tv_date)} 发布，"
            f"本次仅电视版），手机与桌面仍为 {html.escape(base_version)}。"
        )
    elif tv_differs:
        # 基准版没带电视包（如仅手机版更新）时，电视卡取最近的电视包，
        # 版本比基准旧，如实标明，不说成新版。
        tv_note = (
            f"电视版为 {html.escape(tv_version)}（{html.escape(tv_date)} 发布），"
            f"手机与桌面为 {html.escape(base_version)}。"
        )
    else:
        tv_note = ""
    tv_title = (
        f"安卓电视 / 盒子 · {html.escape(tv_version)} 电视版 · 加速下载"
        if tv_differs
        else "安卓电视 / 盒子 · 加速下载"
    )
    buttons = "".join(
        f'<a class="mirror" href="{html.escape(url)}"><span class="mirror-title">{html.escape(title)}</span>'
        f'<span class="mirror-note">{html.escape(note)}</span></a>'
        for title, note, url in mirror_urls(phone["browser_download_url"])
    ) if phone else ""
    tv_cards = "".join(
        asset_chip(asset, label)
        for abi, label in TV_LABELS.items()
        if (asset := tv_asset(tv_release, abi))
    )
    mobile_cards = "".join(
        asset_chip(asset, label)
        for abi, label in ARCH_LABELS.items()
        if (asset := pick(assets, f"-{abi}.apk", "mobile"))
    )
    desktop_cards = "".join(
        asset_chip(asset, label)
        for needle, label in DESKTOP_LABELS
        if (asset := pick(assets, needle))
    )
    # 安卓先行/macos 尽力而为（Jordan 2026-12-15 拍板）：
    # 缺失平台下载页如实标注待补，不留死链接。
    for needle, label in DESKTOP_LABELS:
        if not pick(assets, needle):
            desktop_cards += (
                f'<span class="chip chip-missing">{html.escape(label)} · 本版待补</span>'
            )
    note_html = "".join(f"<li>{html.escape(line)}</li>" for line in data["notes"])
    return f"""
<section class="section" id="download">
  <p class="kicker">下载糖果</p>
  <h2>选你的设备，直接装。</h2>
  <p class="sub">当前版本 {html.escape(data["version"])}（{html.escape(data["date"])} 发布）。{tv_note}
  安卓手机与电视是分开的安装包，别装错；覆盖安装可保留追剧与观看记录。
  所有平台链接默认走 GitHub 加速线路，点不动时用旁边小字的直连或备用线路。</p>
  {f'<div class="notes-box"><h3>本次更新</h3><ul class="notes">{note_html}</ul></div>' if note_html else ''}
  <h3 class="group-title">安卓手机 / 平板 · 加速线路</h3>
  <div class="mirrors">{buttons}</div>
  <div class="group"><h3 class="group-title">安卓手机 / 平板 · 按架构</h3><div class="chips">{mobile_cards}</div></div>
  <div class="group"><h3 class="group-title">{tv_title}</h3><div class="chips">{tv_cards}</div></div>
  <div class="group"><h3 class="group-title">电脑与 iOS · 加速下载</h3><div class="chips">{desktop_cards}</div></div>
  <details class="digest"><summary>Android 签名证书 SHA-256 指纹（核对安装包真伪）</summary><code>{html.escape(data["digest"])}</code></details>
</section>
"""


def render_history(items: list[dict]) -> str:
    rows = []
    for release in items:
        # 防御：调用方直接传未过滤列表时预发布也不进表。
        if is_prerelease(release):
            continue
        phone = phone_asset(release)
        tv = tv_asset(release) or tv_asset(release, "armeabi-v7a")
        # 只推电视版的 Release 没有手机包，也要进历史表（标电视版、
        # 给电视下载链接）；手机与电视包都没有的才跳过。
        primary = phone or tv
        if primary is None:
            continue
        tv_only = phone is None
        notes = changelog(release.get("body") or "")
        summary = " · ".join(notes[:2])
        version_label = display(release.get("tag_name", ""), release.get("name", ""))
        if tv_only:
            version_label += " · 电视版"
        download_label = "电视版加速下载" if tv_only else "加速下载"
        # TV-only 版两个电视架构都给链接：主链接 arm64，老电视 armeabi。
        tv_alt = ""
        if tv_only:
            armeabi = tv_asset(release, "armeabi-v7a")
            if armeabi is not None and armeabi is not primary:
                tv_alt = (
                    f'<a href="{html.escape(accelerated(armeabi["browser_download_url"]))}">'
                    "电视 armeabi</a>"
                )
        rows.append(
            "<tr>"
            f'<td class="v">{html.escape(version_label)}</td>'
            f"<td>{html.escape(summary)}</td>"
            f'<td class="d">{html.escape(_cst_date(release.get("published_at") or ""))}<br>{size_label(primary["size"])}</td>'
            f'<td class="a"><a href="{html.escape(accelerated(primary["browser_download_url"]))}">{download_label}</a>'
            f'<span class="alt">{alt_links(primary["browser_download_url"])}</span>'
            f"{tv_alt}"
            f'<a href="{html.escape(release["html_url"])}">Release</a></td>'
            "</tr>"
        )
    return f"""
<section class="section" id="history">
  <p class="kicker">版本记录</p>
  <h2>每个版本改了什么。</h2>
  <p class="sub">旧版本仅供回退，新设备建议安装上方最新版。</p>
  <div class="table-wrap"><table>
    <thead><tr><th>版本</th><th>更新内容</th><th>日期 / 大小</th><th>下载</th></tr></thead>
    <tbody>{"".join(rows)}</tbody>
  </table></div>
</section>
"""


PAGE = """<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>糖果 Candy · 全端短剧，手机电视电脑一个就够</title>
<meta name="description" content="糖果是全端短剧应用：安卓手机、电视盒子、Windows、macOS、Linux、iOS 一套全端。内置红果开箱即看，无缝连播不转圈；进阶可导入 FongMi/TVBox 影视接口与 Python/JS 站源，全端一致。弹幕、听剧、投屏、离线下载、追剧备份都在。">
<meta name="theme-color" content="#0e1014">
<meta property="og:type" content="website">
<meta property="og:title" content="糖果 Candy · 全端短剧应用">
<meta property="og:description" content="手机、电视、电脑同一个糖果：红果开箱即看，无缝连播，进阶站源自由扩展。">
<link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 64 64'%3E%3Cdefs%3E%3ClinearGradient id='g' x1='0' y1='0' x2='1' y2='1'%3E%3Cstop offset='0' stop-color='%238b5cf6'/%3E%3Cstop offset='1' stop-color='%233b82f6'/%3E%3C/linearGradient%3E%3C/defs%3E%3Ccircle cx='32' cy='32' r='17' fill='url(%23g)'/%3E%3Cpath d='M17 24 L3 14 L8 32 L3 50 L17 40 Z M47 24 L61 14 L56 32 L61 50 L47 40 Z' fill='url(%23g)' opacity='.75'/%3E%3C/svg%3E">
<style>
:root {
  color-scheme: dark;
  --bg: #0e1014; --bg2: #14171f; --card: rgba(28,31,38,.72);
  --line: rgba(255,255,255,.09); --text: #f4f5f7;
  --muted: rgba(244,245,247,.62); --muted2: rgba(244,245,247,.38);
  --grad: linear-gradient(120deg, #8b5cf6, #3b82f6);
}
* { box-sizing: border-box; }
html { scroll-behavior: smooth; }
body { margin: 0; background:
    radial-gradient(90% 480px at 15% -80px, rgba(139,92,246,.28), transparent 60%),
    radial-gradient(80% 420px at 90% 0, rgba(59,130,246,.22), transparent 60%),
    var(--bg);
  color: var(--text);
  font: 15px/1.65 -apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Noto Sans SC", sans-serif;
  -webkit-font-smoothing: antialiased; }
a { color: inherit; }
.wrap { max-width: 1080px; margin: 0 auto; padding: 0 20px 72px; }
nav { position: sticky; top: 0; z-index: 9; backdrop-filter: blur(18px);
  background: rgba(14,16,20,.72); border-bottom: 1px solid var(--line); }
.nav-in { max-width: 1080px; margin: 0 auto; padding: 12px 20px; display: flex; align-items: center; gap: 22px; }
.logo { font-size: 20px; font-weight: 800; letter-spacing: .5px; text-decoration: none;
  background: var(--grad); -webkit-background-clip: text; background-clip: text; color: transparent; }
.logo small { font-size: 10px; letter-spacing: 2px; color: var(--muted2); -webkit-text-fill-color: var(--muted2); margin-left: 6px; }
.nav-links { margin-left: auto; display: flex; gap: 18px; align-items: center; }
.nav-links a { color: var(--muted); text-decoration: none; font-size: 13.5px; }
.nav-links a:hover { color: var(--text); }
.nav-dl { background: var(--grad); color: #fff !important; padding: 7px 16px; border-radius: 999px; font-weight: 600; }
.hero { padding: 72px 0 30px; }
.eyebrow { color: var(--muted); font-size: 13px; letter-spacing: 2px; margin: 0 0 14px; }
h1 { margin: 0; font-size: clamp(44px, 8vw, 76px); line-height: 1.08; letter-spacing: -1px; font-weight: 800; }
h1 em { font-style: normal; background: var(--grad); -webkit-background-clip: text; background-clip: text; color: transparent; }
.lead { max-width: 640px; color: var(--muted); font-size: 16.5px; margin: 22px 0 0; }
.meta { display: flex; flex-wrap: wrap; gap: 10px 26px; margin-top: 26px; color: var(--muted); font-size: 13.5px; }
.meta strong { color: var(--text); }
.cta { display: flex; flex-wrap: wrap; gap: 12px; margin-top: 30px; }
.btn { display: inline-flex; flex-direction: column; padding: 13px 26px; border-radius: 999px;
  text-decoration: none; font-weight: 700; font-size: 15px; line-height: 1.3; }
.btn span { font-size: 11.5px; font-weight: 500; opacity: .75; }
.btn.primary { background: var(--grad); color: #fff; box-shadow: 0 10px 32px rgba(99,102,241,.35); }
.btn.ghost { border: 1px solid var(--line); color: var(--text); justify-content: center; background: var(--card); }
.section { padding: 56px 0 6px; }
.kicker { color: #a78bfa; font-size: 12.5px; letter-spacing: 2.5px; font-weight: 700; margin: 0 0 8px; }
h2 { margin: 0; font-size: clamp(26px, 4.5vw, 36px); letter-spacing: -.5px; line-height: 1.2; }
.sub { color: var(--muted); max-width: 680px; margin: 12px 0 0; }
.grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 14px; margin-top: 28px; }
.card { background: var(--card); border: 1px solid var(--line); border-radius: 18px; padding: 22px; }
.card .ic { width: 38px; height: 38px; border-radius: 12px; background: var(--grad);
  display: grid; place-items: center; font-size: 17px; color: #fff; margin-bottom: 14px; }
.card h3 { margin: 0 0 6px; font-size: 16px; }
.card p { margin: 0; color: var(--muted); font-size: 13.5px; }
.points { display: grid; grid-template-columns: 1fr 1fr; gap: 12px 28px; margin-top: 26px; }
.point { border-left: 2px solid rgba(139,92,246,.55); padding-left: 16px; }
.point strong { display: block; margin-bottom: 2px; }
.point span { color: var(--muted); font-size: 13.5px; }
.steps { display: grid; grid-template-columns: repeat(3, 1fr); gap: 14px; margin-top: 28px; }
.step-col { background: var(--card); border: 1px solid var(--line); border-radius: 18px; padding: 22px; }
.step-col h3 { margin: 0 0 16px; font-size: 16px; }
.step { display: flex; gap: 12px; margin-bottom: 16px; }
.step:last-child { margin-bottom: 0; }
.step b { flex: none; width: 24px; height: 24px; border-radius: 50%; background: var(--grad);
  color: #fff; font-size: 12.5px; display: grid; place-items: center; margin-top: 2px; }
.step strong { display: block; font-size: 14px; }
.step span { color: var(--muted); font-size: 13px; }
.faq { margin-top: 26px; display: grid; gap: 10px; }
.faq details { background: var(--card); border: 1px solid var(--line); border-radius: 14px; padding: 16px 20px; }
.faq summary { cursor: pointer; font-weight: 600; font-size: 14.5px; }
.faq p { color: var(--muted); font-size: 13.5px; margin: 10px 0 0; }
.notes-box { margin-top: 24px; background: var(--card); border: 1px solid var(--line); border-radius: 18px; padding: 20px 22px; }
.notes-box h3 { margin: 0 0 10px; font-size: 15px; }
.notes { margin: 0; padding: 0; list-style: none; display: grid; gap: 7px; }
.notes li { position: relative; padding-left: 15px; color: var(--muted); font-size: 13.5px; }
.notes li::before { content: ""; position: absolute; left: 0; top: 9px; width: 5px; height: 5px; border-radius: 50%; background: #8b5cf6; }
.group { margin-top: 26px; }
.group-title { font-size: 13px; letter-spacing: 1px; color: var(--muted2); margin: 26px 0 12px; }
.mirrors { display: grid; grid-template-columns: repeat(2, 1fr); gap: 10px; }
.mirror { display: flex; flex-direction: column; gap: 1px; padding: 15px 20px; border-radius: 16px;
  background: var(--card); border: 1px solid var(--line); text-decoration: none; }
.mirror:first-child { background: var(--grad); border: none; color: #fff; }
.mirror-title { font-weight: 700; font-size: 14.5px; }
.mirror-note { font-size: 12px; opacity: .65; }
.chips { display: flex; flex-wrap: wrap; gap: 8px; }
.chip { display: inline-flex; align-items: center; gap: 8px; padding: 10px 15px; border-radius: 999px;
  background: var(--card); border: 1px solid var(--line); text-decoration: none; font-size: 13px; }
.chip em { font-style: normal; color: var(--muted2); font-size: 11px; margin-left: 8px; }
.chip-main { color: var(--text); text-decoration: none; font-weight: 600; }
.chip-alt { display: inline-flex; gap: 8px; border-left: 1px solid var(--line); padding-left: 10px; }
.chip-alt a { color: var(--muted2); text-decoration: none; font-size: 11px; }
.chip-alt a:hover { color: #a78bfa; }
.digest { margin-top: 22px; border-top: 1px solid var(--line); padding-top: 12px; }
.digest summary { cursor: pointer; color: var(--muted2); font-size: 12px; }
.digest code { display: block; margin-top: 8px; word-break: break-all; color: var(--muted); font-size: 12px; }
.table-wrap { margin-top: 24px; overflow-x: auto; border: 1px solid var(--line); border-radius: 16px; }
table { width: 100%; border-collapse: collapse; font-size: 13.5px; min-width: 640px; }
th { text-align: left; color: var(--muted2); font-size: 12px; letter-spacing: 1px; padding: 13px 16px; border-bottom: 1px solid var(--line); }
td { padding: 13px 16px; border-bottom: 1px solid var(--line); color: var(--muted); vertical-align: top; }
tr:last-child td { border-bottom: none; }
td.v { color: var(--text); font-weight: 700; white-space: nowrap; }
td.d { white-space: nowrap; font-size: 12px; }
td.a { white-space: nowrap; }
td.a a { color: #a78bfa; text-decoration: none; margin-right: 12px; font-weight: 600; }
td.a .alt a { color: var(--muted2); font-weight: 400; font-size: 11.5px; margin-right: 8px; }
.foot { margin-top: 56px; padding-top: 22px; border-top: 1px solid var(--line);
  color: var(--muted2); font-size: 12.5px; display: flex; flex-wrap: wrap; gap: 8px 22px; }
.foot a { color: var(--muted); text-decoration: none; }
.trust { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 22px; }
.trust span { padding: 6px 13px; border-radius: 999px; border: 1px solid var(--line);
  background: var(--card); color: var(--muted); font-size: 12.5px; }
.trust b { color: #c4b5fd; font-weight: 700; }
.why { display: grid; grid-template-columns: 1fr 1fr; gap: 14px; margin-top: 28px; }
.why-col { background: var(--card); border: 1px solid var(--line); border-radius: 18px; padding: 22px; }
.why-col.hot { border-color: rgba(139,92,246,.55); background: linear-gradient(160deg, rgba(139,92,246,.16), rgba(59,130,246,.08)); }
.why-col h3 { margin: 0 0 14px; font-size: 15px; color: var(--muted); }
.why-col.hot h3 { color: var(--text); }
.why-col ul { margin: 0; padding: 0; list-style: none; display: grid; gap: 10px; }
.why-col li { color: var(--muted); font-size: 13.5px; padding-left: 20px; position: relative; }
.why-col li::before { content: "—"; position: absolute; left: 0; color: var(--muted2); }
.why-col.hot li { color: var(--text); }
.why-col.hot li::before { content: "✓"; color: #a78bfa; font-weight: 800; }
.card { transition: border-color .2s, transform .2s; }
.card:hover { border-color: rgba(167,139,250,.5); transform: translateY(-2px); }
a:focus-visible, summary:focus-visible { outline: 2px solid #a78bfa; outline-offset: 3px; border-radius: 6px; }
.sticky-dl { display: none; }
@media (prefers-reduced-motion: reduce) { html { scroll-behavior: auto; } .card { transition: none; } }
@media (max-width: 820px) { .why { grid-template-columns: 1fr; } }
@media (max-width: 820px) { .grid, .steps { grid-template-columns: 1fr 1fr; } .points { grid-template-columns: 1fr; } }
@media (max-width: 560px) {
  .grid, .steps, .mirrors { grid-template-columns: 1fr; }
  .nav-links a:not(.nav-dl) { display: none; }
  .hero { padding-top: 48px; }
  .wrap { padding-bottom: 110px; }
  .sticky-dl { display: flex; position: fixed; left: 14px; right: 14px; z-index: 10;
    bottom: calc(12px + env(safe-area-inset-bottom)); padding: 15px; border-radius: 999px;
    background: var(--grad); color: #fff; font-weight: 800; font-size: 15px;
    align-items: center; justify-content: center; text-decoration: none;
    box-shadow: 0 12px 36px rgba(99,102,241,.45); }
}
</style>
</head>
<body>
<nav><div class="nav-in">
  <a class="logo" href="#">糖果<small>CANDY</small></a>
  <div class="nav-links">
    <a href="#why">为什么选糖果</a><a href="#features">功能</a><a href="#player">播放</a><a href="#start">上手</a>
    <a href="#faq">常见问题</a><a href="#history">版本记录</a>
    <a class="nav-dl" href="#download">下载</a>
  </div>
</div></nav>
<main class="wrap">
__HERO__

<section class="section" id="why">
  <p class="kicker">为什么选糖果</p>
  <h2>普通短剧 App 只管一台手机，糖果管你所有屏幕。</h2>
  <p class="sub">糖果的定位很简单：打开就能看短剧，换个设备还是同一个糖果；想玩进阶的，站源自己说了算。</p>
  <div class="why">
    <div class="why-col"><h3>普通短剧应用</h3><ul>
      <li>只有手机版，电视、电脑看不了</li>
      <li>内容锁死在一家，剧荒只能换 App</li>
      <li>广告、会员、商城入口堆满首页</li>
      <li>一集一加载，连播总在转圈</li>
      <li>换机之后追剧和进度全丢</li>
    </ul></div>
    <div class="why-col hot"><h3>糖果 Candy</h3><ul>
      <li>手机、电视盒子、Windows、macOS、Linux、iOS 全端都有</li>
      <li>内置红果开箱即看，进阶可导入影视接口与站源自己扩展</li>
      <li>界面干净，没有营销入口，打开就是剧</li>
      <li>下一集提前预载，无缝连播不断档</li>
      <li>追剧、历史可导出备份，换机带走</li>
    </ul></div>
  </div>
</section>

<section class="section" id="features">
  <p class="kicker">功能一览</p>
  <h2>找剧、追剧、看剧，一处搞定。</h2>
  <div class="grid">
    <div class="card"><div class="ic">▦</div><h3>刷一刷 · 榜单 · 分类</h3>
      <p>首页推荐、刷一刷、热门榜单、题材分类一路往下翻，点海报进详情，选集、追剧、下载都在一页，不跳戏。</p></div>
    <div class="card"><div class="ic">◈</div><h3>红果开箱即看</h3>
      <p>内置红果站源，装完打开就能看，不用先学配置；红果模块自动跟随更新，不用手动维护。</p></div>
    <div class="card"><div class="ic">⬢</div><h3>进阶站源，自由扩展</h3>
      <p>兼容 FongMi / TVBox 影视接口，Python、JS、type4 站源内置引擎直接跑，本地文件也能导入；同一份配置全端一致。</p></div>
    <div class="card"><div class="ic">▶</div><h3>无缝连播</h3>
      <p>播放进度到 5% 就提前预载下一集，短剧整集缓存到本地，自动连播不转圈，回看直接命中缓存。</p></div>
    <div class="card"><div class="ic">⏭</div><h3>按剧跳过片头片尾</h3>
      <p>每部剧单独记跳过区间，一键设为当前进度，长按微调，进度条上有刻度；换剧不串设置。</p></div>
    <div class="card"><div class="ic">≡</div><h3>弹幕 · 听剧 · 投屏</h3>
      <p>弹幕开关、位置、行数、字号播放页里直接调；听剧模式放下手机也能追，投屏到电视大屏看。</p></div>
    <div class="card"><div class="ic">↓</div><h3>离线下载与后台播放</h3>
      <p>整集下载到本地没网也能看；切后台、息屏继续播，进度按秒保存，下次接着看。</p></div>
    <div class="card"><div class="ic">◎</div><h3>追剧 · 历史 · 备份</h3>
      <p>追剧与观看历史本机管理，可导出备份文件，换机时在新设备恢复，站源模块也能一起带走。</p></div>
    <div class="card"><div class="ic">✦</div><h3>各端各有样子</h3>
      <p>双主题与皮肤色板，手机竖屏、电视横屏遥控、电脑鼠标键盘分别适配，空间都留给剧本身。</p></div>
  </div>
</section>

<section class="section" id="player">
  <p class="kicker">播放页</p>
  <h2>控制条会自己让开，下一集提前备好。</h2>
  <div class="points">
    <div class="point"><strong>下一集不用等。</strong>
      <span>进度到 5% 就开始预载，拖进度条到中后段也立即触发；短剧整集缓存，自动连播无缝衔接。</span></div>
    <div class="point"><strong>片头片尾按剧跳。</strong>
      <span>这部剧的片头多长就记多长，下一部不误伤；倍速也能自定义，慢看快刷都顺手。</span></div>
    <div class="point"><strong>弹幕归你管。</strong>
      <span>播放页内开关弹幕，位置、行数、字号随手调，竖屏也不会挡住画面。</span></div>
    <div class="point"><strong>放下手机也不停。</strong>
      <span>后台、息屏、听剧三种续播，回来点开就是刚才那一秒；想看大屏一键投屏。</span></div>
    <div class="point"><strong>电视上用遥控器选。</strong>
      <span>电视版单独适配横屏与遥控焦点，方向键选剧、确定开播，不用学新操作。</span></div>
    <div class="point"><strong>更新不用到处找包。</strong>
      <span>应用内更新多条加速线路自动切换，断点续传，下载完校验完整性，坏包不会装进手机。</span></div>
  </div>
</section>

<section class="section" id="start">
  <p class="kicker">三分钟上手</p>
  <h2>装完就会用，不用看说明书。</h2>
  <div class="steps">
    <div class="step-col"><h3>● 安卓手机 / 平板</h3>
      <div class="step"><b>1</b><div><strong>下载对应架构的包</strong>
        <span>新机型选 arm64，旧机型选 armeabi；系统提示「未知来源」时允许本次安装。</span></div></div>
      <div class="step"><b>2</b><div><strong>打开就能看</strong>
        <span>内置红果站源，无需配置；在发现页点一张海报进详情开播。</span></div></div>
      <div class="step"><b>3</b><div><strong>想换站源再装模块</strong>
        <span>到模块管理里在线安装或导入本地模块包，站源随装随换。</span></div></div>
    </div>
    <div class="step-col"><h3>● 电视 / 盒子</h3>
      <div class="step"><b>1</b><div><strong>下电视版安装包</strong>
        <span>电视与手机是分开的包（带 tv 字样），新盒子选 arm64，老盒子选 armeabi。</span></div></div>
      <div class="step"><b>2</b><div><strong>U 盘或电视助手安装</strong>
        <span>把 APK 拷到 U 盘插电视，或用电视助手推送安装。</span></div></div>
      <div class="step"><b>3</b><div><strong>遥控器选剧</strong>
        <span>方向键移动焦点，确定键开播；追剧与历史各设备本机记录，可导出备份带走。</span></div></div>
    </div>
    <div class="step-col"><h3>● 电脑与 iOS</h3>
      <div class="step"><b>1</b><div><strong>Windows / macOS / Linux</strong>
        <span>Windows 有安装包与便携版，macOS 用通用 DMG，Linux 用 AppImage。</span></div></div>
      <div class="step"><b>2</b><div><strong>iOS 是未签名 IPA</strong>
        <span>需要用自己的证书或侧载工具签名后安装，不能直接点开装。</span></div></div>
      <div class="step"><b>3</b><div><strong>换机靠备份文件</strong>
        <span>旧设备在设置里导出备份，新设备恢复即可带走追剧与历史。</span></div></div>
    </div>
  </div>
</section>

__DOWNLOAD__

<section class="section" id="faq">
  <p class="kicker">常见问题</p>
  <h2>装不上、选错包、更新失败。</h2>
  <div class="faq">
    <details><summary>提示「未知来源 / 无法安装」怎么办？</summary>
      <p>在系统设置里允许当前浏览器或文件管理器「安装未知应用」，再重新点安装包。电视盒子可能要在「设置 → 安全」里打开「允许安装第三方应用」。</p></details>
    <details><summary>arm64、armeabi、电视版，该下哪个？</summary>
      <p>近几年的手机和盒子基本都是 arm64，优先下它；装不上再试 armeabi（旧机型）。电视一定要下带 tv 字样的电视版，手机包在电视上布局不对。x86_64 是给模拟器用的。</p></details>
    <details><summary>手机上能装，电视上装不上？</summary>
      <p>先确认电视是 Android 系统（三星 Tizen、LG webOS 装不了），且系统在 Android 7.0 及以上；再确认下的是电视版、架构选对。电视自带安装器拒绝时，换电视助手或 U 盘文件管理器安装。</p></details>
    <details><summary>iOS 的 IPA 为什么装不上？</summary>
      <p>IPA 未签名是正常状态，需要用自己的 Apple ID 证书或侧载工具签名后才能安装，这是 iOS 的限制，不是包坏了。</p></details>
    <details><summary>应用内更新下载慢或失败？</summary>
      <p>更新会自动在多条加速线路间切换并断点续传，下载完还会校验完整性；一直失败可以到本页手动下最新包覆盖安装，追剧与记录不会丢。</p></details>
    <details><summary>为什么打开只有红果？进阶站源在哪？</summary>
      <p>默认只显示红果，是为了打开就能看、界面干净。进阶的影视接口、站源模块等功能默认收起，载入你自己的接口配置后才会显示对应站源，清理接口后又恢复清爽。</p></details>
    <details><summary>能导入 FongMi / TVBox 的影视接口吗？</summary>
      <p>能。糖果兼容 FongMi / TVBox 影视接口，Python、JS、type4 站源由内置引擎直接运行，也可以把站源文件放到本地导入；同一份配置在手机、电视、电脑上表现一致。</p></details>
    <details><summary>换手机了，追剧和进度怎么带走？</summary>
      <p>在旧设备「设置 → 备份」导出备份文件，新设备在同一处恢复即可；站源模块也可以先导出备份，再在新设备导入。</p></details>
  </div>
</section>

__HISTORY__

<footer class="foot">
  <span>糖果 Candy · 开源项目（GPL-3.0）</span>
  <a href="https://github.com/__REPO__">源码仓库 __REPO__</a>
  <a href="https://github.com/__REPO__/releases">全部版本</a>
</footer>
</main>
<a class="sticky-dl" id="stickyDl" href="#download">下载糖果</a>
<script>
// 按当前设备把主下载按钮换成对应平台的包，识别不了就保持安卓版。
(function () {
  var btn = document.getElementById('primaryDl');
  var sticky = document.getElementById('stickyDl');
  if (!btn) return;
  var ua = navigator.userAgent || '';
  var pick = null;
  if (/Windows/i.test(ua)) pick = ['win', '下载 Windows 版'];
  else if (/Macintosh|Mac OS X/i.test(ua) && !/iPhone|iPad/i.test(ua)) pick = ['mac', '下载 macOS 版'];
  else if (/Linux/i.test(ua) && !/Android/i.test(ua)) pick = ['linux', '下载 Linux 版'];
  else if (/iPhone|iPad|iPod/i.test(ua)) pick = ['ios', '下载 iOS 版（未签名）'];
  else if (/Android/i.test(ua) && /TV|Box|BRAVIA|AFT/i.test(ua)) pick = ['tv', '下载电视版'];
  if (pick && btn.dataset[pick[0]]) {
    btn.href = btn.dataset[pick[0]];
    btn.firstChild.textContent = pick[1];
  }
  if (sticky) { sticky.href = btn.href; sticky.textContent = btn.firstChild.textContent.trim(); }
})();
</script>
</body>
</html>
"""



# --- 下载页密码门 -----------------------------------------------------------
# GitHub Pages 没有服务端鉴权，唯一真锁法是把页面内容加密后发布，浏览器里
# 输对密码才用 WebCrypto 解开。构造：PBKDF2-HMAC-SHA256（60 万轮）派生
# 64 字节，前半 AES-256-CTR 加密、后半 HMAC-SHA256 先验后解（错密码直接
# 拒绝，不会解出乱码页）。Python 标准库没有 AES，这里只实现加密方向的
# AES 分组（CTR 只需要加密方向），解密交给浏览器 WebCrypto。
# 密码只从环境变量 DOWNLOAD_PAGE_PASSWORD 读（CI 里来自仓库 Secret，
# 由仓库主人自己在 GitHub 设置页填），不写进代码、仓库或日志。

PAGE_GATE_MARKER = "candy-page-gate-v1"
_PBKDF2_ITERATIONS = 600_000


def _gf_mul(a: int, b: int) -> int:
    result = 0
    while b:
        if b & 1:
            result ^= a
        a = ((a << 1) ^ (0x1B if a & 0x80 else 0)) & 0xFF
        b >>= 1
    return result


def _aes_sbox() -> list[int]:
    # S 盒按定义生成（GF(2^8) 求逆 + 仿射变换），避免手抄 256 项表抄错。
    box = []
    for value in range(256):
        inverse = 0
        if value:
            # value^254 即乘法逆元
            inverse = 1
            base, exponent = value, 254
            while exponent:
                if exponent & 1:
                    inverse = _gf_mul(inverse, base)
                base = _gf_mul(base, base)
                exponent >>= 1
        s = inverse
        for shift in (1, 2, 3, 4):
            s ^= ((inverse << shift) | (inverse >> (8 - shift))) & 0xFF
        box.append((s ^ 0x63) & 0xFF)
    return box


_SBOX = _aes_sbox()
_RCON = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40]


def _aes256_round_keys(key: bytes) -> list[bytes]:
    words = [list(key[i : i + 4]) for i in range(0, 32, 4)]
    for i in range(8, 60):
        temp = list(words[i - 1])
        if i % 8 == 0:
            temp = temp[1:] + temp[:1]
            temp = [_SBOX[b] for b in temp]
            temp[0] ^= _RCON[i // 8 - 1]
        elif i % 8 == 4:
            temp = [_SBOX[b] for b in temp]
        words.append([words[i - 8][j] ^ temp[j] for j in range(4)])
    return [
        bytes(b for word in words[round_ * 4 : round_ * 4 + 4] for b in word)
        for round_ in range(15)
    ]


def _aes256_encrypt_block(round_keys: list[bytes], block: bytes) -> bytes:
    # state 按列主序：state[col * 4 + row]
    state = [block[i] ^ round_keys[0][i] for i in range(16)]
    for round_ in range(1, 15):
        state = [_SBOX[b] for b in state]
        # ShiftRows：第 row 行左移 row 列
        state = [
            state[((col + row) % 4) * 4 + row] for col in range(4) for row in range(4)
        ]
        if round_ < 14:  # MixColumns，最后一轮跳过
            mixed = [0] * 16
            for col in range(4):
                c = state[col * 4 : col * 4 + 4]
                mixed[col * 4 + 0] = _gf_mul(c[0], 2) ^ _gf_mul(c[1], 3) ^ c[2] ^ c[3]
                mixed[col * 4 + 1] = c[0] ^ _gf_mul(c[1], 2) ^ _gf_mul(c[2], 3) ^ c[3]
                mixed[col * 4 + 2] = c[0] ^ c[1] ^ _gf_mul(c[2], 2) ^ _gf_mul(c[3], 3)
                mixed[col * 4 + 3] = _gf_mul(c[0], 3) ^ c[1] ^ c[2] ^ _gf_mul(c[3], 2)
            state = mixed
        state = [state[i] ^ round_keys[round_][i] for i in range(16)]
    return bytes(state)


def _aes256_ctr_crypt(key: bytes, counter_block: bytes, data: bytes) -> bytes:
    round_keys = _aes256_round_keys(key)
    counter = int.from_bytes(counter_block, "big")
    out = bytearray()
    for offset in range(0, len(data), 16):
        keystream = _aes256_encrypt_block(
            round_keys, counter.to_bytes(16, "big")
        )
        chunk = data[offset : offset + 16]
        out.extend(b ^ k for b, k in zip(chunk, keystream))
        counter = (counter + 1) % (1 << 128)
    return bytes(out)


def encrypt_page(page: str, password: str) -> str:
    """把整页 HTML 加密成一个只剩密码输入框的门页。"""
    salt = secrets.token_bytes(16)
    counter_block = secrets.token_bytes(16)
    derived = hashlib.pbkdf2_hmac(
        "sha256", password.encode("utf-8"), salt, _PBKDF2_ITERATIONS, dklen=64
    )
    ciphertext = _aes256_ctr_crypt(
        derived[:32], counter_block, page.encode("utf-8")
    )
    mac = hmac.new(
        derived[32:], salt + counter_block + ciphertext, hashlib.sha256
    ).digest()
    blob = {
        "salt": base64.b64encode(salt).decode(),
        "counter": base64.b64encode(counter_block).decode(),
        "ciphertext": base64.b64encode(ciphertext).decode(),
        "mac": base64.b64encode(mac).decode(),
        "iterations": _PBKDF2_ITERATIONS,
    }
    return PAGE_GATE.replace("__BLOB__", json.dumps(blob))


PAGE_GATE = """<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="robots" content="noindex,nofollow">
<title>糖果 Candy</title>
<style>
  body { margin:0; min-height:100svh; display:grid; place-items:center;
    background:#0e1014; color:#f4f5f7;
    font:15px/1.6 -apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif; }
  main { width:min(340px,calc(100vw - 48px)); text-align:center; }
  h1 { font-size:22px; margin:0 0 6px; }
  p { margin:0 0 22px; color:rgba(244,245,247,.62); font-size:13px; }
  input[type=password] { width:100%; box-sizing:border-box; padding:13px 16px;
    border-radius:14px; border:1px solid rgba(255,255,255,.16);
    background:rgba(255,255,255,.06); color:inherit; font-size:16px; outline:none; }
  input[type=password]:focus { border-color:rgba(255,255,255,.45); }
  label { display:flex; gap:8px; align-items:center; justify-content:center;
    margin:14px 0 4px; font-size:13px; color:rgba(244,245,247,.62); cursor:pointer; }
  button { width:100%; margin-top:14px; padding:13px; border:0; border-radius:14px;
    background:linear-gradient(120deg,#8b5cf6,#3b82f6); color:#fff;
    font-size:16px; font-weight:600; cursor:pointer; }
  button:disabled { opacity:.55; cursor:default; }
  #error { min-height:22px; margin:12px 0 0; color:#ff8a8a; font-size:13px; }
</style>
</head>
<body>
<main>
  <h1>糖果 Candy</h1>
  <p>下载页已加密，请输入密码</p>
  <form id="gate">
    <input id="password" type="password" autocomplete="current-password"
      placeholder="密码" autofocus required>
    <label><input id="remember" type="checkbox">在这台设备记住密码</label>
    <button id="submit" type="submit">打开下载页</button>
    <p id="error" role="alert"></p>
  </form>
</main>
<script>
"use strict";
// candy-page-gate-v1：整页密文，密码对了才在本地解开，服务器上没有明文。
const BLOB = __BLOB__;
const STORE_KEY = "candy-page-gate-pw";
const b64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
async function unlock(password) {
  const salt = b64(BLOB.salt), counter = b64(BLOB.counter);
  const ciphertext = b64(BLOB.ciphertext), mac = b64(BLOB.mac);
  const material = await crypto.subtle.importKey(
    "raw", new TextEncoder().encode(password), "PBKDF2", false, ["deriveBits"]);
  const derived = new Uint8Array(await crypto.subtle.deriveBits(
    { name: "PBKDF2", hash: "SHA-256", salt, iterations: BLOB.iterations },
    material, 512));
  const macKey = await crypto.subtle.importKey(
    "raw", derived.slice(32), { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
  const signed = new Uint8Array(salt.length + counter.length + ciphertext.length);
  signed.set(salt); signed.set(counter, salt.length);
  signed.set(ciphertext, salt.length + counter.length);
  if (!await crypto.subtle.verify("HMAC", macKey, mac, signed)) return null;
  const encKey = await crypto.subtle.importKey(
    "raw", derived.slice(0, 32), "AES-CTR", false, ["decrypt"]);
  const plain = await crypto.subtle.decrypt(
    { name: "AES-CTR", counter, length: 128 }, encKey, ciphertext);
  return new TextDecoder().decode(plain);
}
const form = document.getElementById("gate");
const input = document.getElementById("password");
const remember = document.getElementById("remember");
const submit = document.getElementById("submit");
const error = document.getElementById("error");
async function attempt(password, fromStore) {
  submit.disabled = true; error.textContent = "";
  try {
    const page = await unlock(password);
    if (page === null) {
      if (fromStore) { localStorage.removeItem(STORE_KEY); sessionStorage.removeItem(STORE_KEY); }
      else error.textContent = "密码不对，再试一次";
      return;
    }
    if (remember.checked) localStorage.setItem(STORE_KEY, password);
    else if (!fromStore) sessionStorage.setItem(STORE_KEY, password);
    document.open(); document.write(page); document.close();
  } catch (e) {
    error.textContent = "解锁失败，请换现代浏览器重试";
  } finally { submit.disabled = false; }
}
form.addEventListener("submit", (event) => {
  event.preventDefault();
  attempt(input.value, false);
});
const stored = localStorage.getItem(STORE_KEY) || sessionStorage.getItem(STORE_KEY);
if (stored) { remember.checked = !!localStorage.getItem(STORE_KEY); attempt(stored, true); }
</script>
</body>
</html>
"""



def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "v1").mkdir(exist_ok=True)
    data = releases()
    if not data:
        raise SystemExit("没有可用的 Release")
    # 基准 = 最新含手机包的正式 Release。只推电视版的新 Release
    # 没有手机包，绝不能当基准：更新清单版本指向它时，手机/桌面端
    # 会按版本号构造不存在的安装包。电视卡另取跨 Release 最新电视包。
    latest = latest_phone_release(data)
    if latest is None:
        raise SystemExit("没有含安卓手机包的正式 Release，无法生成下载页与更新清单")
    tv_latest = latest_tv_release(data) or latest
    assets = latest.get("assets", [])
    phone = phone_asset(latest)
    version = display(latest.get("tag_name", ""), latest.get("name", ""))
    version_row = re.search(r"\d+\.\d+\.\d+\+\d+", latest.get("body") or "")
    version_full = version_row.group(0) if version_row else version

    def asset_digest(asset: dict) -> str:
        digest = asset.get("digest") or ""
        return digest.removeprefix("sha256:").lower() if digest.startswith("sha256:") else ""

    # 客户端按资产名取 size/sha256 做完整性校验；旧客户端忽略新字段。
    # digest 来自 GitHub Release 资产 API，缺失时留空，客户端跳过哈希校验。
    # notes/publishedAt 供更新弹窗展示说明与发布时间：取 Release 说明
    # 「更新内容」条目与 published_at 原文，没有就不写字段，
    # 新客户端缺字段时不展示对应行，不编造。
    payload = {
        "available": True,
        "version": version_full,
        "url": latest["html_url"],
        "downloadUrl": phone["browser_download_url"],
        "size": phone.get("size", 0),
        "sha256": asset_digest(phone),
        "assets": {
            asset["name"]: {"size": asset.get("size", 0), "sha256": asset_digest(asset)}
            for asset in assets
            if asset.get("name")
        },
    }
    notes = changelog(latest.get("body") or "")[:20]
    if notes:
        payload["notes"] = notes
    published_at = latest.get("published_at") or latest.get("created_at") or ""
    if published_at:
        payload["publishedAt"] = published_at
    manifest = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
    (OUT / "v1" / "latest").write_text(manifest, encoding="utf-8")
    (OUT / "update.json").write_text(manifest, encoding="utf-8")

    page = (
        PAGE.replace("__HERO__", render_hero(latest, tv_latest))
        .replace("__DOWNLOAD__", render_download(latest, tv_latest))
        .replace("__HISTORY__", render_history(data))
        .replace("__REPO__", REPO)
    )
    # 只锁给人看的下载页；上面的更新清单永远明文，软件内更新不受影响。
    # 密码来自环境变量（CI 里是仓库 Secret DOWNLOAD_PAGE_PASSWORD）。
    # 已加密的页在没密码时绝不降回明文：宁可生成失败报错，也不能悄悄解锁。
    password = os.environ.get("DOWNLOAD_PAGE_PASSWORD") or ""
    index_path = OUT / "index.html"
    if password:
        page = encrypt_page(page, password)
    elif index_path.exists() and PAGE_GATE_MARKER in index_path.read_text(
        encoding="utf-8", errors="ignore"
    ):
        raise SystemExit(
            "下载页已加密但没拿到 DOWNLOAD_PAGE_PASSWORD，拒绝生成明文页。"
            "请确认仓库 Secret 已设置（本地手动生成请先注入该环境变量）。"
        )
    index_path.write_text(page, encoding="utf-8")
    print("生成完成：", datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC"), version_full)
    tv_version = display(tv_latest.get("tag_name", ""), tv_latest.get("name", ""))
    if tv_version != version:
        print(f"电视包取 {tv_version} 版，手机/桌面与更新清单保持 {version_full}。")


if __name__ == "__main__":
    main()
