import SwiftUI
import WebKit
import MeriCore

// SniffPlan 供 sheet(item:) 使用
extension ParseChainEngine.SniffPlan: Identifiable {
    public var id: URL { loadURL }
}

/// 嗅探解析流程（M3-1，P-09 type 0/2）：
/// WKWebView 加载 `parse.url + 播放页地址`，注入 JS 钩子（XHR/fetch/媒体元素）+
/// 导航回调捕获命中特征（.m3u8/.mp4/…）的媒体地址；命中即回调起播。
/// 说明：v1 仅注入主 frame；跨域 iframe 内的播放器需手动复制地址兜底。
struct SniffFlowView: View {
    @EnvironmentObject var model: AppModel
    let plan: ParseChainEngine.SniffPlan
    let onFound: (MediaSource) -> Void
    let onCancel: () -> Void

    @State private var candidates: [String] = []
    @State private var foundURL: String?

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if foundURL == nil { ProgressView().padding(.trailing, 4) }
                    Text(foundURL != nil ? "已捕获媒体地址" : "嗅探中（\(plan.parseName)）")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if let foundURL {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("真实播放地址：", systemImage: "checkmark.seal.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Theme.accent)
                        Text(foundURL)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(3)
                            .textSelection(.enabled)
                        Button {
                            onFound(MediaSource(
                                url: URL(string: foundURL)!,
                                headers: plan.headers,
                                format: .infer(urlString: foundURL),
                                parserName: plan.parseName,
                                title: "云解析 · \(plan.parseName)"
                            ))
                        } label: {
                            Text("开始播放")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Theme.accent)
                                .foregroundColor(.white)
                                .cornerRadius(12)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(14)
                }

                if candidates.count > 1 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("候选地址（手动选择）")
                            .font(.system(size: 12)).foregroundColor(.secondary)
                        ForEach(candidates, id: \.self) { candidate in
                            Button {
                                play(candidate)
                            } label: {
                                Text(candidate)
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                                    .background(Color(.secondarySystemGroupedBackground))
                                    .cornerRadius(8)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                }

                SniffWebView(plan: plan) { url in
                    handleCandidate(url)
                }
                .opacity(0.35)
                .overlay(alignment: .top) {
                    Text("解析页加载中（页面内容仅供嗅探，不展示交互）")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.85))
                        .padding(4)
                        .background(Color.black.opacity(0.5))
                        .cornerRadius(6)
                        .padding(8)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onCancel() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    func handleCandidate(_ url: String) {
        guard foundURL == nil else { return }
        guard plan.matches(url) else { return }
        // 非白名单内的地址仅记录为候选，不自动播放
        let host = URL(string: url)?.host ?? ""
        if !plan.allowedHosts.isEmpty,
           !plan.allowedHosts.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
            if !candidates.contains(url) { candidates.append(url) }
            return
        }
        foundURL = url
    }

    func play(_ url: String) {
        guard let target = URL(string: url) else { return }
        onFound(MediaSource(
            url: target,
            headers: plan.headers,
            format: .infer(urlString: url),
            parserName: plan.parseName,
            title: "云解析 · \(plan.parseName)"
        ))
    }
}

// MARK: - WKWebView 嗅探容器

struct SniffWebView: UIViewRepresentable {
    let plan: ParseChainEngine.SniffPlan
    let onCandidate: (String) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let handler = SniffScriptHandler(plan: plan, onCandidate: onCandidate)
        config.userContentController.add(handler, name: "meriplaySniff")
        config.javaScriptEnabled = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = handler
        webView.isOpaque = false
        webView.backgroundColor = .black
        context.coordinator.webView = webView
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard !context.coordinator.didLoad else { return }
        context.coordinator.didLoad = true
        var request = URLRequest(url: plan.loadURL)
        for (key, value) in plan.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        webView.load(request)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var webView: WKWebView?
        var didLoad = false
    }

    /// JS 消息与导航事件经同一 Coordinator 中转（避免代理循环持有）。
    final class SniffScriptHandler: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let plan: ParseChainEngine.SniffPlan
        let onCandidate: (String) -> Void

        init(plan: ParseChainEngine.SniffPlan, onCandidate: @escaping (String) -> Void) {
            self.plan = plan
            self.onCandidate = onCandidate
        }

        // JS → 原生：{"url": "..."}
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.name == "meriplaySniff" else { return }
            guard let body = message.body as? String,
                  let data = body.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let url = obj["url"] as? String else { return }
            DispatchQueue.main.async { [onCandidate] in
                onCandidate(url)
            }
        }

        // 导航地址直接嗅探（跳转 / 重定向）
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url?.absoluteString,
               plan.matches(url) {
                DispatchQueue.main.async { [onCandidate] in
                    onCandidate(url)
                }
            }
            decisionHandler(.allow)
        }

        // 页面就绪后注入嗅探钩子
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript(Self.sniffScript(patterns: plan.patterns), completionHandler: nil)
        }

        /// 嗅探 JS：XHR/fetch/媒体元素/链接扫描 + 周期复查，命中特征即回传。
        static func sniffScript(patterns: [String]) -> String {
            let patternsJSON = (try? JSONSerialization.data(withJSONObject: patterns))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            return """
            (function(){
              var patterns = \(patternsJSON);
              var found = {};
              function report(u){
                if (!u) return;
                u = String(u);
                if (found[u]) return;
                var l = u.toLowerCase();
                for (var i = 0; i < patterns.length; i++) {
                  if (l.indexOf(patterns[i].toLowerCase()) >= 0) {
                    found[u] = 1;
                    try { webkit.messageHandlers.meriplaySniff.postMessage(JSON.stringify({url: u})); } catch (e) {}
                    return;
                  }
                }
              }
              setInterval(function(){
                try {
                  document.querySelectorAll('video,audio,source').forEach(function(el){
                    if (el.src) report(el.src);
                    if (el.currentSrc) report(el.currentSrc);
                  });
                  document.querySelectorAll('iframe').forEach(function(f){ if (f.src) report(f.src); });
                } catch (e) {}
              }, 800);
              var origOpen = XMLHttpRequest.prototype.open;
              XMLHttpRequest.prototype.open = function(m, u){ report(u); return origOpen.apply(this, arguments); };
              var origFetch = window.fetch;
              if (origFetch) {
                window.fetch = function(input){
                  try { report(typeof input === 'string' ? input : (input && input.url)); } catch (e) {}
                  return origFetch.apply(this, arguments);
                };
              }
            })();
            """
        }
    }
}
