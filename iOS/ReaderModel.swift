import BookCore
import Observation
import PDFKit
import UIKit

enum PageLayout: String, CaseIterable, Identifiable {
    case paged = "넘기기"
    case scroll = "스크롤"
    case twoUp = "두 쪽"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .paged: "book.pages"
        case .scroll: "scroll"
        case .twoUp: "book"
        }
    }
}

enum ReaderPanel: String, CaseIterable, Identifiable {
    case toc = "목차"
    case highlights = "밑줄"
    case search = "검색"

    var id: Self { self }
}

/// 목차 지정 화면의 입력값.
struct TocDraft: Identifiable {
    let id = UUID()
    var entryID: UUID?
    var major: Int
    /// 종류를 바꿀 때 채워 줄 대목차 번호.
    var majorForMain: Int
    var majorForSub: Int
    var isSub: Bool
    var minor: Int
    var title: String
    var page: Int
}

struct SearchHit: Identifiable {
    let id = UUID()
    let selection: PDFSelection
    let page: Int
    let context: String
}

/// 책 한 권을 읽는 화면의 상태. 맥 앱의 ViewerModel과 같은 책 데이터를 쓴다.
@MainActor
@Observable
final class ReaderModel: Identifiable {
    let id = UUID()
    @ObservationIgnored let pdfView = ReaderPDFView()
    @ObservationIgnored private let library: Library
    @ObservationIgnored private var store: BookStore { library.store }
    @ObservationIgnored private var bookKey: String?
    @ObservationIgnored private var watcher: FileWatcher?
    /// 형광펜은 PDF 주석이 아니라 쪽 위에 얹은 그림으로 그린다. 주석으로 그리면 탭할 때마다
    /// PDFKit의 주석 편집 메뉴가 떠서 저장되지 않는 수정을 할 수 있게 되기 때문이다.
    @ObservationIgnored private let overlays = HighlightOverlays()
    @ObservationIgnored private var pageSaveTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var ocrTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private(set) var url: URL
    private(set) var document: PDFDocument?
    private(set) var book = BookData() {
        didSet { if book.highlights != oldValue.highlights { overlays.update(book.highlights) } }
    }
    private(set) var currentPage = 0
    private(set) var isLoading = false
    private(set) var loadError: String?
    private(set) var hasSelection = false
    private(set) var ocrProgress: Double?
    private(set) var ocrComplete = false
    private(set) var toast: String?
    private(set) var hits: [SearchHit] = []

    var chromeVisible = true
    var panel: ReaderPanel?
    var query = ""
    var tocDraft: TocDraft?
    var pendingRemoval: Highlight?
    var layout: PageLayout {
        didSet {
            UserDefaults.standard.set(layout.rawValue, forKey: "pageLayout")
            applyLayout()
        }
    }

    var pageCount: Int { document?.pageCount ?? 0 }
    var title: String { url.deletingPathExtension().lastPathComponent }

