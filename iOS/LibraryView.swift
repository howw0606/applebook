import BookCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct PortiaMobileApp: App {
    @State private var model = LibraryModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            LibraryView(model: model)
                .task { await model.start() }
                .onOpenURL { model.handleOpen($0) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.index.refresh() } else { model.flush() }
                }
        }
    }
}

struct LibraryView: View {
    @Bindable var model: LibraryModel
    @State private var importing = false
    @State private var deleting: LibraryIndex.Item?

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 18)]

    var body: some View {
        NavigationStack {
            Group {
                if model.library == nil {
                    ProgressView("서재를 여는 중…")
                } else if model.index.items.isEmpty {
                    ContentUnavailableView {
                        Label("서재가 비어 있습니다", systemImage: "books.vertical")
                    } description: {
                        Text(emptyDescription)
                    } actions: {
                        Button("책 가져오기") { importing = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 24) {
                            ForEach(model.index.items) { item in
                                Button { model.open(item) } label: { BookCover(item: item) }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        if !item.isDownloaded {
                                            Button("내려받기", systemImage: "icloud.and.arrow.down") {
                                                model.index.download(item)
                                            }
                                        }
                                        Button("삭제", systemImage: "trash", role: .destructive) { deleting = item }
                                    }
                            }
                        }
                        .padding(20)
                    }
                    .refreshable { model.index.refresh() }
                }
            }
            .navigationTitle("applebook")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if let library = model.library {
                        Image(systemName: library.isICloud ? "icloud" : "icloud.slash")
                            .foregroundStyle(library.isICloud ? Color.secondary : Color.orange)
                            .accessibilityLabel(library.isICloud ? "iCloud로 동기화 중" : "iCloud 꺼짐")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("가져오기", systemImage: "plus") { importing = true }
                        .disabled(model.library == nil)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, Self.epubType], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { model.importFiles(urls) }
            }
            .confirmationDialog(
                "‘\(deleting?.title ?? "")’을(를) 지울까요?",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible
            ) {
                Button("삭제", role: .destructive) {
                    if let deleting { model.delete(deleting) }
                }
            } message: {
                Text(model.library?.isICloud == true ? "iCloud에서 지워 모든 기기에서 사라집니다." : "이 기기에서 지웁니다.")
            }
            .alert("알림", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(model.message ?? "")
            }
        }
        .fullScreenCover(item: $model.reader, onDismiss: { model.closeReader() }) { reader in
            ReaderView(model: reader) { model.closeReader() }
        }
        .fullScreenCover(item: $model.epubReader, onDismiss: { model.closeEPUBReader() }) { reader in
            EPUBReaderView(model: reader) { model.closeEPUBReader() }
        }
    }

    static let epubType = UTType("org.idpf.epub-container") ?? UTType(filenameExtension: "epub") ?? .data

    private var emptyDescription: String {
        if model.library?.isICloud == true {
            return "맥의 applebook에서 연 PDF·EPUB는 자동으로 여기에 보입니다. 여기서 가져온 책도 모든 기기에서 보입니다."
        }
        return "iCloud에 로그인하면 맥과 책·밑줄이 동기화됩니다. 지금은 이 기기에만 저장됩니다."
    }
}

private struct BookCover: View {
    let item: LibraryIndex.Item
    @State private var cover: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color(.secondarySystemBackground))
                if let cover {
                    Image(uiImage: cover).resizable().scaledToFill()
                } else {
                    Image(systemName: "book.closed").font(.largeTitle).foregroundStyle(.tertiary)
                }
                if !item.isDownloaded {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            if let progress = item.downloadProgress {
                                ProgressView(value: progress).progressViewStyle(.circular).padding(6)
                            } else {
                                Image(systemName: "icloud.and.arrow.down")
                                    .padding(6)
                                    .background(.thinMaterial, in: Circle())
                                    .padding(6)
                            }
                        }
                    }
                }
            }
            .aspectRatio(0.7, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(0.15), radius: 4, y: 2)

            Text(item.title)
                .font(.footnote)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .task(id: "\(item.isDownloaded)\(item.modified)") {
            guard item.isDownloaded else { return }
            cover = await CoverCache.cover(for: item.url, modified: item.modified)
        }
    }
}
