import AppKit
import BookCore
import SwiftUI

/// 서재 화면에서 고를 수 있는 보기.
enum ShelfFilter: String, CaseIterable, Identifiable {
    case all = "전체"
    case epub = "EPUB"
    case pdf = "PDF"

    var id: Self { self }
}

/// 서재의 PDF 한 권: 열어 본 기록과 PDF 서재 폴더의 파일을 합친 것.
struct PDFShelfItem: Identifiable {
    let url: URL
    var record: PDFRecord?
    var folderItem: LibraryIndex.Item?

    var id: String { LibraryStore.pdfKey(url) }
    var isInFolder: Bool { folderItem != nil }
    var isDownloaded: Bool { folderItem?.isDownloaded ?? true }
    var date: Date { record?.lastOpenedAt ?? record?.addedAt ?? folderItem?.modified ?? .distantPast }
}

/// 서재 책장: EPUB와 PDF를 최근에 읽은 순서로 한 목록에 보여 준다.
/// 서재 창과 PDF 창 안의 서재가 함께 쓴다.
struct LibraryShelf: View {
    @EnvironmentObject private var library: LibraryStore
    /// PDF를 고르면 부른다(서재 창: PDF 창에 열기, PDF 창: 탭에 열기).
    let openPDF: (URL) -> Void
    /// EPUB를 고르면 부른다.
    let openEPUB: (String) -> Void

