import BookCore
import SwiftUI
import WebKit

extension HighlightColor {
    var swiftUIColor: Color {
        let c = rgb
        return Color(.sRGB, red: c.red, green: c.green, blue: c.blue)
    }
}

/// EPUB 읽기 화면. 가장자리를 탭하거나 옆으로 쓸어 넘기고, 가운데를 탭하면 위·아래 막대가 나타난다.
struct EPUBReaderView: View {
    @Bindable var model: EPUBReaderModel
    let onClose: () -> Void
    @State private var panel: EPUBPanel?
    @State private var showingSettings = false
    @State private var editingNote: EPUBHighlight?

    var body: some View {
        ZStack {
            Color(model.settings.theme.background).ignoresSafeArea()
            if let error = model.loadError {
                ContentUnavailableView("열 수 없습니다", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if model.book == nil {
                ProgressView("책을 여는 중…")
            }
            EPUBWebContainer(webView: model.webView)
                .opacity(model.book == nil ? 0 : 1)
            if model.book != nil && model.isLoadingPage {
                ProgressView().controlSize(.large).allowsHitTesting(false)
            }
        }
        // 검색창 키보드가 올라와도 본문 크기가 바뀌어 쪽이 다시 나뉘지 않게 한다.
        .ignoresSafeArea(.keyboard)
        .overlay(alignment: .top) { if model.chromeVisible { topBar } }
        .overlay(alignment: .bottom) {
            if model.hasSelection {
                highlightBar
            } else if model.chromeVisible {
                bottomBar
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.chromeVisible)
        .animation(.easeInOut(duration: 0.15), value: model.hasSelection)
        .statusBarHidden(!model.chromeVisible)
        .preferredColorScheme(model.settings.theme == .dark ? .dark : .light)
        .sheet(item: $panel) { tab in
            EPUBPanelSheet(model: model, initial: tab) { panel = nil }
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingSettings) {
            EPUBSettingsSheet(model: model)
                .presentationDetents([.height(320)])
        }
        .confirmationDialog("형광펜", isPresented: Binding(
            get: { model.tappedHighlight != nil }, set: { if !$0 { model.tappedHighlight = nil } }
        ), titleVisibility: .hidden, presenting: model.tappedHighlight) { highlight in
            ForEach(HighlightColor.allCases) { color in
                Button(color.label + (color == highlight.color ? " ✓" : "")) {
                    var h = highlight
                    h.color = color
                    model.update(h)
                }
            }
            Button(highlight.note.isEmpty ? "메모 쓰기" : "메모 고치기") { editingNote = highlight }
            Button("형광펜 지우기", role: .destructive) { model.deleteHighlight(highlight.id) }
        } message: { highlight in
            Text(highlight.note.isEmpty ? highlight.text : highlight.note)
        }
        .sheet(item: $editingNote) { highlight in
            NoteEditor(highlight: highlight) { model.update($0) }
        }
    }

    private var topBar: some View {
        HStack(spacing: 18) {
            Button { onClose() } label: { Image(systemName: "xmark") }
            Text(model.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            Button { Task { await model.toggleBookmark() } } label: {
                Image(systemName: model.currentBookmarkID == nil ? "bookmark" : "bookmark.fill")
            }
            Button { showingSettings = true } label: { Image(systemName: "textformat.size") }
            Button { panel = .search } label: { Image(systemName: "magnifyingglass") }
            Button { panel = .toc } label: { Image(systemName: "list.bullet") }
        }
        .font(.title3)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            ProgressView(value: model.progress)
                .tint(.secondary)
            HStack {
                Text(model.chapterTitle).lineLimit(1)
                Spacer()
                Text("\(model.page + 1) / \(model.pageCount) · \(Int((model.progress * 100).rounded()))%")
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// 글자를 고르면 아래에 뜨는 형광펜 색 단추.
    private var highlightBar: some View {
        HStack(spacing: 16) {
            Image(systemName: "highlighter").foregroundStyle(.secondary)
            ForEach(HighlightColor.allCases) { color in
                Button { Task { await model.addHighlight(color) } } label: {
                    Circle()
                        .fill(color.swiftUIColor)
                        .frame(width: 30, height: 30)
                        .overlay(Circle().strokeBorder(.black.opacity(0.15)))
                }
                .accessibilityLabel("\(color.label) 형광펜")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .padding(.bottom, 16)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

struct EPUBWebContainer: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

enum EPUBPanel: String, CaseIterable, Identifiable {
    case toc = "목차"
    case highlights = "형광펜"
    case bookmarks = "책갈피"
    case search = "검색"
    var id: Self { self }
}

/// 목차·형광펜·책갈피 목록.
private struct EPUBPanelSheet: View {
    let model: EPUBReaderModel
    @State private var tab: EPUBPanel
    let dismiss: () -> Void

    init(model: EPUBReaderModel, initial: EPUBPanel, dismiss: @escaping () -> Void) {
        self.model = model
        _tab = State(initialValue: initial)
        self.dismiss = dismiss
    }

    var body: some View {
        NavigationStack {
            Group {
                switch tab {
                case .toc: tocList
                case .highlights: highlightList
                case .bookmarks: bookmarkList
                case .search: EPUBSearchList(model: model, dismiss: dismiss)
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("보기", selection: $tab) {
                        ForEach(EPUBPanel.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 300)
                }
                ToolbarItem(placement: .confirmationAction) { Button("완료", action: dismiss) }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var tocList: some View {
        List(model.book?.toc ?? [], children: \.children) { item in
            Button {
                model.go(to: item)
                dismiss()
            } label: {
                Text(item.title)
                    .fontWeight(model.isCurrent(item) ? .semibold : .regular)
                    .foregroundStyle(.primary)
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder private var highlightList: some View {
        let highlights = model.annotations.highlights
        if highlights.isEmpty {
            ContentUnavailableView("형광펜이 없습니다", systemImage: "highlighter",
                                   description: Text("글자를 길게 눌러 고른 뒤 아래의 색을 누르세요."))
        } else {
            List {
                ForEach(highlights) { h in
                    Button {
                        model.go(to: h)
                        dismiss()
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2).fill(h.color.swiftUIColor).frame(width: 4)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(h.text).lineLimit(4).foregroundStyle(.primary)
                                if !h.note.isEmpty {
                                    Text(h.note).font(.footnote).foregroundStyle(.secondary)
                                }
                                Text(model.book?.chapterTitle(h.spine) ?? "")
                                    .font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .swipeActions {
                        Button("지우기", role: .destructive) { model.deleteHighlight(h.id) }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder private var bookmarkList: some View {
        let bookmarks = model.annotations.bookmarks
        if bookmarks.isEmpty {
            ContentUnavailableView("책갈피가 없습니다", systemImage: "bookmark",
                                   description: Text("위 막대의 책갈피 단추로 지금 쪽을 표시하세요."))
        } else {
            List {
                ForEach(bookmarks) { b in
                    Button {
                        model.go(to: b)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(b.chapter).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            Text(b.snippet).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .swipeActions {
                        Button("지우기", role: .destructive) { model.deleteBookmark(b.id) }
                    }
                }
            }
            .listStyle(.plain)
        }
    }
}

/// 책 전체 검색.
private struct EPUBSearchList: View {
    @Bindable var model: EPUBReaderModel
    let dismiss: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("책에서 찾기", text: $model.searchQuery)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { model.search() }
                if !model.searchQuery.isEmpty {
                    Button {
                        model.searchQuery = ""
                        model.clearSearch()
                    } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                }
            }
            .padding(10)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal)
            .padding(.vertical, 8)

            if let progress = model.searchProgress {
                ProgressView(value: progress) { Text("책 본문을 모으는 중…").font(.caption) }
                    .padding()
                Spacer()
            } else if model.searchedQuery.isEmpty {
                ContentUnavailableView("책 전체에서 찾습니다", systemImage: "text.magnifyingglass")
            } else if model.searchResults.isEmpty {
                ContentUnavailableView.search(text: model.searchedQuery)
            } else {
                Text("\(model.searchResults.count)개 찾음")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                List(model.searchResults) { hit in
                    Button {
                        model.go(to: hit)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(hit.chapter).font(.caption2).foregroundStyle(.tertiary)
                            (Text(hit.before) + Text(hit.match).bold().foregroundColor(.orange) + Text(hit.after))
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .lineLimit(3)
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .onAppear { if model.searchedQuery.isEmpty { focused = true } }
    }
}

/// 글자 크기·글꼴·테마.
private struct EPUBSettingsSheet: View {
    @Bindable var model: EPUBReaderModel

    var body: some View {
        VStack(spacing: 22) {
            HStack(spacing: 0) {
                Button { model.adjustFont(-0.1) } label: {
                    Image(systemName: "textformat.size.smaller").frame(maxWidth: .infinity, minHeight: 44)
                }
                Divider().frame(height: 28)
                Text("\(Int((model.settings.fontScale * 100).rounded()))%")
                    .monospacedDigit()
                    .frame(width: 70)
                Divider().frame(height: 28)
                Button { model.adjustFont(0.1) } label: {
                    Image(systemName: "textformat.size.larger").frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .font(.title3)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

            Picker("글꼴", selection: $model.settings.font) {
                ForEach(EPUBSettings.Font.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 14) {
                ForEach(EPUBSettings.Theme.allCases) { theme in
                    Button { model.settings.theme = theme } label: {
                        Text(theme.label)
                            .font(.subheadline)
                            .foregroundStyle(Color(theme.foreground))
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(Color(theme.background), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(model.settings.theme == theme ? Color.accentColor : Color.gray.opacity(0.3),
                                              lineWidth: model.settings.theme == theme ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(24)
    }
}

private struct NoteEditor: View {
    @State var highlight: EPUBHighlight
    let onSave: (EPUBHighlight) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section { Text(highlight.text).foregroundStyle(.secondary) }
                Section("메모") {
                    TextEditor(text: $highlight.note).frame(minHeight: 140)
                }
            }
            .navigationTitle("메모")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") {
                        onSave(highlight)
                        dismiss()
                    }
                }
            }
        }
    }
}
