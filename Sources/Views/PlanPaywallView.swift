import SwiftUI
import UIKit
import StoreKit

// =====================================================================
// プランの画面(Standard / Pro の購入)。StoreKit の SubscriptionStoreView が、値段・期間・購入・復元・
// 利用規約とプライバシーポリシーへのリンクを App Store の決まりどおりに出す。上に、何が変わるかを並べる。
// 「アカウントとポイント」・書き出し(画質・長さ)・有料の機能(王冠の付いたボタンなど。PlanPaywall.present)から開く
// =====================================================================

struct PlanPaywallView: View {
    @Environment(\.dismiss) private var dismiss
    /// 押された有料の機能(上に「○○は Standard で使えます」を出す)
    var feature: PlanFeature? = nil
    /// 買った・復元したあと、サインインしていなければ毎月のポイントの受け取り方を案内するか
    /// (「アカウントとポイント」から開いたときは、その画面にサインインのボタンと案内があるので出さない)
    var guidesSignIn = true

    /// 「購入を復元」の途中(二度押ししないように)
    @State private var isRestoring = false
    @State private var showRestoreResult = false
    @State private var restoreMessage = ""
    /// 復元で有料プランが見つかった(結果を閉じたら、この画面も閉じる)
    @State private var restoredPaid = false

    var entry: PlanEntry = .export
    @State private var yearly = false
    @State private var offers: [YearOffer] = []
    @State private var seen = false

    private var origin: String {
        feature?.rawValue ?? entry.rawValue
    }

    /// 購入ボタンに並べる商品。Pro だけの機能(マルチカメラ)から開いたときは Pro だけにする
    /// (Standard を買っても、その機能は使えないため)
    private var storeProductIDs: [String] {
        let ids: [String] = yearly && !offers.isEmpty ? offers.map(\.id) : PlanStore.monthIDs
        guard feature?.requiredTier == .pro else { return ids }
        let proOnly: [String] = ids.filter { PlanStore.tier(forProductID: $0) == .pro }
        return proOnly.isEmpty ? ids : proOnly
    }

    var body: some View {
        NavigationStack {
            SubscriptionStoreView(productIDs: storeProductIDs) {
                if offers.isEmpty {
                    PlanMarketingHeader(feature: feature)
                } else {
                    VStack(spacing: 12) {
                        PlanMarketingHeader(feature: feature)
                        Picker("お支払いの期間", selection: $yearly) {
                            Text("月額").tag(false)
                            Text("年額").tag(true)
                        }
                            .pickerStyle(.segmented)
                        if yearly {
                            ForEach(offers) { offer in
                                Text(offer.label).font(.footnote)
                            }
                            Text("年額は1年分をまとめてお支払い。ポイントは毎月付きます。")
                                .font(.caption)
                        }
                    }
                }
            }
                .id(yearly)
            // 「購入を復元」は右上の自分のボタンで出す(StoreKit のボタンは、復元が終わったことをアプリに知らせない。restore())
            .subscriptionStorePolicyDestination(url: CloudAIGateway.termsURL, for: .termsOfService)
            .subscriptionStorePolicyDestination(url: CloudAIGateway.privacyPolicyURL, for: .privacyPolicy)
                .onInAppPurchaseStart { product in
                await PurchaseMeasure.start(product.id)
            }
                .onInAppPurchaseCompletion { product, result in
                await PurchaseMeasure.finish(product.id, result)
                // 承認待ち(Ask to Buy など)は、承認されると Transaction.updates で届く。この端末で買ったことを Meta の計測のために覚えておく
                if case .success(.pending) = result {
                    MetaAds.notePendingPurchase()
                }
                guard case .success(.success(let verification)) = result else { return }
                if case .verified(let transaction) = verification {
                    await transaction.finish()
                    // Meta への購入の送信は、買った端末のここからだけ(PlanStore.refresh は別の端末の購入や起動でも動くので使わない)
                    await MainActor.run { MetaAds.logFirstPurchase(transaction) }
                }
                // 購入画面は先に閉じ、サーバーへの送信(毎月のポイント)は裏で待つ。
                // 送れなかったときは PlanStore が前面に戻ったとき・「アカウントとポイント」を開いたときに送り直す
                dismiss()
                await PlanStore.shared.refresh()
                // サインインしていない人は毎月のポイントが付かないので、買った直後に受け取り方を案内する
                let guides = guidesSignIn
                await MainActor.run {
                    if guides { PlanSignInGuide.offerIfNeeded() }
                }
            }
                .onAppear {
                guard !seen else { return }
                seen = true
                Analytics.shared.track("paywall_view", ["source": origin])
            }
                .task {
                // Keep recognition/restoration intact. Enable sales only after the
                // server verifies yearly purchases and grants monthly credits.
                guard GrowthRules.yearlySalesReady, offers.isEmpty else { return }
                let loaded = await YearOffer.load()
                if !Task.isCancelled { offers = loaded }
            }
                .navigationTitle("プラン")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    // 復元の途中は、動いていることがわかるようにぐるぐるを出す
                    if isRestoring {
                        ProgressView()
                    } else {
                        Button("購入を復元") { restore() }
                    }
                }
            }
            .alert("購入の復元", isPresented: $showRestoreResult) {
                Button("OK") {
                    guard restoredPaid else { return }
                    dismiss()
                    if guidesSignIn { PlanSignInGuide.offerIfNeeded() }
                }
            } message: {
                Text(restoreMessage)
            }
        }
    }

    /// 「購入を復元」。App Store に聞き直し、終わったらすぐにプランを読み直す(PlanStore.restorePurchases)。
    /// 見つかったかどうかを知らせる
    private func restore() {
        guard !isRestoring else { return }
        isRestoring = true
        Task { @MainActor in
            let outcome = await PlanStore.shared.restorePurchasesReportingFailure()
            let tier: PlanTier = outcome.tier
            isRestoring = false
            restoredPaid = tier != .free
            // Apple のサインインを自分でやめたときは、何も出さない(「見つかりませんでした」と出すと、買ったものが消えたように見える)
            if tier == .free && outcome.cancelled { return }
            if tier != .free {
                restoreMessage = String(localized: "\(tier.displayName) を復元しました。有料の機能をすぐに使えます。")
            } else if outcome.failed {
                restoreMessage = String(localized: "App Store につながりませんでした。通信を確かめて、もう一度お試しください。")
            } else {
                restoreMessage = String(localized: "復元できる購入が見つかりませんでした。購入したときと同じ Apple アカウントを使っているか確かめてください。")
            }
            showRestoreResult = true
        }
    }
}

