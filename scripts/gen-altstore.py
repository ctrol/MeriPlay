#!/usr/bin/env python3
"""从 IPA 反向生成 AltStore 源清单（D-02 / §3.3.5）。

altstore.json 的 appPermissions 必须与 IPA 内 entitlements / Info.plist 权限文案
一致（AltStore 会比对，不一致拒绝安装），因此由脚本从 IPA 自动抽取而非手写。
"""
import argparse
import hashlib
import json
import os
import plistlib
import zipfile
from datetime import datetime, timezone


def read_plist_from_ipa(ipa_path: str, inner_path: str):
    with zipfile.ZipFile(ipa_path) as z:
        names = z.namelist()
        # 精确匹配主 App 的 Info.plist，避免误读 Frameworks/PlugIns 内的同名文件
        if inner_path in names:
            return plistlib.loads(z.read(inner_path))
        # 回退：非标准打包时按原逻辑取第一个含 Info.plist 的条目
        fallback = [n for n in names if "Info.plist" in n]
        if not fallback:
            return None
        return plistlib.loads(z.read(fallback[0]))


def extract_permissions(info: dict) -> list[str]:
    perms = []
    for key, value in info.items():
        if key.endswith("UsageDescription") and value:
            perms.append(key)
    return sorted(perms)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ipa", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--base-url", required=True, help="HTTPS 稳定地址前缀（Pages）")
    parser.add_argument("--out", default="altstore.json")
    args = parser.parse_args()

    info = read_plist_from_ipa(args.ipa, "Payload/MeriPlay.app/Info.plist")
    if info is None:
        raise SystemExit("FAIL: IPA 内未找到 Info.plist")

    bundle_id = info["CFBundleIdentifier"]
    name = info.get("CFBundleDisplayName", "MeriPlay")
    min_os = info.get("MinimumOSVersion", info.get("CFBundleMinimumOSVersion", "15.5"))
    permissions = extract_permissions(info)

    ipa_size = os.path.getsize(args.ipa)
    digest = hashlib.sha256()
    with open(args.ipa, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(chunk)
    sha256 = digest.hexdigest()
    ipa_name = os.path.basename(args.ipa)
    download_url = f"{args.base_url.rstrip('/')}/{ipa_name}"

    app = {
        "name": name,
        "bundleIdentifier": bundle_id,
        "developerName": "MeriPlay",
        "subtitle": "个人媒体播放器（侧载）",
        "localizedDescription": (
            "融合开放订阅源与模块化站源的个人媒体播放器，"
            "支持 FongMi 订阅、GuoApp 站源模块（QuickJS 沙箱）与 BT/磁力边下边播。"
            "不内置任何内容来源，仅支持用户自行导入的合法授权来源。"
        ),
        "iconURL": f"{args.base_url.rstrip('/')}/icon.png",
        "tintColor": "8CC63F",
        "category": "entertainment",
        "appPermissions": [
            {"type": key, "usageDescription": info.get(key, ""), "enforced": True}
            for key in permissions
        ],
        "versions": [
            {
                "version": args.version,
                "buildVersion": args.build,
                "date": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                "localizedDescription": f"MeriPlay {args.version}（构建 {args.build}）",
                "downloadURL": download_url,
                "size": ipa_size,
                "sha256": sha256,
                "minOSVersion": min_os,
            }
        ],
    }

    with open(args.out, "w", encoding="utf-8") as f:
        json.dump({"name": "MeriPlay 美梨", "apps": [app]}, f, ensure_ascii=False, indent=2)

    # 合规断言：downloadURL 必须为 HTTPS（§3.3.5）
    assert download_url.startswith("https://"), "downloadURL 必须为 HTTPS"
    print(f"OK: {args.out}（bundle={bundle_id}, perms={permissions}）")


if __name__ == "__main__":
    main()
