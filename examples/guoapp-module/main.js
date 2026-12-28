// 示例 GuoApp 站源模块 main.js（api 2，CommonJS 同步导出）
// 契约：categories() / catalogPage(category, page) / detail(id) / resolveMedia(episodeId)
// 能力边界：本脚本运行在 MeriPlay QuickJS-NG 沙箱（无 JIT、无文件/进程能力），
// 所有网络请求必须经 host.get/host.post（域名白名单过滤），不得直连。
"use strict";

var DEMO = [
  {
    id: "demo-001",
    title: "示例影片 A（占位，无真实内容）",
    category: "movie",
    episodes: ["第1集", "第2集"],
    playUrl: "https://api.example.local/demo/media/a.mp4"
  },
  {
    id: "demo-002",
    title: "示例影片 B（占位，无真实内容）",
    category: "series",
    episodes: ["第1集", "第2集", "第3集"],
    playUrl: "https://api.example.local/demo/media/b.mp4"
  }
];

function categories() {
  host.log("[demo] categories");
  return [
    { id: "movie", name: "电影" },
    { id: "series", name: "剧集" }
  ];
}

function catalogPage(category, page) {
  host.log("[demo] catalogPage " + category + " p" + page);
  var list = DEMO.filter(function (item) { return item.category === category; });
  return { list: list, hasMore: false };
}

function detail(id) {
  host.log("[demo] detail " + id);
  var item = DEMO.find(function (it) { return it.id === id; });
  if (!item) return null;
  return {
    id: item.id,
    title: item.title,
    cover: "",
    desc: "演示条目：不指向任何真实内容。",
    episodes: item.episodes.map(function (name, index) {
      return { id: item.id + ":" + index, name: name };
    })
  };
}

function resolveMedia(episodeId) {
  host.log("[demo] resolveMedia " + episodeId);
  var parts = String(episodeId).split(":");
  var item = DEMO.find(function (it) { return it.id === parts[0]; });
  if (!item) return null;
  // 网络请求示例（会被白名单过滤）：
  // var res = host.getJson("https://api.example.local/demo/resolve?id=" + parts[0]);
  return { url: item.playUrl, headers: { "Referer": "https://api.example.local/" } };
}

module.exports = {
  categories: categories,
  catalogPage: catalogPage,
  detail: detail,
  resolveMedia: resolveMedia
};
