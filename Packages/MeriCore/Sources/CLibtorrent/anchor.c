// anchor：使 SPM 将本 target 视为 C/C++ 混合目标。
// 混合目标的 modulemap 不带 requires cplusplus，Swift 侧因此能以
// 纯 C 语义导入 meri_torrent.h（mt_* C ABI），而 .cpp 实现照常编译并链接。
int mt_anchor_symbol(void) { return 0; }
