import SwiftUI

// =====================================================================
// 企業ごとの設定: 案件の約束(長さ・必ず入れる言葉・使わない言葉・PR の表示など)を
// 企業の名前を付けて端末に保存し、次の案件でそのまま使う。
//   - 保存するのは「毎回同じ約束」だけ。その作品だけの記録(修正依頼の履歴、目で確認するメモ)は入れない
//   - 同じ名前で保存すると上書きする(同じ企業が 2 つ並ばない)
//   - 端末の中だけに置く。サーバーには送らない
// =====================================================================

struct ClientPreset: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var minSeconds: Double? = nil
    var maxSeconds: Double? = nil
    var mustSay: [String] = []
    var delivery: [String: SponsorBrief.Delivery]? = nil
    var avoid: [String] = []
    var needsPRLabel = true
    var minMentions: [String: Int]? = nil
    var openingPR: Double? = nil
    var savedAt = Date(timeIntervalSince1970: 0)

    init(name: String, brief: SponsorBrief, now: Date = Date()) {
        self.name = ClientPresets.cleanName(name)
        minSeconds = brief.minSeconds
        maxSeconds = brief.maxSeconds
        mustSay = brief.mustSay
        // 消した言葉の設定は持ち越さない
        let modes = (brief.delivery ?? [:]).filter { brief.mustSay.contains($0.key) && $0.value != .either }
        delivery = modes.isEmpty ? nil : modes
        avoid = brief.avoid
        needsPRLabel = brief.needsPRLabel
        let counts = (brief.minMentions ?? [:]).filter { $0.value > 1 }
        minMentions = counts.isEmpty ? nil : counts
        openingPR = brief.openingPR
        savedAt = now
    }

    /// 作品の約束に入れる。その作品だけの記録(修正の履歴など)は残す
    func applied(to brief: SponsorBrief?) -> SponsorBrief {
        var b = brief ?? SponsorBrief()
        b.name = name
        b.minSeconds = minSeconds
        b.maxSeconds = maxSeconds
        b.mustSay = mustSay
        b.delivery = delivery
        b.avoid = avoid
        b.needsPRLabel = needsPRLabel
        b.minMentions = minMentions
        b.openingPR = openingPR
        return b
    }

    /// いまの約束が、この設定と同じ中身か(名前は比べない)
    func matches(_ brief: SponsorBrief?) -> Bool {
        guard let brief else { return false }
        var mine = self
        var other = ClientPreset(name: name, brief: brief, now: savedAt)
        mine.id = other.id
        other.name = mine.name
        return mine == other
    }

    var summary: String {
        var parts: [String] = []
        switch (minSeconds, maxSeconds) {
            case let (min?, max?): parts.append(String(localized: "\(Int(min))〜\(Int(max))秒"))
            case let (min?, nil): parts.append(String(localized: "\(Int(min))秒以上"))
            case let (nil, max?): parts.append(String(localized: "\(Int(max))秒以内"))
            default: break
        }
        if !mustSay.isEmpty { parts.append(String(localized: "入れる言葉 \(mustSay.count)")) }
        if !avoid.isEmpty { parts.append(String(localized: "使わない言葉 \(avoid.count)")) }
        if needsPRLabel { parts.append(String(localized: "PR の表示あり")) }
        return parts.joined(separator: " ・ ")
    }
}

enum ClientPresets {
    static let limit = 30

    static var file: URL {
        URL.applicationSupportDirectory.appendingPathComponent("ClientPresets.json")
    }

