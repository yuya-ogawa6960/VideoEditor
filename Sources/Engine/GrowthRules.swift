import Foundation
import StoreKit
import SwiftUI

enum PlanEntry: String {
    case export, points, length
}

enum GrowthRules {
    static let yearlySalesReady = false
    enum Usage: String {
        case cut, ask, plan, script, outline, pacing, speech, dubbing
        case polish, translate, summary, transcribe
    }

    static func blocked(_ usage: Usage) {
        Analytics.shared.track("points_blocked", ["feature": usage.rawValue])
    }

    static func transcription(_ error: Error, points: Bool) {
        if points, case .server(402, _)? = error as? CloudTranscriptionError {
            blocked(.transcribe)
        }
    }

    static func first(_ name: String, source: String?, defaults: UserDefaults) -> Bool {
        switch name {
            case "media_add":
            if source == "color" || source == "grid_paper" { return false }
            case "export_done": break
            default: return false
        }
        let key = "analytics.first." + name
        guard !defaults.bool(forKey: key) else { return false }
        defaults.set(true, forKey: key)
        return true
    }

    static func canCompare(months: Int, years: Int, sameGroup: Bool) -> Bool {
        sameGroup && months == 1 && years == 1
    }

    static func end(completed: Bool, cancelled: Bool) -> String {
        if completed { return "auto_edit_done" }
        return cancelled ? "auto_edit_cancelled" : "auto_edit_failed"
    }

    static func canApprove(requested: Date?, purchased: Date, now: Date) -> Bool {
        guard let requested else { return false }
        return requested <= purchased && purchased <= now &&
        now.timeIntervalSince(requested) < 7 * 86400
    }
}

final class PointStop: @unchecked Sendable {
    private let usage: GrowthRules.Usage
    private let lock = NSLock()
    private var sent = false

    init(_ usage: GrowthRules.Usage) { self.usage = usage }

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !sent else { return false }
        sent = true
        return true
    }

    func report() {
        if claim() { GrowthRules.blocked(usage) }
    }
}

final class AutoBuildMeasure {
    let params: [String: String]
    var completed = false

    init(ai: Bool, clip: Bool) {
        params = ["mode": ai ? "ai" : "free", "scope": clip ? "clip" : "project"]
        Analytics.shared.track("auto_edit_start", params)
    }

    func end(cancelled: Bool) {
        Analytics.shared.track(GrowthRules.end(completed: completed, cancelled: cancelled), params)
    }
}

struct PointsPageMeasure: ViewModifier {
    @State private var seen = false

    func body(content: Content) -> some View {
        content.onAppear {
            guard !seen else { return }
            seen = true
            Analytics.shared.track("points_view")
        }
    }
}

struct YearOffer: Identifiable {
    let id: String
    let total: String
    let comparison: String

    struct Quote {
        let monthly: Decimal
        let tenths: Int
    }

    static func quote(month: Decimal, year: Decimal, sameCurrency: Bool) -> Quote? {
        guard sameCurrency, month > 0, year > 0 else { return nil }
        let saved = max(Decimal(0), 12 * month - year)
        let units = NSDecimalNumber(decimal: saved * 10 / month).intValue
        return Quote(monthly: year / 12, tenths: units)
    }

    @MainActor
    static func load() async -> [YearOffer] {
        guard let all = try? await Product.products(for: PlanStore.productIDs) else { return [] }
        var result: [YearOffer] = []
        for id in PlanStore.yearIDs {
            guard let tier = PlanStore.tier(forProductID: id),
            let y = all.first(where: { $0.id == id }),
            let m = all.first(where: {
                    PlanStore.monthIDs.contains($0.id) && PlanStore.tier(forProductID: $0.id) == tier
                }),
            let ys = y.subscription, let ms = m.subscription,
            ms.subscriptionPeriod.unit == .month, ys.subscriptionPeriod.unit == .year,
            GrowthRules.canCompare(months: ms.subscriptionPeriod.value,
                years: ys.subscriptionPeriod.value,
                sameGroup: ys.subscriptionGroupID == ms.subscriptionGroupID),
            let q = quote(month: m.price, year: y.price,
                sameCurrency: m.priceFormatStyle.currencyCode == y.priceFormatStyle.currencyCode)
            else { continue }
            let price = q.monthly.formatted(y.priceFormatStyle)
            let total = String(localized: "\(tier.displayName) 年額 \(y.displayPrice)")
            var text = String(localized: "1か月あたり約\(price)")
            if q.tenths > 0 {
                let n = (Decimal(q.tenths) / 10).formatted()
                text += String(localized: "・月払いより約\(n)か月分お得")
            }
            result.append(YearOffer(id: id, total: total, comparison: text))
        }
        return result
    }
}

@MainActor
enum PurchaseMeasure {
    private static let defaults = UserDefaults.standard

    static func fields(_ id: String) -> [String: String]? {
        guard let tier = PlanStore.tier(forProductID: id) else { return nil }
        return ["plan": tier.rawValue, "period": PlanStore.yearIDs.contains(id) ? "year" : "month"]
    }

    private static var starts: [String: Date] = [:]

    static func start(_ id: String) {
        guard let data = fields(id) else { return }
        starts[id] = Date()
        Analytics.shared.track("purchase_start", data)
    }

    static func finish(_ id: String, _ result: Result<Product.PurchaseResult, Error>) {
        guard let data = fields(id) else { return }
        let started = starts.removeValue(forKey: id) ?? Date()
        switch result {
            case .success(.userCancelled):
            Analytics.shared.track("purchase_cancelled", data)
            case .success(.pending):
            guard Analytics.shared.isEnabled else { return }
            defaults.set(started, forKey: "analytics.pending." + id)
            Analytics.shared.track("purchase_pending", data)
            case .success(.success(.verified(let tx))):
            success(tx)
            case .failure(let error):
            let cancelled = error is CancellationError || (error as? SKError)?.code == .paymentCancelled
            if case .userCancelled? = error as? StoreKitError {
                Analytics.shared.track("purchase_cancelled", data)
            } else {
                Analytics.shared.track(cancelled ? "purchase_cancelled" : "purchase_failed", data)
            }
            default:
            Analytics.shared.track("purchase_failed", data)
        }
    }

    static func approved(_ tx: StoreKit.Transaction) {
        guard fields(tx.productID) != nil, tx.reason == .purchase,
        tx.revocationDate == nil, !tx.isUpgraded else { return }
        let key = "analytics.pending." + tx.productID
        guard GrowthRules.canApprove(requested: defaults.object(forKey: key) as? Date,
            purchased: tx.purchaseDate, now: Date()) else { return }
        success(tx)
    }

    private static func success(_ tx: StoreKit.Transaction) {
        guard let data = fields(tx.productID), tx.revocationDate == nil else { return }
        defaults.removeObject(forKey: "analytics.pending." + tx.productID)
        guard Analytics.shared.isEnabled else { return }
        let key = "analytics.seenPurchases"
        let seen = defaults.stringArray(forKey: key) ?? []
        let localID = String(tx.id)
        guard !seen.contains(localID) else { return }
        defaults.set(Array((seen + [localID]).suffix(32)), forKey: key)
        Analytics.shared.track("purchase_success", data)
    }
}
