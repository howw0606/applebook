import AppKit
import BookCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.openWindow) private var openWindow
    @State private var dropTargeted = false

    var body: some View {
        LibraryShelf(openPDF: { AppActions.openPDF($0) }, openEPUB: { AppActions.open($0) })
            .frame(minWidth: 560, minHeight: 420)
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                        .padding(8)
                }
            }
            .overlay(alignment: .bottom) {
                if library.isImporting {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("책을 가져오는 중…") }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 16)
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { AppActions.presentOpenPanel() } label: { Label("책 열기", systemImage: "plus") }
                        .help("EPUB·PDF 파일 열기 (⌘O)")
                }
            }
            .navigationTitle("서재")
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: handleDrop)
            .onAppear { AppActions.openWindow = openWindow }
            .onReceive(library.$pdfWindowRequest.filter { $0 }) { _ in
                library.pdfWindowRequest = false
                openWindow(id: "pdf")
            }
            .alert("책을 열 수 없습니다", isPresented: Binding(get: { library.importError != nil },
                                                        set: { if !$0 { library.importError = nil } })) {
                Button("확인", role: .cancel) {}
            } message: {
                Text(library.importError ?? "")
            }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for p in providers where p.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in await AppActions.addToLibraryAndOpen([url]) }
            }
        }
        return accepted
    }
}

struct BookCard: View {
    let record: BookRecord
    let coverURL: URL?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverView(url: coverURL, title: record.title, author: record.author)
                .frame(width: 150, height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .shadow(color: .black.opacity(hovering ? 0.35 : 0.2), radius: hovering ? 8 : 4, y: 3)
                .scaleEffect(hovering ? 1.02 : 1)
                .animation(.easeOut(duration: 0.15), value: hovering)
            Text(record.title)
                .font(.callout.weight(.semibold))
                .lineLimit(2)
            if !record.author.isEmpty {
                Text(record.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: 6) {
                ProgressView(value: record.progress)
                    .progressViewStyle(.linear)
                    .controlSize(.mini)
                Text(record.progress > 0 ? "\(Int((record.progress * 100).rounded()))%" : "새 책")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 150)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(record.title)
    }
}

struct CoverView: View {
    let url: URL?
    let title: String
    let author: String
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [palette.0, palette.1], startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.system(size: 17, weight: .bold, design: .serif)).lineLimit(5)
                    Spacer()
                    Text(author).font(.caption).lineLimit(2).opacity(0.85)
                }
                .foregroundStyle(.white)
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .task(id: url) {
            guard let url else { return }
            image = await Task.detached { NSImage(contentsOf: url) }.value
        }
    }

    private var palette: (Color, Color) {
        let options: [(Color, Color)] = [
            (.indigo, .purple), (.teal, .blue), (.orange, .pink), (.brown, .orange), (.green, .teal), (.gray, .black),
        ]
        let h = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        return options[h % options.count]
    }
}

/// PDF 서재의 책 한 권. 표지는 첫 쪽 그림을 쓴다.
struct PDFCard: View {
    let url: URL
    let title: String
    let subtitle: String
    var isDownloaded = true
    var downloadProgress: Double?
    var modified = Date.distantPast
    /// 읽은 정도(0...1). nil이면 표시하지 않는다.
    var progress: Double?
    /// 아직 이 맥에 풀지 않은 iCloud 서재의 EPUB. 표지 대신 제목을 그린다.
    var isEPUB = false
    var uploadError: String?
    @State private var image: NSImage?
    @State private var hovering = false

    init(item: LibraryIndex.Item, progress: Double? = nil) {
        self.progress = progress
        url = item.url
        title = item.title
        isEPUB = item.isEPUB
        uploadError = item.uploadError
        subtitle = (item.isEPUB ? "EPUB · " : "PDF · ")
            + ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)
        isDownloaded = item.isDownloaded
        downloadProgress = item.downloadProgress
        modified = item.modified
    }

    /// 서재 밖의 PDF(최근에 연 파일 등).
    init(url: URL, subtitle: String, progress: Double? = nil) {
        self.progress = progress
        self.url = url
        title = url.deletingPathExtension().lastPathComponent
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    CoverView(url: nil, title: title, author: isEPUB ? "EPUB" : "PDF")
                }
                if !isDownloaded {
                    Color.black.opacity(0.35)
                    VStack(spacing: 8) {
                        Image(systemName: "icloud.and.arrow.down").font(.system(size: 28))
                        if let progress = downloadProgress {
                            ProgressView(value: progress).frame(width: 90).tint(.white)
                        } else {
                            Text("눌러서 내려받기").font(.caption)
                        }
                    }
                    .foregroundStyle(.white)
                }
            }
            .frame(width: 150, height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(hovering ? 0.35 : 0.2), radius: hovering ? 8 : 4, y: 3)
            .scaleEffect(hovering ? 1.02 : 1)
            .animation(.easeOut(duration: 0.15), value: hovering)
            Text(title)
                .font(.callout.weight(.semibold))
                .lineLimit(2)
            if let uploadError {
                // iCloud에 못 올린 책은 다른 기기에 보이지 않으므로 알려 준다.
                Label("iCloud에 못 올림", systemImage: "exclamationmark.icloud")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help(uploadError)
            } else {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let progress {
                HStack(spacing: 6) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                    Text(progress > 0 ? "\(Int((progress * 100).rounded()))%" : "새 책")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 150)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(title)
        .task(id: "\(url.path)|\(isDownloaded)|\(modified.timeIntervalSince1970)") {
            guard isDownloaded, !isEPUB else { return }
            let url = self.url
            image = await Task.detached(priority: .utility) { PDFCard.thumbnail(of: url) }.value
        }
    }

    nonisolated private static func thumbnail(of url: URL) -> NSImage? {
        guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
        return page.thumbnail(of: NSSize(width: 300, height: 440), for: .cropBox)
    }
}
