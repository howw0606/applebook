import AppKit
import BookCore
import SwiftUI
import WebKit

enum NavTarget {
    case start, end
    case offset(Int)
    case fragment(String)
    case search(Int, Int)

    var js: [String: Any] {
        switch self {
        case .start: return ["kind": "start"]
        case .end: return ["kind": "end"]
        case .offset(let o): return ["kind": "offset", "offset": o]
        case .fragment(let f): return ["kind": "fragment", "fragment": f]
        case .search(let s, let e): return ["kind": "search", "start": s, "end": e]
        }
    }
}

enum SidebarTab: String, CaseIterable, Identifiable {
    case toc, search, highlights, bookmarks
    var id: String { rawValue }
    var label: String {
        switch self {
        case .toc: return "목차"
        case .search: return "검색"
        case .highlights: return "형광펜"
        case .bookmarks: return "책갈피"
        }
    }
    var icon: String {
        switch self {
        case .toc: return "list.bullet"
        case .search: return "magnifyingglass"
        case .highlights: return "highlighter"
        case .bookmarks: return "bookmark"
        }
    }
}

struct SearchResult: Identifiable {
    let id = UUID()
    let spine: Int
    let start: Int
    let end: Int
    let chapter: String
    let snippet: AttributedString
}

@MainActor
final class ReaderModel: NSObject, ObservableObject {
    let record: BookRecord
    let book: EPUBBook
    let webView: BookWebView
    private let library: LibraryStore

    @Published var annotations: BookAnnotations
    @Published private(set) var spineIndex = 0
    @Published private(set) var page = 0
    @Published private(set) var pageCount = 1
    @Published private(set) var currentOffset = 0
    @Published private(set) var hasSelection = false
    @Published private(set) var currentBookmarkID: String?