    @AppStorage("shelfFilter") private var filter = ShelfFilter.all
    @State private var pendingDelete: BookRecord?
    @State private var pendingPDFDelete: PDFShelfItem?
    @State private var pdfLibrary: Library?
    private var pdfIndex: LibraryIndex { AppActions.pdfIndex }

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 180), spacing: 28, alignment: .top)]

    private enum Entry: Identifiable {
        case epub(BookRecord)
        /// 다른 기기에서 iCloud 서재에 넣어 아직 이 맥에 풀지 않은 EPUB.
        case cloudEPUB(LibraryIndex.Item)
        case pdf(PDFShelfItem)

        var id: String {
            switch self {
            case .epub(let rec): "epub:\(rec.id)"
            case .cloudEPUB(let item): "cloud:\(item.url.path)"
            case .pdf(let item): "pdf:\(item.id)"
            }
        }

        var date: Date {
            switch self {
            case .epub(let rec): rec.lastOpenedAt ?? rec.addedAt
            case .cloudEPUB(let item): item.modified
            case .pdf(let item): item.date
            }
        }
    }

    /// 서재의 EPUB: 이 맥의 기록과 iCloud 서재 폴더의 .epub 파일을 합친 것.
    /// 다른 기기에서 지운 책(기록에는 있으나 폴더에 없는 파일)은 목록을 다 모은 뒤 숨긴다.
    private var epubEntries: [Entry] {
        let cloud = pdfIndex.items.filter(\.isEPUB)
        let names = Set(cloud.map { $0.url.lastPathComponent })
        let known = Set(library.books.compactMap(\.libraryFileName))
        let records = library.books.filter { rec in
            guard pdfLibrary?.isICloud == true, pdfIndex.isGathered, let name = rec.libraryFileName else { return true }
            return names.contains(name)
        }
        return records.map(Entry.epub) + cloud.filter { !known.contains($0.url.lastPathComponent) }.map(Entry.cloudEPUB)
    }

    private var pdfItems: [PDFShelfItem] {
        var byKey: [String: PDFShelfItem] = [:]
        let fm = FileManager.default
        for record in library.pdfs where fm.fileExists(atPath: record.path) {
            byKey[record.path] = PDFShelfItem(url: record.url, record: record)
        }
        for item in pdfIndex.items where !item.isEPUB {
            let key = LibraryStore.pdfKey(item.url)
            if byKey[key] != nil {
                byKey[key]?.folderItem = item
            } else {
                byKey[key] = PDFShelfItem(url: item.url, record: library.pdfRecord(for: item.url), folderItem: item)
            }
        }
        return Array(byKey.values)
    }

    private var entries: [Entry] {
        var list: [Entry] = []
        if filter != .pdf { list += epubEntries }
        if filter != .epub { list += pdfItems.map(Entry.pdf) }
        return list.sorted { $0.date > $1.date }
    }

    var body: some View {
        let entries = entries
        VStack(spacing: 0) {
            Picker("보기", selection: $filter) {
                ForEach(ShelfFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
            .padding(.top, 14)

            if entries.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 32) {
                        ForEach(entries) { entry in
                            switch entry {
                            case .epub(let rec): epubCard(rec)
                            case .cloudEPUB(let item): cloudEPUBCard(item)
                            case .pdf(let item): pdfCard(item)
                            }
                        }
                    }
                    .padding(28)
                }
            }
        }
        .task { pdfLibrary = await AppActions.startPDFIndex() }
        .onReceive(library.$pdfLibraryChanged) { _ in pdfIndex.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            pdfIndex.refresh()
        }
        .confirmationDialog("‘\(pendingDelete?.title ?? "")’을(를) 서재에서 삭제할까요?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("삭제", role: .destructive) {
                if let rec = pendingDelete { library.remove(rec.id) }
                pendingDelete = nil
            }
        } message: {
            Text(pendingDelete?.libraryFileName != nil
                 ? "iCloud 서재에서 지워 모든 기기에서 사라집니다. 처음 가져온 원본 EPUB 파일은 그대로 남습니다."
                 : "이 맥의 서재에서 지웁니다. 원본 EPUB 파일은 그대로 남습니다.")
        }
        .confirmationDialog("‘\(pendingPDFDelete?.url.deletingPathExtension().lastPathComponent ?? "")’을(를) 삭제할까요?",
                            isPresented: Binding(get: { pendingPDFDelete != nil },
                                                 set: { if !$0 { pendingPDFDelete = nil } })) {
            Button("삭제", role: .destructive) {
                if let item = pendingPDFDelete { deleteFolderPDF(item) }
                pendingPDFDelete = nil
            }
        } message: {
            Text(pdfLibrary?.isICloud == true
                 ? "서재 폴더의 책 파일이 지워지며, iCloud로 연결된 모든 기기에서 사라집니다."
                 : "서재 폴더에 복사해 둔 PDF 파일이 지워집니다.")
        }
    }

    // MARK: 카드

    private func epubCard(_ rec: BookRecord) -> some View {
        BookCard(record: rec, coverURL: library.coverURL(for: rec))
            .overlay(alignment: .topLeading) { FormatBadge(text: "EPUB") }
            .onTapGesture { openEPUB(rec.id) }
            .contextMenu {
                Button("열기") { openEPUB(rec.id) }
                Divider()
                Button("서재에서 삭제…", role: .destructive) { pendingDelete = rec }
            }
    }

    private func cloudEPUBCard(_ item: LibraryIndex.Item) -> some View {
        PDFCard(item: item)
            .overlay(alignment: .topLeading) { FormatBadge(text: "EPUB") }
            .onTapGesture { openCloudEPUB(item) }
            .contextMenu {
                Button(item.isDownloaded ? "열기" : "내려받기") { openCloudEPUB(item) }
                Divider()
                Button("서재 폴더에서 삭제…", role: .destructive) {
                    pendingPDFDelete = PDFShelfItem(url: item.url, record: nil, folderItem: item)
                }
            }
    }

    /// 아직 풀지 않은 EPUB: 내려받기 전이면 내려받기만 시작하고, 받았으면 이 맥에 풀어서 연다.
    private func openCloudEPUB(_ item: LibraryIndex.Item) {
        guard item.isDownloaded else { return pdfIndex.download(item) }
        Task {
            do {
                let rec = try await library.importBook(at: item.url)
                openEPUB(rec.id)
            } catch {
                library.importError = "\(item.url.lastPathComponent)\n\(error.localizedDescription)"
            }
        }
    }

    private func pdfCard(_ item: PDFShelfItem) -> some View {
        Group {
            if let folderItem = item.folderItem {
                PDFCard(item: folderItem, progress: item.record?.progress)
            } else {
                PDFCard(url: item.url, subtitle: item.url.deletingLastPathComponent().lastPathComponent,
                        progress: item.record?.progress)
            }
        }
        .overlay(alignment: .topLeading) { FormatBadge(text: "PDF") }
        .onTapGesture { open(item) }
        .contextMenu {
            Button(item.isDownloaded ? "열기" : "내려받기") { open(item) }
            Button("Finder에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Divider()
            if item.isInFolder {
                Button("서재 폴더에서 삭제…", role: .destructive) { pendingPDFDelete = item }
            } else {
                Button("서재에서 빼기") { library.removePDFRecord(item.url) }
            }
        }
    }

    private func open(_ item: PDFShelfItem) {
        if let folderItem = item.folderItem, !folderItem.isDownloaded {
            pdfIndex.download(folderItem)
        } else {
            openPDF(item.url)
        }
    }

    private func deleteFolderPDF(_ item: PDFShelfItem) {
        guard let pdfLibrary else { return }
        do {
            try pdfLibrary.remove(item.url)
            library.removePDFRecord(item.url)
            pdfIndex.refresh()
        } catch {
            library.importError = "\(item.url.lastPathComponent)\n\(error.localizedDescription)"
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "books.vertical")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.secondary)
            Text(filter == .all ? "서재가 비어 있습니다" : "\(filter.rawValue) 책이 없습니다")
                .font(.title2.weight(.semibold))
            Text("EPUB·PDF 파일을 끌어다 놓거나 ⌘O로 여세요.")
                .foregroundStyle(.secondary)
            Button("책 열기…") { AppActions.presentOpenPanel() }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 표지 왼쪽 위의 형식 표시.
private struct FormatBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
            .padding(6)
            .allowsHitTesting(false)
    }
}
