import AppKit
import BookCore
import Observation
import PDFKit
import UniformTypeIdentifiers

enum PanelTab: String, CaseIterable, Identifiable {
    case toc = "목차"
    case highlights = "밑줄"
    case search = "검색"

    var id: Self { self }
}

/// 목차 지정 시트의 입력값.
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

@MainActor
@Observable
final class ViewerModel: Identifiable {
    let id = UUID()
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored let pdfView = BookPDFView()
    @ObservationIgnored private var store: BookStore { AppModel.library.store }
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var pageSaveTask: Task<Void, Never>?
    @ObservationIgnored private var bookKey: String?
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var ocrTask: Task<Void, Never>?
    @ObservationIgnored private var annotations: [UUID: [PDFAnnotation]] = [:]
    @ObservationIgnored private var enteringFullScreen = false

    private(set) var document: PDFDocument?
    private(set) var url: URL?
    private(set) var book = BookData()
    private(set) var currentPage = 0
    private(set) var ocrProgress: Double?
    private(set) var ocrComplete = false
    private(set) var toast: String?
    private(set) var hits: [SearchHit] = []
    private(set) var scrollMetrics: ScrollMetrics?

    var barVisible = false
    var panelVisible = false
    var panelPinned = false
    var scrollBarVisible = false
    var scrollBarDragging = false
    var tab = PanelTab.toc
    var query = ""
    var tocDraft: TocDraft?
    /// 이 칸 위에 서재(PDF·EPUB 목록)를 띄운다.
    var libraryVisible = false
    var twoPages = false { didSet { applyLayout() } }
    var highlightMode = false {
        didSet {
            guard highlightMode, oldValue != highlightMode else { return }
            if let page = pdfView.currentPage, !page.hasText {
                show(toast: "이 페이지는 글자가 없어 칠할 수 없습니다. 먼저 OCR을 실행하세요.")
            }
        }
    }

    /// 이 탭에 연 EPUB. 있으면 PDF 대신 EPUB 리더를 그린다.
    private(set) var epub: ReaderModel?
    /// EPUB를 해석하는 중이면 그 책의 서재 ID.
    private(set) var loadingEPUBID: String?

    var pageCount: Int { document?.pageCount ?? 0 }
    var title: String { epub?.book.title ?? url?.deletingPathExtension().lastPathComponent ?? "" }
    var epubID: String? { epub?.record.id ?? loadingEPUBID }
    /// 아무 책도 없는 빈 탭인지.
    var isEmpty: Bool { document == nil && epub == nil && loadingEPUBID == nil }

