import AppKit
import SwiftUI

enum ReaderTheme: String, Codable, CaseIterable, Identifiable {
    case light, sepia, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .light: return "밝게"
        case .sepia: return "세피아"
        case .dark: return "어둡게"
        }
    }
    var nsBackground: NSColor {
        switch self {
        case .light: return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        case .sepia: return NSColor(srgbRed: 0.965, green: 0.937, blue: 0.875, alpha: 1)
        case .dark: return NSColor(srgbRed: 0.118, green: 0.118, blue: 0.125, alpha: 1)
        }
    }
    var nsForeground: NSColor {
        switch self {
        case .light: return NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
        case .sepia: return NSColor(srgbRed: 0.25, green: 0.19, blue: 0.13, alpha: 1)
        case .dark: return NSColor(srgbRed: 0.85, green: 0.84, blue: 0.81, alpha: 1)
        }
    }
    var background: Color { Color(nsColor: nsBackground) }
    var foreground: Color { Color(nsColor: nsForeground) }
}

enum ReaderFont: String, Codable, CaseIterable, Identifiable {
    case original, myeongjo, gothic, georgia, system
    var id: String { rawValue }
    var label: String {
        switch self {
        case .original: return "책 기본값"
        case .myeongjo: return "명조 (AppleMyungjo)"
        case .gothic: return "고딕 (Apple SD 산돌고딕 Neo)"
        case .georgia: return "Georgia"
        case .system: return "시스템 (San Francisco)"
        }
    }
    var css: String {
        switch self {
        case .original: return ""
        case .myeongjo: return "'AppleMyungjo', 'Nanum Myeongjo', serif"
        case .gothic: return "'Apple SD Gothic Neo', sans-serif"
        case .georgia: return "Georgia, 'AppleMyungjo', serif"
        case .system: return "-apple-system, 'Apple SD Gothic Neo', sans-serif"
        }
    }
}

struct ReaderSettings: Codable, Equatable {
    var fontScale: Double = 1.0
    var font: ReaderFont = .original
    var lineHeight: Double = 0      // 0 = 책 기본값
    var margin: Double = 56
    var theme: ReaderTheme = .light
    var columns: Int = 0            // 0 = 자동, 1 = 한 쪽, 2 = 두 쪽
    var pageAnimation: Bool = true

    init() {}

    // 새 항목이 추가돼도 기존에 저장된 설정을 잃지 않도록 항목별로 읽는다.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ReaderSettings()
        fontScale = try c.decodeIfPresent(Double.self, forKey: .fontScale) ?? d.fontScale
        font = (try? c.decodeIfPresent(ReaderFont.self, forKey: .font)) ?? d.font
        lineHeight = try c.decodeIfPresent(Double.self, forKey: .lineHeight) ?? d.lineHeight
        margin = try c.decodeIfPresent(Double.self, forKey: .margin) ?? d.margin
        theme = (try? c.decodeIfPresent(ReaderTheme.self, forKey: .theme)) ?? d.theme
        columns = try c.decodeIfPresent(Int.self, forKey: .columns) ?? d.columns
        pageAnimation = try c.decodeIfPresent(Bool.self, forKey: .pageAnimation) ?? d.pageAnimation
    }

    private static let key = "readerSettings"

    static func load() -> ReaderSettings {
        // 번들 ID를 바꾸기 전(app.bookmac.reader)의 보기 설정도 읽는다.
        let stored = UserDefaults.standard.data(forKey: key)
            ?? UserDefaults(suiteName: "app.bookmac.reader")?.data(forKey: key)
        guard let data = stored,
              let s = try? JSONDecoder().decode(ReaderSettings.self, from: data) else { return ReaderSettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    var jsDict: [String: Any] {
        ["fontScale": fontScale, "fontFamily": font.css, "lineHeight": lineHeight,
         "margin": margin, "theme": theme.rawValue, "columns": columns, "animate": pageAnimation]
    }
}