    @Published var settings: ReaderSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            applySettings()
        }
    }

    @Published var sidebarTab: SidebarTab = .toc
    @Published var sidebarRequest = 0
    @Published var searchFocusRequest = 0
    @Published var searchQuery = ""
    @Published private(set) var searchResults: [SearchResult] = []
    @Published private(set) var searchedQuery = ""
    @Published private(set) var searchProgress: Double?
    @Published var editingHighlight: Highlight?

    var contextHighlightID: String?

    private var isReady = false
    private var loadedSpine: Int?
    private var pendingTarget: NavTarget = .start
    private var saveTask: Task<Void, Never>?
    private var watcher: FileWatcher?
    private lazy var indexer = TextIndexer(book: book)
    private let cumulativeWeights: [Double]
    private let totalWeight: Double

    init(record: BookRecord, book: EPUBBook, library: LibraryStore? = nil) {
        self.record = record
        self.book = book
        self.library = library ?? LibraryStore.shared
        self.annotations = self.library.loadAnnotations(record.id)
        self.settings = ReaderSettings.load()

        var acc = 0.0
        var cum: [Double] = []
        for item in book.spine { cum.append(acc); acc += Double(item.size) }
        cumulativeWeights = cum
        totalWeight = max(acc, 1)

        let ucc = WKUserContentController()
        ucc.addUserScript(WKUserScript(source: ReaderScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let config = WKWebViewConfiguration()
        config.userContentController = ucc
        config.suppressesIncrementalRendering = true
        webView = BookWebView(frame: .zero, configuration: config)
        super.init()

        let proxy = WeakScriptHandler()
        proxy.target = self
        ucc.add(proxy, name: "bm")
        webView.navigationDelegate = self
        webView.reader = self
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        webView.underPageBackgroundColor = settings.theme.nsBackground

        // 다른 기기에서 형광펜·책갈피를 고치면 받아 와 합친다.
        watcher = FileWatcher(url: self.library.annotationsURL(record.id)) { [weak self] in self?.reloadFromDisk() }
    }

    deinit {
        watcher?.stop()
    }

    private func reloadFromDisk() {
        let fresh = library.loadAnnotations(record.id)
        let merged = annotations.merged(with: fresh)
        guard merged != annotations else { return }
        annotations = merged
        pushHighlights()
        refreshBookmarkState()
    }

    // MARK: - Derived

    var chapterTitle: String { book.chapterTitle(spineIndex) }

    var overallProgress: Double {
        guard book.spine.indices.contains(spineIndex) else { return 0 }
        let cur = Double(book.spine[spineIndex].size) * Double(page + 1) / Double(max(pageCount, 1))
        return min(1, (cumulativeWeights[spineIndex] + cur) / totalWeight)
    }

    func isCurrent(_ item: TOCItem) -> Bool { book.spineIndex(for: item.url) == spineIndex }

    // MARK: - Navigation

    func start() {
        guard loadedSpine == nil else { return }
        library.markOpened(record.id)
        if let pos = annotations.position, book.spine.indices.contains(pos.spine) {
            go(spine: pos.spine, target: .offset(pos.offset))
        } else {
            go(spine: 0, target: .start)
        }
    }

    func go(spine: Int, target: NavTarget) {
        guard book.spine.indices.contains(spine) else { return }
        if spine == loadedSpine && isReady {
            js("bm.navigate(\(json(target.js)))")
            focusReader()
            return
        }
        isReady = false
        loadedSpine = spine
        spineIndex = spine
        pendingTarget = target
        page = 0
        pageCount = 1
        webView.loadFileURL(book.spine[spine].url, allowingReadAccessTo: book.rootURL)
    }

    func go(to item: TOCItem) {
        guard let url = item.url, let i = book.spineIndex(for: url) else { return }
        if let f = url.fragment, !f.isEmpty { go(spine: i, target: .fragment(f)) } else { go(spine: i, target: .start) }
    }

    func nextPage() { js("bm.next()") }
    func prevPage() { js("bm.prev()") }
    func nextChapter() { go(spine: spineIndex + 1, target: .start) }
    func prevChapter() { go(spine: spineIndex - 1, target: .start) }

    private func startPage() {
        let payload: [String: Any] = [
            "settings": settings.jsDict,
            "highlights": highlightsPayload(),
            "target": pendingTarget.js,
        ]
        js("bm.start(\(json(payload)))")
        isReady = true
        focusReader()
    }

    private func focusReader() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.webView.window else { return }
            if !(window.firstResponder is NSTextView) { window.makeFirstResponder(self.webView) }
        }
    }

    // MARK: - Settings

    private func applySettings() {
        webView.underPageBackgroundColor = settings.theme.nsBackground
        guard isReady else { return }
        js("bm.applySettings(\(json(settings.jsDict)))")
    }

    func adjustFont(_ delta: Double) {
        settings.fontScale = min(2.5, max(0.6, ((settings.fontScale + delta) * 100).rounded() / 100))
    }

    // MARK: - Highlights

    private func highlightsPayload() -> [[String: Any]] {
        annotations.highlights.filter { $0.spine == spineIndex }.map {
            ["id": $0.id, "start": $0.start, "end": $0.end, "color": $0.color.rawValue, "note": $0.note]
        }
    }

    private func pushHighlights() {
        guard isReady else { return }
        js("bm.setHighlights(\(json(highlightsPayload())))")
    }

    var sortedHighlights: [Highlight] {
        annotations.highlights.sorted { ($0.spine, $0.start) < ($1.spine, $1.start) }
    }

    func addHighlight(_ color: HighlightColor, editNote: Bool = false) async {
        guard isReady,
              let sel = await jsValue("bm.selection()") as? [String: Any],
              let s = (sel["start"] as? NSNumber)?.intValue,
              let e = (sel["end"] as? NSNumber)?.intValue, e > s
        else { NSSound.beep(); return }
        let text = sel["text"] as? String ?? ""
        var h: Highlight
        if let existing = annotations.highlights.first(where: { $0.spine == spineIndex && $0.start == s && $0.end == e }) {
            h = existing
            h.color = color
        } else {
            h = Highlight(spine: spineIndex, start: s, end: e, text: text, color: color)
        }
        annotations.upsert(h)
        saveAnnotations()
        pushHighlights()
        js("bm.clearSelection()")
        if editNote { editingHighlight = h }
    }

    func recolorHighlight(id: String, color: HighlightColor) {
        guard var h = annotations.highlight(id) else { return }
        h.color = color
        annotations.upsert(h)
        saveAnnotations()
        pushHighlights()
    }

    func editNote(id: String) {
        editingHighlight = annotations.highlight(id)
    }

    func updateHighlight(_ h: Highlight) {
        guard annotations.highlight(h.id) != nil else { return }
        annotations.upsert(h)
        saveAnnotations()
        pushHighlights()
    }

    func deleteHighlight(id: String) {
        annotations.removeHighlight(id)
        saveAnnotations()
        pushHighlights()
    }

    func go(to h: Highlight) { go(spine: h.spine, target: .offset(h.start)) }

    func highlightsMarkdown() -> String {
        var out = "# \(book.title)\n"
        if !book.author.isEmpty { out += "_\(book.author)_\n" }
        var lastChapter: String?
        for h in sortedHighlights {
            let chapter = book.chapterTitle(h.spine)
            if chapter != lastChapter { out += "\n## \(chapter)\n\n" }
            lastChapter = chapter
            out += "> \(h.text.replacingOccurrences(of: "\n", with: " "))\n"
            if !h.note.isEmpty { out += "\n\(h.note)\n" }
            out += "\n"
        }
        return out
    }

    // MARK: - Bookmarks

    func toggleBookmark() async {
        if let id = currentBookmarkID {
            annotations.removeBookmark(id)
            currentBookmarkID = nil
            saveAnnotations()
            return
        }
        guard isReady else { return }
        let snippet = await jsValue("bm.snippet(\(currentOffset), 90)") as? String ?? ""
        let b = Bookmark(spine: spineIndex, offset: currentOffset, chapter: chapterTitle, snippet: snippet)
        annotations.addBookmark(b)
        currentBookmarkID = b.id
        saveAnnotations()
    }

    func deleteBookmark(id: String) {
        annotations.removeBookmark(id)
        if currentBookmarkID == id { currentBookmarkID = nil }
        saveAnnotations()
    }

    func go(to b: Bookmark) { go(spine: b.spine, target: .offset(b.offset)) }

    var sortedBookmarks: [Bookmark] {
        annotations.bookmarks.sorted { ($0.spine, $0.offset) < ($1.spine, $1.offset) }
    }

    private func refreshBookmarkState() {
        let marks = annotations.bookmarks.filter { $0.spine == spineIndex }
        guard !marks.isEmpty else { currentBookmarkID = nil; return }
        let p = page, s = spineIndex
        Task {
            let pages = (await jsValue("bm.pagesFor(\(json(marks.map(\.offset))))") as? [NSNumber])?.map(\.intValue) ?? []
            guard p == self.page, s == self.spineIndex else { return }
            self.currentBookmarkID = zip(marks, pages).first { $0.1 == p }?.0.id
        }
    }

    // MARK: - Search

    func requestSearchFocus() {
        sidebarTab = .search
        sidebarRequest += 1
        searchFocusRequest += 1
    }

    func showSidebar(_ tab: SidebarTab) {
        sidebarTab = tab
        sidebarRequest += 1
    }

    func performSearch() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { clearSearch(); return }
        searchProgress = 0
        let titles = book.spine.indices.map { book.chapterTitle($0) }
        Task {
            let texts = await indexer.texts { [weak self] p in self?.searchProgress = p }
            let results = await Task.detached(priority: .userInitiated) {
                ReaderModel.find(q, in: texts, titles: titles)
            }.value
            self.searchResults = results
            self.searchedQuery = q
            self.searchProgress = nil
        }
    }

    func clearSearch() {
        searchResults = []
        searchedQuery = ""
        js("bm.clearSearch()")
    }

    func go(to r: SearchResult) { go(spine: r.spine, target: .search(r.start, r.end)) }

    nonisolated static func find(_ q: String, in texts: [String], titles: [String]) -> [SearchResult] {
        var results: [SearchResult] = []
        func clean(_ s: String) -> String { s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression) }
        for (spine, text) in texts.enumerated() {
            let ns = text as NSString
            var range = NSRange(location: 0, length: ns.length)
            while results.count < 2000 {
                let f = ns.range(of: q, options: [.caseInsensitive, .widthInsensitive], range: range)
                if f.location == NSNotFound { break }
                let a = max(0, f.location - 36)
                let b = min(ns.length, NSMaxRange(f) + 70)
                var snippet = AttributedString((a > 0 ? "…" : "") + clean(ns.substring(with: NSRange(location: a, length: f.location - a))).trimmingLeading())
                var match = AttributedString(ns.substring(with: f))
                match.font = .body.bold()
                match.backgroundColor = Color.orange.opacity(0.35)
                snippet += match
                snippet += AttributedString(clean(ns.substring(with: NSRange(location: NSMaxRange(f), length: b - NSMaxRange(f)))) + (b < ns.length ? "…" : ""))
                results.append(SearchResult(spine: spine, start: f.location, end: NSMaxRange(f),
                                            chapter: titles[spine], snippet: snippet))
                range = NSRange(location: NSMaxRange(f), length: ns.length - NSMaxRange(f))
            }
        }
        return results
    }

    // MARK: - Persistence

    private func saveAnnotations() {
        let merged = library.saveAnnotations(annotations, for: record.id)
        // 다른 기기에서 더한 것이 합쳐졌으면 화면에도 보인다.
        if merged != annotations {
            annotations = merged
            pushHighlights()
        }
    }

    /// 탭을 닫거나 다른 책으로 바꿀 때 기다리던 위치 저장을 바로 한다.
    func flush() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        saveAnnotations()
        library.updateProgress(record.id, overallProgress)
    }

    private func schedulePositionSave() {
        annotations.setPosition(ReadingPosition(spine: spineIndex, offset: currentOffset), progress: overallProgress)
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled else { return }
            self.saveAnnotations()
            self.library.updateProgress(self.record.id, self.overallProgress)
        }
    }

    // MARK: - JS helpers

    func js(_ script: String) {
        webView.evaluateJavaScript(script) { _, error in
            if let error { NSLog("applebook JS error: \(error.localizedDescription) — \(script.prefix(80))") }
        }
    }

    func jsValue(_ script: String) async -> Any? {
        await withCheckedContinuation { c in
            webView.evaluateJavaScript(script) { r, _ in c.resume(returning: r) }
        }
    }

    private func json(_ obj: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed]),
              let s = String(data: data, encoding: .utf8) else { return "null" }
        return s
    }
}

