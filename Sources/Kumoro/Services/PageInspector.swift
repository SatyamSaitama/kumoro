import AppKit
import WebKit

/// Agents' eyes for what they build: loads a page (local server or file) in an off-screen web view, optionally runs
/// a script (click, type, navigate), and reports console errors, failed loads, the visible text and a screenshot.
@MainActor
final class PageInspector: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    struct Report {
        var title = ""
        var finalURL = ""
        var errors: [String] = []
        var warnings: [String] = []
        var failedLoads: [String] = []
        var text = ""
        var elementCount = 0
        var scriptResult: String?
        var screenshot: Data?
        var loadError: String?

        var summary: String {
            var s = "Page: \(title.isEmpty ? "(no title)" : title) — \(finalURL)\n"
            if let loadError { s += "LOAD FAILED: \(loadError)\n" }
            s += "Console errors (\(errors.count)):" + (errors.isEmpty ? " none\n" : "\n" + errors.prefix(20).map { "- \($0)" }.joined(separator: "\n") + "\n")
            if !warnings.isEmpty { s += "Console warnings (\(warnings.count)):\n" + warnings.prefix(8).map { "- \($0)" }.joined(separator: "\n") + "\n" }
            s += "Failed resource loads (\(failedLoads.count)):" + (failedLoads.isEmpty ? " none\n" : "\n" + failedLoads.prefix(15).map { "- \($0)" }.joined(separator: "\n") + "\n")
            if let scriptResult { s += "Script result: \(scriptResult)\n" }
            s += "Elements on page: \(elementCount)\nVisible text (start):\n\(text.prefix(2_500))"
            return s
        }
    }

    private var window: NSWindow?
    private var web: WKWebView?
    private var report = Report()
    private var loaded: CheckedContinuation<Void, Never>?

    private static let hook = """
    (function(){
      const send = (level, msg) => { try { window.webkit.messageHandlers.lc.postMessage({level, msg: String(msg).slice(0, 500)}); } catch(e) {} };
      const fmt = a => Array.from(a).map(x => { try { if (x instanceof Error) return x.name + ': ' + x.message + (x.stack ? ' @ ' + String(x.stack).split('\\n')[0] : ''); return typeof x === 'object' ? JSON.stringify(x) : String(x); } catch(e) { return String(x); } }).join(' ');
      const oe = console.error, ow = console.warn;
      console.error = function(){ send('error', fmt(arguments)); oe.apply(console, arguments); };
      console.warn = function(){ send('warn', fmt(arguments)); ow.apply(console, arguments); };
      window.addEventListener('error', e => {
        const t = e.target;
        if (t && t !== window && (t.src || t.href)) send('load', (t.tagName || '') + ' ' + (t.src || t.href));
        else send('error', (e.message || (e.error && String(e.error)) || 'Error') + (e.filename ? ' at ' + e.filename.split('/').pop() + ':' + e.lineno : ''));
      }, true);
      window.addEventListener('unhandledrejection', e => send('error', 'Unhandled promise rejection: ' + ((e.reason && (e.reason.stack || e.reason.message)) || e.reason)));
      const of = window.fetch;
      if (of) window.fetch = function(){ return of.apply(this, arguments).then(r => { if (!r.ok) send('load', r.status + ' ' + r.url); return r; }, err => { send('load', 'fetch failed ' + (arguments[0] && arguments[0].url || arguments[0])); throw err; }); };
    })();
    """

    /// `target` is an http(s) URL or a path to an HTML file inside `root`.
    static func inspect(_ target: String, root: URL, script: String?, width: Int = 1280, height: Int = 800) async -> Report {
        let p = PageInspector()
        return await p.run(target, root: root, script: script, width: width, height: height)
    }

    private func run(_ target: String, root: URL, script: String?, width: Int, height: Int) async -> Report {
        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: Self.hook, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.add(self, name: "lc")
        config.userContentController = ucc
        config.websiteDataStore = .nonPersistent()
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let web = WKWebView(frame: frame, configuration: config)
        web.navigationDelegate = self
        // A real (but invisible, off-screen) window so WebKit lays out, paints and runs timers normally.
        let win = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.alphaValue = 0.01
        win.ignoresMouseEvents = true
        win.contentView = web
        win.orderBack(nil)
        self.window = win
        self.web = web
        defer {
            ucc.removeScriptMessageHandler(forName: "lc")
            win.orderOut(nil)
            win.contentView = nil
            self.window = nil
            self.web = nil
        }

        let isWeb = target.hasPrefix("http://") || target.hasPrefix("https://")
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            loaded = c
            if isWeb, let url = URL(string: target) {
                web.load(URLRequest(url: url, timeoutInterval: 20))
            } else {
                let file = root.appendingPathComponent(target.replacingOccurrences(of: "file://", with: "")).standardizedFileURL
                guard file.path.hasPrefix(root.standardizedFileURL.path), FileManager.default.fileExists(atPath: file.path) else {
                    report.loadError = "No such file in the project folder: \(target)"
                    finishLoad(); return
                }
                web.loadFileURL(file, allowingReadAccessTo: root)
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(20))
                if self?.loaded != nil { self?.report.loadError = self?.report.loadError ?? "Timed out after 20 s"; self?.finishLoad() }
            }
        }
        try? await Task.sleep(for: .milliseconds(1_500))   // let scripts render, fetch and animate

        if let script, !script.trimmingCharacters(in: .whitespaces).isEmpty {
            do {
                let r = try await web.callAsyncJavaScript("return await (async () => { \(script) })();", contentWorld: .page)
                report.scriptResult = r.map { String(describing: $0).prefix(1_000).description } ?? "done"
            } catch {
                report.scriptResult = "Script error: \(error.localizedDescription)"
                report.errors.append("Your script failed: \(error.localizedDescription)")
            }
            try? await Task.sleep(for: .milliseconds(1_200))
        }

        report.title = web.title ?? ""
        report.finalURL = web.url?.absoluteString ?? target
        if let text = try? await web.evaluateJavaScript("document.body ? document.body.innerText : ''") as? String { report.text = text }
        if let n = try? await web.evaluateJavaScript("document.getElementsByTagName('*').length") as? Int { report.elementCount = n }

        let cfg = WKSnapshotConfiguration()
        cfg.snapshotWidth = NSNumber(value: min(width, 1024))
        if let img = try? await web.takeSnapshot(configuration: cfg) {
            report.screenshot = Self.png(img, maxWidth: 1024)
        }
        if report.errors.contains("Script error."), !(target.hasPrefix("http")) {
            report.errors.append("(Details are hidden for file:// pages — serve the folder with a local server, e.g. python3 -m http.server 8000, and inspect http://localhost:8000/ to see full error messages.)")
        }
        return report
    }

    /// Downscales to real pixels (snapshots come back at Retina scale) and encodes PNG.
    private static func png(_ img: NSImage, maxWidth: Int) -> Data? {
        let w = min(maxWidth, Int(img.size.width)), h = Int(img.size.height * CGFloat(w) / max(1, img.size.width))
        guard w > 0, h > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                      bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    private func finishLoad() {
        let c = loaded
        loaded = nil
        c?.resume()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishLoad() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report.loadError = error.localizedDescription; finishLoad()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        report.loadError = error.localizedDescription; finishLoad()
    }

    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let level = body["level"] as? String, let msg = body["msg"] as? String else { return }
        MainActor.assumeIsolated {
            switch level {
            case "error": if report.errors.count < 50 { report.errors.append(msg) }
            case "warn": if report.warnings.count < 30 { report.warnings.append(msg) }
            default: if report.failedLoads.count < 30 { report.failedLoads.append(msg) }
            }
        }
    }
}
