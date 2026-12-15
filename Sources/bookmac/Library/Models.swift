import AppKit
import SwiftUI

import BookCore

// EPUB 주석 모델은 BookCore에 있다(iOS 앱과 함께 쓰고 iCloud로 동기화한다).
// BookCore에도 PDF용 Highlight가 있으므로, 이 앱에서 Highlight는 EPUB 형광펜을 뜻한다.
typealias Highlight = EPUBHighlight
typealias Bookmark = EPUBBookmark
typealias BookAnnotations = EPUBAnnotations

extension HighlightColor {
    var nsColor: NSColor {
        let c = rgb
        return NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
    }

    var color: Color { Color(nsColor: nsColor) }

    var swatch: NSImage {
        let img = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            self.nsColor.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        return img
    }
}

/// 예전 버전이 책 폴더(Books/<id>/annotations.json)에 저장하던 주석. iCloud로 한 번 옮길 때만 읽는다.
struct LegacyBookAnnotations: Codable {
    var highlights: [EPUBHighlight] = []
    var bookmarks: [EPUBBookmark] = []
    var position: ReadingPosition?
}

struct BookRecord: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var author: String
    var coverPath: String?
    var fileName: String
    var addedAt: Date
    var lastOpenedAt: Date?
    var progress: Double = 0
    /// iCloud 서재 폴더 안의 EPUB 파일 이름. 없으면 아직 서재 폴더에 넣지 않은 책이다.
    var libraryFileName: String?
}

/// 서재에 올라온 PDF. 파일은 그 자리에 두고 경로만 기억한다(서재 폴더에 복사한 PDF도 같이 기록된다).
struct PDFRecord: Codable, Identifiable, Hashable {
    var path: String
    var addedAt: Date
    var lastOpenedAt: Date?
    var progress: Double = 0

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
}
