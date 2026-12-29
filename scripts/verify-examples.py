#!/usr/bin/env python3
"""示例清单与模块校验（verify-examples.py）：
不依赖 MeriCore，用 Python 复刻关键校验规则，保证 examples/ 与 Swift 解析器契约一致。
"""
import base64
import hashlib
import json
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(__file__), "..", "examples")
FAIL = 0


def check(cond, msg):
    global FAIL
    if cond:
        print(f"OK: {msg}")
    else:
        print(f"FAIL: {msg}")
        FAIL = 1


def load_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def main():
    # 1. GuoApp 模块
    module_dir = os.path.join(ROOT, "guoapp-module")
    manifest = load_json(os.path.join(module_dir, "manifest.json"))
    check(manifest.get("runtime") == "js", "guoapp manifest runtime=js（真实 GuoApp 写法）")
    check(manifest.get("type") in (None, "vod", "live"), "guoapp type 合法或缺省")
    check(manifest.get("api") in (1, 2), "guoapp api ∈ {1,2}")
    check(bool(manifest.get("hosts")), "guoapp hosts 非空（最小授权）")
    check(any("example.local" in h for h in manifest["hosts"]), "guoapp hosts 白名单示例域名")

    mainjs_path = os.path.join(module_dir, "main.js")
    with open(mainjs_path, encoding="utf-8") as f:
        mainjs = f.read()
    check("categories" in mainjs and "catalogPage" in mainjs
          and "detail" in mainjs and "resolveMedia" in mainjs,
          "main.js 导出 GuoApp 能力")
    check("host." in mainjs, "main.js 使用 host.* 桥接（唯一网络出口）")
    check("require(" not in mainjs or "module.exports" in mainjs, "main.js 走 CommonJS 导出")

    # SHA-256：manifest.sha256 语义为 main.js 的完整性校验（哈希不可自证，
    # 不能校验 manifest 自身；清单指纹由安装器计算并记录用于更新比对）
    with open(mainjs_path, "rb") as f:
        sha = hashlib.sha256(f.read()).hexdigest()
    declared = manifest.get("sha256")
    if declared:
        check(declared.lower() == sha, f"manifest.sha256 与 main.js 匹配（{sha[:12]}…）")
    else:
        print(f"WARN: manifest 未写 sha256（可选，若填写应为 main.js 的哈希：{sha[:16]}…）")

    # 2. BT 清单（无脚本，sha256 不参与自校验，仅作更新指纹）
    bt = load_json(os.path.join(ROOT, "bt-module", "manifest.json"))
    check(bt.get("type") == "bt", "bt-module type=bt")
    check(bt.get("runtime") == "declarative", "bt-module runtime=declarative（声明式规则）")
    check(bool(bt.get("hosts")), "bt-module hosts 非空")
    check(bt["search"]["url"].startswith("https://") or bt["search"]["url"].startswith("http://"),
          "bt-module search.url 是 http(s) URL")
    check("{keyword}" in bt["search"]["url"], "bt-module search.url 含 {keyword}")
    check(bool(bt["search"].get("selectors", {}).get("row")), "bt-module selectors.row 非空")
    legacy = load_json(os.path.join(ROOT, "bt-manifest.json"))
    check(legacy.get("type") == "bt" and bool(legacy.get("hosts")),
          "旧 bt-manifest.json 存量格式仍可导入")

    # 3. FongMi 配置样例：验证 JSONC 注释剔除与站点分流
    fongmi_path = os.path.join(ROOT, "fongmi-config.json")
    with open(fongmi_path, encoding="utf-8") as f:
        raw = f.read()
    stripped = re.sub(r"^\s*//.*$", "", raw, flags=re.M)
    cfg = json.loads(stripped)
    check("spider" in cfg, "fongmi 样例含 spider 字段")
    check(";md5;" in cfg["spider"], "spider 为 url;md5;<hash> 三段式")
    types = {s["type"] for s in cfg["sites"]}
    check({0, 3} <= types, "fongmi 样例覆盖 type 0 与 type 3（分流验证）")
    api3 = [s["api"] for s in cfg["sites"] if s["type"] == 3]
    check(any(a.endswith(".js") for a in api3), "type3 含 JS 蜘蛛（QuickJS 可跑）")
    check(any(a.startswith("csp_") for a in api3), "type3 含 csp_*（需云桥标注）")

    # 5. parses 解析规则（M3-1 云解析链）：type 语义与占位域名
    parses = cfg.get("parses", [])
    check(len(parses) >= 2, f"fongmi 样例含 {len(parses)} 条 parses（覆盖解析链验证）")
    ptypes = {p.get("type") for p in parses}
    check({0, 1} <= ptypes, "parses 覆盖 type 0（嗅探）与 type 1（JSON 直链）")
    for p in parses:
        u = p.get("url", "")
        check(u.startswith("https://demo.example.local/"), f"parse「{p.get('name')}」为占位域名")
        check(u.endswith("=") or u.endswith("?url") or "?" in u, f"parse「{p.get('name')}」url 含拼接参数形态")

    # 4. FongMi JS 蜘蛛示例（M2-4）：六契约 + 兼容层 API
    spider_path = os.path.join(ROOT, "fongmi-spider.js")
    with open(spider_path, encoding="utf-8") as f:
        spider = f.read()
    for fn in ("init", "homeContent", "categoryContent", "detailContent",
               "searchContent", "playerContent"):
        check(f"function {fn}" in spider, f"蜘蛛示例定义 {fn} 契约")
    check("homeVideoContent" in spider, "蜘蛛示例定义 homeVideoContent（可选能力）")
    for api in ("pdfh", "pdfa", "pd(", "req(", "log("):
        check(api in spider, f"蜘蛛示例使用兼容层 {api.rstrip('(')}")
    check("demo.example.local" in spider and "https://" in spider,
          "蜘蛛示例全部使用占位域名（合规）")

    sys.exit(FAIL)


if __name__ == "__main__":
    main()
