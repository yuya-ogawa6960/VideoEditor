import AVKit
import SwiftUI

// =====================================================================
// おまかせ編集の「編集の提案」のカード(中身は EditProposal。会話の「こう作ります」の上に出す)
//   指示文(書き換えられる) → おすすめの設定(1 回押すとまとめて入る) → 残す場面の候補(押すと見られる)
//   どれも選ばなくても作れる。出しただけでは設定も場面も変えない
// =====================================================================

struct EditProposalCard: View {
    typealias Moment = AutoEditTalk.Proposal.Moment

    /// 話した言葉から候補を探す係の様子
    enum Voice: Equatable {
        /// 探せない(字幕がある・声の入った素材が無い)
        case hidden
        /// 押すと探す(前に探しきれなかったときは、そのわけ)
        case offered(String?)
        case searching
        /// 探し終えて、伝えることがある
        case finished(String)
    }

    let plan: AutoEditTalk.Proposal
    let clips: [Clip]
    /// もう「必ず残す」になっている所
    let locked: [AutoEditShotHint]
    @Binding var text: String
    @Binding var choices: [String: ProposalChoice]
    @Binding var settings: AutoEditSettings
    /// 素材の長さ(作品の秒)
    let duration: Double
    let allowsMusic: Bool
    let voice: Voice
    /// AI に渡す文(場面の番号は除いたもの)
    let orderPreview: String
    let onLength: (Double) -> Void
    let onVoice: () -> Void
    let onCancelVoice: () -> Void
    /// 場面を見る前に、うしろのプレビューを止める
    let onPreview: () -> Void
    /// 「この設定にする」を押す前の設定(戻すため。ほかの画面を開いても残るように、呼ぶ側で持つ)
    @Binding var before: AutoEditSettings?

