import AppKit
import PDFKit
import SwiftUI

/// 스크롤 바에 그릴 현재 위치(0은 맨 위)와 화면에 보이는 비율.
struct ScrollMetrics: Equatable {
    var progress: CGFloat
    var visibleFraction: CGFloat
}

final class BookPDFView: PDFView {
    weak var model: ViewerModel?
    private weak var observedClipView: NSClipView?

    override var acceptsFirstResponder: Bool { true }

    var scrollView: NSScrollView? {
        subviews.lazy.compactMap { $0 as? NSScrollView }.first
    }

    /// 스크롤할 길이가 없으면 nil이다.
    var scrollMetrics: ScrollMetrics? {
        guard let scrollView, let content = scrollView.documentView else { return nil }
        let clip = scrollView.contentView.bounds
        let range = content.frame.height - clip.height
        guard range > 1 else { return nil }
        let offset = (clip.minY - content.frame.minY) / range
        return ScrollMetrics(
            progress: max(0, min(scrollView.contentView.isFlipped ? offset : 1 - offset, 1)),
            visibleFraction: clip.height / content.frame.height
        )
    }

    func scroll(toProgress progress: CGFloat) {
        guard let scrollView, let content = scrollView.documentView else { return }
        let clipView = scrollView.contentView
        let range = content.frame.height - clipView.bounds.height
        let offset = clipView.isFlipped ? progress : 1 - progress
        var origin = clipView.bounds.origin
        origin.y = content.frame.minY + offset * range
        clipView.scroll(to: clipView.constrainBoundsRect(NSRect(origin: origin, size: clipView.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clipView)
    }

    @objc private func clipViewBoundsChanged() {
        model?.updateScrollMetrics()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { model?.attach(to: window) }
    }

    /// PDFView가 레이아웃마다 스크롤 막대를 되살리므로 자리도 차지하지 않게 투명한 오버레이로 둔다.
    override func layout() {
        super.layout()
        for scrollView in subviews.compactMap({ $0 as? NSScrollView }) {
            scrollView.scrollerStyle = .overlay
            scrollView.verticalScroller?.alphaValue = 0
            scrollView.horizontalScroller?.alphaValue = 0
        }
        if let clipView = scrollView?.contentView, clipView !== observedClipView {
            observedClipView = clipView
            clipView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(clipViewBoundsChanged),
                name: NSView.boundsDidChangeNotification, object: clipView
            )
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        let page = currentPage
        super.setFrameSize(newSize)
        guard changed else { return }
        model?.fitPageToView()
        if let page { go(to: page) }
    }

    /// 화면 가운데의 글자가 제자리에 머물도록 배율을 바꾼 뒤 그만큼 되돌려 스크롤한다.
    func zoom(by factor: CGFloat) {
        let target = max(0.3, min(scaleFactor * factor, 6))
        let center = NSPoint(x: bounds.midX, y: bounds.midY)
        guard let page = page(for: center, nearest: true) else {
            scaleFactor = target
            return
        }
        let anchor = convert(center, to: page)
        scaleFactor = target
        layoutDocumentView()
        guard let scrollView, let content = scrollView.documentView else { return }
        let clipView = scrollView.contentView
        let moved = convert(anchor, from: page)
        var origin = clipView.bounds.origin
        // 책이 화면보다 좁을 때는 PDFView가 가운데에 놓으므로 가로는 건드리지 않는다.
        if content.frame.width > clipView.bounds.width {
            origin.x += moved.x - center.x
        }
        origin.y += (clipView.isFlipped ? -1 : 1) * (moved.y - center.y)
        clipView.scroll(to: clipView.constrainBoundsRect(NSRect(origin: origin, size: clipView.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clipView)
    }

    override func cancelOperation(_ sender: Any?) {
        if model?.panelPinned == true {
            model?.closePanel()
        } else {
            super.cancelOperation(sender)
        }
    }

    /// 기본 메뉴의 주석 변경은 책 데이터에 저장되지 않으므로 이 앱의 항목만 보여 준다.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.allowsContextMenuPlugIns = false
        guard let model else { return menu }
        let point = convert(event.locationInWindow, from: nil)

        if let page = page(for: point, nearest: true),
           let annotation = page.annotation(at: convert(point, to: page)),
           let id = model.highlightID(of: annotation) {
            menu.addItem(ClosureMenuItem("형광펜 지우기") { model.removeHighlight(id) })
        }
        if currentSelection?.string?.isEmpty == false {
            menu.addItem(ClosureMenuItem("형광펜 칠하기") { model.addHighlightFromSelection() })
            menu.addItem(ClosureMenuItem("복사") { [weak self] in self?.copy(nil) })
        }
        menu.addItem(ClosureMenuItem("이 페이지를 목차로 지정…") { model.beginTocEdit() })
        return menu
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

struct PDFHost: NSViewRepresentable {
    let view: BookPDFView

    func makeNSView(context: Context) -> BookPDFView { view }
    func updateNSView(_ nsView: BookPDFView, context: Context) {}
}
