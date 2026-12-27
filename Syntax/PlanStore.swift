import Foundation
import Observation
import StoreKit
import CryptoKit
import UIKit

// =====================================================================
// アプリ内課金のプラン(Starter 無料 / Standard / Pro。自動更新サブスクリプション)。
//
// - 使えるかどうかは StoreKit 2 の「いま有効な購入」(Transaction.currentEntitlements)で決める。
//   サインインしていなくても、オフラインでも、買ったプランの機能(画質・長さ・広告の減り方・有料の機能)は使える。
//   請求の猶予期間中(支払いに失敗したが Apple がまだ使ってよいとしている間)も有料のまま
// - サーバーに送れなかった購入の記録は、前面に戻ったとき・「アカウントとポイント」を開いたときに送り直す
// - サインインしていれば、有効な購入の記録(JWS)をサーバー(/v1/subscription/sync)に送り、毎月のポイントを受け取る
// - プランの条件(PlanTerms)は、プラン設定のページ(tiers/current の plans)とそろえる
// - 商品 ID は App Store Connect のサブスクリプションと、server/src/subscriptions.js の PRODUCTS と同じにする
// =====================================================================

/// プラン(上ほど使える機能が多い)
enum PlanTier: String, CaseIterable, Comparable {
    case free, standard, pro

    private var rank: Int {
        switch self {
        case .free: return 0
        case .standard: return 1
        case .pro: return 2
        }
    }

    static func < (lhs: PlanTier, rhs: PlanTier) -> Bool { lhs.rank < rhs.rank }

    var displayName: String {
        switch self {
        case .free: return String(localized: "無料プラン")
        case .standard: return "Standard"
        case .pro: return "Pro"
        }
    }
}

/// プランごとの条件
struct PlanTerms {
    /// 書き出しの最高画質
    let maxResolution: ResolutionCap
    /// 書き出せる長さ(分)。nil は無制限
    let maxMinutes: Int?
    /// バナー・ネイティブ広告・広告を見てポイントを出すか(Pro だけ出さない)
    let showsAds: Bool
    /// 全画面広告を出すか(無料だけ)
    let showsFullScreenAds: Bool
    /// 毎月のポイント(サーバーが付ける。表示用)
    let monthlyPoints: Int

    static func terms(for tier: PlanTier) -> PlanTerms {
        switch tier {
        case .free: return PlanTerms(maxResolution: .hd720, maxMinutes: 5, showsAds: true, showsFullScreenAds: true, monthlyPoints: 0)
        case .standard: return PlanTerms(maxResolution: .fhd1080, maxMinutes: 10, showsAds: true, showsFullScreenAds: false, monthlyPoints: 1500)
        case .pro: return PlanTerms(maxResolution: .uhd4k, maxMinutes: nil, showsAds: false, showsFullScreenAds: false, monthlyPoints: 5000)
        }
    }

    /// この画質で書き出せるいちばん下のプラン
    static func lowestTier(allowing resolution: ResolutionCap) -> PlanTier {
        PlanTier.allCases.first(where: { terms(for: $0).allows(resolution) }) ?? .pro
    }

    /// この長さ(秒)を書き出せるいちばん下のプラン
    static func lowestTier(allowingDuration duration: Double) -> PlanTier {
        PlanTier.allCases.first(where: { tier in
            guard let minutes = terms(for: tier).maxMinutes else { return true }
            return duration <= Double(minutes * 60) + 0.5
        }) ?? .pro
    }

    /// この画質で書き出せるか
    func allows(_ resolution: ResolutionCap) -> Bool {
        resolution.maxShortSide <= maxResolution.maxShortSide
    }
}

/// 有料プランの機能(raw value はプラン設定のページの機能 ID。tiers/current の features で free 以外のもの)。
/// 書き出しの画質・長さと広告は PlanTerms で決める。クラウド AI(文字起こし・字幕の整え・翻訳・AI台本・クラウドの声・吹き替え)は
/// プランで止めず、どのプランでもポイントで使う
enum PlanFeature: String, CaseIterable, Identifiable {
    case fillerCut = "ai.fillerCut"
    case editCheck = "ai.editCheck"
    case endScreen = "ai.endScreen"
    case audioEffects = "audio.effects"
    case loudness = "audio.loudness"
    case aiQuality = "color.aiQuality"
    case lookCopyPaste = "color.copyPaste"
    case lut = "color.lut"
    case teleprompter = "import.teleprompter"
    case backgroundRemoval = "motion.bgRemoval"
    case chromaKey = "motion.chromaKey"
    case mosaic = "motion.mosaic"
    case subjectFlash = "motion.subjectFlash"
    case multicam = "edit.multicam"

