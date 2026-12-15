import BookCore
import PDFKit
import SwiftUI

struct ReaderView: View {
    @Bindable var model: ReaderModel
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PDFHost(view: model.pdfView)
                .ignoresSafeArea()

            if model.isLoading {
                ProgressView("책을 내려받는 중…")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if let error = model.loadError {
                ContentUnavailableView("열 수 없음", systemImage: "exclamationmark.triangle", description: Text(error))
                    .foregroundStyle(.white)
            }

            VStack(spacing: 0) {
                if model.chromeVisible {
                    TopBar(model: model, onClose: onClose)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer()
                if model.hasSelection {
                    Button {
                        model.addHighlightFromSelection()
                    } label: {
                        Label("형광펜", systemImage: "highlighter")
                            .font(.headline)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.yellow)
                    .foregroundStyle(.black)
                    .clipShape(Capsule())
                    .padding(.bottom, 24)
                    .transition(.scale.combined(with: .opacity))
                }
                if let progress = model.ocrProgress {
                    OCRBanner(progress: progress) { model.cancelOCR() }
                }
                if model.chromeVisible, model.document != nil {
                    BottomBar(model: model)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            if let toast = model.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.callout)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 120)
                        .padding(.horizontal, 20)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.chromeVisible)
        .animation(.easeInOut(duration: 0.2), value: model.hasSelection)
        .animation(.easeInOut(duration: 0.2), value: model.toast)
        .statusBarHidden(!model.chromeVisible)
        .persistentSystemOverlays(model.chromeVisible ? .automatic : .hidden)
        .preferredColorScheme(.dark)
        .sheet(item: $model.panel) { panel in
            PanelSheet(model: model, initial: panel)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $model.tocDraft) { draft in
            TocEditor(model: model, draft: draft)
                .presentationDetents([.medium])
        }
        .confirmationDialog(
            "형광펜을 지울까요?",
            isPresented: Binding(get: { model.pendingRemoval != nil }, set: { if !$0 { model.pendingRemoval = nil } }),
            titleVisibility: .visible,
            presenting: model.pendingRemoval
        ) { highlight in
            Button("지우기", role: .destructive) { model.removeHighlight(highlight.id) }
            Button("복사") { UIPasteboard.general.string = highlight.text }
        } message: { highlight in
            Text(highlight.text).lineLimit(3)
        }
    }
}

private struct PDFHost: UIViewRepresentable {
    let view: ReaderPDFView

    func makeUIView(context: Context) -> ReaderPDFView { view }
    func updateUIView(_ uiView: ReaderPDFView, context: Context) {}
}

private struct TopBar: View {
    let model: ReaderModel
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onClose) {
                Image(systemName: "chevron.left").frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.title).font(.headline).lineLimit(1)
                if let entry = model.currentEntry {
                    Text("\(entry.label) \(entry.title)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Group {
                Button { model.panel = .toc } label: { Image(systemName: "list.bullet") }
                Button { model.panel = .highlights } label: { Image(systemName: "highlighter") }
                Button { model.panel = .search } label: { Image(systemName: "magnifyingglass") }
                Menu {
                    Picker("보기", selection: Binding(get: { model.layout }, set: { model.layout = $0 })) {
                        ForEach(PageLayout.allCases) { layout in
                            Label(layout.rawValue, systemImage: layout.symbol).tag(layout)
                        }
                    }
                    Divider()
                    Button("이 페이지를 목차로 지정…", systemImage: "bookmark") { model.beginTocEdit() }
                    Button("OCR 실행", systemImage: "text.viewfinder") { model.startOCR() }
                        .disabled(model.ocrProgress != nil || model.ocrComplete)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
            .frame(width: 40, height: 40)
            .disabled(model.document == nil)
        }
        .font(.title3)
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        .background(.bar)
    }
}

private struct BottomBar: View {
    let model: ReaderModel
    @State private var dragging: Double?

    var body: some View {
        let last = Double(max(model.pageCount - 1, 1))
        VStack(spacing: 4) {
            if model.pageCount > 1 {
                Slider(
                    value: Binding(get: { dragging ?? Double(model.currentPage) }, set: { dragging = $0 }),
                    in: 0...last
                ) { editing in
                    if !editing, let dragging {
                        model.go(toPage: Int(dragging.rounded()))
                        self.dragging = nil
                    }
                }
            }
            Text("\(Int((dragging ?? Double(model.currentPage)).rounded()) + 1) / \(model.pageCount)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .background(.bar)
    }
}

private struct OCRBanner: View {
    let progress: Double
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProgressView(value: progress)
            Text("OCR \(Int(progress * 100))%").font(.caption.monospacedDigit())
            Button("취소", action: cancel).font(.caption)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }
}

// MARK: - 패널

private struct PanelSheet: View {
    @Bindable var model: ReaderModel
    @State var tab: ReaderPanel
    @Environment(\.dismiss) private var dismiss

