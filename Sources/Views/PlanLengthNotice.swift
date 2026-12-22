import SwiftUI

// =====================================================================
// 編集画面の上部バーの下に出す帯: タイムラインの長さが、いまのプランで書き出せる長さ(無料 5 分・Standard 10 分。
// PlanTerms.maxMinutes)を超えている間、出し続ける。前は「書き出し」を押すまでわからず、編集し終わってから知ることになった。
// はじめて超えたときは、編集画面のトーストでも 1 回知らせる(onFirstExceed)。
// 書き出しのときの確認(ExportView の blockedByPlan)は今までどおり残す。
// =====================================================================

struct PlanLengthNotice: View {
    let project: EditorProject
    /// 上限をはじめて超えたとき(知らせる文を渡す。編集画面がトーストで出す)
    let onFirstExceed: (String) -> Void

    @State private var plans = PlanStore.shared
    /// この画面を開いてから、もうトーストで知らせた(超えるたびに何度も出さない)
    @State private var didWarn = false

    /// いまの長さがプランの上限を超えていれば、その上限(分)。超えていなければ nil。
    /// 長さの測り方も、超えたかどうかの決め方も、書き出しのときの確認と同じにする(ExportView.timelineDuration・PlanStore.exportBlock)
    private var exceededMinutes: Int? {
        guard !project.isEmpty, plans.terms.maxMinutes != nil else { return nil }
        let total = CompositionBuilder.playbackDuration(for: project.snapshot())
        guard total.isFinite else { return nil }
        // 画質は見ない(いまのプランの最高画質を渡す)ので、返るのは長さの理由だけ
        guard let block = plans.exportBlock(resolution: plans.terms.maxResolution, duration: total) else { return nil }
        if case .length(let minutes) = block { return minutes }
        return nil
    }

    var body: some View {
        let minutes = exceededMinutes
        ZStack {
            // 何も出していないときも部品を置いておく(中身が空だと .onChange が付かない。ExportProgressBanner と同じ)
            Color.clear.frame(width: 0, height: 0)
            if let minutes {
                banner(minutes)
            }
        }
        .onChange(of: minutes) { _, now in
            guard let now, !didWarn else { return }
            didWarn = true
            onFirstExceed(String(localized: "\(now) 分を超えました。いまのプランで書き出せるのは \(now) 分までです"))
        }
    }

    /// 帯(押すとプランの画面)
    private func banner(_ minutes: Int) -> some View {
        Button {
            EditorHaptics.tap()
            PlanPaywall.present()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(VM.Palette.warning)
                Text(String(localized: "いまのプラン(\(plans.tier.displayName))で書き出せるのは \(minutes) 分までです。短くするか、プランを変えると書き出せます"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text(String(localized: "プランを見る"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(VM.Palette.textSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(VM.Palette.warning.opacity(0.3))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
