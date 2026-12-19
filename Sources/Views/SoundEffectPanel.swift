import SwiftUI
import AVFoundation

// =====================================================================
// 効果音パネル(ルートのオーディオ › 効果音)。
// 同梱の効果音(SFXCatalog)を分類のチップで選ぶか、名前で探して並べる。
// 同梱の音がアプリに入っていないとき(作る前のビルド)だけ、前の合成の効果音を出す:
// 上のチップで「場面(SoundScene)」か「分類(SoundEffectCategory)」を選び、
// 場面を選ぶと、その場面のレシピ(SoundRecipe)と、合う内蔵の効果音(SoundEffectKind)を並べる。
// ▶︎ で試聴、「追加」で再生位置にナレーションとして入れる。
// 追加しても選択は変えない(選択が変わるとパネルが閉じ、続けて追加できなくなるため)
// =====================================================================

/// 一覧の 1 行(同梱の効果音、内蔵の合成の効果音、レシピ)
enum SoundEffectItem: Identifiable {
    case bundled(SFXItem)
    case kind(SoundEffectKind)
    case recipe(SoundRecipe)

    var id: String {
        switch self {
        case .bundled(let s): return "se." + s.id
        case .kind(let k): return "kind." + k.rawValue
        case .recipe(let r): return "recipe." + r.id
        }
    }

    var name: String {
        switch self {
        case .bundled(let s): return s.name
        case .kind(let k): return k.name
        case .recipe(let r): return String(localized: String.LocalizationValue(r.name))
        }
    }

    /// 音のファイル(合成の音はなければ作る。失敗したら nil)
    func url() -> URL? {
        switch self {
        case .bundled(let s): return SFXLibrary.url(for: s)
        case .kind(let k): return SoundEffectLibrary.url(for: k)
        case .recipe(let r): return SoundEffectLibrary.url(forRecipe: r)
        }
    }

    var recipeID: String? {
        if case .recipe(let r) = self { return r.id }
        return nil
    }
}

/// チップの選択(同梱の効果音の分類。前の合成の効果音では場面か分類)
enum SoundEffectBrowse: Hashable {
    case bundled(SFXCategory)
    case scene(SoundScene)
    case category(SoundEffectCategory)
}

struct EditorSoundEffectsPanel: View {
    let project: EditorProject
    let player: PlayerController
    let history: EditorHistory

    @State private var browse: SoundEffectBrowse = SFXLibrary.available.isEmpty ? .scene(.ui) : .bundled(.transition)
    @State private var query = ""
    @AppStorage("vm.w2.fx.banks") private var banks = Data()
    @State private var selectedBank: UUID?
    @State private var managingBanks = false
    private var activeBank: VM2SoundBank? {
        VM2SoundBank.read(banks).first { $0.id == selectedBank }
    }
    @State private var preview = SoundEffectPreviewPlayer()
    @State private var resultText: String?
    @State private var errorText: String?
    private struct Overflow {
        let clip: NarrationClip
        let name: String
        let choices: [EffectSpot]
        let total: Double
        let version: Int
    }
    @State private var overflow: Overflow?

    /// 同梱の効果音を使うか(アプリに入っていないときは前の合成の効果音)
    private var usesBundled: Bool { !SFXLibrary.available.isEmpty }

