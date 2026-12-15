import Foundation

/// EPUB 형광펜 색. 화면 색은 맥·iOS 앱에서 각자 붙인다.
public enum HighlightColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case yellow, green, blue, pink, purple

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .yellow: return "노랑"
        case .green: return "초록"
        case .blue: return "파랑"
        case .pink: return "분홍"
        case .purple: return "보라"
        }
    }

    /// sRGB 0...1
    public var rgb: (red: Double, green: Double, blue: Double) {
        switch self {
        case .yellow: return (1.00, 0.84, 0.04)
        case .green: return (0.40, 0.85, 0.40)
        case .blue: return (0.35, 0.68, 1.00)
        case .pink: return (1.00, 0.45, 0.65)
        case .purple: return (0.70, 0.52, 1.00)
        }
    }
}

/// EPUB 형광펜. 위치는 장(spine) 본문의 문자 오프셋이다.
public struct EPUBHighlight: Codable, Identifiable, Hashable, Sendable {
    public var id: String = UUID().uuidString
    public var spine: Int
    public var start: Int
    public var end: Int
    public var text: String
    public var color: HighlightColor
    public var note: String = ""
    public var createdAt: Date = Date()
    /// 색이나 메모를 고친 때. 두 기기에서 고쳤으면 나중 것을 남긴다.
    public var updatedAt: Date = Date()

    public init(spine: Int, start: Int, end: Int, text: String, color: HighlightColor, note: String = "") {
        self.spine = spine
        self.start = start
        self.end = end
        self.text = text
        self.color = color
        self.note = note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        spine = try c.decode(Int.self, forKey: .spine)
        start = try c.decode(Int.self, forKey: .start)
        end = try c.decode(Int.self, forKey: .end)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        color = (try? c.decode(HighlightColor.self, forKey: .color)) ?? .yellow
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .distantPast
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }
}

public struct EPUBBookmark: Codable, Identifiable, Hashable, Sendable {
    public var id: String = UUID().uuidString
    public var spine: Int
    public var offset: Int
    public var chapter: String
    public var snippet: String
    public var createdAt: Date = Date()

    public init(spine: Int, offset: Int, chapter: String, snippet: String) {
        self.spine = spine
        self.offset = offset
        self.chapter = chapter
        self.snippet = snippet
    }
}

public struct ReadingPosition: Codable, Hashable, Sendable {
    public var spine: Int
    public var offset: Int

    public init(spine: Int, offset: Int) {
        self.spine = spine
        self.offset = offset
    }
}

/// EPUB 한 권의 형광펜·책갈피·읽던 위치. iCloud `Data/epub-<책 ID>.json`에 두고 기기끼리 합친다.
public struct EPUBAnnotations: Codable, Equatable, Sendable, SyncedBookData {
    public private(set) var highlights: [EPUBHighlight] = []
    public private(set) var bookmarks: [EPUBBookmark] = []
    public private(set) var position: ReadingPosition?
    public private(set) var positionAt = Date.distantPast
    /// 0...1, 읽던 위치와 함께 저장한다.
    public private(set) var progress: Double = 0
    /// 지운 형광펜·책갈피. 다른 기기의 사본과 합칠 때 되살아나지 않게 남겨 둔다.
    public private(set) var removed: [String: Date] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        highlights = try c.decodeIfPresent([EPUBHighlight].self, forKey: .highlights) ?? []
        bookmarks = try c.decodeIfPresent([EPUBBookmark].self, forKey: .bookmarks) ?? []
        position = try c.decodeIfPresent(ReadingPosition.self, forKey: .position)
        positionAt = try c.decodeIfPresent(Date.self, forKey: .positionAt) ?? .distantPast
        progress = try c.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        removed = try c.decodeIfPresent([String: Date].self, forKey: .removed) ?? [:]
    }

    public func highlight(_ id: String) -> EPUBHighlight? { highlights.first { $0.id == id } }

    /// 새 형광펜을 넣거나, 같은 id가 있으면 고친다.
    public mutating func upsert(_ highlight: EPUBHighlight) {
        var highlight = highlight
        highlight.updatedAt = Date()
        if let i = highlights.firstIndex(where: { $0.id == highlight.id }) {
            highlights[i] = highlight
        } else {
            highlights.append(highlight)
        }
    }

    public mutating func removeHighlight(_ id: String) {
        highlights.removeAll { $0.id == id }
        removed[id] = Date()
    }

    public mutating func addBookmark(_ bookmark: EPUBBookmark) {
        bookmarks.append(bookmark)
    }

    public mutating func removeBookmark(_ id: String) {
        bookmarks.removeAll { $0.id == id }
        removed[id] = Date()
    }

    public mutating func setPosition(_ position: ReadingPosition, progress: Double) {
        guard position != self.position || abs(progress - self.progress) > 0.0001 else { return }
        self.position = position
        self.progress = progress
        positionAt = Date()
    }

    /// 다른 기기의 사본과 합친다. 지운 항목은 계속 지워진 채로 두고, 같은 형광펜을
    /// 양쪽에서 고쳤으면 나중 것을, 읽던 위치도 나중에 본 것을 남긴다.
    public func merged(with other: EPUBAnnotations) -> EPUBAnnotations {
        var result = EPUBAnnotations()
        result.removed = removed.merging(other.removed, uniquingKeysWith: max)

        var highlightsByID: [String: EPUBHighlight] = [:]
        for h in highlights + other.highlights where result.removed[h.id] == nil {
            if let existing = highlightsByID[h.id], existing.updatedAt >= h.updatedAt { continue }
            highlightsByID[h.id] = h
        }
        result.highlights = highlightsByID.values.sorted { ($0.spine, $0.start, $0.id) < ($1.spine, $1.start, $1.id) }

        var bookmarksByID: [String: EPUBBookmark] = [:]
        for b in bookmarks + other.bookmarks where result.removed[b.id] == nil { bookmarksByID[b.id] = b }
        result.bookmarks = bookmarksByID.values.sorted { ($0.spine, $0.offset, $0.id) < ($1.spine, $1.offset, $1.id) }

        let newer = other.positionAt > positionAt ? other : self
        result.position = newer.position
        result.positionAt = newer.positionAt
        result.progress = newer.progress
        return result
    }

    /// 예전 맥 앱이 책 폴더에 따로 저장하던 주석을 읽어 온다(합치기 전용).
    public static func legacy(highlights: [EPUBHighlight], bookmarks: [EPUBBookmark],
                              position: ReadingPosition?, progress: Double) -> EPUBAnnotations {
        var a = EPUBAnnotations()
        a.highlights = highlights
        a.bookmarks = bookmarks
        a.position = position
        a.progress = progress
        // 예전 위치는 언제 본 것인지 모르므로 가장 오래된 것으로 친다.
        a.positionAt = position == nil ? .distantPast : Date(timeIntervalSince1970: 1)
        return a
    }

    private enum CodingKeys: String, CodingKey {
        case highlights, bookmarks, position, positionAt, progress, removed
    }
}
