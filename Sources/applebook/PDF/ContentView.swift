import BookCore
import SwiftUI
import UniformTypeIdentifiers

/// 탭 막대와 한 권 / 두 권 나란히 배치를 그린다.
struct RootView: View {
    let app: AppModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            HStack(spacing: 1) {
                ForEach(app.displayed) { tab in
                    ContentView(model: tab)
                        .id(tab.id)
                }
            }
            .background(Color.white.opacity(0.15))
            if app.tabBarVisible {
                TabBar(app: app)
                    .padding(.top, app.tabBarTopInset)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .focusedSceneValue(\.pdfApp, app)
        .animation(.easeOut(duration: 0.18), value: app.tabBarVisible)
    }
}

/// 브라우저처럼 창 위쪽 전체 폭에 놓이는 탭 줄.
struct TabBar: View {
    let app: AppModel

    var body: some View {
        HStack(spacing: 6) {
            GeometryReader { geometry in
                let count = CGFloat(max(app.tabs.count, 1))
                let width = min(max((geometry.size.width - 4 * (count - 1)) / count, 110), 240)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(app.tabs) { tab in
                            TabChip(app: app, tab: tab)
                                .frame(width: width)
                        }
                        IconButton("plus", help: "새 탭 (⌘T)") { app.newTab() }
                            .padding(.leading, 2)
                    }
                    .frame(height: geometry.size.height)
                }
            }
            Divider().frame(height: 18)
            IconButton("books.vertical", help: "서재 (⇧⌘L)") { app.focused.libraryVisible = true }
            IconButton(
                app.isSplit ? "rectangle" : "rectangle.split.2x1",
                help: app.isSplit ? "한 권만 보기 (⌘\\)" : "두 권 나란히 보기 (⌘\\)",
                active: app.isSplit
            ) { app.toggleSplit() }
        }
        .padding(.leading, app.leavesRoomForWindowButtons ? 80 : 10)
        .padding(.trailing, 10)
        .frame(height: AppModel.tabBarHeight)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct TabChip: View {
    let app: AppModel
    let tab: ViewerModel
    @State private var hovering = false

    var body: some View {
        let shown = app.isDisplayed(tab)
        let focused = app.focusedID == tab.id
        HStack(spacing: 6) {
            Image(systemName: tab.isEmpty ? "doc" : tab.epubID != nil ? "book" : "doc.richtext")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(tab.isEmpty ? "새 탭" : tab.title.isEmpty ? "불러오는 중…" : tab.title)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            Button { app.close(tab) } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering || focused ? 1 : 0)
            .help("탭 닫기 (⌘W)")
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background {
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.primary.opacity(focused ? 0.18 : shown ? 0.1 : hovering ? 0.06 : 0))
        }
        .overlay {
            if shown && app.isSplit {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(focused ? Color.accentColor : .secondary.opacity(0.4), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { app.select(tab) }
        .onHover { hovering = $0 }
        .help(tab.url?.path ?? (tab.isEmpty ? "빈 탭" : tab.title))
    }
}

struct ContentView: View {
    @Bindable var model: ViewerModel

    var body: some View {
        ZStack(alignment: .top) {
            Color.black
            PDFHost(view: model.pdfView)
                .opacity(model.document == nil ? 0 : 1)

            if let epub = model.epub {
                EPUBPane(model: epub)
                    .id(ObjectIdentifier(epub))
            } else if model.loadingEPUBID != nil {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.document == nil {
                EmptyBookView(model: model)
            }
            if model.scrollBarVisible {
                HStack {
                    Spacer()
                    PageScrollBar(model: model)
                }
                .transition(.opacity)
            }
            if model.barVisible {
                VStack {
                    Spacer()
                    BottomBar(model: model)
                        .padding(.bottom, 16)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if model.panelVisible {
                HStack {
                    Spacer()
                    SidePanel(model: model)
                }
                .padding(.top, model.app?.tabBarVisible == true
                         ? (model.app?.tabBarTopInset ?? 0) + AppModel.tabBarHeight + 8 : 34)
                .padding(.trailing, 14)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let toast = model.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, model.barVisible ? 76 : 30)
                }
                .allowsHitTesting(false)
            }
        }
        .clipped()
        .animation(.easeOut(duration: 0.18), value: model.barVisible)
        .animation(.easeOut(duration: 0.18), value: model.panelVisible)
        .animation(.easeOut(duration: 0.18), value: model.scrollBarVisible)
        .sheet(item: $model.tocDraft) { draft in
            TocEditor(model: model, draft: draft)
        }
        .sheet(isPresented: $model.libraryVisible) {
            PDFLibrarySheet(model: model)
                .environmentObject(LibraryStore.shared)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: { AppActions.isPDF($0) || AppActions.isEPUB($0) }) else { return false }
            model.openFile(url)
            return true
        }
    }
}

private struct EmptyBookView: View {
    let model: ViewerModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "book.closed")
                .font(.system(size: 48, weight: .light))
            Text("EPUB·PDF 파일을 여기로 끌어다 놓으세요")
                .font(.title3)
            HStack(spacing: 12) {
                Button("서재에서 고르기…") { model.libraryVisible = true }
                    .buttonStyle(.borderedProminent)
                Button("파일 열기…") { model.showOpenPanel() }
            }
            .controlSize(.large)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PageScrollBar: View {
    let model: ViewerModel
    /// 잡은 지점과 막대 윗끝의 거리. 드래그 중에 막대가 튀지 않게 한다.
    @State private var grabOffset: CGFloat?

    var body: some View {
        if let metrics = model.scrollMetrics {
            GeometryReader { geometry in
                let trackHeight = geometry.size.height
                let thumbHeight = max(trackHeight * metrics.visibleFraction, 36)
                let travel = trackHeight - thumbHeight
                let thumbTop = travel * metrics.progress

                ZStack(alignment: .top) {
                    Color.white.opacity(0.1)
                    Capsule()
                        .fill(.white.opacity(grabOffset == nil ? 0.5 : 0.75))
                        .padding(.horizontal, 2)
                        .frame(height: thumbHeight)
                        .offset(y: thumbTop)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let onThumb = (thumbTop...(thumbTop + thumbHeight)).contains(value.startLocation.y)
                            let grab = grabOffset ?? (onThumb ? value.startLocation.y - thumbTop : thumbHeight / 2)
                            grabOffset = grab
                            model.scrollBarDragging = true
                            model.pdfView.scroll(toProgress: max(0, min((value.location.y - grab) / travel, 1)))
                        }
                        .onEnded { _ in
                            grabOffset = nil
                            model.scrollBarDragging = false
                        }
                )
            }
            .frame(width: 12)
            .accessibilityHidden(true)
        }
    }
}

private struct BottomBar: View {
    @Bindable var model: ViewerModel

    var body: some View {
        HStack(spacing: 12) {
            IconButton("books.vertical", help: "서재 (⇧⌘L)") { model.libraryVisible = true }
            IconButton("folder", help: "이 칸에 다른 PDF 열기") { model.showOpenPanel() }
            Divider().frame(height: 18)

            Text(model.title)
                .lineLimit(1)
                .frame(maxWidth: 200, alignment: .leading)

            if model.pageCount > 1 {
                Slider(
                    value: Binding(
                        get: { Double(model.currentPage) },
                        set: { model.go(toPage: Int($0.rounded())) }
                    ),
                    in: 0...Double(model.pageCount - 1)
                )
                .frame(width: 480)
            }
            Text("\(model.currentPage + 1) / \(model.pageCount)")
                .monospacedDigit()
            Divider().frame(height: 18)

            IconButton("highlighter", help: "형광펜 (H)", active: model.highlightMode) {
                model.highlightMode.toggle()
            }
            IconButton("list.bullet.indent", help: "이 페이지를 목차로 지정 (T)") { model.beginTocEdit() }
            IconButton(model.twoPages ? "book" : "doc", help: "한 쪽 / 두 쪽 보기") { model.twoPages.toggle() }
            IconButton("arrow.up.left.and.arrow.down.right", help: "전체화면") { model.toggleFullScreen() }
            Divider().frame(height: 18)

            if let progress = model.ocrProgress {
                ProgressView(value: progress).frame(width: 90)
                Text("\(Int(progress * 100))%").monospacedDigit()
                IconButton("xmark.circle", help: "OCR 취소") { model.cancelOCR() }
            } else {
                Button(model.ocrComplete ? "OCR 완료" : "OCR") { model.startOCR() }
                    .disabled(model.ocrComplete)
                    .help(model.ocrComplete ? "이미 OCR을 마친 책입니다" : "글자가 없거나 텍스트 층이 부실한 페이지를 인식해 검색 가능한 PDF로 저장")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
    }
}

private struct IconButton: View {
    let symbol: String
    let help: String
    var active = false
    let action: () -> Void

    init(_ symbol: String, help: String, active: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.help = help
        self.active = active
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 22, height: 22)
                .foregroundStyle(active ? Color.yellow : Color.primary)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct SidePanel: View {
    @Bindable var model: ViewerModel

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("패널", selection: $model.tab) {
                    ForEach(PanelTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if model.panelPinned {
                    IconButton("xmark", help: "닫기") { model.closePanel() }
                }
            }
            Group {
                switch model.tab {
                case .toc: TocList(model: model)
                case .highlights: HighlightList(model: model)
                case .search: SearchList(model: model)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(12)
        .frame(width: 340, height: 460)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct PanelMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
    }
}

private struct RowButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
                .padding(.horizontal, 6)
                .contentShape(Rectangle())
                .background(hovering ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct TocList: View {
    let model: ViewerModel

    /// 지금 보고 있는 쪽이 속한 목차: 시작 쪽이 현재 쪽 이하인 것 중 가장 뒤에 오는 항목.
    private var currentEntryID: TocEntry.ID? {
        model.book.toc.enumerated()
            .filter { $0.element.page <= model.currentPage }
            .max { ($0.element.page, $0.offset) < ($1.element.page, $1.offset) }?
            .element.id
    }

    var body: some View {
        if model.book.toc.isEmpty {
            PanelMessage(text: "아직 목차가 없습니다.\n원하는 페이지에서 T를 누르면 지정할 수 있습니다.")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    let currentID = currentEntryID
                    ForEach(model.book.toc) { entry in
                        let isCurrent = entry.id == currentID
                        RowButton(action: { model.go(toPage: entry.page) }) {
                            HStack(spacing: 6) {
                                Text(entry.label)
                                    .monospacedDigit()
                                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                Text(entry.title)
                                    .fontWeight(isCurrent ? .heavy : entry.minor == nil ? .semibold : .regular)
                                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(entry.page + 1)")
                                    .monospacedDigit()
                                    .fontWeight(isCurrent ? .bold : .regular)
                                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            }
                            .padding(.leading, entry.minor == nil ? 0 : 18)
                        }
                        .contextMenu {
                            Button("고치기…") { model.edit(entry) }
                            Button("삭제", role: .destructive) { model.remove(entry) }
                        }
                    }
                }
            }
        }
    }
}

private struct HighlightList: View {
    let model: ViewerModel

    var body: some View {
        if model.book.highlights.isEmpty {
            PanelMessage(text: "아직 밑줄이 없습니다.\nH로 형광펜을 켜고 글자를 드래그하세요.")
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.book.highlights) { highlight in
                        RowButton(action: { model.go(to: highlight) }) {
                            HStack(alignment: .top, spacing: 8) {
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(.yellow)
                                    .frame(width: 3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(highlight.text).lineLimit(4)
                                    Text("\(highlight.page + 1)쪽")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .contextMenu {
                            Button("삭제", role: .destructive) { model.removeHighlight(highlight.id) }
                        }
                    }
                }
            }
        }
    }
}

private struct SearchList: View {
    @Bindable var model: ViewerModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 6) {
            TextField("책에서 검색", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { model.search() }

            if model.hits.isEmpty {
                PanelMessage(text: model.query.isEmpty
                    ? "찾을 말을 입력하고 Return을 누르세요."
                    : "결과가 없습니다. 스캔본은 OCR을 먼저 실행해야 검색됩니다.")
            } else {
                Text("\(model.hits.count)건")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.hits) { hit in
                            RowButton(action: { model.go(to: hit) }) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hit.context).lineLimit(2)
                                    Text("\(hit.page + 1)쪽")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear { focused = model.panelPinned }
    }
}

private struct TocEditor: View {
    let model: ViewerModel
    @State var draft: TocDraft
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            LabeledContent("페이지", value: "\(draft.page + 1)쪽")
            Picker("종류", selection: $draft.isSub) {
                Text("대목차").tag(false)
                Text("소목차").tag(true)
            }
            .pickerStyle(.segmented)
            TextField("대목차 번호", value: $draft.major, format: .number.grouping(.never))
            if draft.isSub {
                TextField("소목차 번호", value: $draft.minor, format: .number.grouping(.never))
            }
            TextField("제목", text: $draft.title)

            if let replaced = model.replacedEntry(for: draft) {
                Text("\(replaced.label)번(\(replaced.page + 1)쪽)을 이 페이지로 바꿉니다.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("취소", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("저장") { model.save(draft) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onChange(of: draft.isSub) { _, isSub in
            draft.major = isSub ? draft.majorForSub : draft.majorForMain
        }
    }
}

/// PDF 창 안에서 띄우는 서재. 전체화면에서도 창을 바꾸지 않고 다른 책을 고를 수 있다.
private struct PDFLibrarySheet: View {
    let model: ViewerModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("서재").font(.title2.weight(.semibold))
                Spacer()
                Button("파일 열기…") {
                    dismiss()
                    AppActions.presentOpenPanel()
                }
                Button("닫기") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding([.horizontal, .top], 20)

            LibraryShelf(
                openPDF: { url in
                    dismiss()
                    if let app = model.app { app.open(url) } else { model.open(url) }
                },
                openEPUB: { id in
                    dismiss()
                    if let app = model.app { app.openEPUB(id: id) } else { model.openEPUB(id: id) }
                }
            )
        }
        .frame(width: 880, height: 620)
        .preferredColorScheme(nil)
    }
}
