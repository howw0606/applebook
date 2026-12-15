import BookCore
import Observation
import UIKit
import WebKit

/// EPUB 보기 설정(이 기기에만 저장).
struct EPUBSettings: Codable, Equatable {
    enum Theme: String, Codable, CaseIterable, Identifiable {
        case light, sepia, dark
        var id: Self { self }
        var label: String {
            switch self {
            case .light: "밝게"
            case .sepia: "세피아"
            case .dark: "어둡게"
            }
        }
        var background: UIColor {
            switch self {
            case .light: UIColor(red: 1, green: 1, blue: 1, alpha: 1)
            case .sepia: UIColor(red: 0.965, green: 0.937, blue: 0.875, alpha: 1)
            case .dark: UIColor(red: 0.118, green: 0.118, blue: 0.125, alpha: 1)
            }
        }
        var foreground: UIColor {
            switch self {
            case .light: UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            case .sepia: UIColor(red: 0.25, green: 0.19, blue: 0.13, alpha: 1)
            case .dark: UIColor(red: 0.85, green: 0.84, blue: 0.81, alpha: 1)
            }
        }
    }

    enum Font: String, Codable, CaseIterable, Identifiable {
        case original, myeongjo, gothic
        var id: Self { self }
        var label: String {
            switch self {
            case .original: "책 기본값"
            case .myeongjo: "명조"
            case .gothic: "고딕"
            }
        }
        var css: String {
            switch self {
            case .original: ""
            case .myeongjo: "'AppleMyungjo', 'Nanum Myeongjo', serif"
            case .gothic: "-apple-system, 'Apple SD Gothic Neo', sans-serif"
            }
        }
    }

    var fontScale = 1.0
    var font = Font.original
    var theme = Theme.light

    private static let key = "epubSettings"

    static func load() -> EPUBSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let settings = try? JSONDecoder().decode(EPUBSettings.self, from: data) else { return EPUBSettings() }
        return settings
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

private enum NavTarget {
    case start, end
    case offset(Int)
    case fragment(String)
    case search(Int, Int)

    var js: [String: Any] {
        switch self {
        case .search(let s, let e): ["kind": "search", "start": s, "end": e]
        case .start: ["kind": "start"]
        case .end: ["kind": "end"]
        case .offset(let o): ["kind": "offset", "offset": o]
        case .fragment(let f): ["kind": "fragment", "fragment": f]
        }
    }
}

/// EPUB 한 권을 읽는 화면의 상태. 형광펜·책갈피·읽던 위치는 맥 앱과 같은 iCloud 파일
/// (`Data/epub-<책 ID>.json`)에 저장해 합친다. 본문은 맥과 같은 주입 스크립트로 쪽을 나눈다.
@MainActor
@Observable
final class EPUBReaderModel: NSObject, Identifiable {
    let id = UUID()
    let url: URL
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private let library: Library
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private var loadedSpine: Int?
    @ObservationIgnored private var pendingTarget = NavTarget.start
    @ObservationIgnored private var cumulativeWeights: [Double] = []
    @ObservationIgnored private var totalWeight = 1.0
    @ObservationIgnored private var indexer: TextIndexer?

    private(set) var book: EPUBBook?
    private(set) var bookID: String?
    private(set) var loadError: String?
    private(set) var annotations = EPUBAnnotations()
    private(set) var spineIndex = 0
    private(set) var page = 0
    private(set) var pageCount = 1
    private(set) var offset = 0
    private(set) var hasSelection = false
    /// 장을 불러와 쪽을 나누는 중(긴 장은 잠깐 걸린다).
    private(set) var isLoadingPage = true
    private(set) var currentBookmarkID: String?
    var chromeVisible = true
    /// 탭한 형광펜(색 바꾸기·메모·지우기 메뉴).
    var tappedHighlight: EPUBHighlight?
    var searchQuery = ""
    private(set) var searchResults: [EPUBSearchHit] = []
    private(set) var searchedQuery = ""
    /// 책 본문을 모으는 중이면 0...1.
    private(set) var searchProgress: Double?

