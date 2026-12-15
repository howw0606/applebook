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

/// 책 전체 검색 결과 하나. 오프셋은 TextIndexer가 만든 장 본문 기준이다.
public struct EPUBSearchHit: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let spine: Int
    public let start: Int
    public let end: Int
    public let chapter: String
    public let before: String
    public let match: String
    public let after: String
}

public enum EPUBSearch {
    /// 대소문자·전각/반각을 가리지 않고 찾는다. 결과가 너무 많으면 limit에서 멈춘다.
    public static func find(_ query: String, in texts: [String], titles: [String], limit: Int = 2000) -> [EPUBSearchHit] {
        var results: [EPUBSearchHit] = []
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        }
        for (spine, text) in texts.enumerated() {
            let ns = text as NSString
            var range = NSRange(location: 0, length: ns.length)
            while results.count < limit {
                let found = ns.range(of: query, options: [.caseInsensitive, .widthInsensitive], range: range)
                if found.location == NSNotFound { break }
                let a = max(0, found.location - 36)
                let b = min(ns.length, NSMaxRange(found) + 70)
                let before = clean(ns.substring(with: NSRange(location: a, length: found.location - a)))
                let after = clean(ns.substring(with: NSRange(location: NSMaxRange(found), length: b - NSMaxRange(found))))
                results.append(EPUBSearchHit(
                    spine: spine, start: found.location, end: NSMaxRange(found),
                    chapter: titles.indices.contains(spine) ? titles[spine] : "",
                    before: (a > 0 ? "…" : "") + before.drop { $0 == " " },
                    match: ns.substring(with: found),
                    after: after + (b < ns.length ? "…" : "")
                ))
                range = NSRange(location: NSMaxRange(found), length: ns.length - NSMaxRange(found))
            }
        }
        return results
    }
}