    @State private var preview: Moment?

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.l) {
            instruction
            if !advice.isEmpty || adviceLength != nil {
                Divider().overlay(VM.Palette.hairline)
                recommended
            }
            if !plan.moments.isEmpty || voice != .hidden {
                Divider().overlay(VM.Palette.hairline)
                scenes
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .vmCard()
        .sheet(item: $preview) { row in
            if let clip = clips.first(where: { $0.id == row.hint.clipID }) {
                ProposalScenePreview(clip: clip, hint: row.hint)
            }
        }
    }

    private var advice: [AutoEditTalk.Proposal.Advice] { plan.advice(allowsMusic: allowsMusic) }

    private var adviceLength: Double? {
        plan.seconds.map(Double.init).flatMap { $0 <= duration ? $0 : nil }
    }

    // MARK: 指示文

    private var instruction: some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            heading(String(localized: "編集の提案"), icon: "wand.and.stars")
            TextField("例: 食べる場面は最後まで残す", text: $text, axis: .vertical)
                .lineLimit(2...12)
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.textPrimary)
                .padding(VM.Space.m)
                .background(VM.Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous).strokeBorder(VM.Palette.hairline))
                .accessibilityLabel(Text("編集の提案"))
                .onChange(of: text) { _, value in
                    if value.count > AutoEditTalk.Proposal.maxCharacters {
                        text = String(value.prefix(AutoEditTalk.Proposal.maxCharacters))
                    }
                }
            caption(String(localized: "この文を AI に渡します。自由に書き換えられます。"))
            if text != plan.summary {
                Button("提案の文に戻す") { text = plan.summary }
                    .font(VM.Font.caption.weight(.semibold))
                    .buttonStyle(.bordered)
            }
            DisclosureGroup {
                Text(orderPreview)
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.top, VM.Space.xs)
            } label: {
                Text("AI に渡す文をすべて見る")
                    .font(VM.Font.caption.weight(.semibold))
                    .foregroundStyle(VM.Palette.textSecondary)
            }
        }
    }

    // MARK: おすすめの設定

    private var recommended: some View {
        VStack(alignment: .leading, spacing: VM.Space.m) {
            heading(String(localized: "おすすめの設定"), icon: "slider.horizontal.3")
            if !advice.isEmpty {
                TranscriptFlowLayout(spacingX: VM.Space.s, spacingY: VM.Space.s) {
                    ForEach(advice) { chip($0) }
                }
                if !advice.allSatisfy({ $0.isApplied(settings) }) {
                    Button {
                        EditorHaptics.tap()
                        // 1 つだけ自分で変えてから押し直したときも、はじめの設定まで戻せるようにする
                        var old = settings
                        if let before {
                            for item in advice where item.isApplied(settings) { item.restore(from: before, in: &old) }
                        }
                        before = old
                        for item in advice { item.apply(to: &settings) }
                    } label: {
                        Text("この設定にする")
                    }
                    .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
                } else if let old = before {
                    Button("設定を元に戻す") {
                        for item in advice { item.restore(from: old, in: &settings) }
                        before = nil
                    }
                    .font(VM.Font.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                }
            }
            if let adviceLength { length(adviceLength) }
        }
    }

    private func chip(_ item: AutoEditTalk.Proposal.Advice) -> some View {
        let applied = item.isApplied(settings)
        return HStack(spacing: VM.Space.xs) {
            Image(systemName: applied ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(applied ? VM.Palette.accent : VM.Palette.textSecondary)
                .accessibilityHidden(true)
            Text(item.label)
                .foregroundStyle(VM.Palette.textPrimary)
        }
        .font(VM.Font.caption.weight(.semibold))
        .padding(.horizontal, VM.Space.m)
        .padding(.vertical, VM.Space.s)
        .background(applied ? VM.Palette.accentSoft : VM.Palette.surfaceRaised, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(applied ? .isSelected : [])
    }

    private func length(_ seconds: Double) -> some View {
        VStack(alignment: .leading, spacing: VM.Space.xs) {
            // 1 行に入らなければ、ボタンを下に置く(前はボタンの文字が 3 行に折れていた)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VM.Space.m) {
                    lengthText(seconds)
                    Spacer(minLength: 0)
                    lengthButton(seconds)
                }
                VStack(alignment: .leading, spacing: VM.Space.s) {
                    lengthText(seconds)
                    lengthButton(seconds)
                }
            }
            if settings.automaticLength {
                caption(String(localized: "選ばなければ、AI が中身を見て決めます。"))
            }
        }
    }

    private func lengthText(_ seconds: Double) -> some View {
        Text("長さの目安は \(AutoEditOrder.durationText(seconds))")
            .font(VM.Font.body)
            .foregroundStyle(VM.Palette.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func lengthButton(_ seconds: Double) -> some View {
        if !settings.automaticLength && settings.targetDuration == seconds {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(VM.Palette.accent)
                .accessibilityLabel(Text("選択中"))
        } else {
            Button("この長さにする") { onLength(seconds) }
                .font(VM.Font.caption.weight(.semibold))
                .buttonStyle(.bordered)
        }
    }

    // MARK: 残す場面の候補

    private var scenes: some View {
        VStack(alignment: .leading, spacing: VM.Space.m) {
            heading(String(localized: "残す場面の候補"), icon: "film")
            if !plan.moments.isEmpty {
                caption(String(localized: "画像を押すと、その場面を見られます。「残す」は必ず残します。「短く」「外す」は AI に希望として伝えます。"))
                ForEach(plan.moments) { moment($0) }
            }
            switch voice {
            case .hidden:
                EmptyView()
            case .offered(let note):
                Button(action: onVoice) {
                    Label("話した言葉からも探す", systemImage: "waveform.badge.magnifyingglass")
                }
                .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
                caption(note ?? String(localized: "iPhone の中だけで声を文字にします。ポイントは使いません。初めてのときは、必要なデータをダウンロードします。"))
            case .searching:
                HStack(spacing: VM.Space.s) {
                    ProgressView().controlSize(.small)
                    caption(String(localized: "話した言葉からも探しています(iPhone の中だけ・無料)。待たずに作れます。"))
                    Spacer(minLength: 0)
                    Button("中止", action: onCancelVoice)
                        .font(VM.Font.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                }
            case .finished(let note):
                caption(note)
            }
        }
    }

    private func moment(_ row: Moment) -> some View {
        let clip = clips.first { $0.id == row.hint.clipID }
        let range = SponsorCheck.clock(row.hint.start) + " – " + SponsorCheck.clock(row.hint.end)
        let isStill = clip?.isStill != false
        return VStack(alignment: .leading, spacing: VM.Space.s) {
            HStack(alignment: .top, spacing: VM.Space.m) {
                Button {
                    onPreview()
                    preview = row
                } label: {
                    SceneThumbnail(clip: clip, time: (row.hint.start + row.hint.end) / 2)
                        .frame(width: 84, height: 84)
                        .overlay {
                            if !isStill {
                                Image(systemName: "play.circle.fill")
                                    .font(VM.Font.title)
                                    .foregroundStyle(VM.Palette.textPrimary, VM.Palette.preview.opacity(0.6))
                                    .vmOnVideo()
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: VM.Radius.button, style: .continuous).strokeBorder(VM.Palette.hairline))
                }
                .buttonStyle(.plain)
                .disabled(isStill)
                .accessibilityLabel(Text("場面を見る \(range)"))
                VStack(alignment: .leading, spacing: VM.Space.xs) {
                    Text(verbatim: range)
                        .font(VM.Font.time)
                        .foregroundStyle(VM.Palette.textPrimary)
                    if clips.count > 1, let clip {
                        Text(verbatim: "\(row.clipIndex + 1). \(clip.name)")
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.textSecondary)
                            .lineLimit(1)
                    }
                    if row.quote.isEmpty {
                        caption(String(localized: "写っているものから選びました"))
                    } else {
                        Text("「\(row.quote)」")
                            .font(VM.Font.body)
                            .foregroundStyle(VM.Palette.textPrimary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if row.shorten {
                        Text("短くする候補")
                            .font(VM.Font.caption.weight(.semibold))
                            .foregroundStyle(VM.Palette.robot)
                    }
                }
                Spacer(minLength: 0)
            }
            if EditKeeps.intersection([row.hint], locked).isEmpty {
                Picker("この場面", selection: Binding(
                    get: { choices[row.id] ?? .automatic },
                    set: { choices[row.id] = $0 }
                )) {
                    ForEach(ProposalChoice.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } else {
                Label("必ず残す場面に入っています", systemImage: "pin.fill")
                    .font(VM.Font.caption.weight(.semibold))
                    .foregroundStyle(VM.Palette.accent)
            }
        }
    }

    // MARK: 部品

    private func heading(_ title: String, icon: String) -> some View {
        Label {
            Text(title).foregroundStyle(VM.Palette.textPrimary)
        } icon: {
            Image(systemName: icon).foregroundStyle(VM.Palette.robot)
        }
        .font(VM.Font.heading)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(VM.Font.caption)
            .foregroundStyle(VM.Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 候補の場面だけを、元の素材で見る
private struct ProposalScenePreview: View {
    let clip: Clip
    let hint: AutoEditShotHint
    @Environment(\.dismiss) private var dismiss
    @State private var player = AVPlayer()

    var body: some View {
        VStack(spacing: VM.Space.m) {
            VideoPlayer(player: player)
                .clipShape(RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
            Text("編集する前の映像です")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
            HStack(spacing: VM.Space.m) {
                Button("もう一度見る", action: play)
                    .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
                Button("閉じる") { dismiss() }
                    .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            }
        }
        .padding(VM.Space.l)
        .vmScreenBackground()
        .presentationDetents([.medium, .large])
        .vmScheme()
        .onAppear {
            let item = AVPlayerItem(url: clip.url)
            item.forwardPlaybackEndTime = CMTime(seconds: hint.end, preferredTimescale: 600)
            player.isMuted = clip.isMuted || clip.audio.volume <= 0.01
            player.replaceCurrentItem(with: item)
            play()
        }
        .onDisappear {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }

    private func play() {
        // 言葉を聞いて選ぶので、マナーモードでも音を出す(できあがりのプレビューと同じ)
        AudioSessionSetup.ensurePlayback()
        player.seek(to: CMTime(seconds: hint.start, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }
}
