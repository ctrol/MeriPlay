// swift-tools-version:5.9
// MeriCore — MeriPlay 领域层：无 UI 依赖，可在 macOS/Linux CI 上直接 swift test。
import PackageDescription

let package = Package(
    name: "MeriCore",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "MeriCore", targets: ["MeriCore"])
    ],
    targets: [
        // QuickJS-NG v0.19.0（MIT）源码级 vendoring，见 Sources/CQuickJS/NOTICE.md。
        // 纯解释器、无 JIT；随 MeriCore 静态编入，沙箱唯一宿主出口为 Swift 注入的 host.*。
        .target(
            name: "CQuickJS",
            path: "Sources/CQuickJS",
            publicHeadersPath: ".",
            cSettings: [
                .define("_GNU_SOURCE")
            ]
        ),
        // libtorrent v2.0.16（BSD）+ Boost 头闭包 + mt_* C ABI 门面（M2-3 BT 边下边播），
        // 见 Sources/CLibtorrent/NOTICE.md。无 OpenSSL/GnuTLS（内置 SHA-1/SHA-256/RC4）。
        .target(
            name: "CLibtorrent",
            path: "Sources/CLibtorrent",
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("libtorrent/include"),
                .headerSearchPath("boost"),
                .headerSearchPath("try_signal"),
                .define("BOOST_ASIO_ENABLE_CANCELIO"),
                .define("BOOST_ASIO_NO_DEPRECATED"),
                .define("BOOST_ASIO_HAS_STD_CHRONO"),
                .define("BOOST_EXCEPTION_DISABLE"),
                .define("_FILE_OFFSET_BITS=64"),
                .define("TORRENT_BUILDING_LIBRARY"),
                .define("TORRENT_USE_I2P=0"),
                .define("_GNU_SOURCE")
            ],
            linkerSettings: [
                // libtorrent ip_notifier 在 Apple 平台用 SCDynamicStore 监听网络变化
                .linkedFramework("SystemConfiguration", .when(platforms: [.iOS, .macOS]))
            ]
        ),
        // 系统 zlib（原始 deflate 解压）：Swift 无内置 zlib 模块，
        // 用 systemLibrary 包装，Apple/Linux 一致。
        .systemLibrary(name: "CZlib", path: "Sources/CZlib"),
        .target(
            name: "MeriCore",
            dependencies: ["CQuickJS", "CLibtorrent", "CZlib"],
            path: "Sources/MeriCore",
            linkerSettings: [
                // GuoApp zip 导入使用系统 zlib 做原始 deflate 解压
                .linkedLibrary("z")
            ]
        ),
        .testTarget(
            name: "MeriCoreTests",
            dependencies: ["MeriCore", "CZlib"],
            path: "Tests/MeriCoreTests"
        )
    ],
    // CLibtorrent（libtorrent 2.x + Boost 头闭包）使用 C++17（参数顺序：须位于 targets 之后）
    cxxLanguageStandard: .cxx17
)