    var settings = EPUBSettings.load() {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            applySettings()
        }
    }

    var title: String { book?.title ?? url.deletingPathExtension().lastPathComponent }
    var chapterTitle: String { book?.chapterTitle(spineIndex) ?? "" }

    var progress: Double {
        guard let book, book.spine.indices.contains(spineIndex) else { return 0 }
        let current = Double(book.spine[spineIndex].size) * Double(page + 1) / Double(max(pageCount, 1))
        return min(1, (cumulativeWeights[spineIndex] + current) / totalWeight)
    }

    init(url: URL, library: Library) {
        self.url = url
        self.library = library
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: ReaderScript.source, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true))
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.suppressesIncrementalRendering = true
        config.dataDetectorTypes = []
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        let proxy = WeakScriptHandler()
        proxy.target = self
        controller.add(proxy, name: "bm")
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsBackForwardNavigationGestures = false
        applyBackground()
    }

    // MARK: - 열기·닫기

    func load() async {
        let url = self.url
        do {
            // iCloud에서 아직 안 받은 책이면 조정된 읽기가 내려받기를 기다린다.
            let (prepared, book) = try await Task.detached(priority: .userInitiated) { () throws -> (EPUBCache.Prepared, EPUBBook) in
                let prepared = try EPUBCache.standard.prepare(url)
                return (prepared, try EPUBBook(rootURL: prepared.content))
            }.value
            self.book = book
            bookID = prepared.id
            var acc = 0.0
            cumulativeWeights = book.spine.map { item in defer { acc += Double(item.size) }; return acc }
            totalWeight = max(acc, 1)
            let store = library.store
            annotations = await Task.detached { store.loadEPUB(prepared.id) }.value
            watcher = FileWatcher(url: store.fileURL(BookStore.epubKey(prepared.id))) { [weak self] in
                self?.reloadFromDisk()
            }
            // 화면에 붙기 전(크기 0)에 쪽을 나누면 빈 쪽이 잠깐 보이므로 크기가 정해질 때까지 기다린다.
            for _ in 0..<40 where webView.bounds.width < 1 {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if let position = annotations.position, book.spine.indices.contains(position.spine) {
                go(spine: position.spine, target: .offset(position.offset))
            } else {
                go(spine: 0, target: .start)
            }
        } catch {
            loadError = error.localizedDescription
        }
    }

    func close() {
        flush()
        watcher?.stop()
        watcher = nil
    }

    /// 기다리던 위치 저장을 바로 한다.
    func flush() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        save()
    }

    // MARK: - 넘기기

    private func go(spine: Int, target: NavTarget) {
        guard let book, book.spine.indices.contains(spine) else { return }
        if spine == loadedSpine && isReady {
            js("bm.navigate(\(json(target.js)))")
            return
        }
        isReady = false
        isLoadingPage = true
        loadedSpine = spine
        spineIndex = spine
        pendingTarget = target
        page = 0
        pageCount = 1
        webView.loadFileURL(book.spine[spine].url, allowingReadAccessTo: book.rootURL)
    }

    func go(to item: TOCItem) {
        guard let url = item.url, let i = book?.spineIndex(for: url) else { return }
        if let f = url.fragment, !f.isEmpty { go(spine: i, target: .fragment(f)) } else { go(spine: i, target: .start) }
    }

    // MARK: - 검색

    /// 책 전체에서 찾는다. 처음 한 번은 장마다 본문을 모으느라 시간이 걸린다.
    func search() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let book, !query.isEmpty else { return clearSearch() }
        let indexer = self.indexer ?? TextIndexer(book: book)
        self.indexer = indexer
        searchProgress = 0
        let titles = book.spine.indices.map { book.chapterTitle($0) }
        Task {
            let texts = await indexer.texts { [weak self] p in self?.searchProgress = p }
            let results = await Task.detached(priority: .userInitiated) {
                EPUBSearch.find(query, in: texts, titles: titles)
            }.value
            guard query == searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            searchResults = results
            searchedQuery = query
            searchProgress = nil
        }
    }

    func clearSearch() {
        searchResults = []
        searchedQuery = ""
        searchProgress = nil
        js("bm.clearSearch && bm.clearSearch()")
    }

    func go(to hit: EPUBSearchHit) {
        chromeVisible = false
        go(spine: hit.spine, target: .search(hit.start, hit.end))
    }

    func go(to highlight: EPUBHighlight) { go(spine: highlight.spine, target: .offset(highlight.start)) }
    func go(to bookmark: EPUBBookmark) { go(spine: bookmark.spine, target: .offset(bookmark.offset)) }
    func nextPage() { js("bm.next()") }
    func prevPage() { js("bm.prev()") }

    func isCurrent(_ item: TOCItem) -> Bool { book?.spineIndex(for: item.url) == spineIndex }

    private func startPage() {
        let payload: [String: Any] = [
            "settings": settingsPayload,
            "highlights": highlightsPayload,
            "target": pendingTarget.js,
        ]
        js("bm.start(\(json(payload)))")
        isReady = true
    }

    // MARK: - 보기 설정

    private var settingsPayload: [String: Any] {
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        return ["fontScale": settings.fontScale, "fontFamily": settings.font.css, "lineHeight": 0,
                "margin": wide ? 44 : 22, "theme": settings.theme.rawValue, "columns": 0, "animate": true]
    }

    private func applySettings() {
        applyBackground()
        guard isReady else { return }
        js("bm.applySettings(\(json(settingsPayload)))")
    }

    private func applyBackground() {
        webView.backgroundColor = settings.theme.background
        webView.scrollView.backgroundColor = settings.theme.background
        webView.underPageBackgroundColor = settings.theme.background
    }

    func adjustFont(_ delta: Double) {
        settings.fontScale = min(2.5, max(0.6, ((settings.fontScale + delta) * 100).rounded() / 100))
    }

    // MARK: - 형광펜

    private var highlightsPayload: [[String: Any]] {
        annotations.highlights.filter { $0.spine == spineIndex }.map {
            ["id": $0.id, "start": $0.start, "end": $0.end, "color": $0.color.rawValue, "note": $0.note]
        }
    }

    private func pushHighlights() {
        guard isReady else { return }
        js("bm.setHighlights(\(json(highlightsPayload)))")
    }

    func addHighlight(_ color: HighlightColor) async {
        guard isReady,
              let selection = await jsValue("bm.selection()") as? [String: Any],
              let start = (selection["start"] as? NSNumber)?.intValue,
              let end = (selection["end"] as? NSNumber)?.intValue, end > start else { return }
        var highlight = annotations.highlights.first { $0.spine == spineIndex && $0.start == start && $0.end == end }
            ?? EPUBHighlight(spine: spineIndex, start: start, end: end,
                             text: selection["text"] as? String ?? "", color: color)
        highlight.color = color
        annotations.upsert(highlight)
        save()
        pushHighlights()
        js("bm.clearSelection()")
        hasSelection = false
    }

    func update(_ highlight: EPUBHighlight) {
        annotations.upsert(highlight)
        save()
        pushHighlights()
    }

    func deleteHighlight(_ id: String) {
        annotations.removeHighlight(id)
        save()
        pushHighlights()
    }

    // MARK: - 책갈피

    func toggleBookmark() async {
        if let id = currentBookmarkID {
            annotations.removeBookmark(id)
            currentBookmarkID = nil
            return save()
        }
        guard isReady else { return }
        let snippet = await jsValue("bm.snippet(\(offset), 90)") as? String ?? ""
        let bookmark = EPUBBookmark(spine: spineIndex, offset: offset, chapter: chapterTitle, snippet: snippet)
        annotations.addBookmark(bookmark)
        currentBookmarkID = bookmark.id
        save()
    }

    func deleteBookmark(_ id: String) {
        annotations.removeBookmark(id)
        if currentBookmarkID == id { currentBookmarkID = nil }
        save()
    }

    private func refreshBookmarkState() {
        let marks = annotations.bookmarks.filter { $0.spine == spineIndex }
        guard !marks.isEmpty else { currentBookmarkID = nil; return }
        let p = page, s = spineIndex
        Task {
            let pages = (await jsValue("bm.pagesFor(\(json(marks.map(\.offset))))") as? [NSNumber])?.map(\.intValue) ?? []
            guard p == page, s == spineIndex else { return }
            currentBookmarkID = zip(marks, pages).first { $0.1 == p }?.0.id
        }
    }

    // MARK: - 저장·동기화

    /// 디스크(다른 기기)의 내용과 합쳐 저장하고, 합쳐진 것을 화면에 반영한다.
    private func save() {
        guard let bookID else { return }
        let merged = (try? library.store.saveEPUB(annotations, bookID: bookID)) ?? annotations
        if merged != annotations {
            annotations = merged
            pushHighlights()
        }
    }

    private func reloadFromDisk() {
        guard let bookID else { return }
        let merged = annotations.merged(with: library.store.loadEPUB(bookID))
        guard merged != annotations else { return }
        annotations = merged
        pushHighlights()
        refreshBookmarkState()
    }

    private func schedulePositionSave() {
        annotations.setPosition(ReadingPosition(spine: spineIndex, offset: offset), progress: progress)
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled else { return }
            saveTask = nil
            save()
        }
    }

    // MARK: - JS

    private func js(_ script: String) {
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private func jsValue(_ script: String) async -> Any? {
        await withCheckedContinuation { c in
            webView.evaluateJavaScript(script) { result, _ in c.resume(returning: result) }
        }
    }

    private func json(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]),
              let s = String(data: data, encoding: .utf8) else { return "null" }
        return s
    }
}

