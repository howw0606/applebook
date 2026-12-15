import Foundation
import WebKit

/// 책 전체 검색용 텍스트를 만든다.
/// 화면에 보이는 문서와 오프셋이 정확히 일치하도록, 같은 WebKit 엔진으로 각 장을 열어
/// `document.body.textContent`를 그대로 가져온다.
@MainActor
public final class TextIndexer: NSObject, WKNavigationDelegate {
    private let book: EPUBBook
    private var webView: WKWebView?
    private var waiter: CheckedContinuation<Void, Never>?
    private var cache: [String]?
    private var building: Task<[String], Never>?

    public init(book: EPUBBook) {
        self.book = book
    }

    public func texts(progress: @escaping (Double) -> Void) async -> [String] {
        if let cache { return cache }
        if let building { return await building.value }
        let task = Task { await self.build(progress: progress) }
        building = task
        let result = await task.value
        cache = result
        building = nil
        return result
    }

    private func build(progress: @escaping (Double) -> Void) async -> [String] {
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        wv.navigationDelegate = self
        webView = wv
        var out: [String] = []
        for (i, item) in book.spine.enumerated() {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                waiter = c
                wv.loadFileURL(item.url, allowingReadAccessTo: book.rootURL)
            }
            let text: String = await withCheckedContinuation { c in
                wv.evaluateJavaScript("document.body ? document.body.textContent : ''") { r, _ in
                    c.resume(returning: (r as? String) ?? "")
                }
            }
            out.append(text)
            progress(Double(i + 1) / Double(book.spine.count))
        }
        webView = nil
        return out
    }

    private func resume() {
        let w = waiter
        waiter = nil
        w?.resume()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { resume() }
    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { resume() }
    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { resume() }
}