/// 有料プランを買った・復元したのにサインインしていない人に、毎月のポイントの受け取り方を案内する。
/// サインインすると PlanStore が購入の記録をサーバーに送り、いまの期間の分がその場で付く(サーバーは同じ期間に 1 回だけ付ける)
@MainActor
enum PlanSignInGuide {
    static func offerIfNeeded() {
        guard PlanStore.shared.pointsWaitForSignIn else { return }
        Task { @MainActor in
            // プランの画面が閉じ終わってから出す
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard PlanStore.shared.pointsWaitForSignIn,
                  let presenter = AdsManager.presentingViewController() else { return }
            // ほかの確認が出ているときは重ねない(「アカウントとポイント」のプランの欄にも同じ案内がある)
            if presenter is UIAlertController { return }
            let points = PlanTerms.terms(for: PlanStore.shared.tier).monthlyPoints
            let alert = UIAlertController(
                title: String(localized: "毎月のポイントを受け取るには"),
                message: String(localized: "Apple でサインインすると、今月の \(points.formatted())pt がすぐに付きます。サインインするまで、毎月のポイントは付きません(有料の機能はこのまま使えます)。"),
                preferredStyle: .alert
            )
            let signIn = UIAlertAction(title: String(localized: "サインインする"), style: .default) { _ in
                Task { @MainActor in AccountPointsPresenter.present() }
            }
            alert.addAction(signIn)
            alert.addAction(UIAlertAction(title: String(localized: "あとで"), style: .cancel))
            alert.preferredAction = signIn
            presenter.present(alert, animated: true)
        }
    }
}

/// SwiftUI のシートを持たない場所(ツールバーの王冠の付いたボタン・クラウド AI の確認・カメラ)からプランの画面を出す
@MainActor
enum PlanPaywall {
    static func present(for feature: PlanFeature? = nil) {
        guard let presenter = AdsManager.presentingViewController() else { return }
        let view = PlanPaywallView(feature: feature, entry: .length)
        presenter.present(UIHostingController(rootView: view), animated: true)
    }
}

/// 無料プランで有料の機能を 1 回だけポイントで使う(PlanFeature.allowsTrial)。確認を出し、サーバーでポイントを引いてから実行する。
/// 引いたポイントは、結果を使ったときだけ確定する(commit)。見つからない・キャンセル・失敗のときは返す(refund)。
/// パネルで使う機能(画質補正・背景を消す)は、✓ で何か変えて閉じたら確定、✕ や何も変えずに閉じたら返す(settle)。
/// すでに付けた効果を直す・外すときは、ツールバーの項目(EditorToolItem.freeToAdjust)がポイントを使わずに開く
@MainActor
enum PlanTrial {
    /// ポイントを引いている途中(確認が閉じたあとにもう一度押されて、二重に引かないように)
    private static var isSpending = false
    /// ポイントを引いて、結果がまだ決まっていない試用(機能 → サーバーの trialID)。
    /// 同じ trialID を AccountService が UserDefaults にも控えている(spendForFeature)。結果の前にアプリが終了したら、
    /// 次の起動で返す(AccountService.refundLeftoverTrials)。結果が決まったら、ここと控えの両方から外す(commit / refund)。
    /// パネルで使う試用(usesPanel)だけは、払ったときに控えから外す(次の起動では返さない)
    private static var pending: [PlanFeature: String] = [:]

