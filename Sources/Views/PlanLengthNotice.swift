import SwiftUI

// =====================================================================
// 編集画面の上部バーの下に出す帯: タイムラインの長さが、いまのプランで書き出せる長さ(無料 5 分・Standard 10 分。
// PlanTerms.maxMinutes)を超えている間、出し続ける。前は「書き出し」を押すまでわからず、編集し終わってから知ることになった。
// はじめて超えたときは、編集画面のトーストでも 1 回知らせる(onFirstExceed)。
// 「5分に収める」は、静かな所だけを詰めてちょうどの長さにする(LengthFit.swift)。書き出しのときの確認(ExportView の
// blockedByPlan)からも同じものを使う。
// =====================================================================

struct PlanLengthNotice: View {
    let project: EditorProject
    /// 上限をはじめて超えたとき(知らせる文を渡す。編集画面がトーストで出す)
    let onFirstExceed: (String) -> Void
    /// 「N分に収める」を押した
    let onFit: (Int) -> Void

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
            onFirstExceed(String(localized: "\(now)分を超えました(このプランの上限)"))
        }
    }

    private func banner(_ minutes: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                notice(minutes)
                Spacer(minLength: 4)
                HStack(spacing: 14) { actions(minutes) }
            }
            VStack(alignment: .leading, spacing: 0) {
                notice(minutes)
                    .padding(.top, 6)
                HStack(spacing: 14) { actions(minutes) }
            }
            // 文字をとても大きくしているとき
            VStack(alignment: .leading, spacing: 0) {
                notice(minutes, wraps: true)
                    .padding(.top, 6)
                actions(minutes)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(VM.Palette.warning.opacity(0.3))
    }

    private func notice(_ minutes: Int, wraps: Bool = false) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(VM.Palette.warning)
            Text(PlanLengthFit.limitText(minutes))
                .font(VM.Font.label(.caption, .medium))
                .foregroundStyle(VM.Palette.ink)
                .fixedSize(horizontal: !wraps, vertical: true)
        }
    }

    @ViewBuilder
    private func actions(_ minutes: Int) -> some View {
        Group {
            Button {
                EditorHaptics.tap()
                onFit(minutes)
            } label: {
                Text(String(localized: "\(minutes)分に収める"))
                    .font(VM.Font.label(.caption, .bold))
                    .foregroundStyle(VM.Palette.onGlass)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
                    .background(FacetedBrandBackground())
                    // 見た目は帯に収まる大きさのまま、押せる範囲を 44pt にする
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            Button {
                EditorHaptics.tap()
                PlanPaywall.present()
            } label: {
                Text(String(localized: "プランを見る"))
                    .font(VM.Font.label(.caption, .bold))
                    .foregroundStyle(VM.Palette.ink)
                    .fixedSize()
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 「5分に収める」

/// 静かな所だけでは、あと seconds 秒長い
struct PlanLengthShortage: Equatable {
    var minutes: Int
    var seconds: Double
    /// 静かな所を全部詰めても、そのほかに seconds 秒か
    var besidesQuiet = true

    var text: String {
        let length = AutoEditOrder.durationText(max(1, seconds.rounded(.up)))
        return besidesQuiet ? String(localized: "静かな所のほかに、あと\(length)切る必要があります。")
            : String(localized: "あと\(length)切る必要があります。")
    }
}

@MainActor
enum PlanLengthFit {
    enum Outcome {
        case done
        case short(PlanLengthShortage)
        case cancelled
        case failed
    }

    static func limitText(_ minutes: Int) -> String { String(localized: "書き出せるのは\(minutes)分まで") }

    static func doneText(_ minutes: Int) -> String { String(localized: "静かな所を詰めて、\(minutes)分に収めました。") }

    static var failedText: String { String(localized: "収められませんでした。もう一度お試しください。") }

    /// 静かな所だけを詰めて、minutes 分にする(「元に戻す」で戻せる)。調べている間に作品が変わったら、何もしない
    static func run(_ project: EditorProject, history: EditorHistory?, minutes: Int,
                    progress: @escaping @MainActor (AudioToolProgress) -> Void) async -> Outcome {
        let started = Date()
        let before = project.snapshot()
        let title = String(localized: "\(minutes)分に収めています")
        progress(AudioToolProgress(title: title, done: 0, total: max(1, before.clips.count)))
        do {
            let found = try await LengthFit.fitProject(before, to: Double(minutes * 60)) { done, total in
                progress(AudioToolProgress(title: title, done: done, total: total))
            }
            // いま押した確認が閉じきってから、次の確認を出す(重なると、次の方が出ない)。待つ間にキャンセルしたら、何も変えない
            let rest = 0.5 - Date().timeIntervalSince(started)
            if rest > 0 { try await Task.sleep(for: .seconds(rest)) }
            try Task.checkCancellation()
            switch found {
            case .short(let seconds, let besidesQuiet):
                return .short(PlanLengthShortage(minutes: minutes, seconds: seconds, besidesQuiet: besidesQuiet))
            case .done(let made):
                guard project.snapshot() == before else { return .failed }
                history?.record(project)
                project.restore(made.snapshot)
                HandEdits.settle(project, from: before)
                return .done
            }
        } catch {
            return Task.isCancelled || error is CancellationError ? .cancelled : .failed
        }
    }

    /// 場面を選び直すときに、おまかせ編集の会話へ送る頼み
    static func wish(_ minutes: Int) -> String { String(localized: "\(minutes)分に収めて") }
}

extension View {
    /// 静かな所だけでは収まらなかったときの確認。onRechoose: 場面を選び直す(できない画面では nil)
    func planLengthShortage(_ shortage: Binding<PlanLengthShortage?>, onRechoose: ((Int) -> Void)?,
                            onPlans: @escaping () -> Void) -> some View {
        alert("静かな所だけでは足りません",
              isPresented: Binding(get: { shortage.wrappedValue != nil }, set: { if !$0 { shortage.wrappedValue = nil } }),
              presenting: shortage.wrappedValue) { item in
            if let onRechoose {
                Button("場面を選び直す") { onRechoose(item.minutes) }
                    .keyboardShortcut(.defaultAction)
            }
            Button("プランを見る") { onPlans() }
            Button("キャンセル", role: .cancel) {}
        } message: { item in
            Text(item.text)
        }
    }
}
