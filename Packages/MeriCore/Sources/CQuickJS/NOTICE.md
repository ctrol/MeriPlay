# CQuickJS — vendored QuickJS-NG

Upstream: <https://github.com/quickjs-ng/quickjs>
Tag: `v0.19.0`（MIT，见同目录 `LICENSE`）
Tarball SHA-256: `99e20b45dc75293abad3a795957de1a5302e16bdbc707c93550aaf20c9891baf`

## 打包文件清单（4 个 .c + 全部依赖头 + LICENSE）

`quickjs.c` / `dtoa.c` / `libregexp.c` / `libunicode.c` 及其全部头文件
（含 builtin-*.h 内置 JS 头与 quickjs-c-atomics.h）。**未包含** `quickjs-libc`
（stdio/文件系统/进程能力——沙箱不需要，也不应暴露）与 qjs/qjsc CLI。

## 与预编译 xcframework 方案的取舍（产品规划 §8.2 M2-1，✅ 已落地）

- 原计划按 tag+SHA-256 下载预编译 XCFramework；落地改为**源码级 vendoring**：
  - SPM / XcodeGen 均按当前架构（arm64 设备、模拟器、CI macOS/Linux）现场编译，
    免除按平台分发二进制的维护面；
  - 上游仍由本文件按 tag + tarball SHA-256 锚定，升级流程 =
    改 tag → 下载 → 核对哈希 → 替换文件 → 重跑 `swift test`；
  - QuickJS 为纯解释器、无 JIT、无内嵌汇编可执行段，源码编译产物即
    常规静态链接代码，符合 iOS「运行时不加载新 Mach-O」边界（§0）。
- 移除 libc 部分即天然收窄沙箱能力面：脚本没有 `std.println`/文件/进程 API，
  唯一宿主出口是 Swift 桥接注入的 `host.*` 对象。

## 安全配额（Swift 桥接层设置，见 SandboxLimits）

- `JS_SetMemoryLimit`：默认 16 MB
- `JS_SetInterruptHandler`：单次执行超时默认 8 s（返回 1 中断执行并销毁上下文）
- 无 JIT、无文件、无进程、无动态加载；网络仅经 `host.get/getJson/post`（域名白名单）
