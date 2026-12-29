// MeriPlay QuickJS 桥接补充：JS_UNDEFINED / JS_EXCEPTION 是展开为结构体
// 复合字面量（JS_MKVAL）的宏，Clang importer 不导入 Swift，故以 static inline
// 函数形式暴露等价的特殊值（与 CLibtorrent 的 mt_* C ABI 门面同一思路）。
#ifndef MERI_QUICKJS_SHIM_H
#define MERI_QUICKJS_SHIM_H

#include "quickjs.h"

static inline JSValue meri_js_undefined(void) { return JS_UNDEFINED; }
static inline JSValue meri_js_exception(void) { return JS_EXCEPTION; }
static inline int meri_js_is_null_or_undefined(JSValue v) {
    return JS_IsNull(v) || JS_IsUndefined(v);
}

#endif /* MERI_QUICKJS_SHIM_H */
