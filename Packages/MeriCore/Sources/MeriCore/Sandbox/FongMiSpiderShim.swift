import Foundation

/// FongMi JS 蜘蛛方言兼容层（S-03 / §3.4 许可边界）。
///
/// **自研实现**（MeriPlay §3.4）：仅实现 drpy 规则所需的运行接口语义——
/// `pdfh / pdfa / pd / req / log / joinUrl` 与轻量 HTML 解析；**不打包 GPL-3.0 的
/// drpy2 运行时本体**。用户导入的蜘蛛 js 文件视为外部数据，由本兼容层在 QuickJS
/// 沙箱内解释执行。
///
/// 子集声明（v1）：
/// - 选择器链：`body&&.class&&a&&href`（`&&` 分段；末段 `Text` / `Html` / `Tag:x` /
///   属性名）；支持 `tag` / `.class` / `#id` / `tag.cls#id` / `[attr]` / `[attr=v]` 组合
/// - `req(url, options)` → `{content, headers, statusCode}`；`fetch` 为别名
/// - `pd(html, parse, baseUrl)` 相对地址补全；`joinUrl(base, rel)`
/// - `log(s)` → host.log（诊断台脱敏留存）
public enum FongMiSpiderShim {
    /// 注入 QuickJS 上下文的预置脚本（须先于蜘蛛代码求值）。
    public static let source = #"""
// ==== MeriSpider Compat Layer v1（自研，MIT，MeriPlay 项目一部分）====
var __mp = (function () {
  var VOID = { img:1, br:1, hr:1, input:1, meta:1, link:1, source:1, area:1,
               base:1, col:1, embed:1, track:1, wbr:1, param:1 };

  function Node(name, attrs) {
    this.name = name; this.attrs = attrs || {}; this.children = []; this.parent = null;
  }
  function TextNode(data) { this.isText = true; this.data = data; this.children = null; }
  function Doc() { this.name = null; this.attrs = {}; this.children = []; this.parent = null; }

  function parseAttrs(raw) {
    var attrs = {};
    if (!raw) return attrs;
    var re = /([a-zA-Z_:][-\w:.]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
    var m;
    while ((m = re.exec(raw)) !== null) {
      var key = m[1].toLowerCase();
      var val = (m[2] !== undefined) ? m[2] : (m[3] !== undefined ? m[3] : (m[4] !== undefined ? m[4] : null));
      if (!(key in attrs)) attrs[key] = val;
    }
    return attrs;
  }

  function parse(html) {
    var doc = new Doc();
    if (!html) return doc;
    var text = String(html);
    var stack = [doc];
    var re = /<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>|<!doctype[^>]*>|<\/([a-zA-Z][\w:-]*)\s*>|<([a-zA-Z][\w:-]*)([^>]*?)(\/)?>/g;
    var rawUntil = null;
    var pos = 0, m;
    function emitText(chunk) {
      if (chunk) {
        var top = stack[stack.length - 1];
        var node = new TextNode(chunk);
        node.parent = top;
        top.children.push(node);
      }
    }
    while (pos < text.length) {
      if (rawUntil) {
        // script/style 内部内容整体视为文本，避免其中的 "<" 破坏解析
        var closeAt = text.toLowerCase().indexOf('</' + rawUntil, re.lastIndex === undefined ? pos : re.lastIndex);
        if (closeAt < 0) { emitText(text.slice(pos)); break; }
        emitText(text.slice(pos, closeAt));
        re.lastIndex = pos = closeAt;
        rawUntil = null;
        continue;
      }
      re.lastIndex = pos;
      m = re.exec(text);
      if (m === null) { emitText(text.slice(pos)); break; }
      if (m.index > pos) emitText(text.slice(pos, m.index));
      pos = re.lastIndex;
      if (m[0].charAt(0) !== '<') { continue; }                 // 注释/CDATA/doctype 直接丢弃
      if (m[1] !== undefined) {                                  // 结束标签
        var endName = m[1].toLowerCase();
        for (var i = stack.length - 1; i > 0; i--) {
          if (stack[i].name === endName) { stack.length = i; break; }
        }
        continue;
      }
      var name = m[2].toLowerCase();
      var node = new Node(name, parseAttrs(m[3]));
      var top = stack[stack.length - 1];
      node.parent = top;
      top.children.push(node);
      var selfClosed = m[4] === '/';
      if (!selfClosed && !VOID[name]) {
        stack.push(node);
        if (name === 'script' || name === 'style') {
          // 内容整体视为文本：跳过正则，直接推进到闭合标签
          rawUntil = name;
          pos = re.lastIndex;
          continue;
        }
      }
    }
    return doc;
  }

  function textOf(node) {
    if (!node) return '';
    if (node.isText) return node.data;
    var out = '';
    var kids = node.children || [];
    for (var i = 0; i < kids.length; i++) out += textOf(kids[i]);
    return out;
  }

  function serializeOpen(node) {
    var s = '<' + node.name;
    for (var k in node.attrs) {
      var v = node.attrs[k];
      if (v === null || v === undefined) s += ' ' + k;
      else s += ' ' + k + '="' + String(v).replace(/"/g, '&quot;') + '"';
    }
    return s + '>';
  }

  function outerOf(node) {
    if (!node) return '';
    if (node.isText) return node.data;
    if (!node.name) { return innerOf(node); }
    return serializeOpen(node) + innerOf(node) + '</' + node.name + '>';
  }

  function innerOf(node) {
    if (!node) return '';
    if (node.isText) return node.data;
    var out = '';
    var kids = node.children || [];
    for (var i = 0; i < kids.length; i++) out += outerOf(kids[i]);
    return out;
  }

  // 选择器 → {tag, classes, id, attrs}
  function parseSel(sel) {
    var s = String(sel || '').trim();
    var out = { tag: null, classes: [], id: null, attrs: [] };
    var attrRe = /\[([-\w:.]+)(?:=(?:"([^"]*)"|'([^']*)'|([^\]\s]+)))?\]/g;
    var m;
    while ((m = attrRe.exec(s)) !== null) {
      out.attrs.push({
        key: m[1].toLowerCase(),
        val: (m[2] !== undefined) ? m[2] : (m[3] !== undefined ? m[3] : (m[4] !== undefined ? m[4] : null))
      });
    }
    s = s.replace(attrRe, ' ');
    var idM = s.match(/#([-\w:.]+)/);
    if (idM) { out.id = idM[1]; s = s.replace(idM[0], ' '); }
    var cls = s.match(/\.([-\w:.]+)/g);
    if (cls) {
      for (var i = 0; i < cls.length; i++) out.classes.push(cls[i].slice(1));
      s = s.replace(/\.([-\w:.]+)/g, ' ');
    }
    var rest = s.trim().toLowerCase();
    if (rest && rest !== '*') out.tag = rest;
    return out;
  }

  function matches(node, sel) {
    if (!node || node.isText || !node.name) return false;
    if (sel.tag && node.name !== sel.tag) return false;
    if (sel.id) {
      var id = node.attrs['id'];
      if (!id || String(id) !== sel.id) return false;
    }
    if (sel.classes.length) {
      var cls = String(node.attrs['class'] || '').split(/\s+/);
      for (var i = 0; i < sel.classes.length; i++) {
        if (cls.indexOf(sel.classes[i]) < 0) return false;
      }
    }
    for (var j = 0; j < sel.attrs.length; j++) {
      var a = sel.attrs[j];
      var v = node.attrs[a.key];
      if (v === undefined) return false;
      if (a.val !== null && String(v) !== a.val) return false;
    }
    return true;
  }

  // root 后代中匹配 sel 的全部元素（文档顺序，不含 root 自身）
  function descendants(root, sel) {
    var parsed = parseSel(sel);
    var out = [];
    function walk(node) {
      var kids = node.children || [];
      for (var i = 0; i < kids.length; i++) {
        var kid = kids[i];
        if (!kid.isText) {
          if (matches(kid, parsed)) out.push(kid);
          walk(kid);
        }
      }
    }
    if (root && !root.isText) walk(root);
    return out;
  }

  return { parse: parse, textOf: textOf, outerOf: outerOf, innerOf: innerOf,
           descendants: descendants, parseSel: parseSel, matches: matches };
})();

// 分段选择链求值：返回匹配元素节点数组（文档顺序去重）
function __elems(html, segs) {
  var doc = __mp.parse(html);
  var current = [doc];
  for (var i = 0; i < segs.length; i++) {
    var next = [];
    var seen = [];
    for (var j = 0; j < current.length; j++) {
      var found = __mp.descendants(current[j], segs[i]);
      for (var k = 0; k < found.length; k++) {
        if (seen.indexOf(found[k]) < 0) { seen.push(found[k]); next.push(found[k]); }
      }
    }
    current = next;
    if (!current.length) return [];
  }
  return current;
}

// drpy 语义 pdfh：末段 Text / Html / Tag:x / 属性名
function pdfh(html, parse) {
  var segs = String(parse || '').split('&&');
  if (!segs.length || !segs[0]) return '';
  var last = segs[segs.length - 1];
  var lt = last.toLowerCase();
  var mode = 'attr';
  if (lt === 'text') { mode = 'text'; segs.pop(); }
  else if (lt === 'html') { mode = 'html'; segs.pop(); }
  else if (/^tag:/i.test(last)) { mode = 'tag'; segs[segs.length - 1] = last.slice(4); }
  else { mode = 'attr'; segs.pop(); }   // 末段即属性名，不属于元素选择链
  if (!segs.length || !segs[0]) segs = ['body'];
  var els = __elems(html, segs);
  var el = els[0];
  if (!el) return '';
  if (mode === 'text') return __mp.textOf(el).replace(/\s+/g, ' ').trim();
  if (mode === 'html') return __mp.innerOf(el);
  if (mode === 'tag') return __mp.outerOf(el);
  var v = el.attrs[String(last).toLowerCase()];
  return (v === undefined || v === null) ? '' : String(v);
}

// drpy 语义 pdfa：返回匹配元素外层 html 数组
function pdfa(html, parse) {
  var segs = String(parse || '').split('&&');
  if (segs.length) {
    var last = segs[segs.length - 1];
    var lt = last.toLowerCase();
    if (lt === 'text' || lt === 'html') segs.pop();
    else if (/^tag:/i.test(last)) segs[segs.length - 1] = last.slice(4);
  }
  if (!segs.length || !segs[0]) segs = ['body'];
  var els = __elems(html, segs);
  var out = [];
  for (var i = 0; i < els.length; i++) out.push(__mp.outerOf(els[i]));
  return out;
}

// 相对地址补全
function joinUrl(base, rel) {
  if (rel === undefined || rel === null) return '';
  rel = String(rel).trim();
  if (!rel) return '';
  if (!base) return rel;
  base = String(base);
  if (/^\/\//.test(rel)) {
    var scheme = base.match(/^([a-zA-Z][\w+.-]*:)\/\//i);
    return (scheme ? scheme[1] : 'https:') + rel;
  }
  if (/^(https?:)?\/\//i.test(rel)) return rel;
  if (/^https?:\/\//i.test(base)) {
    if (rel.charAt(0) === '?') {
      // ?query 形态：替换当前路径的查询串
      return base.replace(/[#?].*$/, '') + rel;
    }
    if (rel.charAt(0) === '/') {
      var origin = base.match(/^(https?:\/\/[^\/?#]+)/i);
      return (origin ? origin[1] : '') + rel;
    }
    var dir = base.replace(/[#?].*$/, '').replace(/\/[^\/]*$/, '/');
    return dir + rel;
  }
  return rel;
}

function pd(html, parse, baseUrl) {
  return joinUrl(baseUrl, pdfh(html, parse));
}

// 二段式别名（drpy 兼容：pdfh2/pdfa2/pd2 本为带 baseUrl 变体，此处并入同语义）
function pdfh2(html, parse) { return pdfh(html, parse); }
function pdfa2(html, parse) { return pdfa(html, parse); }
function pd2(html, parse) { return pd(html, parse, (globalThis.__spider && globalThis.__spider.baseUrl) || ''); }

// 请求桥：req(url, options) → {content, headers, statusCode}；fetch 为别名
function req(u, options) {
  var url = (typeof u === 'string') ? u : (u && (u.url || u.href));
  if (!url) throw new Error('req: 缺少 url 参数');
  var opt = options || {};
  var headers = opt.headers || null;
  var method = String(opt.method || (opt.body !== undefined && opt.body !== null ? 'POST' : 'GET')).toUpperCase();
  var content;
  if (method === 'POST') {
    content = host.post(url, opt.body === undefined || opt.body === null ? '' : String(opt.body), headers);
  } else {
    content = headers ? host.get(url, headers) : host.get(url);
  }
  var text = (content === undefined || content === null) ? '' : String(content);
  return { content: text, result: text, headers: {}, statusCode: 200 };
}
var fetch = req;

function log(s) { try { host.log(s === undefined || s === null ? '' : String(s)); } catch (e) {} }
// ==== Compat Layer 结束 ====
"""#

}
