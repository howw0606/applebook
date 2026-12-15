import Foundation
import Observation

/// 책 PDF와 책 데이터(JSON)를 두는 곳.
///
/// iCloud에 로그인돼 있으면 앱 전용 iCloud 컨테이너를 쓴다. 맥과 iPhone·iPad가 같은 컨테이너를
/// 보므로 서버 없이 동기화된다. PDF는 `Documents`(Finder와 파일 앱에 "applebook" 폴더로 보임)에,
/// 책 데이터는 사용자에게 안 보이는 `Data`에 둔다. iCloud를 쓸 수 없으면 기기 안에 저장한다.
public struct Library: Sendable {
    /// 앱 이름을 applebook으로 바꾸기 전에 만든 ID라 그대로 쓴다(바꾸면 iCloud 서재가 새로 생긴다).
    public static let containerID = "iCloud.com.taekyung.bookmac"
    /// 앱 이름이 PORtia였을 때 쓰던 컨테이너. 처음 한 번 applebook 서재로 옮겨 온다.
    public static let legacyContainerID = "iCloud.com.taekyung.portia"

    /// 책 PDF를 두는 폴더.
    public let documents: URL
    public let store: BookStore
    public let isICloud: Bool

    /// iCloud 컨테이너를 처음 찾을 때는 오래 걸릴 수 있으므로 메인 스레드 밖에서 찾는다.
    public static func resolve() async -> Library {
        await Task.detached(priority: .userInitiated) { resolveBlocking() }.value
    }

    /// 맥 앱은 시작할 때 열린 탭을 되살려야 해서 바로 찾는다.
    public static func resolveBlocking() -> Library {
        let fileManager = FileManager.default
        let library: Library
        if let container = fileManager.url(forUbiquityContainerIdentifier: containerID) {
            library = Library(
                documents: container.appendingPathComponent("Documents", isDirectory: true),
                store: BookStore(directory: container.appendingPathComponent("Data", isDirectory: true)),
                isICloud: true
            )
        } else {
            #if os(macOS)
            let documents = BookStore.legacyDirectory.appendingPathComponent("Books", isDirectory: true)
            #else
            let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            #endif
            library = Library(documents: documents, store: BookStore(), isICloud: false)
        }
        try? fileManager.createDirectory(at: library.documents, withIntermediateDirectories: true)
        if library.isICloud {
            library.migrateLocalData()
            Task.detached(priority: .utility) { library.migrateLegacyContainer() }
        }
        return library
    }