    var id: String { rawValue }

    /// 使えるいちばん下のプラン
    var requiredTier: PlanTier { self == .multicam ? .pro : .standard }

    /// 無料プランで 1 回だけ使うときのポイント(サーバーの POINTS.featureTrial と同じ)
    static let trialPoints = 50

    /// 無料プランでもポイントで 1 回使えるか(1 回で終わる機能。サーバーの FEATURE_TRIALS と同じ)
    var allowsTrial: Bool {
        switch self {
        case .fillerCut, .editCheck, .endScreen, .backgroundRemoval, .aiQuality: return true
        default: return false
        }
    }

    var displayName: String {
        switch self {
        case .fillerCut: return String(localized: "言いよどみカット")
        case .editCheck: return String(localized: "編集チェック")
        case .endScreen: return String(localized: "終了画面")
        case .audioEffects: return String(localized: "音声効果")
        case .loudness: return String(localized: "音量そろえ")
        case .aiQuality: return String(localized: "画質補正")
        case .lookCopyPaste: return String(localized: "カラーのコピー・貼り付け")
        case .lut: return "LUT"
        case .teleprompter: return String(localized: "テレプロンプター")
        case .backgroundRemoval: return String(localized: "背景を消す")
        case .chromaKey: return String(localized: "クロマキー")
        case .mosaic: return String(localized: "モザイク")
        case .subjectFlash: return String(localized: "被写体フラッシュ")
        case .multicam: return String(localized: "マルチカメラ")
        }
    }

    /// ツールバーの項目 ID → 機能(ContentView の EditorToolItem の id。グループの中も見る)
    static let toolbarItems: [String: PlanFeature] = [
        "ai-fillers": .fillerCut,
        "ai-editcheck": .editCheck,
        "ai-endscreen": .endScreen,
        "clip-audio-effects": .audioEffects,
        "narration-audio-effects": .audioEffects,
        "root-loudness": .loudness,
        "narration-loudness": .loudness,
        "clip-ai-quality": .aiQuality,
        "look-copy": .lookCopyPaste,
        "look-paste": .lookCopyPaste,
        "look-apply-all": .lookCopyPaste,
        "overlay-look-copy": .lookCopyPaste,
        "overlay-look-paste": .lookCopyPaste,
        "multi-look-paste": .lookCopyPaste,
        "clip-lut": .lut,
        "clip-bg-removal": .backgroundRemoval,
        "overlay-bg-removal": .backgroundRemoval,
        "clip-chroma-key": .chromaKey,
        "overlay-chroma-key": .chromaKey,
        "clip-subject-flash": .subjectFlash,
        "addMosaic": .mosaic,
        "face-mosaic": .mosaic,
        "clip-multicam": .multicam,
    ]
}

/// 書き出しをプランで止める理由
enum PlanExportBlock: Identifiable, Equatable {
    /// プランの最高画質を超えている(無料 720p・Standard 1080p・Pro 4K)
    case resolution(ResolutionCap)
    /// 長さの上限(分)を超えている
    case length(maxMinutes: Int)

    var id: String {
        switch self {
        case .resolution(let r): return "resolution-\(r.rawValue)"
        case .length(let m): return "length-\(m)"
        }
    }
}

@MainActor
@Observable
final class PlanStore {
    static let shared = PlanStore()

    static let standardProductID = "com.yuyaogawa6960.videomania.standard.month"
    static let proProductID = "com.yuyaogawa6960.videomania.pro.month"
    static let standardYearID = "com.yuyaogawa6960.videomania.standard.year"
    static let proYearID = "com.yuyaogawa6960.videomania.pro.year"
    static let monthIDs = [standardProductID, proProductID]
    static let yearIDs = [standardYearID, proYearID]
    static let productIDs = monthIDs + yearIDs

    /// 前回わかったプラン(起動直後、StoreKit に聞き終わる前の表示・広告の判断に使う)
    private static let cacheKey = "vm.planTier"

