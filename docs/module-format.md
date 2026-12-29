# MeriPlay 模块标准

站源与模块共四类来源，关系如下：

| 来源 | 包形态 | 内容 | 产出 |
|---|---|---|---|
| FongMi 订阅 | URL / JSON | 一份订阅含多个站点 | 点播 / 直播 / 解析 |
| GuoApp 模块 | zip：`manifest.json` + `main.js` | 单个站源，JS 沙箱运行 | 点播 |
| BT 模块 | zip：`manifest.json` | 单个磁力搜索站，声明式规则 | 磁力结果 → BT 下载 |
| 本地能力 | 无 | magnet: / .torrent 直开 | BT 下载 |

GuoApp 模块与 BT 模块共用同一套包形态与 manifest 字段，区别只在
`type` / `runtime` 与执行方式。导入入口一致：上传 zip、粘贴清单 JSON、
或填清单 / zip 的下载链接，先解析预检、确认域名白名单后导入。

## 通用字段

| 字段 | 必填 | 说明 |
|---|---|---|
| `id` | 是 | 模块唯一标识，如 `com.example.module`；同 id 导入即覆盖更新 |
| `name` | 是 | 显示名称 |
| `version` | 是 | 版本号，如 `1.0.0` |
| `description` | 否 | 一句话说明 |
| `type` | BT 必填 `bt`；GuoApp 可省略（默认点播，`live` 为直播） | 来源类型 |
| `runtime` | GuoApp 为 `js`；BT 为 `declarative` | 执行方式 |
| `api` | 否，默认 `1` | 接口版本，GuoApp 支持 1/2，BT 支持 1 |
| `adult` | 否，默认 `false` | 限制级标记，导入后默认禁用 |
| `hosts` | 是 | 域名白名单，支持 `*.example.com` 通配子域；模块所有网络请求只能访问白名单内域名 |
| `capabilities` | 否 | 能力声明，如 `["search"]`（增量声明，基础能力默认具备） |
| `baseUrl` | 否 | 模块默认站点地址；`hosts` 缺省时从它推导 |
| `sha256` | 否 | GuoApp：`main.js` 的 SHA-256，声明后导入时校验 |

约束：`id` / `name` / `version` 不能为空；`hosts` 不能为空（最小授权）；
未知字段会被忽略，方便向前兼容。旧格式（带 `"schema": "meriplay/v1"`
的清单、旧名 `bt-manifest.json`）继续兼容导入。

## GuoApp 模块（真实 GuoApp 写法）

zip 内平铺或单层目录均可：

```
my-module.zip
├── manifest.json
└── main.js
```

`manifest.json` 示例（见 `examples/guoapp-module/`）：

```json
{
  "id": "com.example.theater",
  "name": "示例剧场",
  "version": "1.0.0",
  "description": "示例站源",
  "runtime": "js",
  "api": 1,
  "adult": false,
  "hosts": ["www.example.local", "*.example.local"],
  "capabilities": ["search"],
  "baseUrl": "https://www.example.local"
}
```

`main.js` 在 QuickJS 沙箱中以 CommonJS 运行（无 JIT、无文件/进程能力），
导出：

```js
module.exports = {
  validCategory: function (category) {},        // 可选
  categories: function () {},                    // -> [{id, name}]
  catalogPage: function (page, category) {},     // -> {items: [drama], hasMore}
  search: function (page, query) {},             // -> {items: [drama], hasMore}
  detail: function (sourceId) {},                // -> {drama, chapters}
  resolveMedia: function (task) {}               // task.chapter 为章节对象 -> {url, referer}
};
```

drama 字段：`id`（`host.dramaId(sourceId)` 产物）、`source`（`host.source`）、
`sourceId`（原始 id，detail 回查用）、`title`、`cover`、`badge`、`score`，
详情可加 `desc` / `intro` / `onlineDate` / `tags` / `totalEpisode`。
chapter 字段：`id`（`host.chapterId(vid, key)`）、`source`、`title`、
`currentEpisode`、`videoUrl`。

宿主 API（唯一出口，网络经 hosts 白名单）：

- `host.fetch({url, method?, headers?, body?, timeoutMs?})` → `{status, body, headers}`；
  失败抛带 `status` / `body` 的 Error。
- `host.cacheGet(key)` / `host.cacheSet(key, value, ttlMs)`
- `host.source`、`host.dramaId(sourceId)`、`host.chapterId(vid, key)`
- `host.base64Encode(s)` / `host.base64Decode(s)` / `host.utf8Decode(s)` /
  `host.sha256(s)` / `host.log(s)`

## BT 磁力模块（声明式规则）

zip 内只有清单，不执行脚本（带 `main.js` 会被拒绝）：

```
my-bt-module.zip
└── manifest.json
```

`manifest.json` 示例（见 `examples/bt-module/`）：

```json
{
  "id": "com.example.bt.library",
  "name": "示例 BT 模块",
  "version": "1.0.0",
  "description": "用户自有站点的磁力搜索规则",
  "type": "bt",
  "runtime": "declarative",
  "api": 1,
  "adult": false,
  "hosts": ["bt.example.local", "*.bt.example.local"],
  "capabilities": ["search"],
  "search": {
    "url": "https://bt.example.local/search?q={keyword}",
    "page": "&page={page}",
    "selectors": {
      "row": ".result",
      "title": ".title",
      "size": ".size",
      "seeds": ".seeds",
      "magnet": "a.magnet@href"
    }
  }
}
```

`search` 约束：

- `url` 必填，http(s)，必须包含 `{keyword}` 占位符；其域名必须在 `hosts` 内。
- `page` 可选，声明时必须包含 `{page}`，第 2 页起追加到 `url` 后。
- `selectors.row` 必填（结果行）；`title` / `size` / `seeds` / `magnet` /
  `torrent` 可选，`magnet` 缺省时在行内正则扫描磁力链接。
- 选择器为 CSS 子集，属性取值用 `选择器@属性` 写法。

App 不内置任何公开磁力站或 Tracker；BT 模块只应指向用户自建或获授权的站点。