    init(url: URL?) {
        pdfView.model = self
        pdfView.backgroundColor = .black
        pdfView.pageShadowsEnabled = false
        pdfView.pageBreakMargins = NSEdgeInsets(top: 0, left: 0, bottom: 12, right: 0)
        applyLayout()
        NotificationCenter.default.addObserver(
            forName: .PDFViewPageChanged, object: pdfView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pageChanged() }
        }
        if let url { open(url) }
    }

    /// 탭을 닫을 때 이벤트 감시와 진행 중인 작업을 멈춘다.
    func close() {
        epub?.flush()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        hideTask?.cancel()
        toastTask?.cancel()
        ocrTask?.cancel()
        flushPageSave()
        watcher?.stop()
        NotificationCenter.default.removeObserver(self)
    }

    /// 이 책이 지금 창에 보이는지.
    private var isDisplayed: Bool { window != nil && pdfView.window === window }
    private var isFocused: Bool { app?.focused === self }

    /// 창 좌표로 본 이 책 칸의 영역. 두 권을 나란히 볼 때는 창의 절반이다.
    var paneRect: NSRect {
        guard pdfView.window != nil else { return .zero }
        return pdfView.convert(pdfView.bounds, to: nil)
    }

    // MARK: - 창

    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        app?.attach(to: window)
        enterFullScreen()

        monitors.forEach(NSEvent.removeMonitor)
        monitors = [
            // 로컬 모니터는 앱의 모든 창(EPUB 창 포함) 이벤트를 받으므로 이 창 것만 처리한다.
            NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                MainActor.assumeIsolated { if self?.owns(event) == true { self?.mouseMoved() } }
                return event
            },
            NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                MainActor.assumeIsolated { if self?.owns(event) == true { self?.mouseReleased() } }
                return event
            },
            NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, self.owns(event) else { return event }
                    return self.handleZoom(event) || self.forwardScrollBarWheel(event) ? nil : event
                }
            },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.handleKey(event) == true ? nil : event }
            },
        ].compactMap { $0 }
    }

    /// 이 책 창에서 난 이벤트인지. 전체화면에서 메뉴 막대 위로 간 이벤트는 창이 없을 수 있다.
    private func owns(_ event: NSEvent) -> Bool {
        guard let window else { return false }
        return event.window === window || (event.window == nil && NSApp.keyWindow === window)
    }

    private func enterFullScreen() {
        guard let window, document != nil, !window.styleMask.contains(.fullScreen) else { return }
        guard !enteringFullScreen else { return }
        enteringFullScreen = true
        // 실행 직후에는 창이 아직 화면에 없어 전환이 무시되므로 잠시 뒤에 시도한다.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                self?.enteringFullScreen = false
                if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            }
        }
    }

    func toggleFullScreen() {
        window?.toggleFullScreen(nil)
    }

    private func applyLayout() {
        let page = pdfView.currentPage
        pdfView.displayMode = twoPages ? .twoUpContinuous : .singlePageContinuous
        pdfView.displaysAsBook = twoPages
        // 투명 제목 표시줄 높이만큼 책이 밀리지 않게 한다.
        for scrollView in pdfView.subviews.compactMap({ $0 as? NSScrollView }) {
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets = NSEdgeInsetsZero
        }
        fitPageToView()
        if let page { pdfView.go(to: page) }
    }

    func resetZoom() {
        let page = pdfView.currentPage
        fitPageToView()
        if let page { pdfView.go(to: page) }
    }

    /// 연속 보기의 자동 맞춤은 폭 기준이라 쪽 전체가 화면에 들어오는 배율을 직접 정한다.
    func fitPageToView() {
        guard let page = pdfView.currentPage, pdfView.bounds.width > 0, pdfView.bounds.height > 0 else { return }
        let box = page.bounds(for: .cropBox)
        let size = page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        let columns: CGFloat = twoPages ? 2 : 1
        pdfView.scaleFactor = min(pdfView.bounds.width / (size.width * columns), pdfView.bounds.height / size.height)
    }

    /// PDFView 안쪽 뷰가 키를 먼저 받고 한글 입력 중에는 글자가 달라지므로 물리 키로 처리한다.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard document != nil, tocDraft == nil, isFocused, isDisplayed, event.window === window,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
              !(window?.firstResponder is NSText) else { return false }
        switch event.keyCode {
        case 49 where event.modifierFlags.contains(.shift), 123:
            pdfView.goToPreviousPage(nil)
        case 49, 124:
            pdfView.goToNextPage(nil)
        case 4: highlightKeyPressed()
        case 17: beginTocEdit()
        default: return false
        }
        return true
    }

    /// 안쪽 스크롤 뷰가 휠을 먼저 받으므로 Cmd 스크롤은 여기서 가로챈다.
    private func handleZoom(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), document != nil, tocDraft == nil, let window else {
            return false
        }
        let mouse = window.mouseLocationOutsideOfEventStream
        guard window.contentView?.hitTest(mouse)?.isDescendant(of: pdfView) == true else { return false }
        let speed = event.hasPreciseScrollingDeltas ? 0.01 : 0.05
        pdfView.zoom(by: exp(event.scrollingDeltaY * speed))
        return true
    }

    /// 스크롤 바는 책 위에 얹힌 SwiftUI 뷰라 휠이 책까지 가지 않으므로 직접 넘긴다.
    private func forwardScrollBarWheel(_ event: NSEvent) -> Bool {
        guard scrollBarVisible, isDisplayed, tocDraft == nil, let window else { return false }
        let mouse = window.mouseLocationOutsideOfEventStream, pane = paneRect
        guard pane.contains(mouse), mouse.x > pane.maxX - 12 else { return false }
        pdfView.scrollView?.scrollWheel(with: event)
        return true
    }

    // MARK: - 메뉴 표시

    /// 마우스 위치에서 각 메뉴가 떠 있어야 하는지 계산한다.
    private func menusWanted(at windowPoint: NSPoint) -> (panel: Bool, bar: Bool, scrollBar: Bool) {
        let pane = paneRect
        guard isDisplayed, !pane.isEmpty, (pane.minX...pane.maxX).contains(windowPoint.x) else {
            return (panelPinned && isDisplayed, false, false)
        }
        let bounds = NSRect(origin: .zero, size: pane.size)
        let point = NSPoint(x: windowPoint.x - pane.minX, y: windowPoint.y - pane.minY)
        let fromTop = bounds.height - point.y
        let inCorner = fromTop < 56 && point.x > bounds.width - 240
        let overPanel = panelVisible && fromTop < 510 && point.x > bounds.width - 370
        let overBar = barVisible && point.y < 80
        let atRightEdge = point.x > bounds.width - 24 && point.x <= bounds.width
        return (inCorner || overPanel || panelPinned, point.y < 56 || overBar, atRightEdge || scrollBarDragging)
    }

    func updateScrollMetrics() {
        scrollMetrics = pdfView.scrollMetrics
    }

    /// 전체화면에서 메뉴 막대가 내려오면 이벤트가 시스템 창으로 가므로 책 창 기준 위치를 쓴다.
    private func mouseMoved() {
        guard let window, document != nil, isDisplayed, NSEvent.pressedMouseButtons == 0 else { return }
        let mouse = window.mouseLocationOutsideOfEventStream
        let wanted = menusWanted(at: mouse)
        if wanted.panel { setPanel(visible: true) }
        if wanted.bar { barVisible = true }
        if wanted.scrollBar {
            updateScrollMetrics()
            scrollBarVisible = true
        }
        if !wanted.panel && panelVisible || !wanted.bar && barVisible || !wanted.scrollBar && scrollBarVisible {
            scheduleHide()
        } else {
            hideTask?.cancel()
            hideTask = nil
        }
    }

    private func scheduleHide() {
        guard hideTask == nil else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.hideTask = nil
            guard let mouse = self.window?.mouseLocationOutsideOfEventStream else { return }
            let wanted = self.menusWanted(at: mouse)
            if !wanted.panel { self.setPanel(visible: false) }
            if !wanted.bar { self.barVisible = false }
            if !wanted.scrollBar { self.scrollBarVisible = false }
        }
    }

    private func setPanel(visible: Bool) {
        guard panelVisible != visible else { return }
        panelVisible = visible
        if !visible { window?.makeFirstResponder(pdfView) }
    }

    func showPanel(_ tab: PanelTab) {
        guard document != nil else { return }
        self.tab = tab
        panelPinned = true
        setPanel(visible: true)
    }

    func closePanel() {
        panelPinned = false
        setPanel(visible: false)
    }

    // MARK: - 열기

    /// 이 칸에 다른 책을 연다.
    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, AppActions.epubType]
        if panel.runModal() == .OK, let url = panel.url { openFile(url) }
    }

    /// 이 칸에 PDF나 EPUB 파일을 연다. EPUB는 서재로 가져온 뒤 연다.
    func openFile(_ url: URL) {
        if AppActions.isEPUB(url) {
            Task {
                do {
                    let record = try await LibraryStore.shared.importBook(at: url)
                    openEPUB(id: record.id)
                } catch {
                    show(toast: "EPUB를 열 수 없습니다: \(error.localizedDescription)")
                }
            }
        } else {
            open(url)
        }
    }

    // MARK: - EPUB

    /// 서재의 EPUB를 이 탭에 연다. 책을 해석하는 동안은 불러오는 중으로 보인다.
    func openEPUB(id: String) {
        let library = LibraryStore.shared
        guard library.record(id: id) != nil else {
            return show(toast: "서재에서 이 책을 찾을 수 없습니다.")
        }
        loadingEPUBID = id
        let dir = library.contentDir(id)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { () throws -> EPUBBook in
                    EPUBCache.fixXHTMLEntities(in: dir)
                    return try EPUBBook(rootURL: dir)
                }
            }.value
            // 기다리는 사이 다른 책을 열었으면 버린다.
            guard loadingEPUBID == id else { return }
            loadingEPUBID = nil
            switch result {
            case .success(let book):
                guard let record = library.record(id: id) else { return }
                closePDF()
                epub?.flush()
                epub = ReaderModel(record: record, book: book)
                app?.saveSession()
            case .failure(let error):
                show(toast: "EPUB를 열 수 없습니다: \(error.localizedDescription)")
            }
        }
    }

    /// PDF를 닫고 빈 상태로 돌린다(EPUB를 열 때).
    private func closePDF() {
        guard document != nil else { return }
        flushPageSave()
        watcher?.stop()
        watcher = nil
        ocrTask?.cancel()
        pdfView.document = nil
        document = nil
        url = nil
        bookKey = nil
        book = BookData()
        hits = []
        highlightMode = false
        barVisible = false
        panelVisible = false
        panelPinned = false
        scrollBarVisible = false
    }

    func open(_ url: URL, keepingPage page: Int? = nil) {
        // iCloud 서재를 쓰면 연 PDF를 서재 폴더로 복사해 iPhone·iPad에서도 보이게 한다.
        // 목차와 형광펜은 파일 내용으로 찾으므로 그대로 따라간다. 원본 파일은 그대로 둔다.
        let original = url
        let url = AppModel.library.adopt(url)
        if url != original { LibraryStore.shared.pdfLibraryChanged += 1 }
        guard let document = PDFDocument(url: url) else {
            return show(toast: "PDF를 열 수 없습니다: \(url.lastPathComponent)")
        }
        guard !document.isLocked else {
            return show(toast: "암호가 걸린 PDF는 열 수 없습니다.")
        }
        flushPageSave()
        do {
            let key = try store.key(for: url)
            let book = store.load(key: key)
            self.bookKey = key
            self.book = book
            watcher?.stop()
            watcher = FileWatcher(url: store.fileURL(key)) { [weak self] in self?.reloadFromDisk() }
        } catch {
            return show(toast: error.localizedDescription)
        }
        if let epub {
            epub.flush()
            self.epub = nil
        }
        loadingEPUBID = nil
        self.document = document
        self.url = url
        ocrComplete = SearchablePDF.isComplete(document)
        hits = []
        query = ""
        // 문서를 붙이는 순간 첫 쪽으로 가며 lastPage가 덮이므로 먼저 읽어 둔다.
        let target = page ?? book.lastPage
        pdfView.document = document
        fitPageToView()
        annotations = [:]
        book.highlights.forEach(addAnnotations)
        go(toPage: target)
        currentPage = pdfView.currentPage.map(document.index(for:)) ?? 0
        app?.saveSession()
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        LibraryStore.shared.notePDFOpened(url)
        // 문서를 막 붙였을 때는 PDFView의 현재 쪽이 아직 0일 수 있어 가려던 쪽으로 계산한다.
        LibraryStore.shared.updatePDFProgress(url, Double(min(target, pageCount - 1) + 1) / Double(max(pageCount, 1)))
        enterFullScreen()
    }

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
        reportProgress()
        pageSaveTask?.cancel()
        pageSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// 서재 카드의 진행률을 갱신한다.
    private func reportProgress() {
        guard let url, pageCount > 0 else { return }
        LibraryStore.shared.updatePDFProgress(url, Double(currentPage + 1) / Double(pageCount))
    }

    private func flushPageSave() {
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

    /// 합친 결과를 화면의 형광펜에 반영한다.
    private func apply(_ newBook: BookData) {
        guard newBook != book else { return }
        let oldIDs = Set(book.highlights.map(\.id)), newIDs = Set(newBook.highlights.map(\.id))
        for id in oldIDs.subtracting(newIDs) {
            for annotation in annotations.removeValue(forKey: id) ?? [] {
                annotation.page?.removeAnnotation(annotation)
            }
        }
        // 지금 읽고 있는 쪽은 다른 기기 기록으로 덮지 않는다.
        let (keepPage, keepAt) = (book.lastPage, book.lastPageAt)
        book = newBook
        book.lastPage = keepPage
        book.lastPageAt = keepAt
        newBook.highlights.filter { !oldIDs.contains($0.id) }.forEach(addAnnotations)
    }

    func go(toPage index: Int) {
        guard let page = document?.page(at: max(0, min(index, pageCount - 1))) else { return }
        pdfView.go(to: page)
    }

    func show(toast message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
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
            isSub: entry.minor != nil,
            minor: entry.minor ?? 1, title: entry.title, page: entry.page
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

    // MARK: - 형광펜

    func highlightKeyPressed() {
        if pdfView.currentSelection?.string?.isEmpty == false {
            addHighlightFromSelection()
        } else {
            highlightMode.toggle()
        }
    }

    private func mouseReleased() {
        guard highlightMode, let window, tocDraft == nil,
              let hit = window.contentView?.hitTest(window.mouseLocationOutsideOfEventStream),
              hit.isDescendant(of: pdfView) else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.addHighlightFromSelection() }
        }
    }

    func addHighlightFromSelection() {
        guard let document, let selection = pdfView.currentSelection else { return }
        for page in selection.pages {
            let lines = selection.selectionsByLine().filter { $0.pages.contains(page) }
            let rects = lines.map { $0.bounds(for: page) }.filter { !$0.isEmpty }
            let text = lines.compactMap(\.string).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rects.isEmpty, !text.isEmpty else { continue }
            let highlight = BookCore.Highlight(page: document.index(for: page), rects: rects, text: text)
            book.addHighlight(highlight)
            addAnnotations(for: highlight)
        }
        pdfView.clearSelection()
        save()
    }

    func removeHighlight(_ id: UUID) {
        for annotation in annotations.removeValue(forKey: id) ?? [] {
            annotation.page?.removeAnnotation(annotation)
        }
        book.removeHighlight(id)
        save()
    }

    func highlightID(of annotation: PDFAnnotation) -> UUID? {
        annotations.first { $0.value.contains(annotation) }?.key
    }

    func go(to highlight: BookCore.Highlight) {
        guard let page = document?.page(at: highlight.page), let rect = highlight.rects.first else { return }
        pdfView.go(to: rect, on: page)
    }

    private func addAnnotations(for highlight: BookCore.Highlight) {
        guard let page = document?.page(at: highlight.page) else { return }
        annotations[highlight.id] = highlight.rects.map { rect in
            let annotation = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
            annotation.color = NSColor.systemYellow.withAlphaComponent(0.45)
            annotation.quadrilateralPoints = [
                NSPoint(x: 0, y: rect.height), NSPoint(x: rect.width, y: rect.height),
                NSPoint(x: 0, y: 0), NSPoint(x: rect.width, y: 0),
            ].map { NSValue(point: $0) }
            page.addAnnotation(annotation)
            return annotation
        }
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
        guard let url, ocrTask == nil, !ocrComplete else { return }
        let store = store
        ocrProgress = 0
        ocrTask = Task { [weak self] in
            do {
                let result = try await SearchablePDF.create(
                    from: url, to: SearchablePDF.outputURL(for: url)
                ) { done, total in
                    Task { @MainActor in self?.ocrProgress = Double(done) / Double(total) }
                }
                guard let self else { return }
                if let output = result.output {
                    // 쪽 번호와 좌표가 그대로이므로 목차와 형광펜을 새 파일로 옮긴다.
                    var moved = self.book
                    moved.setLastPage(self.currentPage)
                    try store.save(moved, key: store.key(for: output))
                    self.open(output, keepingPage: self.currentPage)
                    self.show(toast: "\(result.recognizedPages)쪽을 인식해 \(output.lastPathComponent)로 저장했습니다.")
                } else {
                    self.ocrComplete = true
                    self.show(toast: "모든 페이지에 이미 제대로 된 글자가 있어 OCR이 필요 없습니다.")
                }
            } catch is CancellationError {
                self?.show(toast: "OCR을 취소했습니다.")
            } catch {
                self?.show(toast: error.localizedDescription)
            }
            self?.ocrProgress = nil
            self?.ocrTask = nil
        }
    }

    func cancelOCR() {
        ocrTask?.cancel()
    }

    // MARK: - iCloud 서재

    var isInLibrary: Bool {
        guard let url else { return false }
        let folder = AppModel.library.documents.standardizedFileURL.resolvingSymlinksInPath().path
        return url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(folder + "/")
    }

    /// 지금 책을 서재(iCloud) 폴더로 복사해 iPhone·iPad에서도 보이게 한다.
    /// 목차와 형광펜은 파일 내용으로 찾으므로 그대로 따라간다.
    func addToLibrary() {
        guard let url, !isInLibrary else { return }
        do {
            let copy = try AppModel.library.importPDF(from: url)
            LibraryStore.shared.pdfLibraryChanged += 1
            open(copy, keepingPage: currentPage)
            show(toast: AppModel.library.isICloud
                 ? "iCloud 서재에 넣었습니다. 다른 기기에서도 볼 수 있습니다."
                 : "서재에 넣었습니다.")
        } catch {
            show(toast: "서재에 넣지 못했습니다: \(error.localizedDescription)")
        }
    }
}

private extension PDFPage {
    var hasText: Bool {
        string?.contains { !$0.isWhitespace } == true
    }
}