    init(url: URL, library: Library) {
        self.url = url
        self.library = library
        let saved = UserDefaults.standard.string(forKey: "pageLayout").flatMap(PageLayout.init)
        layout = saved ?? (UIDevice.current.userInterfaceIdiom == .pad ? .twoUp : .paged)
        pdfView.model = self
        overlays.document = { [weak self] in self?.document }
        pdfView.pageOverlayViewProvider = overlays
        pdfView.backgroundColor = .black
        pdfView.pageShadowsEnabled = false
        pdfView.displaysPageBreaks = true
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pageChanged() }
            },
            center.addObserver(forName: .PDFViewSelectionChanged, object: pdfView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.selectionChanged() }
            },
        ]
        applyLayout()
    }

    /// 화면을 닫을 때 저장하고 감시를 멈춘다.
    func close() {
        flushPageSave()
        watcher?.stop()
        watcher = nil
        ocrTask?.cancel()
        toastTask?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    // MARK: - 열기

    /// iCloud에만 있는 책은 내려받은 뒤에 연다. 해시를 구할 때 조정된 읽기가 내려받기를 기다린다.
    func load(keepingPage page: Int? = nil) async {
        isLoading = true
        loadError = nil
        flushPageSave()
        let url = url, store = store
        let result: Result<(String, BookData), Error> = await Task.detached(priority: .userInitiated) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            do {
                let key = try store.key(for: url)
                return .success((key, store.load(key: key)))
            } catch {
                return .failure(error)
            }
        }.value
        isLoading = false
        let key: String, book: BookData
        switch result {
        case .success(let value): (key, book) = value
        case .failure(let error): return loadError = "책을 열 수 없습니다: \(error.localizedDescription)"
        }
        guard let document = PDFDocument(url: url) else { return loadError = "PDF를 열 수 없습니다." }
        guard !document.isLocked else { return loadError = "암호가 걸린 PDF는 열 수 없습니다." }

        bookKey = key
        self.book = book
        self.document = document
        ocrComplete = SearchablePDF.isComplete(document)
        hits = []
        // 문서를 붙이는 순간 첫 쪽으로 가며 lastPage가 덮이므로 먼저 읽어 둔다.
        let target = page ?? book.lastPage
        pdfView.document = document
        applyLayout()
        overlays.update(book.highlights)
        go(toPage: target)
        currentPage = pdfView.currentPage.map(document.index(for:)) ?? 0
        watcher?.stop()
        watcher = FileWatcher(url: store.fileURL(key)) { [weak self] in self?.reloadFromDisk() }
    }

    func applyLayout() {
        let page = pdfView.currentPage
        switch layout {
        case .paged:
            pdfView.displayMode = .singlePage
            pdfView.displayDirection = .horizontal
            pdfView.displaysAsBook = false
            pdfView.usePageViewController(true, withViewOptions: [UIPageViewController.OptionsKey.interPageSpacing: 12])
        case .scroll:
            pdfView.usePageViewController(false)
            pdfView.displayMode = .singlePageContinuous
            pdfView.displayDirection = .vertical
            pdfView.displaysAsBook = false
        case .twoUp:
            pdfView.usePageViewController(false)
            pdfView.displayMode = .twoUp
            pdfView.displayDirection = .horizontal
            pdfView.displaysAsBook = true
        }
        pdfView.autoScales = true
        pdfView.minScaleFactor = pdfView.scaleFactorForSizeToFit * 0.8
        pdfView.maxScaleFactor = 6
        if let page { pdfView.go(to: page) }
    }

    func go(toPage index: Int) {
        guard let page = document?.page(at: max(0, min(index, pageCount - 1))) else { return }
        pdfView.go(to: page)
    }

    func goToNextPage() {
        if layout == .twoUp { go(toPage: currentPage + 2) } else { pdfView.goToNextPage(nil) }
    }

    func goToPreviousPage() {
        if layout == .twoUp { go(toPage: currentPage - 2) } else { pdfView.goToPreviousPage(nil) }
    }

    func show(toast message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: - 저장과 동기화

    private func save() {
        guard let bookKey else { return }
        pageSaveTask?.cancel()
        pageSaveTask = nil
        do {
            apply(try store.save(book, key: bookKey))
        } catch {
            show(toast: "저장하지 못했습니다: \(error.localizedDescription)")
        }
    }

    /// 쪽을 넘길 때마다 iCloud에 올리지 않도록 잠시 모았다가 저장한다.
    private func pageChanged() {
        guard let document, let page = pdfView.currentPage else { return }
        currentPage = document.index(for: page)
        book.setLastPage(currentPage)
        pageSaveTask?.cancel()
        pageSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func flushPageSave() {
        if pageSaveTask != nil { save() }
    }

    /// 다른 기기에서 바뀐 책 데이터를 받아 합친다.
    private func reloadFromDisk() {
        guard let bookKey else { return }
        let onDisk = store.load(key: bookKey)
        let merged = book.merged(with: onDisk)
        apply(merged)
        if merged != onDisk { save() }
    }

    /// 합친 결과를 화면의 형광펜에 반영한다. 지금 읽는 쪽은 다른 기기 기록으로 덮지 않는다.
    private func apply(_ newBook: BookData) {
        guard newBook != book else { return }
        let (keepPage, keepAt) = (book.lastPage, book.lastPageAt)
        book = newBook
        book.lastPage = keepPage
        book.lastPageAt = keepAt
    }

    // MARK: - 형광펜

    private func selectionChanged() {
        hasSelection = pdfView.currentSelection?.string?.contains { !$0.isWhitespace } == true
        if hasSelection { chromeVisible = false }
    }

    func addHighlightFromSelection() {
        guard let document, let selection = pdfView.currentSelection else { return }
        var added = 0
        for page in selection.pages {
            let lines = selection.selectionsByLine().filter { $0.pages.contains(page) }
            let rects = lines.map { $0.bounds(for: page) }.filter { !$0.isEmpty }
            let text = lines.compactMap(\.string).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rects.isEmpty, !text.isEmpty else { continue }
            let highlight = Highlight(page: document.index(for: page), rects: rects, text: text)
            book.addHighlight(highlight)
            added += 1
        }
        pdfView.clearSelection()
        hasSelection = false
        if added == 0 {
            show(toast: "글자가 없는 부분이라 칠할 수 없습니다. 먼저 OCR을 실행하세요.")
        }
        save()
    }

    func removeHighlight(_ id: UUID) {
        book.removeHighlight(id)
        save()
    }

    /// PDFView 안의 한 점에 있는 형광펜.
    func highlight(at point: CGPoint) -> Highlight? {
        guard let document, let page = pdfView.page(for: point, nearest: false) else { return nil }
        let location = pdfView.convert(point, to: page)
        let index = document.index(for: page)
        return book.highlights.last { highlight in
            highlight.page == index && highlight.rects.contains { $0.insetBy(dx: -3, dy: -3).contains(location) }
        }
    }

    func go(to highlight: Highlight) {
        guard let page = document?.page(at: highlight.page), let rect = highlight.rects.first else { return }
        pdfView.go(to: rect, on: page)
    }

    // MARK: - 목차

    func beginTocEdit() {
        guard document != nil else { return }
        if let existing = book.toc.first(where: { $0.page == currentPage }) {
            return edit(existing)
        }
        let previous = book.toc.last { $0.page <= currentPage } ?? book.toc.last
        tocDraft = TocDraft(
            entryID: nil,
            major: (previous?.major ?? 0) + 1,
            majorForMain: (previous?.major ?? 0) + 1,
            majorForSub: max(previous?.major ?? 1, 1),
            isSub: false,
            minor: (previous?.minor ?? 0) + 1,
            title: pdfView.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            page: currentPage
        )
    }

    func edit(_ entry: TocEntry) {
        tocDraft = TocDraft(
            entryID: entry.id, major: entry.major, majorForMain: entry.major, majorForSub: entry.major,
            isSub: entry.minor != nil, minor: entry.minor ?? 1, title: entry.title, page: entry.page
        )
    }

    func replacedEntry(for draft: TocDraft) -> TocEntry? {
        let minor = draft.isSub ? draft.minor : nil
        return book.toc.first { $0.id != draft.entryID && $0.major == draft.major && $0.minor == minor }
    }

    func save(_ draft: TocDraft) {
        var entry = TocEntry(
            major: draft.major, minor: draft.isSub ? draft.minor : nil,
            title: draft.title.trimmingCharacters(in: .whitespacesAndNewlines), page: draft.page
        )
        if let id = draft.entryID { entry.id = id }
        book.upsert(entry)
        save()
        tocDraft = nil
    }

    func remove(_ entry: TocEntry) {
        book.removeToc(entry.id)
        save()
    }

    /// 지금 쪽이 속한 목차(가장 가까운 앞쪽 목차).
    var currentEntry: TocEntry? {
        book.toc.filter { $0.page <= currentPage }.max { ($0.page, $0.minor ?? 0) < ($1.page, $1.minor ?? 0) }
    }

    // MARK: - 검색

    func search() {
        guard let document else { return }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return hits = [] }
        hits = document.findString(text, withOptions: .caseInsensitive).compactMap { selection in
            guard let page = selection.pages.first,
                  let context = selection.copy() as? PDFSelection else { return nil }
            context.extendForLineBoundaries()
            return SearchHit(
                selection: selection,
                page: document.index(for: page),
                context: context.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? text
            )
        }
    }

    func go(to hit: SearchHit) {
        pdfView.go(to: hit.selection)
        pdfView.setCurrentSelection(hit.selection, animate: true)
    }

    // MARK: - OCR

    func startOCR() {
        guard document != nil, ocrTask == nil, !ocrComplete else { return }
        let store = store, source = url
        ocrProgress = 0
        UIApplication.shared.isIdleTimerDisabled = true
        ocrTask = Task { [weak self] in
            do {
                let result = try await SearchablePDF.create(
                    from: source, to: SearchablePDF.outputURL(for: source)
                ) { done, total in
                    Task { @MainActor in self?.ocrProgress = Double(done) / Double(total) }
                }
                guard let self else { return }
                if let output = result.output {
                    // 쪽 번호와 좌표가 그대로이므로 목차와 형광펜을 새 파일로 옮긴다.
                    var moved = self.book
                    moved.setLastPage(self.currentPage)
                    let page = self.currentPage
                    try await Task.detached { try store.save(moved, key: store.key(for: output)) }.value
                    self.url = output
                    await self.load(keepingPage: page)
                    self.show(toast: "\(result.recognizedPages)쪽을 인식해 \(output.lastPathComponent)로 저장했습니다.")
                } else {
                    self.ocrComplete = true
                    self.show(toast: "모든 페이지에 이미 글자가 있어 OCR이 필요 없습니다.")
                }
            } catch is CancellationError {
                self?.show(toast: "OCR을 취소했습니다.")
            } catch {
                self?.show(toast: error.localizedDescription)
            }
            UIApplication.shared.isIdleTimerDisabled = false
            self?.ocrProgress = nil
            self?.ocrTask = nil
        }
    }

    func cancelOCR() {
        ocrTask?.cancel()
    }
}

