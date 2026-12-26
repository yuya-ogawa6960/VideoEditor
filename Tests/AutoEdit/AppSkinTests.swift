import SwiftUI
import UIKit
import XCTest
@testable import VideoEditor

/// 設定の「アプリの見た目」(スタンダード・かっこいい・かわいい)
final class AppSkinTests: XCTestCase {
    // MARK: 覚えておく

    func testNothingChosenIsStandard() throws {
        let defaults = try freshDefaults()
        XCTAssertEqual(AppSkinStore(defaults: defaults).skin, .standard)
        // 新しい版で増えた見た目を選んだまま、古い版に戻したとき
        defaults.set("future", forKey: "app.skin")
        XCTAssertEqual(AppSkinStore(defaults: defaults).skin, .standard)
    }

    func testChoiceIsRemembered() throws {
        let defaults = try freshDefaults()
        let store = AppSkinStore(defaults: defaults)
        for skin in [AppSkin.cool, .cute, .standard] {
            store.choose(skin)
            XCTAssertEqual(store.skin, skin)
            XCTAssertEqual(AppSkinStore(defaults: defaults).skin, skin, "開き直しても同じ見た目")
        }
    }

    private func freshDefaults() throws -> UserDefaults {
        let name = "AppSkinTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    // MARK: 読めるか

    /// 文字と地の明るさの差(WCAG のコントラスト比)。小さな文字は 4.5、大きな文字やアイコンは 3 あれば読める
    func testTextIsReadableInEveryLook() {
        for skin in AppSkin.allCases {
            let c = skin.colors
            let glass = skin.glass
            for (place, ground) in [("画面", c.background), ("カード", c.surface), ("浮いた面", c.surfaceRaised)] {
                check(skin, "文字 / " + place, c.textPrimary, on: ground, atLeast: 7)
                check(skin, "いちばん強い色 / " + place, c.ink, on: ground, atLeast: 7)
                check(skin, "説明の文字 / " + place, c.textSecondary, on: ground, atLeast: 4.5)
                check(skin, "差し色 / " + place, c.accent, on: ground, atLeast: 4.2)
                for (name, color) in [("できた", c.success), ("注意", c.warning), ("消す", c.danger), ("ロボット", c.robot)] {
                    check(skin, name + " / " + place, color, on: ground, atLeast: 4.2)
                }
            }
            check(skin, "差し色のボタン", c.onAccent, on: c.accent, atLeast: 4.5)
            check(skin, "選んでいるチップ", c.onInk, on: c.ink, atLeast: 7)
            check(skin, "濃い差し色の上の白", .white, on: c.accentDeep, atLeast: skin == .standard ? 3 : 4)
            // ガラスは場所ごとに明るさが違う。いちばん暗い所と明るい所の両方で見る
            for (from, to, depth, text, name) in [(glass.from, glass.to, glass.depth, c.onGlass, "主なボタン"),
                                                  (glass.quietFrom, glass.quietTo, glass.quietDepth, c.onQuietGlass, "2 番目のボタン")] {
                for tone in [from, to] {
                    for shade in [0.78, 1.22] {
                        let light = 1 + (shade - 1) * depth
                        let color = Color(red: min(tone.red * light, 1), green: min(tone.green * light, 1), blue: min(tone.blue * light, 1))
                        check(skin, name, text, on: color, atLeast: 4)
                    }
                }
            }
        }
    }

    /// 映像の上(.vmOnVideo())では、明るい見た目でも黒の上で読める色になる
    func testTextOverVideoStaysReadable() {
        for skin in AppSkin.allCases {
            let c = skin.colors
            for (name, color) in [("文字", c.textPrimary), ("説明", c.textSecondary), ("差し色", c.accent), ("ink", c.ink),
                                  ("できた", c.success), ("注意", c.warning), ("消す", c.danger), ("ロボット", c.robot)] {
                check(skin, name + " / 映像の上", color, on: .black, atLeast: 4.5, style: .dark)
            }
        }
    }

    /// タイムラインの段の上の文字(スタンダードは、文字に影を付けて読ませている今の作りのまま)
    func testTimelineLabelsAreReadable() {
        for skin in [AppSkin.cool, .cute] {
            let t = skin.tracks
            for (name, color) in [("音声", t.audio), ("テキスト", t.text), ("重ね", t.overlay), ("ナレーション", t.narration),
                                  ("つながった音声", t.linkedAudio), ("手書き", t.drawing), ("画面の効果", t.effect)] {
                check(skin, name, t.onStrong, on: color, atLeast: 3.4)
            }
            check(skin, "字幕", t.onSoft, on: t.caption, atLeast: 7)
            check(skin, "再生位置の時刻", skin.colors.onInk, on: t.playhead, atLeast: 4.5)
            check(skin, "段の札", .white, on: t.chip, atLeast: 4.5)
        }
    }

    private func check(_ skin: AppSkin, _ what: String, _ color: Color, on ground: Color, atLeast limit: Double,
                       style: UIUserInterfaceStyle? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let traits = UITraitCollection(userInterfaceStyle: style ?? (skin.colorScheme == .light ? .light : .dark))
        let back = Self.channels(ground, traits, over: Self.channels(skin.colors.background, traits, over: [0, 0, 0]))
        let front = Self.channels(color, traits, over: back)
        let a = Self.luminance(front) + 0.05
        let b = Self.luminance(back) + 0.05
        let ratio = max(a, b) / min(a, b)
        XCTAssertGreaterThanOrEqual(ratio, limit, "\(skin.rawValue) \(what): \(String(format: "%.2f", ratio))", file: file, line: line)
    }

    /// 地に重ねたときの赤・緑・青
    private static func channels(_ color: Color, _ traits: UITraitCollection, over ground: [Double]) -> [Double] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        return zip([r, g, b], ground).map { Double($0) * Double(a) + $1 * (1 - Double(a)) }
    }

