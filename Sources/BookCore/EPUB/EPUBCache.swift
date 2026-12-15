import CryptoKit
import Foundation

/// EPUB 파일을 기기 안에 풀어 두는 곳. 서재(iCloud)에는 .epub 파일 하나만 두고,
/// 기기마다 처음 열 때 `<폴더>/<책 ID>/content`에 푼다.
public struct EPUBCache: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// iOS 앱이 쓰는 기본 위치.
    public static var standard: EPUBCache {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return EPUBCache(directory: support.appendingPathComponent("EPUB", isDirectory: true))
    }

    public func bookDirectory(_ id: String) -> URL { directory.appendingPathComponent(id, isDirectory: true) }
    public func contentDirectory(_ id: String) -> URL {
        bookDirectory(id).appendingPathComponent("content", isDirectory: true)
    }

    /// 책 ID: EPUB 파일 내용의 SHA-256 앞 20자. 어느 기기에서 계산해도 같다.
    public static func bookID(of data: Data) -> String {
        String(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(20))
    }

    public struct Prepared: Sendable {
        public let id: String
        public let content: URL
    }

    /// 파일을 읽어 책 ID를 구하고, 아직 풀지 않았으면 푼다. 오래 걸리므로 메인 스레드 밖에서 부른다.
    public func prepare(_ file: URL) throws -> Prepared {
        let data = try Self.coordinatedData(file)
        let id = Self.bookID(of: data)
        let content = contentDirectory(id)
        let fm = FileManager.default
        if !fm.fileExists(atPath: content.appendingPathComponent("META-INF/container.xml").path) {
            try? fm.removeItem(at: content)
            do {
                try ZipArchive.extract(data, to: content)
            } catch {
                try? fm.removeItem(at: bookDirectory(id))
                throw error
            }
        }
        Self.fixXHTMLEntities(in: content)
        return Prepared(id: id, content: content)
    }

    public func remove(_ id: String) {
        try? FileManager.default.removeItem(at: bookDirectory(id))
    }

    /// iCloud 파일은 다른 기기가 쓰는 중일 수 있어 조정된 읽기로 읽는다(아직 없으면 내려받기를 기다린다).
    public static func coordinatedData(_ url: URL) throws -> Data {
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            result = Result { try Data(contentsOf: url) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    /// WebKit의 XML 파서는 XHTML 안의 HTML 엔티티(&nbsp; 등)를 오류로 처리하므로
    /// 풀 때 숫자 엔티티로 바꿔 둔다. (한 번만 실행)
    public static func fixXHTMLEntities(in content: URL) {
        let marker = content.appendingPathComponent(".bookmac-entities")
        let fm = FileManager.default
        guard !fm.fileExists(atPath: marker.path) else { return }
        let exts: Set<String> = ["xhtml", "xht", "xml", "opf", "ncx"]
        if let e = fm.enumerator(at: content, includingPropertiesForKeys: nil) {
            for case let url as URL in e where exts.contains(url.pathExtension.lowercased()) {
                if let data = try? Data(contentsOf: url), let fixed = XNode.fixEntities(data) {
                    try? fixed.write(to: url, options: .atomic)
                }
            }
        }
        fm.createFile(atPath: marker.path, contents: Data())
    }
}
