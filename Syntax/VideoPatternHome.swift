import SwiftUI

// MARK: - ホームの入口

struct VideoPatternHomeButton: View {
    let onOpen: (ProjectMeta, Bool) -> Void

    @State private var showing = false
    @State private var chosen: VideoPattern?
    @State private var errorMessage: String?

    var body: some View {
        Button {
            chosen = nil
            showing = true
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.title2)
                    .foregroundStyle(VM.Palette.accent)

                VStack(alignment: .leading, spacing: 4) {
                    Text("いつもの型で作る")
                        .font(VM.Font.heading)
                        .foregroundStyle(VM.Palette.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("前のプロジェクトの字幕・色・音楽の設定を使えます")
                        .font(.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                RoundedRectangle(cornerRadius: VM.Radius.adjusted(16))
                    .fill(VM.Palette.surface)
            )
                // ほかのカードと同じ細いふち(標準の見た目には、前から無い)
                .overlay {
                    RoundedRectangle(cornerRadius: VM.Radius.adjusted(16))
                        .strokeBorder(VM.skin == .standard ? .clear : VM.Palette.hairline)
                }
        }
            .buttonStyle(.plain)
            .sheet(isPresented: $showing, onDismiss: openChosen) {
            VideoPatternHomeSheet { item in
                chosen = item
                showing = false
            }
        }
            .alert(
            "いつもの型で作る",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK") {
                errorMessage = nil
            }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func openChosen() {
        guard let selected = chosen else { return }
        chosen = nil

        guard let item = VideoPatternStore.shared.item(id: selected.id)
        else {
            errorMessage = String(localized: "選んだ型が見つかりません。")
            return
        }

        let mode = NewProjectMediaMode.last
        let library = ProjectLibrary.shared
        let meta = library.create(mediaMode: mode)

        var initial = EditorProject().snapshot()
        initial.canvas.aspect = item.ratio

        if item.ratio == .portrait9x16 {
            initial.canvas.scaling = .fitBlur
        }

        // まだ素材のない新規プロジェクトだけを初期化する。
        guard ProjectStore.saveNow(initial, projectID: meta.id) else {
            library.delete(id: meta.id)
            errorMessage = String(localized: "新しいプロジェクトを保存できませんでした。空き容量を確認してください。")
            return
        }

        VideoPatternHandoff.set(patternID: item.id, for: meta.id)

        Analytics.shared.track(
            "project_create",
            ["media": String(describing: mode)]
        )

        onOpen(meta, true)
    }
}

// MARK: - 型を選ぶ・作る

struct VideoPatternHomeSheet: View {
    let onChoose: (VideoPattern) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var showProjects = false
    @State private var savedToUse: VideoPattern?

    private var store: VideoPatternStore {
        VideoPatternStore.shared
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Button {
                    showProjects = true
                } label: {
                    Label(
                        "Video Mania で作ったプロジェクトから選ぶ",
                        systemImage: "film.stack"
                    )
                        // 長い名前なので、太い文字の見た目では 1 段小さくする
                        .font(VM.skin == .standard ? .body : VM.Font.label(.subheadline))
                        .frame(maxWidth: .infinity, minHeight: 42)
                }
                    .buttonStyle(BrandProminentButtonStyle())
                    .padding()

                ReferenceCaptionButton(onChoose: onChoose)
                    .padding(.horizontal)
                    .padding(.bottom, 8)

                VideoPatternListView(onChoose: onChoose, drawsGround: false)
            }
                .vmListBackground()
                .navigationTitle("いつもの型で作る")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") {
                        dismiss()
                    }
                }
            }
                .sheet(
                isPresented: $showProjects,
                onDismiss: {
                    if let item = savedToUse {
                        savedToUse = nil
                        onChoose(item)
                    }
                }
            ) {
                VideoPatternProjectPicker { item in
                    savedToUse = item
                    showProjects = false
                }
            }
        }
    }
}

// MARK: - 既存作品から設定を読む

struct VideoPatternProjectPicker: View {
    let onSaved: (VideoPattern) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var reading = false
    @State private var loaded: Loaded?
    @State private var message: String?
    @State private var generation = UUID()
    @State private var savedItem: VideoPattern?

