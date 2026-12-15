import BookCore
import Observation
import PDFKit
import UIKit

/// 서재(책 목록)와 지금 읽고 있는 책.
@MainActor
@Observable
final class LibraryModel {
    private(set) var library: Library?
    let index = LibraryIndex()
    var reader: ReaderModel?
    var epubReader: EPUBReaderModel?
    var message: String?
    @ObservationIgnored private var identityObserver: NSObjectProtocol?
    @ObservationIgnored private var pendingOpen: URL?

    func start() async {
        guard library == nil else { return }
        await connect()
        identityObserver = NotificationCenter.default.addObserver(
            forName: .NSUbiquityIdentityDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.connect() }
        }
    }

    /// iCloud 로그인 상태가 바뀌면 서재 위치를 다시 찾는다.
    private func connect() async {
        let library = await Library.resolve()
        self.library = library
        index.start(library)
        if let url = pendingOpen {
            pendingOpen = nil
            handleOpen(url)
        }
    }

    func open(_ item: LibraryIndex.Item) {
        guard let library else { return }
        if !item.isDownloaded { index.download(item) }
        if item.isEPUB { return openEPUB(item.url, library: library) }
        let reader = ReaderModel(url: item.url, library: library)
        self.reader = reader
        Task { await reader.load() }
    }

    func closeReader() {
        reader?.close()
        reader = nil
        index.refresh()
    }

    private func openEPUB(_ url: URL, library: Library) {
        epubReader?.close()
        let reader = EPUBReaderModel(url: url, library: library)
        epubReader = reader
        Task { await reader.load() }
    }

    func closeEPUBReader() {
        epubReader?.close()
        epubReader = nil
        index.refresh()
    }

    /// 앱이 뒤로 갈 때 읽던 위치를 바로 저장한다.
    func flush() {
        reader?.flushPageSave()
        epubReader?.flush()
    }

    /// 파일 앱에서 고른 PDF·EPUB들을 서재로 복사한다.
    func importFiles(_ urls: [URL]) {
        guard let library else { return }
        Task {
            var failed: [String] = []
            for url in urls {
                let ok = await Task.detached {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return (try? library.importFile(from: url)) != nil
                }.value
                if !ok { failed.append(url.lastPathComponent) }
            }
            index.refresh()
            if !failed.isEmpty { message = "가져오지 못한 파일: \(failed.joined(separator: ", "))" }
        }
    }

    /// 다른 앱에서 "applebook로 열기"한 PDF·EPUB는 서재에 넣고 바로 연다.
    func handleOpen(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        guard ext == "pdf" || ext == "epub" else { return }
        guard let library else { return pendingOpen = url }
        Task {
            let copy = await Task.detached { () -> URL? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try? library.importFile(from: url)
            }.value
            guard let copy else { return message = "\(url.lastPathComponent)을(를) 열 수 없습니다." }
            index.refresh()
            if ext == "epub" { return openEPUB(copy, library: library) }
            reader?.close()
            let reader = ReaderModel(url: copy, library: library)
            self.reader = reader
            await reader.load()
        }
    }

    func delete(_ item: LibraryIndex.Item) {
        guard let library else { return }
        do {
            try library.remove(item.url)
            index.refresh()
        } catch {
            message = "지우지 못했습니다: \(error.localizedDescription)"
        }
    }
}

/// 책 표지(첫 쪽) 그림을 만들어 두고 다시 쓴다.
@MainActor
enum CoverCache {
    private static let cache = NSCache<NSURL, UIImage>()

    static func cover(for url: URL, modified: Date) async -> UIImage? {
        if url.pathExtension.lowercased() == "epub" { return await epubCover(for: url, modified: modified) }
        let key = "\(url.path)|\(modified.timeIntervalSince1970)" as NSString
        let cacheKey = NSURL(string: key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "") ?? url as NSURL
        if let image = cache.object(forKey: cacheKey) { return image }
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
            return page.thumbnail(of: CGSize(width: 240, height: 340), for: .cropBox)
        }.value
        if let image { cache.setObject(image, forKey: cacheKey) }
        return image
    }

    /// EPUB는 이 기기에 풀어 둔 뒤 책에 든 표지 그림을 쓴다.
    private static func epubCover(for url: URL, modified: Date) async -> UIImage? {
        let key = NSURL(fileURLWithPath: url.path + "|\(modified.timeIntervalSince1970)")
        if let image = cache.object(forKey: key) { return image }
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let prepared = try? EPUBCache.standard.prepare(url),
                  let cover = (try? EPUBBook(rootURL: prepared.content))?.coverURL,
                  let image = UIImage(contentsOfFile: cover.path) else { return nil }
            return image.preparingThumbnail(of: CGSize(width: 240, height: 340)) ?? image
        }.value
        if let image { cache.setObject(image, forKey: key) }
        return image
    }
}