    /// いまのプラン
    private(set) var tier: PlanTier
    /// いまのプランの期限(自動更新なら次の更新日。請求の猶予期間中は猶予の終わり)
    private(set) var expiresAt: Date?
    /// 自動更新がオンか(オフ = 解約済みなら「○月○日まで」と出す)。わからないときは true
    private(set) var willAutoRenew = true
    /// 購入の記録をサーバーに送れなかった(前面に戻ったとき・「アカウントとポイント」を開いたときに送り直す)
    private(set) var syncPending = false
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    /// 有効な購入がほかのアカウントに結びついていて、ポイントを受け取れなかった
    private(set) var ownedByOtherAccount = false

    @ObservationIgnored private var updatesTask: Task<Void, Never>?

    /// オーナー用の合言葉(設定のバージョンを 7 回タップ → 入力)で開けた状態。
    /// 端末の中だけで効く機能(画質・長さ・プランの機能)を Pro と同じにする。広告はそのまま出す。
    /// サーバーには送らないので、毎月のポイントは付かず、クラウド AI はこれまでどおりポイントを使う
    private(set) var ownerPass: Bool
    private static let ownerPassKey = "vm.ownerPass"
    /// 合言葉の SHA-256(文字そのものはアプリに入れない)
    private static let ownerPassHash = "383ff0754c8fb826ca80308344f8d91413d5c240b4d6cb862005855940a258bc"

    /// 合言葉を使えるビルドか(TestFlight とデバッグだけ。App Store 版では入力も効き目もない)
    static var ownerPassAvailable: Bool { AdsManager.usesTestAds }

    /// 機能・書き出しの判断に使うプラン(TestFlight で合言葉が効いていれば Pro)
    var effectiveTier: PlanTier { ownerPass && Self.ownerPassAvailable ? .pro : tier }
    /// 画質・長さは effectiveTier、広告は実際に買ったプランで決める(合言葉では広告を消さない)
    var terms: PlanTerms {
        let unlocked = PlanTerms.terms(for: effectiveTier)
        let purchased = PlanTerms.terms(for: tier)
        return PlanTerms(maxResolution: unlocked.maxResolution, maxMinutes: unlocked.maxMinutes,
                         showsAds: purchased.showsAds, showsFullScreenAds: purchased.showsFullScreenAds,
                         monthlyPoints: unlocked.monthlyPoints)
    }
    /// 実際に購入しているか(合言葉は含めない。購入の管理・表示用)
    var isPaid: Bool { tier != .free }

    /// この機能をいまのプランで使えるか
    func allows(_ feature: PlanFeature) -> Bool { effectiveTier >= feature.requiredTier }

    /// 合言葉が合っていれば開ける(合っていたら true)
    func unlockOwnerPass(code: String) -> Bool {
        guard Self.ownerPassAvailable else { return false }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = SHA256.hash(data: Data(trimmed.utf8)).map { String(format: "%02x", $0) }.joined()
        guard digest == Self.ownerPassHash else { return false }
        ownerPass = true
        UserDefaults.standard.set(true, forKey: Self.ownerPassKey)
        return true
    }

    func disableOwnerPass() {
        ownerPass = false
        UserDefaults.standard.set(false, forKey: Self.ownerPassKey)
    }

    private init() {
        tier = PlanTier(rawValue: UserDefaults.standard.string(forKey: Self.cacheKey) ?? "") ?? .free
        ownerPass = UserDefaults.standard.bool(forKey: Self.ownerPassKey)
    }

    static func tier(forProductID id: String) -> PlanTier? {
        switch id {
        case standardProductID, standardYearID: return .standard
        case proProductID, proYearID: return .pro
        default: return nil
        }
    }

