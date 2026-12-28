// MeriPlay FongMi JS 蜘蛛示例（合规演示：纯占位数据，无真实站源）
//
// 运行环境：MeriPlay QuickJS-NG 沙箱（M2-4）
//   - 宿主预注入 MeriSpider Compat Layer：pdfh / pdfa / pd / joinUrl / req / log
//   - init(cfg) 收到 {type:"meriplay", ext:<站点 ext>}
//   - 网络仅可访问站点 api/ext 声明的域名（host.* 白名单出口）
//   - 内存配额 16 MB、单次执行 8 s 中断
//
// 契约：init / homeContent / homeVideoContent / categoryContent /
//       detailContent / searchContent(Page) / playerContent（FongMi Spider 语义）

var SITE = 'https://demo.example.local';

var DATA = {
  d: [{ vod_id: 's1', vod_name: '演示剧集', vod_pic: SITE + '/pic/s1.jpg', vod_remarks: '更新至2集',
        vod_content: '蜘蛛示例数据', vod_actor: '甲,乙',
        vod_play_from: '演示线路$$$备用线路',
        vod_play_url: '第1集$' + SITE + '/play/s1e1.mp4#第2集$' + SITE + '/play/s1e2.mp4$$$备$' + SITE + '/play/s1-alt.mp4' }]
};

var CLASSES = [{ type_id: 'd', type_name: '剧集' }, { type_id: 'mv', type_name: '电影' }];

function init(cfg) {
  log('spider init, ext=' + (cfg && cfg.ext));
  return {};
}

function homeContent(filter) {
  return {
    class: CLASSES,
    filters: { d: [{ key: '剧情', name: '剧情', value: [{ n: '全部', v: '' }, { n: '悬疑', v: '悬疑' }] }] }
  };
}

function homeVideoContent() {
  return { list: [{ vod_id: 's1', vod_name: '演示剧集', vod_pic: SITE + '/pic/s1.jpg', vod_remarks: '推荐' }] };
}

function categoryContent(tid, pg, filter, extend) {
  // 演示 pdfh 用法：从占位列表页 HTML 提取条目（真实蜘蛛用 req(url) 抓取）
  var html = "<body><ul class='list'><li class='item'><a href='/play/s1.mp4'>演示剧集</a><em>2集</em></li></ul></body>";
  var title = pdfh(html, 'body&&.list&&.item&&a&&Text');
  var play = pd(html, 'body&&.list&&.item&&a&&href', SITE + '/vod/index.html');
  log('category ' + tid + ' pg' + pg + ' -> ' + title + ' @ ' + play);
  return { list: DATA[tid] || [], pagecount: 1 };
}

function detailContent(id) {
  var found = DATA.d.filter(function (it) { return it.vod_id === id; });
  return { list: found.length ? found : [] };
}

function searchContent(key, quick) {
  return { list: DATA.d.filter(function (it) { return it.vod_name.indexOf(key) >= 0; }) };
}

function playerContent(flag, id, vipFlags) {
  return { code: 1, parse: 0, url: id, header: { 'Referer': SITE + '/' } };
}