// MARK: - WebKit delegates

extension ReaderModel: WKScriptMessageHandler, WKNavigationDelegate {
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "page":
            page = (body["page"] as? NSNumber)?.intValue ?? 0
            pageCount = max(1, (body["pageCount"] as? NSNumber)?.intValue ?? 1)
            currentOffset = (body["offset"] as? NSNumber)?.intValue ?? 0
            schedulePositionSave()
            refreshBookmarkState()
        case "nextChapter":
            if spineIndex + 1 < book.spine.count { go(spine: spineIndex + 1, target: .start) }
        case "prevChapter":
            if spineIndex > 0 { go(spine: spineIndex - 1, target: .end) }
        case "selection":
            hasSelection = (body["has"] as? Bool) ?? false
        case "context":
            contextHighlightID = body["highlightId"] as? String
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else { return .allow }
        if url.isFileURL {
            if let i = book.spineIndex(for: url) {
                if let f = url.fragment, !f.isEmpty { go(spine: i, target: .fragment(f)) } else { go(spine: i, target: .start) }
            }
        } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        startPage()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let spine = loadedSpine ?? 0
        loadedSpine = nil
        go(spine: spine, target: .offset(currentOffset))
    }
}

private extension String {
    func trimmingLeading() -> String {
        guard let i = firstIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(self[i...])
    }
}
