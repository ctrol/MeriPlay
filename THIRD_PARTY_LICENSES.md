# 第三方许可声明（THIRD_PARTY_LICENSES.md）

MeriPlay（美梨）在「我的 › 关于与使用条款」页同步展示本清单。
侧载分发不含任何 GPL 组件本体；下方许可义务随对应库实际接入时生效。

| 组件 | 许可 | 用途 | 接入阶段 | 义务 |
| --- | --- | --- | --- | --- |
| QuickJS-NG **v0.19.0**（vendored 源码，`Sources/CQuickJS/`） | MIT | JS 模块 / JS 蜘蛛解释执行（纯解释器，无 JIT；静态编入；不含 quickjs-libc） | **已接入（M2-1）** | 版权声明已随 `LICENSE` 保留；关于页列明库名、版本与许可 |
| libtorrent **v2.0.16**（vendored 源码，`Sources/CLibtorrent/libtorrent/`） + Boost 1.84.0 头闭包（`Sources/CLibtorrent/boost/`） | BSD-3-Clause + Boost Software License 1.0 | BT/磁力边下边播（`LibtorrentEngine`，无 OpenSSL：内置 SHA-1/SHA-256/RC4） | **已接入（M2-3）** | 版权与许可声明随 `NOTICE.md` / `LICENSE` 保留；关于页列明库名、版本与许可 |
| MobileVLCKit 3.7.5（CocoaPods 精确锁定 `3.7.5`，见 `Podfile`） | LGPLv2.1 | 兼容解码引擎（MKV/AVI/TS/FLV/RTMP/RTSP），`VLCPlayerEngine` | **已接入（M2-2）** | **动态框架链接**（`use_frameworks! :linkage => :dynamic`，LGPL 允许的可替换方式）；官方二进制不含 GPL 插件；关于页列明库名、版本、许可与源码获取途径 |
| ZIPFoundation | MIT | GuoApp 模块 zip 安装 | M1 | 版权声明保留 |

**明确不打包**：
- drpy2 / dr_py 运行时本体（GPL-3.0）——drpy 规则文件视为外部数据，由 MeriPlay 自研兼容层解释执行；
- KSPlayer 默认版（GPL）；
- 任何 JAR 爬虫（TVBox 生态 JAR 内为 Android dex，设备端不可运行，见产品规划 §3.4）。

各组件版本号以仓库 `Packages/` 与 CI 构建日志为准；接入后在本文件补齐精确版本与版权行。
