import SwiftUI

// =====================================================================
// 案件チェックの画面: 約束を書いておく所と、確かめた結果(SponsorCheck.swift)。
// おまかせ編集の画面・結果の画面・書き出しの画面から開く。書いた約束は作品と一緒に保存される。
// =====================================================================

/// 「案件チェック」の 1 行(結果のまとめ)
struct SponsorSummaryRow: View {
    let project: EditorProject
    /// 書き出しの一覧では、行の矢印がもう付くので出さない
    var showsChevron = true

    var body: some View {
        let items = project.sponsorBrief.map { SponsorCheck.run($0, snapshot: project.snapshot()) } ?? []
        let failed = items.filter { $0.status == .fail }.count
        let unknown = items.filter { $0.status == .unknown }.count
        HStack(spacing: 12) {
            Image(systemName: failed > 0 ? "exclamationmark.triangle.fill" : (unknown > 0 || items.isEmpty ? "checklist" : "checkmark.seal.fill"))
                .foregroundStyle(failed > 0 ? VM.Palette.warning : (unknown > 0 || items.isEmpty ? VM.Palette.accent : VM.Palette.success))
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text("案件チェック")
                    .font(VM.Font.label(.subheadline))
                    .foregroundStyle(VM.Palette.ink)
                Text(summary(total: items.count, failed: failed, unknown: unknown))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 4)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func summary(total: Int, failed: Int, unknown: Int) -> String {
        if project.sponsorBrief == nil { return String(localized: "企業から頼まれた動画なら、約束を書いておくと書き出す前に確かめられます") }
        if total == 0 { return String(localized: "約束をまだ書いていません") }
        if failed > 0 { return String(localized: "\(failed) 件、約束と違う所があります") }
        if unknown > 0 { return String(localized: "\(unknown) 件、確かめられない約束があります") }
        return String(localized: "書いた約束はすべて確かめました")
    }
}

struct SponsorCheckView: View {
    @Bindable var project: EditorProject
    /// 「元に戻す」に入れる(無ければ入れない)
    var history: EditorHistory? = nil
    /// 見つかった所へ移る(呼んだ画面を閉じて、その時刻に合わせる)。無ければ押せない
    var onJump: ((Double) -> Void)? = nil
    /// 書き出し画面のように、もう画面の中にいるとき(「完了」と題の枠を付けない)
    var isEmbedded = false
    var deliveryProjectID: UUID? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var mustText = ""
    @State private var avoidText = ""
    @State private var minText = ""
    @State private var maxText = ""
    @State private var loaded = false
    @State private var confirmStop = false

