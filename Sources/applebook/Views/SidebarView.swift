import BookCore
import AppKit
import SwiftUI

struct SidebarView: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.sidebarTab) {
                ForEach(SidebarTab.allCases) { tab in
                    Label(tab.label, systemImage: tab.icon).labelStyle(.iconOnly).help(tab.label).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            switch model.sidebarTab {
            case .toc: TOCPane(model: model)
            case .search: SearchPane(model: model)
            case .highlights: HighlightsPane(model: model)
            case .bookmarks: BookmarksPane(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - 목차

struct TOCPane: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        List {
            OutlineGroup(model.book.toc, children: \.children) { item in
                Button { model.go(to: item) } label: {
                    Text(item.title)
                        .fontWeight(model.isCurrent(item) ? .semibold : .regular)
                        .foregroundStyle(model.isCurrent(item) ? Color.accentColor : Color.primary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.sidebar)
    }
}

// MARK: - 검색

struct SearchPane: View {
    @ObservedObject var model: ReaderModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("책 전체에서 검색", text: $model.searchQuery)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit { model.performSearch() }
                if !model.searchQuery.isEmpty {
                    Button { model.searchQuery = ""; model.clearSearch() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(7)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.25)))
            .padding(10)

            if let p = model.searchProgress {
                VStack(spacing: 6) {
                    ProgressView(value: p)
                    Text("책 내용을 색인하는 중…").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                Spacer(minLength: 0)
            } else if model.searchedQuery.isEmpty {
                ContentUnavailableView("검색", systemImage: "magnifyingglass",
                                       description: Text("검색어를 입력하고 Return을 누르세요."))
            } else if model.searchResults.isEmpty {
                ContentUnavailableView.search(text: model.searchedQuery)
            } else {
                Text("\(model.searchResults.count)개 결과")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                List(model.searchResults) { r in
                    Button { model.go(to: r) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.chapter).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text(r.snippet).font(.callout).lineLimit(3)
                        }
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.sidebar)
            }
        }
        .onAppear { if model.searchFocusRequest > 0 { focused = true } }
        .onChange(of: model.searchFocusRequest) { focused = true }
    }
}

// MARK: - 형광펜

struct HighlightsPane: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        let items = model.sortedHighlights
        if items.isEmpty {
            ContentUnavailableView("형광펜이 없습니다", systemImage: "highlighter",
                                   description: Text("본문에서 텍스트를 선택한 뒤 우클릭하거나 ⌘⇧H를 누르세요."))
        } else {
            VStack(spacing: 0) {
                List(items) { h in
                    HighlightRow(highlight: h, chapter: model.book.chapterTitle(h.spine))
                        .contentShape(Rectangle())
                        .onTapGesture { model.go(to: h) }
                        .contextMenu {
                            Menu("색상") {
                                ForEach(HighlightColor.allCases) { c in
                                    Button(c.label) { model.recolorHighlight(id: h.id, color: c) }
                                }
                            }
                            Button("메모 편집…") { model.editNote(id: h.id) }
                            Button("텍스트 복사") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(h.text, forType: .string)
                            }
                            Divider()
                            Button("삭제", role: .destructive) { model.deleteHighlight(id: h.id) }
                        }
                }
                .listStyle(.sidebar)
                Divider()
                HStack {
                    Text("\(items.count)개").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("전체 복사 (Markdown)") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.highlightsMarkdown(), forType: .string)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
        }
    }
}

struct HighlightRow: View {
    let highlight: Highlight
    let chapter: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(highlight.color.color)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 4) {
                Text(chapter).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(highlight.text).font(.callout).lineLimit(4)
                if !highlight.note.isEmpty {
                    Label(highlight.note, systemImage: "note.text")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - 책갈피

struct BookmarksPane: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        let items = model.sortedBookmarks
        if items.isEmpty {
            ContentUnavailableView("책갈피가 없습니다", systemImage: "bookmark",
                                   description: Text("툴바의 책갈피 버튼이나 ⌘D로 현재 페이지를 저장하세요."))
        } else {
            List(items) { b in
                VStack(alignment: .leading, spacing: 3) {
                    Text(b.chapter).font(.callout.weight(.medium)).lineLimit(1)
                    Text(b.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Text(b.createdAt, style: .date).font(.caption2).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { model.go(to: b) }
                .contextMenu {
                    Button("삭제", role: .destructive) { model.deleteBookmark(id: b.id) }
                }
            }
            .listStyle(.sidebar)
        }
    }
}
