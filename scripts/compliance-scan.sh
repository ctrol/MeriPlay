#!/usr/bin/env bash
# IPA 合规扫描（§3.3.5）。用法：compliance-scan.sh <解包后的 MeriPlay.app 路径>
set -euo pipefail

APP="${1:?用法: compliance-scan.sh <MeriPlay.app 路径>}"
FAIL=0

fail() { echo "FAIL: $1"; FAIL=1; }
ok()   { echo "OK: $1"; }

# 1. Bundle ID 固定（AltStore 重签后更新不丢数据）
PLIST="$APP/Info.plist"
if /usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$PLIST" 2>/dev/null | grep -q "com.meriplay.ios"; then
  ok "Bundle ID = com.meriplay.ios"
else
  fail "Bundle ID 不符合预期"
fi

# 2. IPA 内不得包含可执行代码模块 / 私钥 / 描述文件 / 站源清单（§3.3.4）
if [ -n "$(find "$APP" \( -name "*.jar" -o -name "main.js" -o -name "*.mobileprovision" -o -name "manifest.json" -o -name "bt-manifest.json" \) -print -quit)" ]; then
  fail "发现违禁文件（jar/main.js/manifest/描述文件）"
else
  ok "无违禁文件（模块与脚本均为用户运行时导入）"
fi

# 3. 私钥文件
if [ -n "$(find "$APP" \( -name "*.pem" -o -name "*.p12" -o -name "*.key" \) -print -quit)" ]; then
  fail "发现疑似私钥文件"
else
  ok "无私钥文件"
fi

# 4. 本地化（中文名「美梨」在 zh-Hans）
if [ -d "$APP/zh-Hans.lproj" ] || /usr/libexec/PlistBuddy -c "Print :CFBundleLocalizations" "$PLIST" 2>/dev/null | grep -q zh-Hans; then
  ok "包含 zh-Hans 本地化"
else
  echo "WARN: 建议补充 zh-Hans 本地化（CFBundleDisplayName 中文名「美梨」）"
fi

# 5. 权限文案最小化：只允许 LocalNetwork（§3.3.3 最小 entitlements）
FOUND_PERMS=$(/usr/libexec/PlistBuddy -c "Print" "$PLIST" 2>/dev/null | grep -c "UsageDescription" || true)
if [ "$FOUND_PERMS" -le 3 ]; then
  ok "权限声明最小化（$FOUND_PERMS 项 UsageDescription）"
else
  echo "WARN: UsageDescription 数量偏多（$FOUND_PERMS），请核对是否超出最小权限"
fi

# 6. VLCKit（LGPL-2.1）：必须以动态框架嵌入（M2-2）
if [ -d "$APP/Frameworks/MobileVLCKit.framework" ]; then
  ok "MobileVLCKit 以动态框架嵌入（LGPL-2.1 允许的链接方式）"
else
  # 双引擎设计中 VLCKit 为必备引擎；缺失说明 pod 集成失败
  fail "未发现 MobileVLCKit 动态框架（Podfile 未生效或链接方式错误）"
fi

if [ "$FAIL" -ne 0 ]; then
  exit 1
fi
echo "合规扫描通过"
