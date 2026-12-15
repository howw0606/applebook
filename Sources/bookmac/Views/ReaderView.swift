import BookCore
import AppKit
import SwiftUI

struct StatusBar: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        let fg = model.settings.theme.foreground
        HStack(spacing: 10) {
            Button { model.prevPage() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless)
                .help("이전 페이지")
            Text(model.chapterTitle)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 12)
            Text("이 장 \(model.page + 1) / \(model.pageCount)쪽")
                .monospacedDigit()
            Text("·")
            Text("\(Int((model.overallProgress * 100).rounded()))%")
                .monospacedDigit()
            Button { model.nextPage() } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless)
                .help("다음 페이지")
        }
        .font(.caption)
        .foregroundStyle(fg.opacity(0.6))
        .tint(fg.opacity(0.7))
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(model.settings.theme.background)
    }
}

struct NoteEditor: View {
    @State var highlight: Highlight
    let onSave: (Highlight) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("메모").font(.headline)
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(highlight.color.color).frame(width: 4)
                Text(highlight.text).lineLimit(4).foregroundStyle(.secondary)
            }
            Picker("색상", selection: $highlight.color) {
                ForEach(HighlightColor.allCases) { c in Text(c.label).tag(c) }
            }
            .pickerStyle(.segmented)
            TextEditor(text: $highlight.note)
                .font(.body)
                .frame(minHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("저장") { onSave(highlight); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

struct ReaderSettingsView: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("글자 크기")
                Spacer()
                Button { model.adjustFont(-0.1) } label: { Image(systemName: "textformat.size.smaller") }
                Text("\(Int((model.settings.fontScale * 100).rounded()))%")
                    .monospacedDigit()
                    .frame(width: 48)
                Button { model.adjustFont(0.1) } label: { Image(systemName: "textformat.size.larger") }
            }

            Picker("글꼴", selection: $model.settings.font) {
                ForEach(ReaderFont.allCases) { f in Text(f.label).tag(f) }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("줄 간격")
                Picker("줄 간격", selection: $model.settings.lineHeight) {
                    Text("기본").tag(0.0)
                    Text("좁게").tag(1.4)
                    Text("보통").tag(1.7)
                    Text("넓게").tag(2.0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("여백")
                Slider(value: $model.settings.margin, in: 20...140, step: 4) {
                    EmptyView()
                } minimumValueLabel: {
                    Image(systemName: "arrow.left.and.right").font(.caption)
                } maximumValueLabel: {
                    Image(systemName: "arrow.right.and.line.vertical.and.arrow.left").font(.caption)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("쪽 보기")
                Picker("쪽 보기", selection: $model.settings.columns) {
                    Text("자동").tag(0)
                    Text("한 쪽").tag(1)
                    Text("두 쪽").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("테마")
                HStack(spacing: 12) {
                    ForEach(ReaderTheme.allCases) { t in
                        Button { model.settings.theme = t } label: {
                            VStack(spacing: 4) {
                                Text("가").font(.system(size: 17, weight: .medium, design: .serif))
                                    .foregroundStyle(t.foreground)
                                    .frame(width: 54, height: 36)
                                    .background(t.background, in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6)
                                        .stroke(model.settings.theme == t ? Color.accentColor : Color.secondary.opacity(0.35),
                                                lineWidth: model.settings.theme == t ? 2.5 : 1))
                                Text(t.label).font(.caption)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Toggle("페이지 넘김 애니메이션", isOn: $model.settings.pageAnimation)

            Divider()
            Text("단어 위에서 세 손가락 탭(또는 강한 클릭, ⌃⌘D)으로 사전을 찾을 수 있습니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(width: 320)
    }
}