extension EPUBReaderModel: WKScriptMessageHandler, WKNavigationDelegate {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String, let book else { return }
        switch type {
        case "page":
            isLoadingPage = false
            let newPage = (body["page"] as? NSNumber)?.intValue ?? 0
            // 직접 쪽을 넘기면 위·아래 막대를 숨긴다(가운데를 탭하면 다시 나온다).
            if body["user"] as? Bool == true { chromeVisible = false }
            page = newPage
            pageCount = max(1, (body["pageCount"] as? NSNumber)?.intValue ?? 1)
            offset = (body["offset"] as? NSNumber)?.intValue ?? 0
            schedulePositionSave()
            refreshBookmarkState()
        case "nextChapter":
            if spineIndex + 1 < book.spine.count { chromeVisible = false; go(spine: spineIndex + 1, target: .start) }
        case "prevChapter":
            if spineIndex > 0 { chromeVisible = false; go(spine: spineIndex - 1, target: .end) }
        case "selection":
            hasSelection = (body["has"] as? Bool) ?? false
        case "tapCenter":
            chromeVisible.toggle()
        case "tapHighlight":
            if let id = body["id"] as? String { tappedHighlight = annotations.highlight(id) }
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else { return .allow }
        if url.isFileURL {
            if let i = book?.spineIndex(for: url) {
                if let f = url.fragment, !f.isEmpty { go(spine: i, target: .fragment(f)) } else { go(spine: i, target: .start) }
            }
        } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            await UIApplication.shared.open(url)
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        startPage()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let spine = loadedSpine ?? 0
        loadedSpine = nil
        go(spine: spine, target: .offset(offset))
    }
}

/// WKUserContentController가 핸들러를 강하게 잡기 때문에 순환 참조를 끊는다.
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