    /// 起動時に 1 回。ほかの端末での購入・更新・返金(Transaction.updates)も受け取る
    func start() {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                if case .verified(let transaction) = update {
                    // 承認待ちだった購入(Ask to Buy など)は、購入画面を通らずここに届く
                    PurchaseMeasure.approved(transaction)
                    MetaAds.logApprovedPurchase(transaction)
                    await transaction.finish()
                }
                await self?.refresh()
            }
        }
        // 購入の記録をサーバーに送れなかったときは、前面に戻ったときに送り直す
        activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { _ in
            Task { @MainActor in
                await PlanStore.shared.retrySyncIfNeeded()
            }
        }
        Task { await refresh() }
    }

    /// 前に購入の記録をサーバーに送れなかったときだけ、もう一度送る
    func retrySyncIfNeeded() async {
        guard syncPending else { return }
        await refresh()
    }

    /// いま有効な購入からプランを決め、サインインしていればサーバーに送って毎月のポイントを受け取る
    func refresh() async {
        let signed = await loadEntitlements()
        await syncWithServer(signed)
    }

    /// 「購入を復元」(プランの画面)。App Store に聞き直してから、いま有効な購入を読み直して、その場でプランを反映する。
    /// (前は復元しても読み直さず、アプリを開き直すまで有料の機能が使えないことがあった)
    /// サーバーへの送信(毎月のポイント)は待たない。見つかったプランを返す
    func restorePurchases() async -> PlanTier {
        await restorePurchasesReportingFailure().tier
    }

    /// restorePurchases と同じ。App Store に聞けなかったか(failed)、利用者が Apple のサインインをやめたか(cancelled)も返す
    /// (見つからなかったのか、つながらなかっただけなのかを画面で言い分けるため)
    func restorePurchasesReportingFailure() async -> (tier: PlanTier, failed: Bool, cancelled: Bool) {
        var failed = false
        var cancelled = false
        // 利用者がやめた・通信できないときも、いまわかっている購入は読み直す
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            cancelled = true
        } catch {
            failed = true
        }
        let signed = await loadEntitlements()
        Task { await self.syncWithServer(signed) }
        return (tier: tier, failed: failed, cancelled: cancelled)
    }

    /// いま有効な購入(StoreKit)からプラン・期限を決める。返すのはサーバーに送る購入の記録(JWS)
    private func loadEntitlements() async -> [String] {
        var best: PlanTier = .free
        var expiry: Date?
        var autoRenew = true
        var signed: [String] = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.revocationDate == nil,
                  let plan = Self.tier(forProductID: transaction.productID) else { continue }
            // 自動更新の状態(解約済みか・請求の猶予期間中か)
            var periodEnd = transaction.expirationDate
            var renews = true
            var inGracePeriod = false
            if let status = await transaction.subscriptionStatus {
                inGracePeriod = status.state == .inGracePeriod
                if case .verified(let renewal) = status.renewalInfo {
                    renews = renewal.willAutoRenew
                    if inGracePeriod, let graceEnd = renewal.gracePeriodExpirationDate {
                        periodEnd = graceEnd
                    }
                }
            }
            // 期限を過ぎたものは外す。ただし請求の猶予期間中は Apple がまだ使ってよいとしているので有料のまま
            if !inGracePeriod, let expiration = transaction.expirationDate, expiration < Date() { continue }
            signed.append(result.jwsRepresentation)
            if plan > best || (plan == best && expiry == nil) {
                best = plan
                expiry = periodEnd
                autoRenew = renews
            }
        }
        tier = best
        expiresAt = expiry
        willAutoRenew = autoRenew
        UserDefaults.standard.set(best.rawValue, forKey: Self.cacheKey)
        return signed
    }

    /// 購入の記録をサーバーに送る(サインインしていれば、毎月のポイントを受け取る)
    private func syncWithServer(_ signed: [String]) async {
        if !signed.isEmpty {
            let result = await AccountService.shared.syncSubscriptions(signed)
            ownedByOtherAccount = result == .ownedByOtherAccount
            // 送れなかった(通信エラーなど)ときは、あとで送り直す
            syncPending = result == .failed
        } else {
            ownedByOtherAccount = false
            syncPending = false
        }
    }

    /// 有料プランなのにサインインしていないので、毎月のポイントをまだ受け取れていない
    /// (サインインすると AccountService.signIn が refresh を呼び、いまの期間の分がその場で付く。サーバーは同じ期間に 1 回だけ付ける)
    var pointsWaitForSignIn: Bool {
        isPaid && AccountService.shared.isAvailable && !AccountService.shared.isSignedIn
    }

    /// いまのプランで書き出せる長さ(秒)。決まりが無ければ nil
    var exportLimit: Double? { terms.maxMinutes.map { Double($0 * 60) } }

    /// 書き出してよいか(だめならその理由)
    /// 長さを先に見る(画質の確認で「(プランの最高画質)で書き出す」を選んだら、そのまま書き出せるように)
    func exportBlock(resolution: ResolutionCap, duration: Double) -> PlanExportBlock? {
        let current = self.terms
        if let maxMinutes = current.maxMinutes, duration > Double(maxMinutes * 60) + 0.5 {
            return .length(maxMinutes: maxMinutes)
        }
        if !current.allows(resolution) { return .resolution(resolution) }
        return nil
    }
}
