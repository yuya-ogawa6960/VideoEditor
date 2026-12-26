import SwiftUI

// =====================================================================
// おまかせ編集が切るか迷って残した所(AutoEditReport.Doubt)を、できあがりの画面で選んでもらうカード。
//   - 言葉を思い出している間は、間のびにもなるし、おもしろい所にもなる。どちらかは見る人にしか決められない
//   - 「聞く」で前後 1.5 秒を付けて流し、「外す」か「そのまま」を選ぶ。外した所は「カットした場面」から戻せる
//   - いつも同じ答えの人は、次から聞かないようにできる(DoubtTaste。この iPhone の中だけで覚える)
// =====================================================================

/// 切るか迷った所を、次からどうするか
enum DoubtTaste: String, CaseIterable, Identifiable {
    case ask, remove, keep

    static let key = "vm.autoEdit.doubtTaste"
    static var current: DoubtTaste {
        UserDefaults.standard.string(forKey: key).flatMap { DoubtTaste(rawValue: $0) } ?? .ask
    }

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ask: return String(localized: "毎回聞く")
        case .remove: return String(localized: "聞かずに外す")
        case .keep: return String(localized: "聞かずに残す")
        }
    }
}

/// 好みを選ぶメニュー
struct DoubtTasteMenu: View {
    @AppStorage(DoubtTaste.key) private var taste = DoubtTaste.ask

    var body: some View {
        Menu {
            Picker("切るか迷った所", selection: $taste) {
                ForEach(DoubtTaste.allCases) { Text($0.label).tag($0) }
            }
        } label: {
            HStack(spacing: VM.Space.xs) {
                Text(taste.label)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
            }
            .font(VM.Font.caption.weight(.semibold))
            .foregroundStyle(VM.Palette.accent)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("切るか迷った所"))
        .accessibilityValue(Text(taste.label))
    }
}

/// 作る前の「自動でやること」に、ほかの項目と並べる形
struct DoubtTasteTile: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "questionmark")
                .font(VM.Font.caption.weight(.semibold))
                .foregroundStyle(VM.Palette.accent)
                .frame(width: 32, height: 32)
                .background(VM.Palette.accentSoft, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("切るか迷った所")
                    .font(VM.Font.caption.weight(.semibold))
                    .foregroundStyle(VM.Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("言葉を思い出している間など、切ってよいか決めきれない所")
                    .font(VM.Font.toolLabel)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                DoubtTasteMenu()
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(VM.Palette.surface, in: RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: VM.Radius.card, style: .continuous)
                .strokeBorder(VM.Palette.hairline, lineWidth: 1)
        )
    }
}

/// 迷って残した所と、いまの場所(できあがりの秒)
struct DoubtPlace: Identifiable, Equatable {
    let doubt: AutoEditReport.Doubt
    let start: Double
    let end: Double

    var id: UUID { doubt.id }
    var seconds: Int { max(1, Int((end - start).rounded())) }

    /// 前後を付けて流す範囲
    var listeningRange: ClosedRange<Double> { max(0, start - 1.5)...(end + 1.5) }

    var title: String {
        switch SpokenTidy.Doubt.Kind(rawValue: doubt.kind) {
        case .again: return String(localized: "言葉を思い出しながら、話し直した所")
        case .search: return String(localized: "言葉を思い出している所")
        case .retake, nil: return String(localized: "言い直しかもしれない所")
        }
    }
}

struct DoubtsCard: View {
    let places: [DoubtPlace]
    /// いま流している所
    let playing: UUID?
    let isBusy: Bool
    let listen: (DoubtPlace) -> Void
    let remove: (DoubtPlace) -> Void
    let keep: (DoubtPlace) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.m) {
            VStack(alignment: .leading, spacing: VM.Space.xs) {
                Text("切るか迷って残した所")
                    .font(VM.Font.heading)
                    .foregroundStyle(VM.Palette.textPrimary)
                Text("おもしろい間かもしれないので、切らずに残しました。聞いて選んでください。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(places) { place in
                Divider().overlay(VM.Palette.hairline)
                row(place)
            }
            Divider().overlay(VM.Palette.hairline)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VM.Space.s) {
                    next
                    Spacer(minLength: 0)
                    DoubtTasteMenu()
                }
                VStack(alignment: .leading, spacing: 0) {
                    next
                    DoubtTasteMenu()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .vmCard()
    }

    private var next: some View {
        Text("次から同じような所は")
            .font(VM.Font.caption)
            .foregroundStyle(VM.Palette.textSecondary)
    }

    private func row(_ place: DoubtPlace) -> some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: place.title)
                    .font(VM.Font.body.weight(.semibold))
                    .foregroundStyle(VM.Palette.textPrimary)
                Text("\(SponsorCheck.clock(place.start)) から約\(place.seconds)秒")
                    .font(VM.Font.time)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            // 文字を大きくしていて 1 行に並ばないときは、縦に並べる
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VM.Space.s) { buttons(place) }
                VStack(alignment: .leading, spacing: VM.Space.s) { buttons(place) }
            }
            .font(VM.Font.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .disabled(isBusy)
        }
    }

    @ViewBuilder
    private func buttons(_ place: DoubtPlace) -> some View {
        let isPlaying = playing == place.id
        Button { listen(place) } label: {
            Label(isPlaying ? String(localized: "止める") : String(localized: "聞く"),
                  systemImage: isPlaying ? "stop.fill" : "play.fill")
                .frame(minHeight: 30)
        }
        .accessibilityHint(Text("前後も少し付けて再生します"))
        Button { remove(place) } label: { Text("外す").frame(minHeight: 30) }
            .accessibilityLabel(Text("\(place.title)を外す"))
        Button { keep(place) } label: { Text("そのまま").frame(minHeight: 30) }
            .accessibilityLabel(Text("\(place.title)をそのままにする"))
    }
}
