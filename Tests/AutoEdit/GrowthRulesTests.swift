import XCTest
@testable import VideoEditor

final class GrowthRulesTests: XCTestCase {
    func testPointEstimateOnlyReportsKnownShortfalls() {
        XCTAssertEqual(PointEstimate(20, balance: nil).shortfall, 0)
        XCTAssertEqual(PointEstimate(20, balance: 0).shortfall, 20)
        XCTAssertEqual(PointEstimate(20, balance: 19).shortfall, 1)
        XCTAssertEqual(PointEstimate(20, balance: 20).shortfall, 0)
        XCTAssertEqual(PointEstimate(20, balance: 21).shortfall, 0)
        XCTAssertEqual(PointEstimate(0, balance: 0).shortfall, 0)
    }

    func testPointsRecoveryIsSeparateFromAuthenticationAndNetworkFailures() {
        let lack = AccountError.server("", status: 402, code: "insufficient_points")
        let expired = AccountError.server("", status: 401, code: "unauthorized")
        let unavailable = AccountError.server("", status: 503, code: "")
        XCTAssertEqual(CloudAIGateway.recovery(for: lack), .points)
        XCTAssertEqual(CloudAIGateway.recovery(for: expired), .signIn)
        XCTAssertEqual(CloudAIGateway.recovery(for: unavailable), .none)
        XCTAssertEqual(CloudAIGateway.recovery(for: SubtitlePolisherError.insufficientPoints), .points)
        XCTAssertNotEqual(CloudAIRecovery.points.accountButtonTitle, CloudAIRecovery.signIn.accountButtonTitle)
    }

    @MainActor
    func testStoreProducts() {
        XCTAssertEqual(Set(PlanStore.productIDs).count, 4)
        XCTAssertEqual(PlanStore.tier(forProductID: PlanStore.standardProductID), .standard)
        XCTAssertEqual(PlanStore.tier(forProductID: PlanStore.proProductID), .pro)
        XCTAssertEqual(PlanStore.tier(forProductID: "com.yuyaogawa6960.videomania.standard.year"), .standard)
        XCTAssertEqual(PlanStore.tier(forProductID: "com.yuyaogawa6960.videomania.pro.year"), .pro)
        XCTAssertNil(PlanStore.tier(forProductID: "other.pro.year"))
        XCTAssertNil(PurchaseMeasure.fields("buy"))
        XCTAssertEqual(PurchaseMeasure.fields(PlanStore.proYearID),
            ["period": "year", "plan": "pro"])
        XCTAssertEqual(PurchaseMeasure.fields(PlanStore.standardProductID)?["period"], "month")
    }

    func testPeriods() {
        XCTAssertTrue(GrowthRules.canCompare(months: 1, years: 1, sameGroup: true))
        XCTAssertFalse(GrowthRules.canCompare(months: 3, years: 1, sameGroup: true))
        XCTAssertFalse(GrowthRules.canCompare(months: 1, years: 1, sameGroup: false))
    }

    func testAnnualPrice() throws {
        func quote(_ m: Decimal, _ y: Decimal) -> YearOffer.Quote? {
            YearOffer.quote(month: m, year: y, sameCurrency: true)
        }
        let q = try XCTUnwrap(quote(120, 1200))
        XCTAssertEqual(q.monthly, 100)
        XCTAssertEqual(q.tenths, 20)
        XCTAssertEqual(quote(100, 1151)?.tenths, 4)
        XCTAssertEqual(quote(100, 1200)?.tenths, 0)
        XCTAssertEqual(quote(100, 1300)?.tenths, 0)
        XCTAssertNil(quote(0, 1))
        XCTAssertNil(quote(1, 0))
        XCTAssertNil(YearOffer.quote(month: 10, year: 100, sameCurrency: false))
    }

    func testFirstPerEvent() throws {
        let key = "VM.E." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { store.removePersistentDomain(forName: key) }
        func first(_ name: String, _ source: String? = nil) -> Bool {
            GrowthRules.first(name, source: source, defaults: store)
        }
        XCTAssertFalse(first("media_add", "color"))
        XCTAssertFalse(first("media_add", "grid_paper"))
        XCTAssertTrue(first("media_add", "camera"))
        XCTAssertFalse(first("media_add", "photos"))
        XCTAssertFalse(first("export_start"))
        XCTAssertFalse(first("export_failed"))
        XCTAssertTrue(first("export_done"))
        XCTAssertFalse(first("export_done"))
    }

    func testBatchAndBuild() {
        let batch = PointStop(.translate)
        XCTAssertTrue(batch.claim())
        XCTAssertFalse(batch.claim())
        XCTAssertTrue(PointStop(.translate).claim())
        XCTAssertEqual(GrowthRules.end(completed: true, cancelled: true), "auto_edit_done")
        XCTAssertEqual(GrowthRules.end(completed: false, cancelled: true), "auto_edit_cancelled")
        XCTAssertEqual(GrowthRules.end(completed: false, cancelled: false), "auto_edit_failed")
    }

    func testPending() {
        let now = Date()
        func check(_ start: Date?) -> Bool {
            GrowthRules.canApprove(requested: start, purchased: now.addingTimeInterval(-5), now: now)
        }
        XCTAssertFalse(check(nil))
        XCTAssertFalse(check(now))
        XCTAssertTrue(check(now.addingTimeInterval(-60)))
        XCTAssertFalse(check(now.addingTimeInterval(-8 * 86400)))
    }
}
