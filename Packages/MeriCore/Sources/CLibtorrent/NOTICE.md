# CQuickJS 等同级：C 库 vendoring 说明（CLibtorrent）

本目录以**源码级 vendoring** 方式引入 libtorrent 2.x（BSD-3-Clause）、其 Boost 头文件闭包子集（Boost Software License 1.0）与 try_signal 辅助模块（BSD-3-Clause），供 MeriCore 的 BT 边下边播（M2-3）使用。与 QuickJS（CQuickJS）同款方案：不分发二进制，CI / 本地构建现场编译，版本由 tag + tarball SHA-256 锚定。

## 版本锚定

| 组件 | 版本 | 锚定 |
| --- | --- | --- |
| libtorrent（rasterbar） | **v2.0.16** | tag `v2.0.16`，tarball SHA-256 `8463b8d786141c3923dbf54ab34e5c3312af9913b591239cb0e30f66ead34b9b` |
| Boost（头文件闭包子集） | **1.84.0** | tag `boost-1.84.0`（modular git 浅克隆） |
| try_signal | 随 libtorrent v2.0.16 tarball | `deps/try_signal` |
| mt_* C ABI 门面 | 本仓库自研 | `include/meri_torrent.h` + `meri_torrent.cpp` |

## 目录结构

- `include/` — 对 Swift 暴露的唯一公开头 `meri_torrent.h`（C ABI 门面）
- `libtorrent/include/` + `libtorrent/src/` — libtorrent 源码（含 `src/kademlia/`、`src/ed25519/`）
- `boost/` — libtorrent 编译所需的 Boost 头闭包（2552+ 头，含 mpl 预生成目录）
- `try_signal/` — POSIX 信号安全辅助（mmap_storage 依赖）
- `meri_torrent.cpp` — 门面实现

## 编译定义（Package.swift 同步）

`BOOST_ASIO_ENABLE_CANCELIO` / `BOOST_ASIO_NO_DEPRECATED` / `BOOST_ASIO_HAS_STD_CHRONO` /
`BOOST_EXCEPTION_DISABLE` / `_FILE_OFFSET_BITS=64` / `TORRENT_BUILDING_LIBRARY` / `TORRENT_USE_I2P=0`

**关键兼容性事实**（本沙箱已实测）：
- 不定义 `TORRENT_USE_OPENSSL` / `TORRENT_USE_GNUTLS` 时，libtorrent 使用内置 SHA-1/SHA-256/RC4，**零外部密码库依赖**
- `BOOST_ASIO_NO_DEPRECATED` 是 GCC 13 / clang 18 下 `polymorphic_socket`（boost::variant lambda visitor）编译通过**必需**的 define（官方 CMake 同款）
- 语言标准 C++17（wrapper 使用 `std::filesystem`）

## 升级流程

1. 下载新 tag tarball，校验 SHA-256
2. 替换 `libtorrent/`；重新收集 Boost 闭包（扫描 `#include <boost/...>` 递归闭包 + mpl 预生成目录整拷）
3. 重跑本沙箱/CI 编译 + `meri_torrent.h` 冒烟测试
4. 更新本文件锚定信息与 `THIRD_PARTY_LICENSES.md`
