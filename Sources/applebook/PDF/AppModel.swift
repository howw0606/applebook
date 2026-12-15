import AppKit
import BookCore
import Observation
import SwiftUI

/// PDF 서재 위치. iCloud 컨테이너를 처음 찾을 때 오래 걸릴 수 있어, 필요할 때 한 번만 찾는다.
enum PDFLibrary {
    static let shared = Library.resolveBlocking()

    /// 메인 스레드를 막지 않고 서재를 찾는다.
    static func resolve() async -> Library {
        await Task.detached(priority: .userInitiated) { shared }.value
    }
}

/// PDF 창: 열린 책 탭들과 화면 배치(한 권 / 두 권 나란히)를 관리한다.
@MainActor
@Observable
final class AppModel {
    /// 책 PDF와 책 데이터를 두는 곳(iCloud 또는 이 맥).
    nonisolated static var library: Library { PDFLibrary.shared }
    /// PDF 창은 하나뿐이므로 처음 열 때 한 번 만든다.
    static let shared = AppModel()
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    /// 전체화면에서 제목 막대(창 단추 줄)에 붙여 같이 내려오는 탭 줄.
    @ObservationIgnored private var titlebarTabs: NSTitlebarAccessoryViewController?
    @ObservationIgnored private var fullScreenObservers: [Any] = []
    @ObservationIgnored private var behaviorObservation: NSKeyValueObservation?
    @ObservationIgnored private static let openBooksKey = "openBookPaths"
    @ObservationIgnored private static let splitKey = "splitView"
    @ObservationIgnored private static let legacyLastBookKey = "lastBookPath"
    @ObservationIgnored private static let epubPrefix = "epub:"

    private(set) var tabs: [ViewerModel] = []
    /// 한 권 보기에서 보이는 탭이자, 나란히 보기의 왼쪽 탭.
    private(set) var leftID: UUID
    /// nil이 아니면 두 권을 나란히 본다.
    private(set) var rightID: UUID?
    /// 키보드와 메뉴 명령을 받는 탭.
    private(set) var focusedID: UUID
    var tabBarVisible = false
    /// 창 모드에서 마우스로 띄우는 탭 줄의 윗여백.
    let tabBarTopInset: CGFloat = 0
    /// 창 단추(빨강·노랑·초록) 자리를 비울지. 전체화면에서는 단추가 없다.
    private(set) var leavesRoomForWindowButtons = true
    /// 탭 줄 높이.
    static let tabBarHeight: CGFloat = 38

    var isSplit: Bool { rightID != nil }
    var displayed: [ViewerModel] { [leftID, rightID].compactMap { id in tabs.first { $0.id == id } } }
    var focused: ViewerModel { tabs.first { $0.id == focusedID } ?? tabs[0] }

    private init() {
        Self.migrateLegacyDefaults()
        let defaults = UserDefaults.standard
        var paths = defaults.stringArray(forKey: Self.openBooksKey)
            ?? defaults.string(forKey: Self.legacyLastBookKey).map { [$0] } ?? []
        // PDF는 파일 경로, EPUB는 "epub:<서재 ID>"로 저장한다.
        var restored: [ViewerModel] = []
        for path in paths {
            if path.hasPrefix(Self.epubPrefix) {
                let id = String(path.dropFirst(Self.epubPrefix.count))
                guard LibraryStore.shared.record(id: id) != nil else { continue }
                let tab = ViewerModel(url: nil)
                tab.openEPUB(id: id)
                restored.append(tab)
            } else if FileManager.default.fileExists(atPath: path) {
                let tab = ViewerModel(url: URL(fileURLWithPath: path))
                if tab.document != nil { restored.append(tab) }
            }
        }
        if restored.isEmpty { restored = [ViewerModel(url: nil)] }
        tabs = restored
        leftID = restored[0].id
        focusedID = restored[0].id
        if restored.count > 1, defaults.bool(forKey: Self.splitKey) { rightID = restored[1].id }
        tabs.forEach { $0.app = self }
        installMonitors()
    }

    // MARK: - 탭

    func isDisplayed(_ tab: ViewerModel) -> Bool { tab.id == leftID || tab.id == rightID }

    func select(_ tab: ViewerModel) {
        if !isDisplayed(tab) {
            if focusedID == rightID { rightID = tab.id } else { leftID = tab.id }
        }
        focusedID = tab.id
        saveSession()
    }

    @discardableResult
    func newTab() -> ViewerModel {
        let tab = ViewerModel(url: nil)
        tab.app = self
        tabs.append(tab)
        select(tab)
        return tab
    }

