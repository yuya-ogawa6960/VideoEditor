import SwiftUI

// =====================================================================
// 型の「いつものオープニング・エンディング」
//   オープニングとエンディングそのものは、保存済みのパーツ(FormatKitStore の オープニング / クロージング)を使う。
//   ここでは「この型ではどのパーツを使うか」を覚えて、型で作った作品に 1 回押すだけで入れる。
//   - 覚える先は端末の中(型のファイルは変えない)。パーツを消したら「なし」に戻る
//   - 入れるのは押したときだけ。おまかせ編集が勝手に足すことはしない(長さの約束がある案件で困るため)
//   - すでに先頭・末尾に同じパーツがあるときは二重に入れない
// =====================================================================

struct VideoPatternBookends: Codable, Equatable {
    var opening: UUID? = nil
    var closing: UUID? = nil

    var isEmpty: Bool { opening == nil && closing == nil }

    private static func key(_ id: UUID) -> String { "vm.pattern.bookends.v1." + id.uuidString }

    static func read(_ id: UUID, defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key(id)),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    func save(_ id: UUID, defaults: UserDefaults = .standard) {
        if isEmpty {
            defaults.removeObject(forKey: Self.key(id))
        } else if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key(id))
        }
    }

    /// 消されたパーツを外す
    func cleaned(existing: Set<UUID>) -> Self {
        Self(opening: opening.flatMap { existing.contains($0) ? $0 : nil },
             closing: closing.flatMap { existing.contains($0) ? $0 : nil })
    }

    struct Need: Equatable {
        var opening: Bool
        var closing: Bool
        var any: Bool { opening || closing }
    }

    /// まだ入っていないものだけ入れる。クリップが 1 つも無い作品には入れない。
    /// パーツで入れたクリップはパーツの名前が付くので、先頭・末尾のクリップの名前で見分ける
    static func need(clipNames: [String], openingName: String?, closingName: String?) -> Need {
        guard !clipNames.isEmpty else { return Need(opening: false, closing: false) }
        return Need(opening: openingName.map { clipNames.first != $0 } ?? false,
                    closing: closingName.map { clipNames.last != $0 } ?? false)
    }
}

/// おまかせ編集の「できあがり」に出すカード(型で作った作品のときだけ)
struct VideoPatternBookendsRow: View {
    let project: EditorProject
    let history: EditorHistory

    @State private var choice = VideoPatternBookends()
    @State private var loadedFor: UUID?
    @State private var note = ""

    private var store: FormatKitStore { FormatKitStore.shared }

    private var pattern: VideoPattern? {
        guard let id = project.autoEditReport?.recipe?.patternID else { return nil }
        return VideoPatternStore.shared.item(id: id)
    }

    var body: some View {
        let openings = store.blocks(of: .opening)
        let closings = store.blocks(of: .closing)
        if let pattern, pattern.captionOnly != true, !(openings.isEmpty && closings.isEmpty) {
            let opening = choice.opening.flatMap { store.block(id: $0) }
            let closing = choice.closing.flatMap { store.block(id: $0) }
            let need = VideoPatternBookends.need(clipNames: project.clips.map(\.name),
                                                 openingName: opening.flatMap(Self.clipName),
                                                 closingName: closing.flatMap(Self.clipName))
            VStack(alignment: .leading, spacing: 10) {
                Text("いつものオープニング・エンディング")
                    .font(VM.Font.heading)
                Text("「\(pattern.name)」で使うパーツを選んでおくと、次からも同じものをすぐ入れられます。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !openings.isEmpty {
                    picker(String(localized: "オープニング"), blocks: openings, selection: binding(\.opening, pattern: pattern.id))
                }
                if !closings.isEmpty {
                    picker(String(localized: "エンディング"), blocks: closings, selection: binding(\.closing, pattern: pattern.id))
                }
                if need.any {
                    Button {
                        insert(opening: need.opening ? opening : nil, closing: need.closing ? closing : nil)
                    } label: {
                        Label("この作品に入れる", systemImage: "rectangle.stack.badge.plus")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
                if !note.isEmpty {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(VM.skin == .standard ? Color(white: 0.12) : VM.Palette.surface, in: RoundedRectangle(cornerRadius: 14))
            .onAppear { load(pattern.id) }
            .onChange(of: pattern.id) { _, id in load(id) }
        }
    }

    /// クリップを入れるパーツだけ、名前で見分けられる(文字だけ重ねるパーツは見分けられないので毎回入れられる)
    private static func clipName(_ block: FormatBlock) -> String? {
        block.mediaURL != nil || block.backgroundColorHex != nil ? block.name : nil
    }

    private func load(_ id: UUID) {
        guard loadedFor != id else { return }
        loadedFor = id
        let saved = VideoPatternBookends.read(id)
        let cleaned = saved.cleaned(existing: Set(store.blocks.map(\.id)))
        if cleaned != saved { cleaned.save(id) }
        choice = cleaned
        note = ""
    }

    private func binding(_ path: WritableKeyPath<VideoPatternBookends, UUID?>, pattern: UUID) -> Binding<UUID?> {
        Binding(get: { choice[keyPath: path] }, set: { value in
            choice[keyPath: path] = value
            choice.save(pattern)
            note = ""
        })
    }

    private func picker(_ title: String, blocks: [FormatBlock], selection: Binding<UUID?>) -> some View {
        Picker(title, selection: selection) {
            Text("なし").tag(UUID?.none)
            ForEach(blocks) { block in
                Text(block.name).tag(UUID?.some(block.id))
            }
        }
        .pickerStyle(.menu)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private func insert(opening: FormatBlock?, closing: FormatBlock?) {
        guard opening != nil || closing != nil, !project.clips.isEmpty else { return }
        history.record(project)
        let before = project.layoutDuration
        // 先にエンディングを末尾へ。あとからオープニングを先頭に入れると、全体が後ろへずれる
        if let closing { store.insert(closing, into: project, at: project.layoutDuration) }
        if let opening { store.insert(opening, into: project, at: 0) }
        let added = max(0, project.layoutDuration - before)
        note = String(localized: "入れました。全体が \(Int(added.rounded())) 秒長くなりました。")
        Analytics.shared.track("style_bookends_insert")
    }
}
