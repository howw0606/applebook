import BookCore
import AppKit
import SwiftUI
import WebKit

/// 본문을 그리는 WKWebView.
/// 세 손가락 탭 찾아보기는 직접 처리한다. WebKit 기본 동작은 다단으로 나눈 페이지에서
/// 손가락 아래 낱말을 엇나가게 찾아 문단 전체를 고르거나 아무 반응이 없을 때가 있다.
final class BookWebView: WKWebView {
    weak var reader: ReaderModel?

    override func quickLook(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let cssY = isFlipped ? p.y : bounds.height - p.y
        let script = "window.bm && bm.wordAt(\(Double(p.x)), \(Double(cssY)))"
        evaluateJavaScript(script) { [weak self] result, _ in
            guard let self, let info = result as? [String: Any],
                  let text = info["text"] as? String, !text.isEmpty,
                  let x = info["x"] as? Double, let y = info["y"] as? Double else { return }
            let size = (info["fontSize"] as? Double) ?? 16
            let word = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size)])
            let point = NSPoint(x: x, y: self.isFlipped ? y : self.bounds.height - y)
            self.showDefinition(for: word, at: point)
        }
    }

    private static let hiddenItems: Set<String> = [
        "WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward",
        "WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierDownloadLinkedFile",
        "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierDownloadImage",
        "WKMenuItemIdentifierOpenFrameInNewWindow", "WKMenuItemIdentifierInspectElement",
    ]

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items where BookWebView.hiddenItems.contains(item.identifier?.rawValue ?? "") {
            menu.removeItem(item)
        }
        guard let reader else { return }

        var custom: [NSMenuItem] = []
        let hl = NSMenuItem(title: "형광펜", action: nil, keyEquivalent: "")
        hl.image = NSImage(systemSymbolName: "highlighter", accessibilityDescription: nil)
        let sub = NSMenu()
        for c in HighlightColor.allCases {
            let it = NSMenuItem(title: c.label, action: #selector(highlightAction(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = c.rawValue
            it.image = c.swatch
            sub.addItem(it)
        }
        hl.submenu = sub
        custom.append(hl)

        let noteItem = NSMenuItem(title: "메모와 함께 형광펜…", action: #selector(highlightWithNote(_:)), keyEquivalent: "")
        noteItem.target = self
        noteItem.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: nil)
        custom.append(noteItem)

        if let id = reader.contextHighlightID {
            custom.append(.separator())
            let recolor = NSMenuItem(title: "형광펜 색 바꾸기", action: nil, keyEquivalent: "")
            let rsub = NSMenu()
            for c in HighlightColor.allCases {
                let it = NSMenuItem(title: c.label, action: #selector(recolorAction(_:)), keyEquivalent: "")
                it.target = self
                it.representedObject = [id, c.rawValue]
                it.image = c.swatch
                rsub.addItem(it)
            }
            recolor.submenu = rsub
            custom.append(recolor)

            let edit = NSMenuItem(title: "메모 편집…", action: #selector(editNoteAction(_:)), keyEquivalent: "")
            edit.target = self
            edit.representedObject = id
            custom.append(edit)

            let del = NSMenuItem(title: "형광펜 지우기", action: #selector(deleteAction(_:)), keyEquivalent: "")
            del.target = self
            del.representedObject = id
            del.image = NSImage(systemSymbolName: "eraser", accessibilityDescription: nil)
            custom.append(del)
        }
        custom.append(.separator())
        for (i, item) in custom.enumerated() { menu.insertItem(item, at: i) }
    }

    @objc private func highlightAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let color = HighlightColor(rawValue: raw) else { return }
        Task { @MainActor in await reader?.addHighlight(color) }
    }

    @objc private func highlightWithNote(_ sender: NSMenuItem) {
        Task { @MainActor in await reader?.addHighlight(.yellow, editNote: true) }
    }

    @objc private func recolorAction(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2,
              let color = HighlightColor(rawValue: pair[1]) else { return }
        reader?.recolorHighlight(id: pair[0], color: color)
    }

    @objc private func editNoteAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        reader?.editNote(id: id)
    }

    @objc private func deleteAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        reader?.deleteHighlight(id: id)
    }
}

/// WKUserContentController가 핸들러를 강하게 잡기 때문에 순환 참조를 끊는 용도.
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(ucc, didReceive: message)
    }
}

struct ReaderWebContainer: NSViewRepresentable {
    let model: ReaderModel
    func makeNSView(context: Context) -> BookWebView { model.webView }
    func updateNSView(_ nsView: BookWebView, context: Context) {}
}