    func close(_ tab: ViewerModel) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let wasLeft = tab.id == leftID, wasRight = tab.id == rightID
        tab.close()
        tabs.remove(at: index)
        if tabs.isEmpty {
            let empty = ViewerModel(url: nil)
            empty.app = self
            tabs = [empty]
        }
        // 닫힌 자리에는 화면에 없는 이웃 탭을 넣고, 없으면 한 권 보기로 돌아간다.
        let spare = tabs.indices
            .sorted { abs($0 - index) < abs($1 - index) }
            .map { tabs[$0] }
            .first { !isDisplayed($0) && $0.id != tab.id }
        if wasRight {
            rightID = spare?.id
        } else if wasLeft {
            if let spare {
                leftID = spare.id
            } else if let rightID {
                leftID = rightID
                self.rightID = nil
            } else {
                leftID = tabs[0].id
            }
        }
        if !displayed.contains(where: { $0.id == focusedID }) { focusedID = leftID }
        saveSession()
    }

    func closeFocused() { close(focused) }

    /// 나란히 볼 때는 반대쪽 칸에 떠 있는 탭을 건너뛰어, 지금 칸의 책이 실제로 바뀌게 한다.
    func selectNeighbor(_ offset: Int) {
        guard let index = tabs.firstIndex(where: { $0.id == focusedID }), tabs.count > 1 else { return }
        for step in 1..<tabs.count {
            let candidate = tabs[((index + offset * step) % tabs.count + tabs.count) % tabs.count]
            if !isDisplayed(candidate) { return select(candidate) }
        }
    }

    /// 두 권 나란히 보기를 켜고 끈다. 오른쪽에 둘 책이 없으면 빈 탭을 만든다.
    func toggleSplit() {
        if isSplit {
            leftID = focusedID
            rightID = nil
        } else {
            let other = tabs.first { $0.id != leftID } ?? {
                let tab = ViewerModel(url: nil)
                tab.app = self
                tabs.append(tab)
                return tab
            }()
            rightID = other.id
            focusedID = other.id
        }
        saveSession()
    }

    // MARK: - 열기

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    /// 이미 열린 책이면 그 탭으로 가고, 지금 탭이 비어 있으면 거기에, 아니면 새 탭에 연다.
    func open(_ url: URL) {
        // 탭은 iCloud 서재의 사본을 연다(ViewerModel.open). 같은 책이 이미 열려 있는지도 사본으로 본다.
        let url = AppModel.library.adopt(url)
        if let existing = tabs.first(where: { $0.url?.standardizedFileURL == url.standardizedFileURL }) {
            return select(existing)
        }
        let reuse = focused.isEmpty
        let target = reuse ? focused : newTab()
        target.open(url)
        if target.document == nil, !reuse {
            // 열지 못했으면 방금 만든 빈 탭은 닫고 알림만 남긴다.
            let message = target.toast
            close(target)
            if let message { focused.show(toast: message) }
        }
        saveSession()
    }

    /// 서재의 EPUB를 연다. 이미 열린 책이면 그 탭으로 가고, 지금 탭이 비어 있으면 거기에, 아니면 새 탭에 연다.
    func openEPUB(id: String) {
        if let existing = tabs.first(where: { $0.epubID == id }) {
            return select(existing)
        }
        let target = focused.isEmpty ? focused : newTab()
        target.openEPUB(id: id)
        saveSession()
    }

    /// 예전 앱(PORtia: com.taekyung.portia, 그 전 local.pdfbookviewer)에서 열어 둔 탭을 가져온다.
    private static func migrateLegacyDefaults() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: openBooksKey) == nil else { return }
        for suite in ["com.taekyung.portia", "local.pdfbookviewer"] {
            guard let legacy = UserDefaults(suiteName: suite),
                  legacy.object(forKey: openBooksKey) != nil || legacy.object(forKey: legacyLastBookKey) != nil
            else { continue }
            for key in [openBooksKey, splitKey, legacyLastBookKey] {
                if let value = legacy.object(forKey: key) { defaults.set(value, forKey: key) }
            }
            return
        }
    }

    func showLibraryFolder() {
        NSWorkspace.shared.open(Self.library.documents)
    }

    func saveSession() {
        let defaults = UserDefaults.standard
        defaults.set(tabs.compactMap { tab in tab.epubID.map { Self.epubPrefix + $0 } ?? tab.url?.path },
                     forKey: Self.openBooksKey)
        defaults.set(isSplit, forKey: Self.splitKey)
    }

    // MARK: - 창

    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        window.acceptsMouseMovedEvents = true
        Self.makeFullScreenPrimary(window)
        // SwiftUI는 두 번째 Window 장면인 이 창을 보조 창(.auxiliary, .fullScreenAuxiliary)으로 보고
        // 창을 갱신할 때마다 그렇게 되돌린다. 그러면 초록 단추가 전체화면 대신 확대(+)가 되므로 다시 바로잡는다.
        behaviorObservation = window.observe(\.collectionBehavior) { window, _ in
            MainActor.assumeIsolated { Self.makeFullScreenPrimary(window) }
        }
        window.backgroundColor = .black
        updateWindowButtons(visible: false)
        let center = NotificationCenter.default
        fullScreenObservers.forEach(center.removeObserver)
        fullScreenObservers = [
            center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setTitlebarTabs(true) }
            },
            center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setTitlebarTabs(false) }
            },
        ]
        setTitlebarTabs(window.styleMask.contains(.fullScreen))
    }

    private static func makeFullScreenPrimary(_ window: NSWindow) {
        var behavior = window.collectionBehavior
        behavior.subtract([.fullScreenAuxiliary, .fullScreenNone, .auxiliary])
        behavior.formUnion([.fullScreenPrimary, .primary])
        if behavior != window.collectionBehavior { window.collectionBehavior = behavior }
    }

    /// 전체화면에서는 브라우저처럼 탭 줄을 제목 막대 바로 아래에 붙인다.
    /// macOS가 맨 위로 마우스를 올리면 창 단추 줄과 함께 내려 보내고 함께 거둔다.
    private func setTitlebarTabs(_ on: Bool) {
        guard let window else { return }
        leavesRoomForWindowButtons = !on
        tabBarVisible = false
        if on, titlebarTabs == nil {
            let host = NSHostingView(rootView: TabBar(app: self).preferredColorScheme(.dark))
            host.frame = NSRect(x: 0, y: 0, width: window.frame.width, height: Self.tabBarHeight)
            let accessory = NSTitlebarAccessoryViewController()
            accessory.layoutAttribute = .bottom
            accessory.view = host
            window.addTitlebarAccessoryViewController(accessory)
            titlebarTabs = accessory
        } else if !on, let accessory = titlebarTabs {
            accessory.removeFromParent()
            titlebarTabs = nil
        }
    }

    private func installMonitors() {
        monitors = [
            // 앱의 다른 창(서재, EPUB) 이벤트는 건드리지 않는다.
            NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                MainActor.assumeIsolated { if self?.owns(event) == true { self?.mouseMoved() } }
                return event
            },
            NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated { if self?.owns(event) == true { self?.focusPaneUnderMouse() } }
                return event
            },
        ].compactMap { $0 }
    }

    private func owns(_ event: NSEvent) -> Bool {
        guard let window else { return false }
        return event.window === window || (event.window == nil && NSApp.keyWindow === window)
    }

    private func updateWindowButtons(visible: Bool) {
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window?.standardWindowButton(kind)?.isHidden = !visible
        }
    }

    /// 나란히 볼 때는 마우스가 올라간 쪽 책이 키보드를 받는다.
    private func focusPaneUnderMouse() {
        guard isSplit, let window else { return }
        let mouse = window.mouseLocationOutsideOfEventStream
        if let pane = displayed.first(where: { $0.paneRect.contains(mouse) }), pane.id != focusedID,
           pane.tocDraft == nil, focused.tocDraft == nil {
            focusedID = pane.id
        }
    }

    /// 브라우저처럼 마우스를 창 맨 위로 올리면 탭 줄을 띄우고, 탭 줄 위에 있는 동안 둔다.
    private func tabBarWanted(at point: NSPoint) -> Bool {
        guard titlebarTabs == nil, let bounds = window?.contentView?.bounds,
              (bounds.minX...bounds.maxX).contains(point.x) else { return false }
        let fromTop = bounds.height - point.y
        if tabBarVisible { return fromTop < Self.tabBarHeight + 10 }
        return fromTop < 6
    }

    private func mouseMoved() {
        guard let window, NSEvent.pressedMouseButtons == 0 else { return }
        let mouse = window.mouseLocationOutsideOfEventStream
        updateWindowButtons(visible: (window.contentView?.bounds.height ?? 0) - mouse.y < 28)
        focusPaneUnderMouse()
        if tabBarWanted(at: mouse) {
            hideTask?.cancel()
            hideTask = nil
            tabBarVisible = true
        } else if tabBarVisible, hideTask == nil {
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self else { return }
                self.hideTask = nil
                if let mouse = self.window?.mouseLocationOutsideOfEventStream, !self.tabBarWanted(at: mouse) {
                    self.tabBarVisible = false
                }
            }
        }
    }
}