    static func offer(_ feature: PlanFeature, run: @escaping () -> Void) {
        guard !isSpending, let presenter = AdsManager.presentingViewController() else { return }
        let account = AccountService.shared
        let cost = PlanFeature.trialPoints
        let plan = feature.requiredTier.displayName
        let canSpend = account.isSignedIn && account.isAvailable
        // 残りが足りないとわかっているとき(「○pt で使う」を出さず、ポイントを増やす画面へ案内する)
        let known: Int? = canSpend ? account.points : nil
        let lacksPoints: Bool = (known ?? cost) < cost
        let message: String
        if !canSpend {
            message = String(localized: "サインインすると 1 回 \(cost)pt で使えます(「アカウントとポイント」から)。\(plan) なら何回でも使えます。")
        } else if let have = account.points, have < cost {
            let missing: Int = cost - have
            message = String(localized: "1 回 \(cost)pt で使えますが、あと \(missing)pt 足りません(いま \(have)pt)。毎日のボーナスや広告で増やせます。\(plan) なら何回でも使えます。")
        } else if let have = account.points {
            message = String(localized: "1 回 \(cost)pt で使えます(いま \(have)pt)。\(plan) なら何回でも使えます。")
        } else {
            message = String(localized: "1 回 \(cost)pt で使えます。\(plan) なら何回でも使えます。")
        }
        // 結果を使わなかったときは返すことを、払う前に伝える
        let fullMessage = canSpend && !lacksPoints
            ? message + "\n" + String(localized: "結果を使わなかったとき(見つからない・キャンセル・失敗)は、ポイントを戻します。")
            : message
        let alert = UIAlertController(title: String(localized: "「\(feature.displayName)」は \(plan) の機能です"),
                                      message: fullMessage, preferredStyle: .alert)
        if canSpend && lacksPoints {
            // 足りない: 「アカウントとポイント」を開き、閉じたらこの確認に戻る(増えていれば「○pt で使う」が出る)
            let earn = UIAlertAction(title: String(localized: "ポイントを増やす"), style: .default) { _ in
                Task { @MainActor in
                    AccountPointsPresenter.present(onSignedIn: { offer(feature, run: run) })
                }
            }
            alert.addAction(earn)
            alert.preferredAction = earn
        } else if canSpend {
            let use = UIAlertAction(title: String(localized: "\(cost)pt で使う"), style: .default) { _ in
                Task { @MainActor in
                    guard !isSpending else { return }
                    isSpending = true
                    defer { isSpending = false }
                    do {
                        let trialID = try await account.spendForFeature(feature)
                        if let trialID {
                            // 同じ機能の前の試用が決まらないまま残っていたら、控えから外す(今までどおり、返さない)
                            if let previous = pending.updateValue(trialID, forKey: feature) {
                                account.closeFeatureTrial(previous)
                            }
                            // パネルで使う試用は、次の起動では返さない(今までどおり)。パネルの中で変えた内容は開いている間も
                            // 自動で保存されるので、アプリを終了するだけで「効果は残ってポイントも戻る」にならないように
                            if usesPanel(feature) {
                                account.closeFeatureTrial(trialID)
                            }
                        }
                        run()
                    } catch {
                        showFailure(error, feature: feature)
                    }
                }
            }
            alert.addAction(use)
            alert.preferredAction = use
        } else if account.isAvailable {
            // サインインしていない: その場で「アカウントとポイント」を開き、サインインしたらこの確認に戻る
            let signIn = UIAlertAction(title: String(localized: "サインインする"), style: .default) { _ in
                Task { @MainActor in
                    AccountPointsPresenter.present(onSignedIn: { offer(feature, run: run) })
                }
            }
            alert.addAction(signIn)
            alert.preferredAction = signIn
        }
        alert.addAction(UIAlertAction(title: String(localized: "プランを見る"), style: .default) { _ in
            Task { @MainActor in PlanPaywall.present(for: feature) }
        })
        alert.addAction(UIAlertAction(title: String(localized: "キャンセル"), style: .cancel))
        presenter.present(alert, animated: true)
    }