    /// 同梱の音がある分類だけ(空のチップは出さない)
    private var bundledCategories: [SFXCategory] {
        SFXCategory.allCases.filter { c in SFXLibrary.available.contains { $0.category == c } }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var items: [SoundEffectItem] {
        if let activeBank { return activeBank.items }
        if usesBundled, !trimmedQuery.isEmpty {
            return SFXLibrary.search(trimmedQuery).map { SoundEffectItem.bundled($0) }
        }
        switch browse {
        case .bundled(let category):
            return SFXLibrary.items(in: category).map { SoundEffectItem.bundled($0) }
        case .scene(let scene):
            // 先にレシピ、そのあと合う内蔵の効果音(同じ音が 2 回出ないように)
            let sceneRecipes: [SoundRecipe] = SoundRecipe.recipes(in: scene)
            // レシピと同じ名前の内蔵効果音は出さない(レシピの方が豊かなステレオ版)。
            // 内蔵の名前は翻訳されるので、元の日本語と翻訳後の両方で比べる
            var recipeNames: Set<String> = []
            for recipe in sceneRecipes {
                recipeNames.insert(recipe.name)
                recipeNames.insert(String(localized: String.LocalizationValue(recipe.name)))
            }
            let recipes: [SoundEffectItem] = sceneRecipes.map { SoundEffectItem.recipe($0) }
            let kinds: [SoundEffectItem] = scene.relatedKinds
                .filter { !recipeNames.contains($0.name) }
                .map { SoundEffectItem.kind($0) }
            return recipes + kinds
        case .category(let category):
            return SoundEffectKind.allCases.filter { $0.category == category }.map { SoundEffectItem.kind($0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VM2SoundBar(data: $banks, selected: $selectedBank)
                .onChange(of: selectedBank) { _, _ in preview.stop(); query = "" }
                .sheet(isPresented: $managingBanks) {
                    VM2SoundManager(data: $banks, selected: $selectedBank)
                }
            if activeBank == nil, usesBundled {
                searchField
            }
            if activeBank == nil {
            // 分類のチップ(多いので横に流す)。名前で探しているあいだは、どのチップも選んでいない表示にする
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if usesBundled {
                        ForEach(bundledCategories) { c in
                            EditorChip(title: c.title, isSelected: trimmedQuery.isEmpty && browse == .bundled(c)) {
                                query = ""
                                browse = .bundled(c)
                            }
                        }
                    } else {
                        ForEach(SoundScene.allCases) { s in
                            EditorChip(title: s.title, isSelected: browse == .scene(s)) {
                                browse = .scene(s)
                            }
                        }
                        Divider()
                            .frame(height: 20)
                        ForEach(SoundEffectCategory.allCases) { c in
                            EditorChip(title: c.title, isSelected: browse == .category(c)) {
                                browse = .category(c)
                            }
                        }
                    }
                }
                .padding(.horizontal, 2)
            }

            }
            ScrollView {
                VStack(spacing: 6) {
                    if let activeBank, activeBank.items.isEmpty { Text("一覧の星から効果音を登録できます。") }
                    ForEach(items) { item in
                        row(item)
                    }
                    if items.isEmpty && !trimmedQuery.isEmpty {
                        Text("合う効果音はありません")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                }
            }

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if let resultText {
                Text(resultText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("▶︎ で試聴、「追加」で再生位置に入れます")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 6)
        .onAppear {
            // 前の合成の効果音を出すときは、まだ作っていない音を先に作っておく(試聴・追加ですぐ鳴るように)。
            // 同梱の音はファイルがあるので作らない
            if !usesBundled {
                Task.detached(priority: .utility) {
                    SoundEffectLibrary.prepareAll()
                }
            }
            prepareScene()
        }
            .confirmationDialog("効果音が動画の終わりを超えます",
            isPresented: Binding(get: { overflow != nil },
                set: { if !$0 { overflow = nil } }),
            titleVisibility: .visible, presenting: overflow
        ) { request in
            if let first = request.choices.first {
                if first.duration == request.clip.duration {
                    Button("終わりに合わせて全部入れる") { insert(request, first) }
                } else {
                    Button("先頭から入る分だけ入れる") { insert(request, first) }
                }
            }
            if request.choices.count == 2 {
                Button("再生位置から入る分だけ入れる") {
                    insert(request, request.choices[1])
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: { request in
            Text("\(request.clip.name)・長さ \(MediaTimeText.precise(request.clip.duration))")
        }
            .onDisappear {
            preview.stop()
            overflow = nil
        }
        .onChange(of: browse) {
            preview.stop()
            prepareScene()
        }
        .onChange(of: trimmedQuery) {
            preview.stop()
        }
    }

    /// 名前で探す欄
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("効果音を探す", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("クリア"))
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 40)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    /// 選んだ場面のレシピをまとめて作っておく
    private func prepareScene() {
        guard case .scene(let scene) = browse else { return }
        Task.detached(priority: .utility) {
            SoundEffectLibrary.prepare(scene: scene)
        }
    }

    private func row(_ item: SoundEffectItem) -> some View {
        let isPlaying = preview.playingID == item.id
        return HStack(spacing: 8) {
            Button {
                togglePreview(item)
            } label: {
                Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill")
                    .font(.system(size: 28))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlaying ? Text("試聴を止める") : Text("試聴"))

            Menu {
                ForEach(VM2SoundBank.read(banks)) { bank in
                    Button {
                        banks = VM2SoundBank.toggled(banks, bank: bank.id, sound: item.id)
                    } label: {
                        Label(bank.name, systemImage: bank.ids.contains(item.id) ? "checkmark" : "plus")
                    }
                }
                Button("セットを管理") { managingBanks = true }
            } label: {
                Image(systemName: VM2SoundBank.read(banks).contains(where: { $0.ids.contains(item.id) }) ? "star.fill" : "star")
                    .frame(width: 32, height: 40)
            }.accessibilityLabel("定番の効果音")
            Text(item.name)
                .font(.subheadline)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                add(item)
            } label: {
                Label("追加", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 48)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func togglePreview(_ item: SoundEffectItem) {
        if preview.playingID == item.id {
            preview.stop()
            return
        }
        // 編集中の再生と重ならないよう止める
        if player.isPlaying { player.pause() }
        if let url = item.url(), preview.play(url: url, id: item.id) {
            errorText = nil
        } else {
            errorText = String(localized: "効果音を再生できませんでした。")
        }
    }

    private func add(_ item: SoundEffectItem) {
        preview.stop()
        guard let url = item.url(),
              let duration = SoundEffectLibrary.duration(of: url) else {
            errorText = String(localized: "効果音を作れませんでした。")
            return
        }
        errorText = nil
        resultText = nil
        let total = CompositionBuilder.playbackDuration(for: project.snapshot())
        let start = max(0, player.currentTime)
        let choices = EffectSpot.choices(at: start, seconds: duration, total: total)
        guard let first = choices.first else {
            errorText = String(localized: "効果音を置ける長さがありません")
            return
        }
        var clip = NarrationClip(url: url, name: String(localized: "効果音: ") + item.name,
            start: start, duration: duration)
        clip.soundRecipeID = item.recipeID
        let request = Overflow(clip: clip, name: item.name, choices: choices,
            total: total, version: project.restoreCount)
        if first.start == start, first.duration == duration {
            insert(request, first)
        } else {
            player.pause()
            overflow = request
        }
    }

    private func insert(_ request: Overflow, _ spot: EffectSpot) {
        guard request.version == project.restoreCount,
        request.total == CompositionBuilder.playbackDuration(for: project.snapshot()),
        !project.narration.contains(where: { $0.id == request.clip.id }) else {
            errorText = String(localized: "作品が変わったため、効果音を追加しませんでした")
            return
        }
        var clip = request.clip
        clip.start = spot.start
        clip.duration = spot.duration
        EditorHaptics.tap()
        history.record(project)
        project.narration.append(clip)
        project.sortNarration()
        resultText = String(localized: "\(MediaTimeText.precise(clip.start)) に「\(request.name)」を追加しました。")
    }
}

// MARK: - 試聴

/// 効果音の試聴(AVAudioPlayer)。鳴っている行の id を出す
@Observable
final class SoundEffectPreviewPlayer {
    private(set) var playingID: String? = nil
    @ObservationIgnored private var audioPlayer: AVAudioPlayer? = nil
    private let proxy = SoundEffectPreviewDelegateProxy()

    init() {
        proxy.owner = self
    }

    /// 内蔵の効果音を鳴らす(鳴らせたら true)
    func play(_ kind: SoundEffectKind) -> Bool {
        guard let url = SoundEffectLibrary.url(for: kind) else { return false }
        return play(url: url, id: SoundEffectItem.kind(kind).id)
    }

    /// ファイルを鳴らす(鳴らせたら true)
    func play(url: URL, id: String) -> Bool {
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return false }
        AudioSessionSetup.ensurePlayback()
        p.delegate = proxy
        p.prepareToPlay()
        guard p.play() else { return false }
        audioPlayer = p
        playingID = id
        return true
    }

    func stop() {
        audioPlayer?.delegate = nil
        audioPlayer?.stop()
        audioPlayer = nil
        playingID = nil
    }

    fileprivate func didFinish(_ player: AVAudioPlayer) {
        guard audioPlayer === player else { return }
        audioPlayer = nil
        playingID = nil
    }
}

/// AVAudioPlayer の delegate を受けて SoundEffectPreviewPlayer に渡す(NSObject でないため)
private final class SoundEffectPreviewDelegateProxy: NSObject, AVAudioPlayerDelegate {
    weak var owner: SoundEffectPreviewPlayer?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        // delegate がどのスレッドで呼ばれるかは決まっていないので、メインスレッドで処理する
        DispatchQueue.main.async { [weak self] in
            self?.owner?.didFinish(player)
        }
    }
}