    var body: some View {
        if isEmbedded {
            form
        } else {
            NavigationStack {
                form
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完了") { dismiss() }
                        }
                    }
            }
            .vmScheme()
        }
    }

    private var form: some View {
        VMForm {
            JobPasteSection(project:project,history:history,onJump:onJump) { b in
                mustText = b.mustSay.joined(separator:"\n")
                avoidText = b.avoid.joined(separator:"\n")
                minText = b.minSeconds.map { String(Int($0)) } ?? ""
                maxText = b.maxSeconds.map { String(Int($0)) } ?? ""
            }
            if let brief = project.sponsorBrief {
                resultSection(SponsorCheck.run(brief, snapshot: project.snapshot()))
                if let id = deliveryProjectID {
                    NavigationLink("保存した初稿・修正版") {
                        JobArchiveView(id:id)
                    }
                }
            }
            Section {
                TextField("企業・商品の名前(メモ)", text: briefBinding(\.name))
                HStack {
                    Text("長さ")
                        .fixedSize()
                    Spacer(minLength: 0)
                    TextField("なし", text: $minText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(minWidth: 40, maxWidth: 56)
                        .layoutPriority(1)
                    Text("〜")
                        .fixedSize()
                    TextField("なし", text: $maxText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(minWidth: 40, maxWidth: 56)
                        .layoutPriority(1)
                    Text(String(localized: "秒(単位)", defaultValue: "秒"))
                        .fixedSize()
                }
                Toggle("PR の表示がいる", isOn: briefBinding(\.needsPRLabel))
            } header: {
                Text("約束")
            }
            Section {
                TextField("例: 新発売、公式サイト", text: $mustText, axis: .vertical)
                    .lineLimit(2...6)
                ForEach(project.sponsorBrief?.mustSay ?? [], id: \.self) { word in
                    Picker(word, selection: Binding<SponsorBrief.Delivery>(
                            get: { project.sponsorBrief?.mode(word) ?? .either },
                            set: { mode in
                                change { b in
                                    var modes = b.delivery ?? [:]
                                    modes[word] = mode
                                    b.delivery = modes
                                }
                            }
                        )) {
                        ForEach(SponsorBrief.Delivery.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                }
            } header: {
                Text("必ず入れる言葉")
            } footer: {
                Text("1 行に 1 つ(「、」でも区切れます)。おまかせ編集では、字幕にこの言葉がある所を必ず残します。")
            }
            Section {
                TextField("例: 絶対、世界一", text: $avoidText, axis: .vertical)
                    .lineLimit(2...6)
            } header: {
                Text("使わない言葉")
            }
            if project.sponsorBrief != nil {
                Section {
                    Button("案件チェックをやめる", role: .destructive) {
                        confirmStop = true
                    }
                } footer: {
                    Text("字幕と画面の文字から確かめます。法律や投稿先の決まりを満たすことを保証するものではありません。投稿するときは、投稿先の「タイアップ投稿」などの設定も確かめてください。")
                }
            }
        }
        .navigationTitle("案件チェック")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .confirmationDialog("案件チェックをやめますか?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("やめる", role: .destructive) {
                mustText = ""
                avoidText = ""
                minText = ""
                maxText = ""
                project.sponsorBrief = nil
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("書いた約束と修正依頼の記録がこのプロジェクトから消えます。")
        }
        .onAppear(perform: load)
        .onDisappear { history?.discardLastIfUnchanged(project) }
            .onChange(of: mustText) { _, text in
            change { brief in
                let words = SponsorBrief.words(from: text)
                brief.mustSay = words
                brief.delivery = brief.delivery?.filter { words.contains($0.key) }
            }
        }
        .onChange(of: avoidText) { _, text in change { $0.avoid = SponsorBrief.words(from: text) } }
        .onChange(of: minText) { _, text in change { $0.minSeconds = Self.seconds(text) } }
        .onChange(of: maxText) { _, text in change { $0.maxSeconds = Self.seconds(text) } }
    }

    private func resultSection(_ items: [SponsorCheckItem]) -> some View {
        Section {
            if items.isEmpty {
                Text("下に約束を書くと、ここで確かめます")
                    .foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                row(item)
            }
        } header: {
            Text("確かめた結果")
        }
    }

    @ViewBuilder
    private func row(_ item: SponsorCheckItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.status == .pass ? "checkmark.circle.fill"
                                                   : (item.status == .fail ? "xmark.circle.fill" : "questionmark.circle.fill"))
                .foregroundStyle(item.status == .pass ? VM.Palette.success : (item.status == .fail ? VM.Palette.danger : VM.Palette.warning))
                .accessibilityLabel(item.status == .pass ? Text("できています")
                                                         : (item.status == .fail ? Text("約束と違います") : Text("確かめられません")))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(VM.Font.label(.subheadline))
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if item.kind == .label, item.status == .fail {
                Button("PR を入れる") { addLabel() }
                    .font(VM.Font.label(.caption))
                    .buttonStyle(.bordered)
            } else if let time = item.time, let onJump {
                Button("見る") { onJump(time) }
                    .font(VM.Font.label(.caption))
                    .buttonStyle(.bordered)
            }
        }
    }

    private func addLabel() {
        EditorHaptics.success()
        project.textClips.append(SponsorCheck.prLabel(duration: CompositionBuilder.playbackDuration(for: project.snapshot())))
        project.sortTextClips()
    }

    // MARK: 約束の読み書き

    private func load() {
        guard !loaded else { return }
        // 開く前の状態を「元に戻す」に入れておく(何も変えずに閉じたら外す)
        history?.record(project)
        let brief = project.sponsorBrief
        mustText = (brief?.mustSay ?? []).joined(separator: "\n")
        avoidText = (brief?.avoid ?? []).joined(separator: "\n")
        minText = brief?.minSeconds.map { String(Int($0)) } ?? ""
        maxText = brief?.maxSeconds.map { String(Int($0)) } ?? ""
        loaded = true
    }

    private func change(_ body: (inout SponsorBrief) -> Void) {
        guard loaded else { return }
        let before = project.sponsorBrief
        var brief = before ?? SponsorBrief()
        body(&brief)
        // 何も書いていないのに案件にしない(欄を消しただけ・「やめる」のあと)
        if before == nil, brief == SponsorBrief() { return }
        if brief != before { project.sponsorBrief = brief }
    }

    private func briefBinding<T>(_ path: WritableKeyPath<SponsorBrief, T>) -> Binding<T> {
        Binding(get: { (project.sponsorBrief ?? SponsorBrief())[keyPath: path] },
                set: { value in change { $0[keyPath: path] = value } })
    }

    private static func seconds(_ text: String) -> Double? {
        let digits = text.precomposedStringWithCompatibilityMapping.filter(\.isNumber)
        guard let value = Double(digits), value > 0 else { return nil }
        return min(value, 36_000)
    }
}
