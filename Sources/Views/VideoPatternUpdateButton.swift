import SwiftUI

// MARK: - 書き出し後: 今回の変更を型に反映
//
// 型で作った作品を手で直して書き出したときだけ出す。
// 直した項目を一覧にして、選んだものだけを型に取り込む。

struct VideoPatternUpdateButton: View {
    let project: EditorProject
    let projectID: UUID?

    @State private var showing = false
    @State private var saved = false

    private var pattern: VideoPattern? {
        guard let id = project.autoEditReport?.recipe?.patternID else { return nil }
        return VideoPatternStore.shared.item(id: id)
    }

    private var items: [VideoPatternUpdate.Item] {
        guard let pattern, let projectID else { return [] }
        return VideoPatternUpdate.items(
            snapshot: project.snapshot(),
            projectID: projectID,
            pattern: pattern,
            cap: PlanStore.shared.terms.maxResolution
        )
    }

    var body: some View {
        if let pattern, saved || !items.isEmpty {
            Button {
                showing = true
            } label: {
                Label(
                    saved
                        ? String(localized: "型を更新しました")
                        : String(localized: "今回の変更を「\(pattern.name)」に反映"),
                    systemImage: saved
                        ? "checkmark.circle.fill"
                        : "arrow.triangle.2.circlepath"
                )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
                .buttonStyle(.bordered)
                .disabled(saved)
                .sheet(isPresented: $showing) {
                VideoPatternUpdateSheet(
                    pattern: pattern,
                    snapshot: project.snapshot(),
                    items: items
                ) {
                    saved = true
                }
            }
        }
    }
}

struct VideoPatternUpdateSheet: View {
    let pattern: VideoPattern
    let snapshot: ProjectSnapshot
    let items: [VideoPatternUpdate.Item]
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selection = Set<VideoPatternUpdate.Item>()
    @State private var initialized = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(items) { item in
                        Toggle(isOn: Binding(
                            get: { selection.contains(item) },
                            set: { on in
                                if on {
                                    selection.insert(item)
                                } else {
                                    selection.remove(item)
                                }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                if let detail = detail(item) {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("この作品で直した所")
                } footer: {
                    Text("オンにした項目だけ、次に「\(pattern.name)」で作る動画から使います。これまでに作った動画は変わりません。")
                }
            }
            .vmListBackground()
                .navigationTitle("型を更新")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("更新") {
                        save()
                    }
                        .disabled(selection.isEmpty)
                }
            }
                .onAppear {
                guard !initialized else { return }
                initialized = true
                selection = Set(items)
            }
                .alert(
                "いつもの型",
                isPresented: Binding(
                    get: { message != nil },
                    set: { value in
                        if !value { message = nil }
                    }
                )
            ) {
                Button("OK") {
                    message = nil
                }
            } message: {
                Text(message ?? "")
            }
        }
    }

    private func detail(_ item: VideoPatternUpdate.Item) -> String? {
        switch item {
        case .music:
            let music = VideoPattern.Music(snapshot)
            return music.enabled
                ? String(localized: "あり・音量 \(Int((music.volume * 100).rounded()))%")
                : String(localized: "なし")
        case .song:
            return snapshot.audio.bgmName.map {
                BGMTrack.displayName(forStoredName: $0)
            }
        case .export:
            return VideoPatternExport(snapshot.canvas).summary(cap: .uhd4k)
        case .subtitle, .color:
            return nil
        }
    }

    private func save() {
        do {
            try VideoPatternUpdater.save(
                patternID: pattern.id,
                snapshot: snapshot,
                items: selection
            )

            // 型の名前・作品名・曲名は送らない。項目の数だけ送る。
            Analytics.shared.track(
                "style_update",
                ["items": String(selection.count)]
            )

            onSaved()
            dismiss()
        } catch VideoPatternUpdater.Failure.missing {
            message = String(localized: "この型は削除されています。")
        } catch VideoPatternUpdater.Failure.song {
            message = String(localized: "曲を保存できませんでした。端末の空き容量を確認してください。")
        } catch {
            message = String(localized: "いつもの型を保存できませんでした。端末の空き容量を確認してください。")
        }
    }
}
