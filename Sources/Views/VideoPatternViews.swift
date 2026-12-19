import SwiftUI

// MARK: - 書き出し後の入口

struct SaveVideoPatternButton: View {
    let project: EditorProject

    @State private var showingSave = false
    @State private var saved = false

    var body: some View {
        Button {
            showingSave = true
        } label: {
            Label(
                saved
                    ? String(localized: "いつもの型に保存しました")
                    : String(localized: "この編集をいつもの型に保存"),
                systemImage: saved
                    ? "checkmark.circle.fill"
                    : "square.stack.3d.up"
            )
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 40)
        }
            .buttonStyle(.bordered)
            .disabled(project.clips.isEmpty)
            .sheet(isPresented: $showingSave) {
            VideoPatternSaveSheet(
                snapshot: project.snapshot(),
                source: .export
            ) { _ in
                saved = true
            }
        }
    }
}

// MARK: - 保存画面

struct VideoPatternSaveSheet: View {
    enum Source: String {
        case export
        case project
    }

    let snapshot: ProjectSnapshot
    let source: Source
    let onSaved: (VideoPattern) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var selectedTextStyle: UUID?
    @State private var initialized = false
    @State private var saving = false
    @State private var showPlans = false
    @State private var message: String?
    @State private var keepSong = true

    private var store: VideoPatternStore {
        VideoPatternStore.shared
    }

    private var tier: PlanTier {
        PlanStore.shared.tier
    }

    private var myStyles: [SavedTextStyle] {
        TextStylePresetStore.shared.saved
    }

    private var music: VideoPattern.Music {
        VideoPattern.Music(snapshot)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("型の名前", text: $name)
                        .onChange(of: name) { _, value in
                        if value.count > 48 {
                            name = String(value.prefix(48))
                        }
                    }
                } footer: {
                    Text("商品レビュー、日常の動画など、使い分けやすい名前を付けてください。")
                }

                Section("保存するもの") {
                    Label("自動字幕のデザイン", systemImage: "captions.bubble")

                    LabeledContent("画面の比率") {
                        Text(snapshot.canvas.aspect.displayName)
                    }

                    Label("色の傾向", systemImage: "camera.filters")

                    if music.enabled {
                        LabeledContent("BGM") {
                            Text("あり・音量 \(Int((music.volume * 100).rounded()))%")
                        }

                        if snapshot.audio.bgmURL != nil {
                            Toggle(isOn: $keepSong) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("この曲をいつもの曲にする")
                                    if let title = snapshot.audio.bgmName {
                                        Text(BGMTrack.displayName(forStoredName: title))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } else {
                        LabeledContent("BGM") {
                            Text("なし")
                        }
                    }

                    if snapshot.autoEditReport?.recipe != nil {
                        Label(
                            "おまかせ編集の設定",
                            systemImage: "wand.and.stars"
                        )
                    } else {
                        Label(
                            "カットは素材に合わせておまかせ",
                            systemImage: "wand.and.stars"
                        )
                    }
                }

                Section {
                    Picker("テキストの見た目", selection: $selectedTextStyle) {
                        if snapshot.textClips.isEmpty {
                            Text("指定しない")
                                .tag(Optional<UUID>.none)
                        } else {
                            Text("作品の最初のテキスト")
                                .tag(Optional<UUID>.none)
                        }

                        ForEach(myStyles) { item in
                            Text(item.name)
                                .tag(Optional(item.id))
                        }
                    }
                } footer: {
                    Text("自動字幕とは別に、見出しなどの文字の見た目を保存します。文章は保存しません。")
                }

                Section {
                    if let limit = VideoPattern.limit(for: tier) {
                        LabeledContent("保存している型") {
                            Text("\(store.items.count) / \(limit)")
                        }
                    } else {
                        LabeledContent("保存している型") {
                            Text("\(store.items.count) 個")
                        }
                    }

                    NavigationLink {
                        VideoPatternListView()
                    } label: {
                        Label(
                            "保存した型を管理",
                            systemImage: "square.stack"
                        )
                    }
                } footer: {
                    Text("動画そのもの、依頼文、案件条件は保存しません。曲は「この曲をいつもの曲にする」をオンにしたときだけ、次の動画でも使えるように保存します。")
                }

                if store.unavailable {
                    Section {
                        Text("保存した型を読み込めませんでした。元のファイルは変更していません。")
                            .foregroundStyle(.red)

                        Button("もう一度読み込む") {
                            store.reload()
                        }
                    }
                }
            }
                .navigationTitle("いつもの型に保存")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save()
                    }
                        .disabled(
                        saving ||
                        store.unavailable ||
                        snapshot.clips.isEmpty ||
                        VideoPattern.validName(name) == nil
                    )
                }
            }
                .onAppear {
                guard !initialized else { return }
                initialized = true
                name = VideoPattern.suggestedName(existing: store.items)
            }
                .sheet(isPresented: $showPlans) {
                PlanPaywallView()
            }
                .alert(
                "編集の型",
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

    private func save() {
        guard !saving, !store.unavailable else { return }

        guard let validName = VideoPattern.validName(name) else {
            message = String(localized: "型の名前を入力してください。")
            return
        }

        guard VideoPattern.canAdd(
            count: store.items.count,
            tier: tier
        ) else {
            showPlans = true
            return
        }

        var selected: SavedTextStyle?

        if let id = selectedTextStyle {
            guard let found = myStyles.first(where: { $0.id == id }) else {
                message = String(localized: "選んだマイスタイルが見つかりません。選び直してください。")
                selectedTextStyle = nil
                return
            }

            selected = found
        }

        saving = true

        var item = VideoPattern(
            source: snapshot,
            name: validName,
            selected: selected
        )

        if keepSong, item.music.enabled {
            item.song = VideoPatternMusic.capture(
                from: snapshot,
                patternID: item.id
            )
        }

        do {
            do {
                try store.add(item, tier: tier)
            } catch {
                // 型を保存できなかったら、コピーした曲も残さない。
                if let song = item.song { VideoPatternMusic.remove(song) }
                throw error
            }

            // 保存に成功したときだけ送る。
            // 型の名前・作品名・字幕・マイスタイル名は送らない。
            Analytics.shared.track(
                "style_save",
                ["source": source.rawValue, "song": item.song == nil ? "0" : "1"]
            )

            onSaved(item)
            dismiss()
        } catch VideoPatternStore.Failure.full {
            saving = false
            showPlans = true
        } catch {
            saving = false
            message = String(localized: "編集の型を保存できませんでした。端末の空き容量を確認してください。")
        }
    }
}