/// 한 번 탭하면 메뉴를 보이거나 숨기고, 형광펜을 탭하면 지울지 묻는다.
final class ReaderPDFView: PDFView {
    weak var model: ReaderModel?
    /// PDFView가 이미 자기 제스처의 delegate라서 우리 탭은 따로 둔다.
    private let tapDelegate = TapDelegate()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tapDelegate.view = self
        tap.delegate = tapDelegate
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private final class TapDelegate: NSObject, UIGestureRecognizerDelegate {
        weak var view: ReaderPDFView?
        var hadSelection = false

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            hadSelection = MainActor.assumeIsolated { view?.model?.hasSelection == true }
            return true
        }
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard let model, !tapDelegate.hadSelection else { return }
        let point = recognizer.location(in: self)
        if let highlight = model.highlight(at: point) {
            model.pendingRemoval = highlight
            return
        }
        // 가장자리를 탭하면 쪽을 넘기고, 가운데를 탭하면 메뉴를 보이거나 숨긴다.
        let edge = bounds.width * 0.2
        if model.layout != .scroll, point.x < edge {
            model.goToPreviousPage()
        } else if model.layout != .scroll, point.x > bounds.width - edge {
            model.goToNextPage()
        } else {
            model.chromeVisible.toggle()
        }
    }

    /// 글자를 고르면 뜨는 메뉴 맨 앞에 "형광펜"을 넣는다.
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard let model else { return }
        // 형광펜을 탭하면 PDFKit이 주석 편집 메뉴를 띄우는데, 거기서 바꾼 것은 책 데이터에
        // 저장되지 않으므로 숨긴다. 지우기는 이 앱의 확인 창에서 한다.
        guard model.hasSelection else {
            return builder.replaceChildren(ofMenu: .root) { _ in [] }
        }
        let action = UIAction(title: "형광펜", image: UIImage(systemName: "highlighter")) { [weak model] _ in
            model?.addHighlightFromSelection()
        }
        builder.insertChild(UIMenu(options: .displayInline, children: [action]), atStartOfMenu: .root)
    }
}