    init(model: ReaderModel, initial: ReaderPanel) {
        self.model = model
        _tab = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch tab {
                case .toc: TocList(model: model, done: dismiss.callAsFunction)
                case .highlights: HighlightList(model: model, done: dismiss.callAsFunction)
                case .search: SearchList(model: model, done: dismiss.callAsFunction)
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("패널", selection: $tab) {
                        ForEach(ReaderPanel.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct TocList: View {
    let model: ReaderModel
    let done: () -> Void

    var body: some View {
        List {
            Section {
                Button("이 페이지(\(model.currentPage + 1)쪽)를 목차로 지정", systemImage: "plus") {
                    done()
                    model.beginTocEdit()
                }
            }
            if model.book.toc.isEmpty {
                Text("아직 목차가 없습니다. 목차 페이지로 가서 위 버튼을 누르세요.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.book.toc) { entry in
                Button {
                    model.go(toPage: entry.page)
                    done()
                } label: {
                    HStack {
                        Text(entry.label)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 32, alignment: .leading)
                        Text(entry.title.isEmpty ? "(제목 없음)" : entry.title)
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(entry.page + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .padding(.leading, entry.minor == nil ? 0 : 20)
                    .fontWeight(entry.id == model.currentEntry?.id ? .semibold : .regular)
                }
                .swipeActions {
                    Button("삭제", role: .destructive) { model.remove(entry) }
                    Button("수정") {
                        done()
                        model.edit(entry)
                    }
                    .tint(.blue)
                }
            }
        }
    }
}

private struct HighlightList: View {
    let model: ReaderModel
    let done: () -> Void

    var body: some View {
        List {
            if model.book.highlights.isEmpty {
                Text("글자를 길게 눌러 고른 뒤 ‘형광펜’을 누르면 여기에 모입니다.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.book.highlights) { highlight in
                Button {
                    model.go(to: highlight)
                    done()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(highlight.text)
                            .foregroundStyle(.primary)
                            .lineLimit(4)
                        Text("\(highlight.page + 1)쪽")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(.yellow).frame(width: 3)
                    }
                }
                .swipeActions {
                    Button("삭제", role: .destructive) { model.removeHighlight(highlight.id) }
                    Button("복사") { UIPasteboard.general.string = highlight.text }.tint(.gray)
                }
            }
        }
    }
}

private struct SearchList: View {
    @Bindable var model: ReaderModel
    let done: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        List {
            TextField("책에서 찾기", text: $model.query)
                .focused($focused)
                .submitLabel(.search)
                .onSubmit { model.search() }
            if !model.query.isEmpty, model.hits.isEmpty {
                Text(model.ocrComplete ? "찾는 글자가 없습니다." : "찾는 글자가 없습니다. 스캔본이면 OCR을 먼저 실행하세요.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.hits) { hit in
                Button {
                    model.go(to: hit)
                    done()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hit.context).foregroundStyle(.primary).lineLimit(3)
                        Text("\(hit.page + 1)쪽").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { focused = model.query.isEmpty }
    }
}

private struct TocEditor: View {
    let model: ReaderModel
    @State var draft: TocDraft
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                LabeledContent("페이지", value: "\(draft.page + 1)쪽")
                Picker("종류", selection: $draft.isSub) {
                    Text("대목차").tag(false)
                    Text("소목차").tag(true)
                }
                .pickerStyle(.segmented)
                Stepper("대목차 번호  \(draft.major)", value: $draft.major, in: 0...999)
                if draft.isSub {
                    Stepper("소목차 번호  \(draft.minor)", value: $draft.minor, in: 0...999)
                }
                TextField("제목", text: $draft.title)
                if let replaced = model.replacedEntry(for: draft) {
                    Text("\(replaced.label)번(\(replaced.page + 1)쪽)을 이 페이지로 바꿉니다.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .navigationTitle("목차 지정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("저장") { model.save(draft) } }
            }
            .onChange(of: draft.isSub) { _, isSub in
                draft.major = isSub ? draft.majorForSub : draft.majorForMain
            }
        }
    }
}