// MARK: - 型の一覧・管理
//
// onChoose があるときは「この型で作る」を表示する。
// 管理だけの画面では表示しない。

struct VideoPatternListView: View {
    var onChoose: ((VideoPattern) -> Void)? = nil

    @State private var renameID: UUID?
    @State private var renameText = ""
    @State private var deleteID: UUID?
    @State private var message: String?

    private var store: VideoPatternStore {
        VideoPatternStore.shared
    }

    var body: some View {
        List {
            if store.unavailable {
                Section {
                    Text("保存した型を読み込めませんでした。元のファイルは変更していません。")
                        .foregroundStyle(.red)

                    Button("もう一度読み込む") {
                        store.reload()
                    }
                }
            } else if store.items.isEmpty {
                Section {
                    ContentUnavailableView(
                        "まだ型がありません",
                        systemImage: "square.stack.3d.up",
                        description: Text("仕上げた作品から編集の型を保存できます。")
                    )
                }
            } else {
                Section {
                    ForEach(store.items) { item in
                        patternRow(item)
                    }
                } footer: {
                    Text("型を削除しても、すでに作った作品は消えません。")
                }
            }
        }
            .navigationTitle("いつもの編集の型")
            .navigationBarTitleDisplayMode(.inline)
            .alert(
            "型の名前を変更",
            isPresented: Binding(
                get: { renameID != nil },
                set: { value in
                    if !value { renameID = nil }
                }
            )
        ) {
            TextField("型の名前", text: $renameText)

            Button("キャンセル", role: .cancel) {
                renameID = nil
            }

            Button("変更") {
                rename()
            }
        } message: {
            Text("48文字以内で入力してください。")
        }
            .confirmationDialog(
            "この型を削除しますか？",
            isPresented: Binding(
                get: { deleteID != nil },
                set: { value in
                    if !value { deleteID = nil }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("削除", role: .destructive) {
                remove()
            }

            Button("キャンセル", role: .cancel) {
                deleteID = nil
            }
        } message: {
            Text("すでに作った作品とマイスタイルは残ります。")
        }
            .alert(
            "編集の型",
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

    private func patternRow(_ item: VideoPattern) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(item.name)
                    .font(.headline)

                Spacer()

                Menu {
                    Button {
                        renameText = item.name
                        renameID = item.id
                    } label: {
                        Label("名前を変更", systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        deleteID = item.id
                    } label: {
                        Label("削除", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("型の管理")
            }

            HStack(spacing: 12) {
                Text(item.ratio.displayName)

                if item.captionOnly == true {
                    Label("字幕の見た目", systemImage: "captions.bubble")
                } else if item.song != nil {
                    Label("いつもの曲あり", systemImage: "music.note")
                } else if item.music.enabled {
                    Label("BGMあり", systemImage: "music.note")
                } else {
                    Text("BGMなし")
                }

                if item.text != nil {
                    Image(systemName: "textformat")
                        .accessibilityLabel("テキストの見た目あり")
                }
            }
                .font(.caption)
                .foregroundStyle(.secondary)

            NavigationLink {
                PatternChoiceView(item:item)
            } label: {
                let changes = PatternChoice.read(item.id).suggestion(VideoPatternHistory.records(for:item.id))
                Label(changes.fields.isEmpty ? String(localized:"私の編集の好み") :
                    String(localized:"いつもの編集を更新しますか？"),systemImage:"slider.horizontal.3")
                    .font(.subheadline)
            }
                .buttonStyle(.borderless)

            if let onChoose {
                Button {
                    guard let current = store.item(id: item.id) else {
                        message = String(localized: "この型は削除されています。")
                        return
                    }

                    onChoose(current)
                } label: {
                    Label("この型で作る", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                    .buttonStyle(.borderedProminent)
            }
        }
            .padding(.vertical, 4)
    }

    private func rename() {
        guard let id = renameID else { return }
        renameID = nil

        guard let name = VideoPattern.validName(renameText) else {
            message = String(localized: "型の名前は1〜48文字で入力してください。")
            return
        }

        do {
            try store.rename(id, to: name)
        } catch {
            message = String(localized: "型の名前を変更できませんでした。")
        }
    }

    private func remove() {
        guard let id = deleteID else { return }
        deleteID = nil

        do {
            try store.remove(id)
        } catch {
            message = String(localized: "型を削除できませんでした。")
        }
    }
}
