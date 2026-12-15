import CryptoKit
import Foundation

/// 사용자가 직접 지정한 목차. `minor`가 nil이면 대목차, 값이 있으면 소목차다.
public struct TocEntry: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var major: Int
    public var minor: Int?
    public var title: String
    public var page: Int
    /// 기기 사이에서 같은 목차를 고쳤을 때 나중 것을 남기려고 둔다.
    public var updatedAt = Date()

    public init(major: Int, minor: Int?, title: String, page: Int) {
        self.major = major
        self.minor = minor
        self.title = title
        self.page = page
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        major = try c.decode(Int.self, forKey: .major)
        minor = try c.decodeIfPresent(Int.self, forKey: .minor)
        title = try c.decode(String.self, forKey: .title)
        page = try c.decode(Int.self, forKey: .page)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }

    public var label: String {
        minor.map { "\(major).\($0)" } ?? "\(major)"
    }

    var slot: [Int] { [major, minor ?? -1] }
}

/// 한 쪽 안의 형광펜. 여러 쪽에 걸친 선택은 쪽마다 하나씩 저장한다.
public struct Highlight: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var page: Int
    public var rects: [CGRect]
    public var text: String
    public var createdAt = Date()

    public init(page: Int, rects: [CGRect], text: String) {
        self.page = page
        self.rects = rects
        self.text = text
    }
}

/// iCloud에 두고 기기끼리 합치는 책 데이터(PDF의 BookData, EPUB의 EPUBAnnotations).
public protocol SyncedBookData: Codable, Equatable, Sendable {
    init()
    func merged(with other: Self) -> Self
}

public struct BookData: Codable, Equatable, Sendable, SyncedBookData {
    public var toc: [TocEntry] = []
    public var highlights: [Highlight] = []
    public var lastPage = 0
    public var lastPageAt = Date.distantPast
    /// 지운 목차와 형광펜. 다른 기기의 사본과 합칠 때 되살아나지 않게 남겨 둔다.
    public var removed: [UUID: Date] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        toc = try c.decodeIfPresent([TocEntry].self, forKey: .toc) ?? []
        highlights = try c.decodeIfPresent([Highlight].self, forKey: .highlights) ?? []
        lastPage = try c.decodeIfPresent(Int.self, forKey: .lastPage) ?? 0
        lastPageAt = try c.decodeIfPresent(Date.self, forKey: .lastPageAt) ?? .distantPast
        removed = try c.decodeIfPresent([UUID: Date].self, forKey: .removed) ?? [:]
    }

    /// 같은 번호의 목차가 있으면 교체하고, 번호 순서로 정렬해 둔다.
    public mutating func upsert(_ entry: TocEntry) {
        var entry = entry
        entry.updatedAt = Date()
        for old in toc where old.id != entry.id && old.slot == entry.slot {
            removed[old.id] = entry.updatedAt
        }
        toc.removeAll { $0.id == entry.id || $0.slot == entry.slot }
        toc.append(entry)
        sortToc()
    }

    public mutating func removeToc(_ id: UUID) {
        toc.removeAll { $0.id == id }
        removed[id] = Date()
    }

    public mutating func addHighlight(_ highlight: Highlight) {
        highlights.append(highlight)
        sortHighlights()
    }

    public mutating func removeHighlight(_ id: UUID) {
        highlights.removeAll { $0.id == id }
        removed[id] = Date()
    }

    public mutating func setLastPage(_ page: Int) {
        guard page != lastPage else { return }
        lastPage = page
        lastPageAt = Date()
    }

    /// 다른 기기에서 저장한 사본과 합친다. 지운 항목은 계속 지워진 채로 두고,
    /// 같은 목차를 양쪽에서 고쳤으면 나중에 고친 것을, 읽던 쪽도 나중에 본 것을 남긴다.
    public func merged(with other: BookData) -> BookData {
        var result = BookData()
        result.removed = removed.merging(other.removed, uniquingKeysWith: max)

        var highlightsByID: [UUID: Highlight] = [:]
        for highlight in highlights + other.highlights where result.removed[highlight.id] == nil {
            highlightsByID[highlight.id] = highlight
        }
        result.highlights = Array(highlightsByID.values)
        result.sortHighlights()

        var tocByID: [UUID: TocEntry] = [:]
        for entry in toc + other.toc where result.removed[entry.id] == nil {
            if let existing = tocByID[entry.id], existing.updatedAt >= entry.updatedAt { continue }
            tocByID[entry.id] = entry
        }
        // 두 기기에서 따로 같은 번호를 정했으면 나중 것만 남긴다.
        var bySlot: [[Int]: TocEntry] = [:]
        for entry in tocByID.values {
            if let existing = bySlot[entry.slot] {
                let (keep, drop) = existing.updatedAt >= entry.updatedAt ? (existing, entry) : (entry, existing)
                bySlot[entry.slot] = keep
                result.removed[drop.id] = keep.updatedAt
            } else {
                bySlot[entry.slot] = entry
            }
        }
        result.toc = Array(bySlot.values)
        result.sortToc()

        let newer = other.lastPageAt > lastPageAt ? other : self
        result.lastPage = newer.lastPage
        result.lastPageAt = newer.lastPageAt
        return result
    }

    private mutating func sortToc() {
        toc.sort { ($0.major, $0.minor ?? 0) < ($1.major, $1.minor ?? 0) }
    }

    private mutating func sortHighlights() {
        highlights.sort {
            ($0.page, -($0.rects.first?.maxY ?? 0), $0.createdAt.timeIntervalSince1970)
                < ($1.page, -($1.rects.first?.maxY ?? 0), $1.createdAt.timeIntervalSince1970)
        }
    }
}

