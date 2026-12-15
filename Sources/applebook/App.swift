import AppKit
import BookCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct BookmacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var library = LibraryStore.shared

    var body: some Scene {
        Window("applebook 서재", id: "library") {
            LibraryView()
                .environmentObject(library)
        }
        .defaultSize(width: 900, height: 620)
        .commands { AppCommands() }

        // 읽기 창: EPUB와 PDF를 탭으로 열고, 두 권을 나란히 볼 수 있다.
        Window("applebook", id: "pdf") {
            RootView(app: AppModel.shared)
                .frame(minWidth: 640, minHeight: 480)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 800)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in await AppActions.importAndOpen(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@MainActor
enum AppActions {
    static var openWindow: OpenWindowAction?

    static let epubType = UTType("org.idpf.epub-container") ?? UTType(filenameExtension: "epub") ?? .data

    static func isEPUB(_ url: URL) -> Bool { url.pathExtension.lowercased() == "epub" }
    static func isPDF(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pdf" }

    /// EPUB는 서재로 가져와 열고, PDF는 그 자리에서 연다. 둘 다 읽기 창의 탭으로 열린다.
    static func importAndOpen(_ urls: [URL]) async {
        let store = LibraryStore.shared
        for url in urls {
            if isPDF(url) {
                openPDF(url)
            } else if isEPUB(url) {
                do {
                    let rec = try await store.importBook(at: url)
                    open(rec.id)
                } catch {
                    store.importError = "\(url.lastPathComponent)\n\(error.localizedDescription)"
                }
            }
        }
    }

    /// 서재 창에 끌어다 놓은 파일: PDF도 서재(iCloud) 폴더로 복사한 뒤 연다.
    static func addToLibraryAndOpen(_ urls: [URL]) async {
        let store = LibraryStore.shared
        for url in urls {
            guard isPDF(url) else {
                await importAndOpen([url])
                continue
            }
            store.isImporting = true
            let result = await Task.detached(priority: .userInitiated) {
                Result { try PDFLibrary.shared.importPDF(from: url) }
            }.value
            store.isImporting = false
            switch result {
            case .success(let copy):
                store.pdfLibraryChanged += 1
                openPDF(copy)
            case .failure(let error):
                store.importError = "\(url.lastPathComponent)\n\(error.localizedDescription)"
            }
        }
    }

    /// 서재의 EPUB를 읽기 창의 탭으로 연다.
    static func open(_ id: String) {
        AppModel.shared.openEPUB(id: id)
        showPDFWindow()
    }

    static func openPDF(_ url: URL) {
        AppModel.shared.open(url)
        showPDFWindow()
    }

    static func showPDFWindow() {
        if let openWindow {
            openWindow(id: "pdf")
        } else {
            LibraryStore.shared.pdfWindowRequest = true
        }
    }

    static func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [epubType, .pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "읽을 EPUB 또는 PDF 파일을 선택하세요"
        panel.prompt = "열기"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await importAndOpen(urls) }
    }

    /// 서재 창과 PDF 창의 서재 패널이 함께 쓰는 PDF 서재 목록.
    static let pdfIndex = LibraryIndex()
    private static var pdfIndexStarted = false

    /// PDF 서재를 찾아 목록 감시를 (한 번만) 시작한다.
    @discardableResult
    static func startPDFIndex() async -> Library {
        let library = await PDFLibrary.resolve()
        if !pdfIndexStarted {
            pdfIndexStarted = true
            pdfIndex.start(library)
        }
        return library
    }

    /// 최근에 연 PDF 중 지금도 있는 파일(서재 폴더 안의 것은 뺀다).
    static func recentPDFs(excludingFolder folder: URL?) -> [URL] {
        let prefix = folder.map { $0.standardizedFileURL.resolvingSymlinksInPath().path + "/" }
        return NSDocumentController.shared.recentDocumentURLs.filter { url in
            isPDF(url) && FileManager.default.fileExists(atPath: url.path)
                && !(prefix.map { url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix($0) } ?? false)
        }
    }

    static func showPDFLibraryFolder() {
        Task {
            let library = await PDFLibrary.resolve()
            NSWorkspace.shared.open(library.documents)
        }
    }
}

/// PDF 창이 앞에 있을 때 메뉴가 그 창의 AppModel을 쓰도록 넘겨준다.
struct PDFAppKey: FocusedValueKey {
    typealias Value = AppModel
}

extension FocusedValues {
    var pdfApp: AppModel? {
        get { self[PDFAppKey.self] }
        set { self[PDFAppKey.self] = newValue }
    }
}

struct AppCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.pdfApp) private var pdf: AppModel?

    var body: some Commands {
        // 읽기 창에서 지금 키보드를 받는 탭. EPUB 탭이면 reader, PDF 탭이면 book.document가 있다.
        let tab = pdf?.focused
        let reader = tab?.epub
        let book = reader == nil ? tab : nil

        CommandGroup(replacing: .newItem) {
            Button("열기…") { AppActions.presentOpenPanel() }
                .keyboardShortcut("o")
            // PDF 창(전체화면일 때가 많다)에서는 창을 바꾸지 않고 그 안에 서재를 띄운다.
            Button("서재 보기") {
                if let tab { tab.libraryVisible = true } else { openWindow(id: "library") }
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            if pdf != nil {
                Button("서재 창 열기") { openWindow(id: "library") }
            }
            Button("읽기 창 보기") { AppActions.showPDFWindow() }
            Button("PDF 서재 폴더 열기") { AppActions.showPDFLibraryFolder() }
            if let pdf, let tab {
                Divider()
                Button("새 탭") { pdf.newTab() }
                    .keyboardShortcut("t")
                Button(AppModel.library.isICloud ? "이 책을 iCloud 서재에 넣기" : "이 책을 서재에 넣기") {
                    tab.addToLibrary()
                }
                    .disabled(tab.document == nil || tab.isInLibrary)
                Divider()
                Button("탭 닫기") { pdf.closeFocused() }
                    .keyboardShortcut("w")
            }
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("책에서 검색…") {
                if let reader {
                    reader.requestSearchFocus()
                } else {
                    book?.showPanel(.search)
                }
            }
            .keyboardShortcut("f")
            .disabled(reader == nil && book?.document == nil)
        }

        CommandMenu("읽기") {
            Button("다음 페이지") { reader?.nextPage() }
                .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
            Button("이전 페이지") { reader?.prevPage() }
                .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
            Button("다음 장") { reader?.nextChapter() }
                .keyboardShortcut("]")
            Button("이전 장") { reader?.prevChapter() }
                .keyboardShortcut("[")
            Divider()
            Button("형광펜 칠하기") { Task { await reader?.addHighlight(.yellow) } }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Menu("형광펜 색") {
                ForEach(HighlightColor.allCases) { c in
                    Button(c.label) { Task { await reader?.addHighlight(c) } }
                }
            }
            Button("메모와 함께 형광펜…") { Task { await reader?.addHighlight(.yellow, editNote: true) } }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("책갈피 추가/제거") { Task { await reader?.toggleBookmark() } }
                .keyboardShortcut("d")
            Divider()
            Button("목차") { reader?.showSidebar(.toc) }
                .keyboardShortcut("1", modifiers: [.command, .option])
            Button("검색") { reader?.requestSearchFocus() }
                .keyboardShortcut("2", modifiers: [.command, .option])
            Button("형광펜 목록") { reader?.showSidebar(.highlights) }
                .keyboardShortcut("3", modifiers: [.command, .option])
            Button("책갈피 목록") { reader?.showSidebar(.bookmarks) }
                .keyboardShortcut("4", modifiers: [.command, .option])
        }

        CommandMenu("탭") {
            Button("새 탭") { pdf?.newTab() }
                .disabled(pdf == nil)
            Button(pdf?.isSplit == true ? "한 권만 보기" : "두 권 나란히 보기") { pdf?.toggleSplit() }
                .keyboardShortcut("\\")
                .disabled(pdf == nil)
            Button("다음 탭") { pdf?.selectNeighbor(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(pdf == nil)
            Button("이전 탭") { pdf?.selectNeighbor(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(pdf == nil)
        }

        CommandMenu("PDF") {
            let noBook = book?.document == nil
            Button("목차 패널") { book?.showPanel(.toc) }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(noBook)
            Button("밑줄 패널") { book?.showPanel(.highlights) }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(noBook)
            Divider()
            Button("이 페이지를 목차로 지정…") { book?.beginTocEdit() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(noBook)
            Button(book?.highlightMode == true ? "형광펜 끄기" : "형광펜 켜기") { book?.highlightMode.toggle() }
                .keyboardShortcut("h", modifiers: [.command, .option])
                .disabled(noBook)
            Button(book?.twoPages == true ? "한 쪽 보기" : "두 쪽 보기") { book?.twoPages.toggle() }
                .disabled(noBook)
            Divider()
            Button("OCR 실행") { book?.startOCR() }
                .disabled(noBook || book?.ocrProgress != nil || book?.ocrComplete == true)
        }

        CommandGroup(after: .toolbar) {
            if let book, book.document != nil {
                Button("화면에 맞추기") { book.resetZoom() }
                    .keyboardShortcut("0")
                    .disabled(book.document == nil)
            } else {
                Button("글자 크게") { reader?.adjustFont(0.1) }
                    .keyboardShortcut("=")
                Button("글자 작게") { reader?.adjustFont(-0.1) }
                    .keyboardShortcut("-")
                Button("기본 글자 크기") { reader?.settings.fontScale = 1 }
                    .keyboardShortcut("0")
                Menu("테마") {
                    ForEach(ReaderTheme.allCases) { t in
                        Button(t.label) { reader?.settings.theme = t }
                    }
                }
            }
            Divider()
        }
    }
}