    /// 예전 PORtia iCloud 서재의 PDF와 책 데이터를 applebook 서재로 복사한다. 원본은 그대로 둔다.
    /// 아직 기기에 없는 파일은 조정된 읽기가 내려받으므로 오래 걸릴 수 있어 백그라운드에서 한다.
    private func migrateLegacyContainer() {
        let fileManager = FileManager.default
        let marker = store.directory.appendingPathComponent(".portia-migrated")
        guard !fileManager.fileExists(atPath: marker.path),
              let legacy = fileManager.url(forUbiquityContainerIdentifier: Self.legacyContainerID) else { return }
        try? fileManager.createDirectory(at: store.directory, withIntermediateDirectories: true)

        let oldDocuments = legacy.appendingPathComponent("Documents", isDirectory: true)
        let pdfs = (try? fileManager.contentsOfDirectory(at: oldDocuments, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension.lowercased() == "pdf" } ?? []
        var failed = false
        for source in pdfs {
            let destination = documents.appendingPathComponent(source.lastPathComponent)
            guard !fileManager.fileExists(atPath: destination.path) else { continue }
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(
                readingItemAt: source, options: [], writingItemAt: destination, options: .forReplacing,
                error: &coordinationError
            ) { from, to in
                do { try fileManager.copyItem(at: from, to: to) } catch { copyError = error }
            }
            if coordinationError != nil || copyError != nil { failed = true }
        }
        store.importAll(from: BookStore(directory: legacy.appendingPathComponent("Data", isDirectory: true)))
        // 실패한 파일이 있으면 다음 실행 때 다시 시도한다(이미 옮긴 파일은 건너뛴다).
        if !failed { fileManager.createFile(atPath: marker.path, contents: Data()) }
    }

    /// iCloud를 쓰기 전에 기기 안에 저장한 책 데이터를 iCloud로 합친다.
    /// 원본은 지우지 않고 `Migrated` 폴더로 옮겨 둔다.
    private func migrateLocalData() {
        let local = BookStore()
        let fileManager = FileManager.default
        let files = (try? fileManager.contentsOfDirectory(at: local.directory, includingPropertiesForKeys: nil)) ?? []
        let jsons = files.filter { $0.pathExtension == "json" }
        guard !jsons.isEmpty else { return }
        store.importAll(from: local)
        let backup = local.directory.appendingPathComponent("Migrated", isDirectory: true)
        try? fileManager.createDirectory(at: backup, withIntermediateDirectories: true)
        for file in jsons {
            let target = backup.appendingPathComponent(file.lastPathComponent)
            try? fileManager.removeItem(at: target)
            try? fileManager.moveItem(at: file, to: target)
        }
    }

    /// PDF를 서재 폴더로 복사한다. 이미 서재 안에 있으면 그대로 돌려준다.
    public func importPDF(from source: URL) throws -> URL { try importFile(from: source) }

    public func contains(_ url: URL) -> Bool {
        let folder = documents.standardizedFileURL.resolvingSymlinksInPath().path
        return url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(folder + "/")
    }

    /// iCloud 서재를 쓰고 있으면 파일을 서재로 복사해 그 사본을 돌려준다(모든 기기에서 보이게).
    /// 이미 서재 안에 있거나, iCloud가 아니거나, 복사하지 못하면 원래 파일을 돌려준다.
    public func adopt(_ url: URL) -> URL {
        guard isICloud, !contains(url) else { return url }
        return (try? importFile(from: url)) ?? url
    }

    /// PDF·EPUB 파일을 서재 폴더로 복사한다. 이미 서재 안에 있으면 그대로 돌려주고,
    /// 같은 이름에 내용까지 같은 파일이 있으면 새로 복사하지 않고 그 파일을 돌려준다.
    public func importFile(from source: URL) throws -> URL {
        if contains(source) { return source }
        let name = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension.lowercased().isEmpty ? "pdf" : source.pathExtension.lowercased()
        let fm = FileManager.default
        try? fm.createDirectory(at: documents, withIntermediateDirectories: true)
        var destination = documents.appendingPathComponent("\(name).\(ext)")
        var index = 2
        while fm.fileExists(atPath: destination.path) {
            if Self.sameContents(source, destination) { return destination }
            destination = documents.appendingPathComponent("\(name) \(index).\(ext)")
            index += 1
        }
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(
            readingItemAt: source, options: [], writingItemAt: destination, options: .forReplacing,
            error: &coordinationError
        ) { from, to in
            do { try FileManager.default.copyItem(at: from, to: to) } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError { throw error }
        return destination
    }

    private static func sameContents(_ a: URL, _ b: URL) -> Bool {
        let sizeA = (try? a.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        let sizeB = (try? b.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        guard let sizeA, sizeA == sizeB else { return false }
        var equal = false
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: b, options: [], error: &coordinationError) { b in
            equal = FileManager.default.contentsEqual(atPath: a.path, andPath: b.path)
        }
        return equal
    }

    /// 서재에서 PDF를 지운다. iCloud면 모든 기기에서 지워진다.
    public func remove(_ url: URL) throws {
        var coordinationError: NSError?
        var removeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { url in
            do { try FileManager.default.removeItem(at: url) } catch { removeError = error }
        }
        if let error = coordinationError ?? removeError { throw error }
    }
}

/// 파일이 다른 기기에서 바뀌면(iCloud가 새 내용을 받아오면) 알려 준다.
public final class FileWatcher: NSObject, NSFilePresenter, @unchecked Sendable {
    public let presentedItemURL: URL?
    public let presentedItemOperationQueue = OperationQueue.main
    private let onChange: @MainActor () -> Void

    public init(url: URL, onChange: @escaping @MainActor () -> Void) {
        presentedItemURL = url
        self.onChange = onChange
        super.init()
        NSFileCoordinator.addFilePresenter(self)
    }

    public func stop() {
        NSFileCoordinator.removeFilePresenter(self)
    }

    public func presentedItemDidChange() { notify() }
    public func presentedItemDidGain(_ version: NSFileVersion) { notify() }

    private func notify() {
        MainActor.assumeIsolated { onChange() }
    }
}

/// 서재 폴더의 PDF·EPUB 목록. iCloud면 아직 내려받지 않은 책도 보여 주고, 책 데이터(JSON)는
/// 작으므로 모두 미리 내려받아 둔다.
@MainActor
@Observable
public final class LibraryIndex {
    public struct Item: Identifiable, Hashable, Sendable {
        public var url: URL
        public var isDownloaded: Bool
        /// 내려받는 중이면 0...1.
        public var downloadProgress: Double?
        public var modified: Date
        public var size: Int
        /// iCloud에 올리지 못한 까닭(예: iCloud 저장 공간 부족). 다른 기기에는 보이지 않는다.
        public var uploadError: String?

        public var id: URL { url }
        public var title: String { url.deletingPathExtension().lastPathComponent }
        public var isEPUB: Bool { url.pathExtension.lowercased() == "epub" }
    }

    public private(set) var items: [Item] = []
    /// 처음 목록을 다 모았는지. 그 전에는 items가 비어 있어도 책이 없다는 뜻이 아니다.
    public private(set) var isGathered = false
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var library: Library?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    public init() {}

    public func start(_ library: Library) {
        stop()
        self.library = library
        guard library.isICloud else { return refreshLocal() }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope, NSMetadataQueryUbiquitousDataScope]
        query.predicate = NSPredicate(
            format: "%K LIKE[c] '*.pdf' OR %K LIKE[c] '*.epub' OR %K LIKE[c] '*.json'",
            NSMetadataItemFSNameKey, NSMetadataItemFSNameKey, NSMetadataItemFSNameKey
        )
        let center = NotificationCenter.default
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(center.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.readQuery() }
            })
        }
        self.query = query
        query.start()
    }

    public func stop() {
        query?.stop()
        query = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    /// iCloud가 아니면 폴더를 다시 읽는다. iCloud면 알아서 갱신된다.
    public func refresh() {
        if library?.isICloud == false { refreshLocal() }
    }

    /// 아직 기기에 없는 책을 내려받기 시작한다.
    public func download(_ item: Item) {
        try? FileManager.default.startDownloadingUbiquitousItem(at: item.url)
    }

    private func refreshLocal() {
        guard let library else { return }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: library.documents, includingPropertiesForKeys: keys, options: .skipsHiddenFiles
        )) ?? []
        isGathered = true
        items = files.filter { ["pdf", "epub"].contains($0.pathExtension.lowercased()) }.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return Item(url: url, isDownloaded: true, downloadProgress: nil,
                        modified: values?.contentModificationDate ?? .distantPast, size: values?.fileSize ?? 0,
                        uploadError: nil)
        }
        .sorted { $0.modified > $1.modified }
    }

    private func readQuery() {
        guard let query else { return }
        query.disableUpdates()
        defer { query.enableUpdates() }
        var pdfs: [Item] = []
        for case let item as NSMetadataItem in query.results {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { continue }
            let status = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String
            let downloaded = status == NSMetadataUbiquitousItemDownloadingStatusCurrent
            if url.pathExtension.lowercased() == "json" {
                if !downloaded { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
                continue
            }
            let downloading = item.value(forAttribute: NSMetadataUbiquitousItemIsDownloadingKey) as? Bool == true
            let percent = item.value(forAttribute: NSMetadataUbiquitousItemPercentDownloadedKey) as? Double
            pdfs.append(Item(
                url: url,
                isDownloaded: downloaded,
                downloadProgress: downloading && !downloaded ? (percent ?? 0) / 100 : nil,
                modified: item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date ?? .distantPast,
                size: (item.value(forAttribute: NSMetadataItemFSSizeKey) as? NSNumber)?.intValue ?? 0,
                uploadError: (item.value(forAttribute: NSMetadataUbiquitousItemUploadingErrorKey) as? NSError)?
                    .localizedDescription
            ))
        }
        items = pdfs.sorted { $0.modified > $1.modified }
        isGathered = true
    }
}
