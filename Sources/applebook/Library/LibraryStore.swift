import BookCore
import Foundation

/// 서재: 가져온 책 목록을 저장한다.
/// ~/Library/Application Support/bookmac/
///   library.json
///   Books/<id>/content/      (이 맥에 풀어 둔 EPUB)
/// EPUB 파일 자체와 책별 주석(형광펜/책갈피/읽던 위치)은 PDF 서재와 같은 곳(iCloud)에 둔다:
///   Documents/<책>.epub, Data/epub-<id>.json
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var books: [BookRecord] = []
    /// 열어 본 PDF. 서재에는 이것과 PDF 서재 폴더의 파일이 함께 보인다.
    @Published private(set) var pdfs: [PDFRecord] = []
    @Published var importError: String?
    @Published var openRequest: String?
    /// 서재 창이 뜨기 전에 PDF 창을 열어 달라는 요청(예: Finder에서 PDF로 실행).
    @Published var pdfWindowRequest = false
    /// PDF 서재 폴더에 책을 넣었을 때 늘려서 목록을 다시 읽게 한다(iCloud가 아닐 때).
    @Published var pdfLibraryChanged = 0
    @Published var isImporting = false

    let baseDir: URL
    private var booksDir: URL { baseDir.appendingPathComponent("Books", isDirectory: true) }
    private var libraryFile: URL { baseDir.appendingPathComponent("library.json") }
    private var pdfsFile: URL { baseDir.appendingPathComponent("pdfs.json") }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // 앱 이름이 bookmac일 때부터 쓰던 폴더라 그대로 둔다.
        baseDir = support.appendingPathComponent("bookmac", isDirectory: true)
        try? FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)
        load()
        loadPDFs()
        Task { await migrateToICloud() }
    }

    var sortedBooks: [BookRecord] {
        books.sorted { ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt) }
    }

    func record(id: String) -> BookRecord? { books.first { $0.id == id } }

    func bookDir(_ id: String) -> URL { booksDir.appendingPathComponent(id, isDirectory: true) }
    func contentDir(_ id: String) -> URL { bookDir(id).appendingPathComponent("content", isDirectory: true) }
    private func annotationsFile(_ id: String) -> URL { bookDir(id).appendingPathComponent("annotations.json") }

    func coverURL(for record: BookRecord) -> URL? {
        record.coverPath.map { contentDir(record.id).appendingPathComponent($0) }
    }

    // MARK: Import

    /// EPUB를 서재에 넣는다. iCloud를 쓰면 파일을 iCloud 서재 폴더로 복사해 iPhone·iPad에서도 보이게 하고,
    /// 이 맥에서 읽을 수 있게 `Books/<id>/content`에 푼다. 이미 있는 책이면 그 기록을 돌려준다.
    func importBook(at url: URL) async throws -> BookRecord {
        isImporting = true
        defer { isImporting = false }
        let cache = EPUBCache(directory: booksDir)
        let info = try await Task.detached(priority: .userInitiated) { () throws -> (String, String, String, String?, String?) in
            let library = PDFLibrary.shared
            let file = library.adopt(url)
            let prepared = try cache.prepare(file)
            do {
                let book = try EPUBBook(rootURL: prepared.content)
                var cover: String?
                if let c = book.coverURL?.standardizedFileURL.path {
                    let prefix = prepared.content.standardizedFileURL.path + "/"
                    if c.hasPrefix(prefix) { cover = String(c.dropFirst(prefix.count)) }
                }
                let libraryName = library.isICloud && library.contains(file) ? file.lastPathComponent : nil
                return (prepared.id, book.title, book.author, cover, libraryName)
            } catch {
                cache.remove(prepared.id)
                throw error
            }
        }.value

        if let i = books.firstIndex(where: { $0.id == info.0 }) {
            books[i].lastOpenedAt = Date()
            if books[i].libraryFileName == nil { books[i].libraryFileName = info.4 }
            save()
            return books[i]
        }
        let rec = BookRecord(id: info.0, title: info.1, author: info.2, coverPath: info.3,
                             fileName: url.lastPathComponent, addedAt: Date(), lastOpenedAt: nil,
                             libraryFileName: info.4)
        books.append(rec)
        save()
        return rec
    }

    // MARK: iCloud로 옮기기

    /// 예전 버전은 EPUB를 이 맥에만 풀어 두고 PDF는 경로만 기억했다. iCloud 서재를 쓰게 되면
    /// 서재의 책 파일을 모두 iCloud 서재 폴더에 넣고, 형광펜·책갈피·읽던 위치도 iCloud로 옮긴다.
    /// 원본 파일은 그대로 둔다. 매번 실행해도 이미 옮긴 것은 건너뛴다.
    private func migrateToICloud() async {
        let library = await PDFLibrary.resolve()
        guard library.isICloud else { return }

        // EPUB 파일
        for record in books where record.libraryFileName == nil {
            let booksDir = self.booksDir
            let result = await Task.detached(priority: .utility) { () -> (String, String)? in
                guard let source = Self.findOriginal(of: record) ?? Self.repack(record, booksDir: booksDir),
                      let file = try? library.importFile(from: source),
                      let prepared = try? EPUBCache(directory: booksDir).prepare(file) else { return nil }
                return (prepared.id, file.lastPathComponent)
            }.value
            guard let (newID, name) = result, let i = books.firstIndex(where: { $0.id == record.id }) else { continue }
            if newID != record.id {
                // 다시 묶은 파일은 해시가 달라 책 ID가 바뀐다. 주석을 새 ID로 옮긴다.
                migrateAnnotations(of: record.id, to: newID)
                try? FileManager.default.removeItem(at: bookDir(record.id))
                let old = books.remove(at: i)
                books.append(BookRecord(id: newID, title: old.title, author: old.author, coverPath: old.coverPath,
                                        fileName: old.fileName, addedAt: old.addedAt, lastOpenedAt: old.lastOpenedAt,
                                        progress: old.progress, libraryFileName: name))
            } else {
                books[i].libraryFileName = name
            }
            save()
        }
        for record in books { migrateAnnotations(of: record.id, to: record.id) }

        // PDF 파일: 서재 폴더 밖에 있던 책을 iCloud 서재로 복사하고 기록이 사본을 가리키게 한다.
        for record in pdfs where !library.contains(record.url) && FileManager.default.fileExists(atPath: record.path) {
            let copy = await Task.detached(priority: .utility) { library.adopt(record.url) }.value
            guard copy != record.url, let i = pdfs.firstIndex(where: { $0.path == record.path }) else { continue }
            let key = Self.pdfKey(copy)
            pdfs[i].path = key
            // 같은 사본을 가리키는 기록이 둘이면 하나만 남긴다.
            var seen = Set<String>()
            pdfs = pdfs.filter { seen.insert($0.path).inserted }
            savePDFs()
        }
        pdfLibraryChanged += 1
    }

    /// 가져올 때 쓴 EPUB 파일이 다운로드·데스크탑·문서 폴더에 그대로 있으면 찾는다(내용 해시로 확인).
    nonisolated private static func findOriginal(of record: BookRecord) -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        for folder in ["Downloads", "Desktop", "Documents"] {
            let url = home.appendingPathComponent(folder).appendingPathComponent(record.fileName)
            if let data = try? Data(contentsOf: url), EPUBCache.bookID(of: data) == record.id { return url }
        }
        return nil
    }

    /// 원본을 찾을 수 없으면 풀어 둔 폴더를 다시 EPUB로 묶는다(mimetype은 압축 없이 맨 앞에).
    nonisolated private static func repack(_ record: BookRecord, booksDir: URL) -> URL? {
        let content = booksDir.appendingPathComponent(record.id).appendingPathComponent("content")
        guard FileManager.default.fileExists(atPath: content.appendingPathComponent("META-INF/container.xml").path)
        else { return nil }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        var name = record.fileName.lowercased().hasSuffix(".epub") ? record.fileName : "\(record.title).epub"
        name = name.replacingOccurrences(of: "/", with: "-")
        let out = temp.appendingPathComponent(name)
        func zip(_ args: [String]) -> Bool {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            p.currentDirectoryURL = content
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return false }
            p.waitUntilExit()
            return p.terminationStatus == 0
        }
        let hasMimetype = FileManager.default.fileExists(atPath: content.appendingPathComponent("mimetype").path)
        if hasMimetype, !zip(["-X0q", out.path, "mimetype"]) { return nil }
        guard zip(["-Xr9Dq", out.path, ".", "-x", "mimetype", "-x", ".bookmac-entities", "-x", ".DS_Store"]) else { return nil }
        return out
    }

    /// 책 폴더의 예전 주석 파일과 (ID가 바뀌었으면) 예전 ID의 iCloud 주석을 새 ID로 합친다.
    private func migrateAnnotations(of oldID: String, to newID: String) {
        let store = PDFLibrary.shared.store
        var merged = store.loadEPUB(newID)
        var changed = false
        let legacy = annotationsFile(oldID)
        if let data = try? Data(contentsOf: legacy), let old = try? decoder.decode(LegacyBookAnnotations.self, from: data) {
            let progress = books.first { $0.id == oldID }?.progress ?? 0
            merged = merged.merged(with: .legacy(highlights: old.highlights, bookmarks: old.bookmarks,
                                                 position: old.position, progress: progress))
            changed = true
        }
        if oldID != newID {
            merged = merged.merged(with: store.loadEPUB(oldID))
            changed = true
        }
        guard changed, (try? store.saveEPUB(merged, bookID: newID)) != nil else { return }
        // 옮긴 파일은 지우지 않고 이름만 바꿔 둔다.
        let done = legacy.deletingLastPathComponent().appendingPathComponent("annotations.migrated.json")
        try? FileManager.default.removeItem(at: done)
        try? FileManager.default.moveItem(at: legacy, to: done)
    }

    // MARK: Mutations

    /// 서재에서 지운다. iCloud 서재 폴더의 EPUB 파일도 지우므로 모든 기기에서 사라진다.
    func remove(_ id: String) {
        if let name = record(id: id)?.libraryFileName {
            let library = PDFLibrary.shared
            try? library.remove(library.documents.appendingPathComponent(name))
            pdfLibraryChanged += 1
        }
        books.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: bookDir(id))
        save()
    }

    func markOpened(_ id: String) {
        guard let i = books.firstIndex(where: { $0.id == id }) else { return }
        books[i].lastOpenedAt = Date()
        save()
    }

    func updateProgress(_ id: String, _ progress: Double) {
        guard let i = books.firstIndex(where: { $0.id == id }), abs(books[i].progress - progress) > 0.0001 else { return }
        books[i].progress = progress
        save()
    }

    // MARK: PDF

    nonisolated static func pdfKey(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    func pdfRecord(for url: URL) -> PDFRecord? {
        let key = Self.pdfKey(url)
        return pdfs.first { $0.path == key }
    }

    /// PDF를 열 때마다 불러 서재에 올리고 최근에 연 순서를 갱신한다.
    func notePDFOpened(_ url: URL) {
        let key = Self.pdfKey(url)
        if let i = pdfs.firstIndex(where: { $0.path == key }) {
            pdfs[i].lastOpenedAt = Date()
        } else {
            pdfs.append(PDFRecord(path: key, addedAt: Date(), lastOpenedAt: Date()))
        }
        savePDFs()
    }

    func updatePDFProgress(_ url: URL, _ progress: Double) {
        let key = Self.pdfKey(url)
        guard let i = pdfs.firstIndex(where: { $0.path == key }), abs(pdfs[i].progress - progress) > 0.0001 else { return }
        pdfs[i].progress = progress
        savePDFs()
    }

    /// 서재 목록에서만 뺀다. 파일과 밑줄·목차는 그대로 남는다.
    func removePDFRecord(_ url: URL) {
        let key = Self.pdfKey(url)
        pdfs.removeAll { $0.path == key }
        savePDFs()
    }

    private func loadPDFs() {
        if let data = try? Data(contentsOf: pdfsFile), let list = try? decoder.decode([PDFRecord].self, from: data) {
            pdfs = list
        } else {
            // 처음 실행: 예전 PDF 뷰어(PORtia)에서 열어 두었던 책을 서재에 올린다.
            var paths = UserDefaults.standard.stringArray(forKey: "openBookPaths") ?? []
            for suite in ["com.taekyung.portia", "local.pdfbookviewer"] {
                let legacy = UserDefaults(suiteName: suite)
                paths += legacy?.stringArray(forKey: "openBookPaths") ?? []
                if let last = legacy?.string(forKey: "lastBookPath") { paths.append(last) }
            }
            var seen = Set<String>()
            for path in paths where path.lowercased().hasSuffix(".pdf") {
                let key = Self.pdfKey(URL(fileURLWithPath: path))
                guard seen.insert(key).inserted else { continue }
                pdfs.append(PDFRecord(path: key, addedAt: Date(), lastOpenedAt: nil))
            }
            savePDFs()
        }
    }

    private func savePDFs() {
        guard let data = try? encoder.encode(pdfs) else { return }
        try? data.write(to: pdfsFile, options: .atomic)
    }

    // MARK: Annotations

    /// 다른 기기가 고치면 바뀌는 주석 파일(감시용).
    func annotationsURL(_ id: String) -> URL {
        PDFLibrary.shared.store.fileURL(BookStore.epubKey(id))
    }

    func loadAnnotations(_ id: String) -> BookAnnotations {
        migrateAnnotations(of: id, to: id)
        return PDFLibrary.shared.store.loadEPUB(id)
    }

    /// 디스크(다른 기기)의 내용과 합쳐 저장하고, 합친 결과를 돌려준다.
    @discardableResult
    func saveAnnotations(_ a: BookAnnotations, for id: String) -> BookAnnotations {
        (try? PDFLibrary.shared.store.saveEPUB(a, bookID: id)) ?? a
    }

    // MARK: Persistence

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private func load() {
        guard let data = try? Data(contentsOf: libraryFile),
              let list = try? decoder.decode([BookRecord].self, from: data) else { return }
        books = list.filter { FileManager.default.fileExists(atPath: contentDir($0.id).path) }
    }

    private func save() {
        guard let data = try? encoder.encode(books) else { return }
        try? data.write(to: libraryFile, options: .atomic)
    }
}