    private struct Loaded: Identifiable {
        let id: UUID
        let snapshot: ProjectSnapshot
    }

    private var projects: [ProjectMeta] {
        ProjectLibrary.shared.projects.filter { $0.clipCount > 0 }
    }

    var body: some View {
        NavigationStack {
            VMList {
                if projects.isEmpty {
                    ContentUnavailableView {
                        Label {
                            // 幅の狭い画面や長い訳でも「…」で切らず、2 行にして全部見せる
                            Text("選べるプロジェクトがありません")
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "film")
                        }
                    } description: {
                        Text("動画を入れたプロジェクトを保存すると、ここに表示されます。")
                    }
                } else {
                    Section {
                        ForEach(projects) { meta in
                            Button {
                                read(meta)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "film")
                                        .foregroundStyle(.secondary)

                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(meta.name)
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)

                                        Text("\(meta.clipCount) 本のクリップ")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .foregroundStyle(.secondary)
                                }
                                    .contentShape(Rectangle())
                            }
                                .disabled(reading)
                        }
                    } footer: {
                        Text("元のプロジェクトは変更しません。編集の設定だけを読み取ります。")
                    }
                }
            }
                .navigationTitle("お手本のプロジェクト")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") {
                        generation = UUID()
                        dismiss()
                    }
                }
            }
                .overlay {
                if reading {
                    ProgressView("編集の設定を読み込んでいます")
                        .padding(24)
                        .background(
                            VM.skin == .standard ? AnyShapeStyle(.regularMaterial) : VM.Palette.floating,
                        in: RoundedRectangle(cornerRadius: VM.Radius.adjusted(16))
                    )
                }
            }
                .sheet(
                item: $loaded,
                onDismiss: {
                    if let item = savedItem {
                        savedItem = nil
                        onSaved(item)
                    }
                }
            ) { source in
                VideoPatternSaveSheet(
                    snapshot: source.snapshot,
                    source: .project
                ) { item in
                    savedItem = item
                }
            }
                .alert(
                "プロジェクトの読み込み",
                isPresented: Binding(
                    get: { message != nil },
                    set: { if !$0 { message = nil } }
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

    private func read(_ meta: ProjectMeta) {
        guard !reading else { return }

        reading = true
        generation = UUID()

        let token = generation
        let id = meta.id

        Task { @MainActor in
            let data = await Task.detached(priority: .userInitiated) {
                ProjectStore.projectFileData(projectID: id)
            }.value

            guard generation == token else { return }
            reading = false

            guard let data,
            !ProjectStore.projectFileIsFromNewerApp(data),
            let snapshot = ProjectStore.snapshot(
                fromProjectFileData: data
            ),
            !snapshot.clips.isEmpty else {
                message = String(localized: "このプロジェクトの設定を読み込めませんでした。元のプロジェクトを開いて確認してください。")
                return
            }

            loaded = Loaded(id: id, snapshot: snapshot)
        }
    }
}

// MARK: - 素材の取り込み後に型を使う

struct VideoPatternStartBar: View {
    let pattern: VideoPattern
    let enabled: Bool
    let onStart: () -> Void
    let onCancel: () -> Void

    /// 名前の下の 1 行。まだ押せない間(動画の読み込み中・ほかの処理の途中)は、その理由を出す
    private var caption: String {
        if !enabled { return String(localized: "読み込みや処理が終わると押せます") }
        return pattern.captionOnly == true
            ? String(localized: "お手本から保存した設定を使います")
            : String(localized: "字幕の見た目・色・BGMの設定を使います")
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up")
                .foregroundStyle(VM.Palette.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text(pattern.name)
                    .font(VM.Font.label(.subheadline))
                    .lineLimit(1)

                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)

            Button {
                onStart()
            } label: {
                // 丸い文字は少し幅が広く、同じ大きさだと 2 行に割れるので、ひと回り小さくする
                Text("この型で作る")
                    .font(VM.skin == .cute ? VM.Font.label(.subheadline) : VM.Font.heading)
            }
                .buttonStyle(VMPrimaryButtonStyle())
                .disabled(!enabled)

            Button {
                onCancel()
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
                .buttonStyle(.plain)
                .accessibilityLabel("型を使わずに編集する")
        }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(VM.Palette.surface)
    }
}
