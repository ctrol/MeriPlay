# MeriPlay（美梨）

面向 iOS 侧载的个人媒体播放器。融合 [FongMi/TV](https://github.com/FongMi/TV) 的开放订阅源能力与 [Xanerix/guoapp](https://github.com/Xanerix/guoapp) 的模块化站源体验，并扩展 BT/磁力边下边播。

- 产品规划：见仓库上层 `MeriPlay-产品规划.md`（v1.9）
- 界面原型：见 `MeriPlay-界面原型.html`（v1.7）

## 仓库结构

```
project.yml                 XcodeGen 工程定义（.xcodeproj 不入仓，CI 生成）
Podfile                     MobileVLCKit 3.7.5（LGPL-2.1 动态框架链接；Pods/ 不入仓）
Packages/MeriCore/          领域层（无 UI 依赖；macOS/Linux 可 swift test）
  Sources/CQuickJS/         QuickJS-NG v0.19.0 vendored 源码（MIT，见 NOTICE.md）
  Sources/CLibtorrent/      libtorrent v2.0.16 + Boost 1.84 头闭包 + mt_* C ABI 门面（BSD/BSL，见 NOTICE.md）
  Sources/MeriCore/Sandbox/ QuickJS C 桥接（内存配额/超时中断/host.*）+ 模块引擎工厂
                            + FongMiSpiderShim/Engine（M2-4 自研 drpy 兼容层与蜘蛛方言）
                            + FongMiVodHTTPEngine（type 0/1/4 CatVod JSON 直连）
  Sources/MeriCore/CloudBridge/ CloudBridgeClient（M2-5 用户自建云桥客户端）
  Sources/MeriCore/BT/      LibtorrentEngine + POSIXStreamServer（127.0.0.1 byte-range 边下边播）
App/                        SwiftUI 目标（iOS 15.5+）
  Players/                  MeriPlayerEngine 协议 + SystemPlayerEngine(AVPlayer) + VLCPlayerEngine(MobileVLCKit)
docs/module-format.md       模块标准（GuoApp / BT 包形态、字段与约束）
examples/                   合规示例（占位地址，不含真实站源/Tracker；fongmi-spider.js 为蜘蛛契约样例）
scripts/                    gen-altstore.py / compliance-scan.sh / verify-examples.py
.github/workflows/build.yml CI：测试 → 未签名 IPA → altstore.json → Release
```

- **M2-1 QuickJS-NG**：模块 `main.js` 在沙箱内以 CommonJS 解释执行，内存配额 16 MB、
  单次执行超时 8 s，网络仅经 `host.get/getJson/post`（域名白名单过滤）。
- **M2-2 双播放引擎**：`MeriPlayerEngine` 统一协议；自动档按格式判定
  （HLS/MP4/MOV → AVPlayer；MKV/AVI/TS/FLV/RTMP/RTSP → MobileVLCKit），
  失败自动降级且进度继承；系统引擎支持画中画（PiP）。
- **M2-3 BT 边下边播**：libtorrent 2.x 源码级 vendoring（无 OpenSSL，内置哈希），
  磁力/.torrent 入列 → 元数据 → 视频文件头尾预载（moov atom 策略）→
  `POSIXStreamServer` 对 127.0.0.1 提供 HTTP Range（206）流式响应，AVPlayer/VLC 直接起播。
- **M2-4 FongMi JS 蜘蛛方言**：type 3 `.js` / `js:` 蜘蛛在 QuickJS 执行；自研
  MeriSpider Compat Layer（pdfh/pdfa/pd/joinUrl/req，**非 drpy2 本体**，规避 GPL-3.0）；
  `init/homeContent/categoryContent/detailContent/searchContent/playerContent`
  六契约映射统一模型；`vodHTTP` 站点走 CatVod JSON 直连引擎。
- **M2-5 云桥客户端**：`csp_*` JAR 站点由用户自部署服务端运行，App 按 MeriPlay
  云桥协议 v1（`/v1/ping` + 五站点端点，Bearer Token）消费 CatVod Result JSON；
  仅允许 HTTPS（局域网调试放行私网地址）；「我的 → 云桥」配置页。
- **M3-1 FongMi 云解析链**：订阅 `parses` 随导入持久化；`ParseChainEngine` 对
  needsParse 播放页地址按序解析——type 1/2 JSON 直链（`url`/`url_enc`/`data.url`
  三形态）、type 0/2 嗅探交由 `SniffWebView`（WKWebView JS 注入：XHR/fetch 钩子 +
  媒体元素扫描，命中 `.m3u8/.mp4/…` 自动回传起播，非白名单地址降级手动候选）。
- **M3-2 BT 磁力搜索**：`BtRuleParser v1` 声明式规则执行——`MiniHTML`（纯 Swift
  迷你 HTML 解析器 + drpy 语义选择器，与 JS shim 同语义）按 `bt-manifest.json`
  的 `search.url/{keyword}/{page}` 与 `selectors` 抽取磁力结果；搜索页「BT 模块」
  范围真实搜索，「入列」一键创建 libtorrent 边下边播任务。

## 本地开发

```bash
# 生成 Xcode 工程并集成 pods
brew install xcodegen && xcodegen generate
pod install --repo-update
open MeriPlay.xcworkspace

# 仅跑核心库测试（无需 Xcode 工程即可在 macOS/Linux 执行）
cd Packages/MeriCore && swift test

# 校验示例清单契约
python3 scripts/verify-examples.py
```

## 发布

推送 `v*` tag（与 `VERSION` 一致）触发 CI：模拟器测试 → `CODE_SIGNING_ALLOWED=NO` 真机归档 → 未签名 IPA → 合规扫描 → `altstore.json`（从 IPA 反向抽取 appPermissions）→ GitHub Release。AltStore/SideStore 用户自签安装，Bundle ID 固定 `com.meriplay.ios`。

## 合规要点

App 本体不内置、不存储、不分发任何站源代码、Tracker、磁力索引或影视内容；全部来源由用户自行导入（FongMi 订阅 / GuoApp 模块 / BT 清单 / 本地种子），模块 JS 在 QuickJS-NG 沙箱解释执行，网络仅经域名白名单。首次启动强制阅读条款。
