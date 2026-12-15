import BookCore
import AppKit
import SwiftUI

/// 탭 안에서 읽는 EPUB. 창의 도구 막대를 쓰지 않으므로(두 권을 나란히 볼 수도 있어서)
/// 위쪽에 이 칸만의 작은 막대를 둔다.
struct EPUBPane: View {
    @ObservedObject var model: ReaderModel
    @AppStorage("epubSidebarVisible") private var sidebarVisible = true
    @State private var showSettings = false

    private var fg: Color { model.settings.theme.foreground }

    var body: some View {
        HStack(spacing: 0) {
            if sidebarVisible {
                SidebarView(model: model)
                    .frame(width: 280)
                    .padding(.top, 34)
                    .background(.regularMaterial)
                Divider()
            }
            VStack(spacing: 0) {
                topBar
                ReaderWebContainer(model: model)
                StatusBar(model: model)
            }
            .background(model.settings.theme.background)
        }
        .environment(\.colorScheme, model.settings.theme == .dark ? .dark : .light)
        .sheet(item: $model.editingHighlight) { h in
            NoteEditor(highlight: h) { model.updateHighlight($0) }
        }
        .onAppear { model.start() }
        .onChange(of: model.sidebarRequest) { sidebarVisible = true }
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Button { sidebarVisible.toggle() } label: { Image(systemName: "sidebar.left") }
                .help(sidebarVisible ? "사이드바 숨기기" : "사이드바 보기 (목차·검색·형광펜·책갈피)")
            Text(model.book.title)
                .fontWeight(.semibold)
                .lineLimit(1)
            Text(model.chapterTitle)
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(0.6)
            Spacer(minLength: 12)

            Menu {
                ForEach(HighlightColor.allCases) { c in
                    Button { Task { await model.addHighlight(c) } } label: {
                        Label { Text(c.label) } icon: { Image(nsImage: c.swatch) }
                    }
                }
                Divider()
                Button("메모와 함께 형광펜…") { Task { await model.addHighlight(.yellow, editNote: true) } }
            } label: {
                Image(systemName: "highlighter")
            } primaryAction: {
                Task { await model.addHighlight(.yellow) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("선택한 텍스트에 형광펜 칠하기 (⌘⇧H)")

            Button { Task { await model.toggleBookmark() } } label: {
                Image(systemName: model.currentBookmarkID == nil ? "bookmark" : "bookmark.fill")
            }
            .help("이 페이지 책갈피 (⌘D)")

            Button { showSettings.toggle() } label: { Image(systemName: "textformat.size") }
                .help("글꼴, 크기, 테마")
                .popover(isPresented: $showSettings, arrowEdge: .bottom) {
                    ReaderSettingsView(model: model)
                }
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .foregroundStyle(fg.opacity(0.8))
        .tint(fg.opacity(0.8))
        // 왼쪽 위는 창 단추와 탭 막대가 뜨는 자리라 비워 둔다.
        .padding(.leading, sidebarVisible ? 14 : 84)
        .padding(.trailing, 14)
        .frame(height: 34)
        .background(model.settings.theme.background)
    }
}
