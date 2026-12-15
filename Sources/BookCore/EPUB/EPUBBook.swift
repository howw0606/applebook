import Foundation

public struct TOCItem: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let title: String
    public let url: URL?
    public var children: [TOCItem]?
}

public struct SpineItem: Hashable, Sendable {
    public let url: URL
    public let size: Int
}

public enum EPUBError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self {
        case .invalid(let m): return m
        }
    }
}

/// 압축이 풀린 EPUB 폴더를 해석한다.
public final class EPUBBook: @unchecked Sendable {
    public let rootURL: URL
    public let opfURL: URL
    public let title: String
    public let author: String
    public let language: String?
    public let spine: [SpineItem]
    public let toc: [TOCItem]
    public let coverURL: URL?
    private let spineLookup: [String: Int]
    private let spineTitles: [String]

    public init(rootURL: URL) throws {
        self.rootURL = rootURL.standardizedFileURL

        guard let container = XNode.parse(url: rootURL.appendingPathComponent("META-INF/container.xml")),
              let fullPath = container.first("rootfile")?.attr("full-path"),
              let opfURL = EPUBBook.resolve(fullPath, relativeTo: URL(fileURLWithPath: rootURL.path, isDirectory: true))
        else { throw EPUBError.invalid("META-INF/container.xml을 읽을 수 없습니다.") }
        self.opfURL = opfURL

        guard let opf = XNode.parse(url: opfURL) else { throw EPUBError.invalid("패키지 문서(OPF)를 읽을 수 없습니다.") }

        // 메타데이터
        let metadata = opf.first("metadata")
        let title = metadata?.first("title")?.collapsedText ?? ""
        self.title = title.isEmpty ? opfURL.deletingPathExtension().lastPathComponent : title
        self.author = (metadata?.all("creator") ?? []).map(\.collapsedText).filter { !$0.isEmpty }.joined(separator: ", ")
        self.language = metadata?.first("language")?.collapsedText

        // 매니페스트
        struct Item { let url: URL; let mediaType: String; let properties: String }
        var manifest: [String: Item] = [:]
        for node in opf.first("manifest")?.childElements("item") ?? [] {
            guard let id = node.attr("id"), let href = node.attr("href"),
                  let url = EPUBBook.resolve(href, relativeTo: opfURL) else { continue }
            manifest[id] = Item(url: url, mediaType: node.attr("media-type") ?? "", properties: node.attr("properties") ?? "")
        }

        // 스파인
        let spineNode = opf.first("spine")
        var spine: [SpineItem] = []
        for ref in spineNode?.childElements("itemref") ?? [] {
            guard let idref = ref.attr("idref"), let item = manifest[idref] else { continue }
            let size = (try? item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 1000
            spine.append(SpineItem(url: item.url, size: max(size, 200)))
        }
        guard !spine.isEmpty else { throw EPUBError.invalid("읽을 수 있는 본문이 없습니다.") }
        self.spine = spine

        var lookup: [String: Int] = [:]
        for (i, s) in spine.enumerated() where lookup[EPUBBook.key(s.url)] == nil { lookup[EPUBBook.key(s.url)] = i }
        self.spineLookup = lookup

        // 표지
        var cover: URL? = manifest.values.first { $0.properties.split(separator: " ").contains("cover-image") }?.url
        if cover == nil,
           let coverID = metadata?.childElements("meta").first(where: { $0.attr("name") == "cover" })?.attr("content") {
            cover = manifest[coverID]?.url
        }
        if cover == nil {
            cover = manifest.first { $0.key.lowercased().contains("cover") && $0.value.mediaType.hasPrefix("image/") }?.value.url
        }
        self.coverURL = cover

        // 목차: EPUB3 nav → EPUB2 NCX → 스파인
        var toc: [TOCItem] = []
        if let nav = manifest.values.first(where: { $0.properties.split(separator: " ").contains("nav") }),
           let navRoot = XNode.parse(url: nav.url) {
            toc = EPUBBook.parseNav(navRoot, base: nav.url)
        }
        if toc.isEmpty {
            let ncx = spineNode?.attr("toc").flatMap { manifest[$0] }
                ?? manifest.values.first { $0.mediaType == "application/x-dtbncx+xml" }
            if let ncx, let ncxRoot = XNode.parse(url: ncx.url) {
                toc = EPUBBook.parseNCX(ncxRoot, base: ncx.url)
            }
        }
        if toc.isEmpty {
            toc = spine.enumerated().map { TOCItem(title: "\($0.offset + 1)", url: $0.element.url, children: nil) }
        }
        self.toc = toc

        // 스파인 항목별 장 제목
        var titles = [String?](repeating: nil, count: spine.count)
        func walk(_ items: [TOCItem]) {
            for item in items {
                if let url = item.url, let i = lookup[EPUBBook.key(url)], titles[i] == nil { titles[i] = item.title }
                if let c = item.children { walk(c) }
            }
        }
        walk(toc)
        var last = self.title
        self.spineTitles = titles.map { t in
            if let t { last = t }
            return last
        }
    }

    public func spineIndex(for url: URL?) -> Int? {
        guard let url else { return nil }
        return spineLookup[EPUBBook.key(url)]
    }

    public func chapterTitle(_ spine: Int) -> String {
        spineTitles.indices.contains(spine) ? spineTitles[spine] : title
    }

    public var flatTOC: [TOCItem] {
        var out: [TOCItem] = []
        func walk(_ items: [TOCItem]) { for i in items { out.append(i); if let c = i.children { walk(c) } } }
        walk(toc)
        return out
    }

    // MARK: - Helpers

    public static func key(_ url: URL) -> String { url.standardizedFileURL.path }

    public static func resolve(_ href: String, relativeTo base: URL) -> URL? {
        if let u = URL(string: href, relativeTo: base) { return u.absoluteURL }
        var allowed = CharacterSet.urlPathAllowed
        allowed.insert("#")
        if let enc = href.addingPercentEncoding(withAllowedCharacters: allowed),
           let u = URL(string: enc, relativeTo: base) { return u.absoluteURL }
        return nil
    }

    private static func parseNav(_ root: XNode, base: URL) -> [TOCItem] {
        let navs = root.all("nav")
        let toc = navs.first { ($0.attr("type") ?? "").split(separator: " ").contains("toc") } ?? navs.first
        guard let ol = toc?.first("ol") else { return [] }
        return parseOL(ol, base: base)
    }

    private static func parseOL(_ ol: XNode, base: URL) -> [TOCItem] {
        ol.childElements("li").compactMap { li in
            let a = li.childElements("a").first ?? li.childElements("span").first ?? li.first("a")
            let title = a?.collapsedText ?? ""
            let url = a?.attr("href").flatMap { resolve($0, relativeTo: base) }
            let sub = li.childElements("ol").first.map { parseOL($0, base: base) } ?? []
            if title.isEmpty && sub.isEmpty { return nil }
            return TOCItem(title: title.isEmpty ? "—" : title, url: url, children: sub.isEmpty ? nil : sub)
        }
    }

    private static func parseNCX(_ root: XNode, base: URL) -> [TOCItem] {
        guard let navMap = root.first("navMap") else { return [] }
        func point(_ p: XNode) -> TOCItem {
            let title = p.childElements("navLabel").first?.first("text")?.collapsedText ?? ""
            let url = p.childElements("content").first?.attr("src").flatMap { resolve($0, relativeTo: base) }
            let kids = p.childElements("navPoint").map(point)
            return TOCItem(title: title.isEmpty ? "—" : title, url: url, children: kids.isEmpty ? nil : kids)
        }
        return navMap.childElements("navPoint").map(point)
    }
}