    /// 試用の結果を使った(適用した)。もう返さない(次の起動でも返さないよう、AccountService の控えからも外す)
    static func commit(_ feature: PlanFeature) {
        guard let trialID = pending.removeValue(forKey: feature) else { return }
        AccountService.shared.closeFeatureTrial(trialID)
    }

    /// 試用の結果が出なかった(見つからない・キャンセル・失敗)。払ったポイントを返す。返す試用があれば true
    @discardableResult
    static func refund(_ feature: PlanFeature) -> Bool {
        guard let trialID = pending.removeValue(forKey: feature) else { return false }
        Task { @MainActor in
            await AccountService.shared.refundFeatureTrial(trialID)
        }
        return true
    }

    /// パネルで使う試用(画質補正・背景を消す)を閉じたとき。applied(✓ で何か変えて閉じた)なら確定、そうでなければ返す。
    /// 返したら true
    @discardableResult
    static func settle(panel: EditorPanel, applied: @autoclosure () -> Bool) -> Bool {
        guard let feature = trialFeature(for: panel), pending[feature] != nil else { return false }
        if applied() {
            commit(feature)
            return false
        }
        return refund(feature)
    }

    /// パネルで使う試用の機能
    private static func trialFeature(for panel: EditorPanel) -> PlanFeature? {
        switch panel {
        case .enhance: return .aiQuality
        case .backgroundRemoval, .overlayBackgroundRemoval: return .backgroundRemoval
        default: return nil
        }
    }

    /// パネルで使う試用の機能か(trialFeature(for:) が返す機能と同じ)
    private static func usesPanel(_ feature: PlanFeature) -> Bool {
        feature == .aiQuality || feature == .backgroundRemoval
    }

    /// ポイントを引けなかった(足りない・通信エラーなど)。実行はしない
    private static func showFailure(_ error: Error, feature: PlanFeature) {
        guard let presenter = AdsManager.presentingViewController() else { return }
        let alert = UIAlertController(title: String(localized: "ポイントで使えませんでした"),
                                      message: error.localizedDescription, preferredStyle: .alert)
        // ポイントが足りないときは、増やす画面(毎日のボーナス・広告)へ行けるようにする
        if CloudAIGateway.recovery(for: error) == .points {
            let earn = UIAlertAction(title: String(localized: "ポイントを増やす"), style: .default) { _ in
                Task { @MainActor in AccountPointsPresenter.present() }
            }
            alert.addAction(earn)
            alert.preferredAction = earn
        }
        alert.addAction(UIAlertAction(title: String(localized: "プランを見る"), style: .default) { _ in
            Task { @MainActor in PlanPaywall.present(for: feature) }
        })
        alert.addAction(UIAlertAction(title: String(localized: "閉じる"), style: .cancel))
        presenter.present(alert, animated: true)
    }
}

/// 購入ボタンの上: 有料プランで変わること。ほかのアプリにない機能(言いよどみカット・編集チェック・吹き替え など)を目立たせる
private struct PlanMarketingHeader: View {
    var feature: PlanFeature?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "crown.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(BrandStyle.coral)
                if let feature {
                    Text("「\(feature.displayName)」は \(feature.requiredTier.displayName) で使えます")
                        .font(.title3.weight(.bold))
                    if feature.requiredTier == .pro {
                        Text("この機能は Standard では使えません。")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(VM.Palette.warning)
                    }
                } else {
                    Text("もっと自由に、もっときれいに")
                        .font(.title2.weight(.bold))
                }
                Text("Standard で王冠の付いた機能が使えます。Pro はさらに 4K・長さの制限なし・マルチカメラが使え、毎月のポイントも多くなります。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                row("wand.and.stars",
                    String(localized: "ほかのアプリにない AI 編集"),
                    String(localized: "言いよどみカット・編集チェック・被写体フラッシュ・画質補正"))
                row("person.and.background.dotted",
                    String(localized: "プロの仕上げ"),
                    String(localized: "背景を消す・クロマキー・LUT・音声効果・音量そろえ・モザイク・テレプロンプター"))
                row("sparkles.tv",
                    String(localized: "きれいに、長く書き出せる"),
                    String(localized: "Standard 1080p・10 分まで/Pro 4K・長さの制限なし(無料は 720p・5 分まで)"))
                row("nosign", String(localized: "広告が減る・出ない"), String(localized: "Standard は全画面広告なし/Pro は広告がいっさい出ない"))
                row("star.circle.fill",
                    String(localized: "毎月ポイントが付く"),
                    String(localized: "Standard \(PlanTerms.terms(for: .standard).monthlyPoints.formatted())pt・Pro \(PlanTerms.terms(for: .pro).monthlyPoints.formatted())pt(Apple でサインインしたアカウントに付きます。翌月に繰り越しません)"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(BrandStyle.coral)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