    static func cleanName(_ name: String) -> String {
        String(name.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
    }

    /// 同じ企業とみなす名前(大文字小文字・全角半角のちがいは同じ)
    static func key(_ name: String) -> String {
        cleanName(name).precomposedStringWithCompatibilityMapping.lowercased()
    }

    /// 保存する値があるか(何も書いていない約束は保存しない)
    static func canSave(_ brief: SponsorBrief?) -> Bool {
        guard let b = brief else { return false }
        return b.minSeconds != nil || b.maxSeconds != nil || !b.mustSay.isEmpty || !b.avoid.isEmpty ||
            b.openingPR != nil || b.minMentions?.isEmpty == false
    }

    /// これ以上は新しい名前で保存できないか(同じ名前の上書きはできる)。古い設定を黙って消さないため
    static func isFull(_ list: [ClientPreset], name: String) -> Bool {
        list.count >= limit && !list.contains { key($0.name) == key(name) }
    }

    /// 保存した後の一覧。同じ名前は上書き(元の id を保つ)、新しい順。いっぱいのときの新しい名前は入れない
    static func saved(_ list: [ClientPreset], adding preset: ClientPreset) -> [ClientPreset] {
        guard !preset.name.isEmpty, !isFull(list, name: preset.name) else { return list }
        var item = preset
        if let old = list.first(where: { key($0.name) == key(preset.name) }) { item.id = old.id }
        let rest = list.filter { key($0.name) != key(preset.name) }
        return Array(([item] + rest).prefix(limit))
    }

    /// まだ 1 つも保存していないときは空。ファイルはあるのに読めないときは nil
    /// (読めなかった一覧を、空の一覧で上書きしないため)
    static func read(from file: URL = ClientPresets.file) -> [ClientPreset]? {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        guard let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode([ClientPreset].self, from: data) else { return nil }
        return Array(list.filter { !$0.name.isEmpty }.prefix(limit))
    }

    @discardableResult
    static func write(_ list: [ClientPreset], to file: URL = ClientPresets.file) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(list).write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

/// 「お仕事モード」に出す 2 行(保存する・保存した設定を使う)
struct ClientPresetRows: View {
    let project: EditorProject
    let history: EditorHistory?
    let synced: (SponsorBrief) -> Void

    @State private var presets: [ClientPreset] = []
    @State private var loaded = false
    /// 保存した一覧を読めなかった(このときは保存も削除もしない)
    @State private var unreadable = false
    @State private var asking = false
    @State private var name = ""
    @State private var listOpen = false
    @State private var note = ""
    @State private var replacing: ClientPreset?

    var body: some View {
        Group {
            if ClientPresets.canSave(project.sponsorBrief), !unreadable {
                Button("この約束を企業の設定として保存") {
                    name = project.sponsorBrief?.name ?? ""
                    asking = true
                }
                .alert("企業の名前", isPresented: $asking) {
                    TextField("例: ○○株式会社", text: $name)
                    Button("保存") { save() }
                        .disabled(ClientPresets.cleanName(name).isEmpty)
                    Button("キャンセル", role: .cancel) {}
                } message: {
                    Text("同じ名前で保存すると上書きします。保存した設定は次の案件でそのまま使えます。")
                }
            }
            if !presets.isEmpty {
                Button("保存した企業の設定を使う") { listOpen = true }
                    .sheet(isPresented: $listOpen) { list }
            }
            if !note.isEmpty { Text(note).font(.footnote) }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let list = ClientPresets.read() { presets = list } else { unreadable = true }
        }
    }

    private var list: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(presets) { preset in
                        Button {
                            if project.sponsorBrief == nil || !ClientPresets.canSave(project.sponsorBrief) || preset.matches(project.sponsorBrief) {
                                apply(preset)
                            } else {
                                replacing = preset
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name).font(.subheadline.weight(.semibold))
                                if !preset.summary.isEmpty {
                                    Text(preset.summary).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .swipeActions {
                            Button("削除", role: .destructive) {
                                // 保存できたときだけ画面から消す(失敗したのに消えたように見せない)
                                let next = presets.filter { $0.id != preset.id }
                                if ClientPresets.write(next) { presets = next }
                            }
                        }
                    }
                } footer: {
                    Text("押すと、この作品の約束に入れます。横にスワイプすると削除できます。")
                }
            }
            .vmListBackground()
            .navigationTitle("企業の設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { listOpen = false }
                }
            }
            .confirmationDialog("いまの約束を置き換えますか?", isPresented: Binding(
                get: { replacing != nil }, set: { if !$0 { replacing = nil } }), titleVisibility: .visible) {
                Button("置き換える") {
                    if let preset = replacing { apply(preset) }
                    replacing = nil
                }
                Button("キャンセル", role: .cancel) { replacing = nil }
            } message: {
                Text("長さ・入れる言葉・使わない言葉などが、保存した設定に変わります。修正依頼の記録は残ります。")
            }
        }
        .vmScheme()
    }

    private func save() {
        guard let brief = project.sponsorBrief else { return }
        let preset = ClientPreset(name: name, brief: brief)
        guard !preset.name.isEmpty else { return }
        guard !ClientPresets.isFull(presets, name: preset.name) else {
            note = String(localized: "保存できるのは \(ClientPresets.limit) 件までです。使わない設定を削除してから保存してください。")
            return
        }
        let next = ClientPresets.saved(presets, adding: preset)
        guard ClientPresets.write(next) else {
            note = String(localized: "保存できませんでした。空き容量を確認してください。")
            return
        }
        presets = next
        if brief.name.isEmpty {
            var b = brief
            b.name = preset.name
            project.sponsorBrief = b
        }
        note = String(localized: "「\(preset.name)」を保存しました。")
        Analytics.shared.track("client_preset_save")
    }

    private func apply(_ preset: ClientPreset) {
        history?.record(project)
        let brief = preset.applied(to: project.sponsorBrief)
        project.sponsorBrief = brief
        synced(brief)
        note = String(localized: "「\(preset.name)」の設定を入れました。")
        Analytics.shared.track("client_preset_apply")
        listOpen = false
    }
}