/// 목차와 형광펜은 원본 PDF를 건드리지 않도록 파일 내용 해시별 JSON으로 저장한다.
///
/// iCloud 폴더에 있으면 다른 기기도 같은 파일을 고치므로 늘 조정된(coordinated) 읽기·쓰기를
/// 하고, 쓸 때는 디스크에 있는 내용과 합쳐서 쓴다. iCloud가 만든 충돌 사본도 합친 뒤 지운다.
public struct BookStore: Sendable {
    public let directory: URL

    /// 예전 버전이 쓰던 로컬 저장 위치(맥).
    public static var legacyDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PDFBookViewer", isDirectory: true)
    }

    public init(directory: URL? = nil) {
        self.directory = directory ?? Self.legacyDirectory
    }

    public func key(for pdf: URL) throws -> String {
        var hasher = SHA256()
        try coordinatedRead(pdf) { url in
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func fileURL(_ key: String) -> URL {
        directory.appendingPathComponent("\(key).json")
    }

    public func load(key: String) -> BookData { load(BookData.self, key: key) }

    public func load<T: SyncedBookData>(_ type: T.Type, key: String) -> T {
        let url = fileURL(key)
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var book = T()
        try? coordinatedRead(url) { book = Self.decode(T.self, $0) ?? T() }
        let resolved = resolveConflicts(at: url, into: book)
        if resolved != book { return (try? save(resolved, key: key)) ?? resolved }
        return resolved
    }

    /// 디스크에 있는 내용과 합쳐 저장하고, 합친 결과를 돌려준다.
    @discardableResult
    public func save<T: SyncedBookData>(_ book: T, key: String) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = fileURL(key)
        var merged = book
        var writeError: Error?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { url in
            do {
                if let onDisk = Self.decode(T.self, url) { merged = merged.merged(with: onDisk) }
                merged = resolveConflicts(at: url, into: merged)
                try JSONEncoder().encode(merged).write(to: url, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let error = coordinationError ?? writeError { throw error }
        return merged
    }

    /// 다른 저장소(예전 로컬 폴더나 예전 PORtia iCloud 서재)의 책 데이터를 모두 이 저장소로 합친다.
    public func importAll(from other: BookStore) {
        let files = (try? FileManager.default.contentsOfDirectory(at: other.directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            let key = file.deletingPathExtension().lastPathComponent
            if key.hasPrefix(Self.epubPrefix) {
                var decoded: EPUBAnnotations?
                _ = try? coordinatedRead(file) { decoded = Self.decode(EPUBAnnotations.self, $0) }
                if let decoded { try? save(decoded, key: key) }
                continue
            }
            var decoded: BookData?
            _ = try? coordinatedRead(file) { decoded = Self.decode(BookData.self, $0) }
            guard let book = decoded else { continue }
            try? save(book, key: file.deletingPathExtension().lastPathComponent)
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: EPUB

    static let epubPrefix = "epub-"

    /// EPUB 주석 파일의 키. 책 ID는 EPUB 파일 내용의 해시다.
    public static func epubKey(_ bookID: String) -> String { epubPrefix + bookID }

    public func loadEPUB(_ bookID: String) -> EPUBAnnotations {
        load(EPUBAnnotations.self, key: Self.epubKey(bookID))
    }

    @discardableResult
    public func saveEPUB(_ annotations: EPUBAnnotations, bookID: String) throws -> EPUBAnnotations {
        try save(annotations, key: Self.epubKey(bookID))
    }

    private func resolveConflicts<T: SyncedBookData>(at url: URL, into book: T) -> T {
        guard let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !versions.isEmpty else {
            return book
        }
        var merged = book
        for version in versions {
            if let other = Self.decode(T.self, version.url) { merged = merged.merged(with: other) }
            version.isResolved = true
        }
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        return merged
    }

    private func coordinatedRead(_ url: URL, _ body: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var readError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            do { try body(url) } catch { readError = error }
        }
        if let error = coordinationError ?? readError { throw error }
    }
}
