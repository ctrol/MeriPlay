// 示例 GuoApp 站源模块（真实 GuoApp 写法，见 docs/module-format.md）
// 占位数据，不指向任何真实内容；网络只能经 host.fetch（hosts 白名单）。
var DEMO = [
  { sourceId: "demo-001", title: "示例影片 A（占位）", category: "1" },
  { sourceId: "demo-002", title: "示例影片 B（占位）", category: "2" }
];

function makeDrama(item) {
  return {
    id: host.dramaId(item.sourceId),
    source: host.source,
    sourceId: item.sourceId,
    title: item.title,
    cover: "",
    badge: "演示"
  };
}

module.exports = {
  validCategory: function (category) {
    return category === "" || category === "1" || category === "2";
  },
  categories: function () {
    return [{ id: "1", name: "电影" }, { id: "2", name: "剧集" }];
  },
  catalogPage: function (page, category) {
    var items = DEMO.filter(function (item) {
      return !category || item.category === category;
    }).map(makeDrama);
    return { items: items, hasMore: false };
  },
  search: function (page, query) {
    var items = DEMO.filter(function (item) {
      return item.title.indexOf(query) >= 0;
    }).map(makeDrama);
    return { items: items, hasMore: false };
  },
  detail: function (sourceId) {
    var item = DEMO.filter(function (it) { return it.sourceId === sourceId; })[0];
    if (!item) throw new Error("条目不存在");
    var drama = makeDrama(item);
    drama.desc = "演示条目：不指向任何真实内容。";
    return {
      drama: drama,
      chapters: [1, 2].map(function (ep) {
        return {
          id: host.chapterId(sourceId, "1-" + ep),
          source: host.source,
          title: "第" + ep + "集",
          currentEpisode: String(ep),
          videoUrl: "/w/" + sourceId + "-1-" + ep + ".html"
        };
      })
    };
  },
  resolveMedia: function (task) {
    var chapter = (task && task.chapter) || {};
    if (!chapter.videoUrl) throw new Error("缺少播放地址");
    return {
      url: "https://www.example.local/demo/media.mp4",
      referer: "https://www.example.local/"
    };
  }
};