/// 쪽마다 형광펜 사각형을 그리는 투명한 뷰를 PDFView에 얹는다.
final class HighlightOverlays: NSObject, PDFPageOverlayViewProvider {
    var document: () -> PDFDocument? = { nil }
    private var highlights: [Highlight] = []
    private var views: [ObjectIdentifier: (page: PDFPage, view: HighlightOverlayView)] = [:]

    func update(_ highlights: [Highlight]) {
        self.highlights = highlights
        for (page, view) in views.values { view.rects = rects(on: page) }
    }

    private func rects(on page: PDFPage) -> [CGRect] {
        guard let index = document()?.index(for: page) else { return [] }
        return highlights.filter { $0.page == index }.flatMap(\.rects)
    }

    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        let overlay = HighlightOverlayView(page: page)
        overlay.rects = rects(on: page)
        views[ObjectIdentifier(page)] = (page, overlay)
        return overlay
    }

    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        views[ObjectIdentifier(page)] = nil
    }
}

final class HighlightOverlayView: UIView {
    let page: PDFPage
    var rects: [CGRect] = [] { didSet { if rects != oldValue { setNeedsLayout() } } }

    init(page: PDFPage) {
        self.page = page
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 쪽 좌표(왼쪽 아래가 원점)를 이 뷰의 좌표로 바꾼다. 쪽이 회전돼 있어도 맞게 놓인다.
    override func layoutSubviews() {
        super.layoutSubviews()
        while (layer.sublayers?.count ?? 0) > rects.count { layer.sublayers?.last?.removeFromSuperlayer() }
        while (layer.sublayers?.count ?? 0) < rects.count {
            let mark = CALayer()
            mark.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.5).cgColor
            mark.compositingFilter = "multiplyBlendMode"
            layer.addSublayer(mark)
        }
        let box = page.bounds(for: .cropBox)
        let toDisplay = page.transform(for: .cropBox)
        let display = box.applying(toDisplay)
        guard display.width > 0, display.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (mark, rect) in zip(layer.sublayers ?? [], rects) {
            let shown = rect.applying(toDisplay)
            mark.frame = CGRect(
                x: (shown.minX - display.minX) / display.width * bounds.width,
                y: (display.maxY - shown.maxY) / display.height * bounds.height,
                width: shown.width / display.width * bounds.width,
                height: shown.height / display.height * bounds.height
            )
        }
        CATransaction.commit()
    }
}