    private static func luminance(_ c: [Double]) -> Double {
        let v = c.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
    }

    // MARK: 文字・形

    func testScreenFontsAreInTheApp() {
        for skin in AppSkin.allCases {
            BundledFonts.register(files: skin.fontFiles)
            for name in skin.fontFiles {
                XCTAssertEqual(UIFont(name: name, size: 20)?.fontName, name)
            }
        }
    }

    /// ボタンの形は、どんな大きさでもボタンからはみ出さない
    func testButtonShapesStayInside() {
        for skin in AppSkin.allCases {
            for size in [CGSize(width: 340, height: 52), CGSize(width: 44, height: 30), CGSize(width: 6, height: 6)] {
                let rect = CGRect(origin: CGPoint(x: 5, y: 7), size: size)
                let box = skin.buttonShape.path(in: rect).boundingRect
                XCTAssertTrue(rect.insetBy(dx: -0.01, dy: -0.01).contains(box), "\(skin.rawValue) \(size)")
                XCTAssertEqual(box.width, size.width, accuracy: 0.5)
                XCTAssertEqual(box.height, size.height, accuracy: 0.5)
            }
            XCTAssertTrue(skin.buttonShape.inset(by: 40).path(in: CGRect(x: 0, y: 0, width: 44, height: 44)).isEmpty)
        }
    }

    // MARK: 切り替え

    /// 開いている画面が、作り直されずにその場で新しい見た目になる
    @MainActor
    func testOpenScreenChangesInPlace() throws {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            throw XCTSkip("画面が無い")
        }
        let before = AppSkinStore.shared.skin
        defer {
            AppSkinStore.shared.choose(before)
            SkinChrome.apply(before)
        }
        AppSkinStore.shared.choose(.standard)
        let log = SkinLog()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: SkinProbe(log: log).vmSkinRoot())
        window.isHidden = false
        defer { window.isHidden = true }
        settle()
        let first = try XCTUnwrap(log.last)
        XCTAssertEqual(first.accent, UIColor(AppSkin.standard.colors.accent))
        XCTAssertEqual(first.environment, .standard)

        for skin in [AppSkin.cute, .cool, .standard] {
            SkinChrome.change(to: skin)
            settle()
            let now = try XCTUnwrap(log.last)
            XCTAssertEqual(now.accent, UIColor(skin.colors.accent), skin.rawValue)
            XCTAssertEqual(now.radius, skin.radius.card, skin.rawValue)
            XCTAssertEqual(now.environment, skin, skin.rawValue)
            XCTAssertEqual(now.id, first.id, "画面の中身(開いている所や入力中の文字)はそのまま")
        }
    }

    @MainActor
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    }
}

/// 画面が描かれるたびに、使った色などを控える
private final class SkinLog {
    struct Entry {
        let accent: UIColor
        let radius: CGFloat
        let environment: AppSkin
        let id: UUID
    }
    var last: Entry?
}

private struct SkinProbe: View {
    let log: SkinLog
    @State private var id = UUID()
    @Environment(\.appSkin) private var skin

    var body: some View {
        let _ = (log.last = SkinLog.Entry(accent: UIColor(VM.Palette.accent), radius: VM.Radius.card, environment: skin, id: id))
        Text(verbatim: "見本").foregroundStyle(VM.Palette.accent)
    }
}
