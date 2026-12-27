import Foundation

// =====================================================================
// 同梱の効果音(SFXCatalog)のファイルを探す。
// ファイルはアプリに入れてある Resources/SFX/se_<id>.m4a(書き出しやコピーはしない)。
// タイムラインにはナレーション(NarrationClip)として置き、保存データにはファイル名(se_<id>.m4a)だけが残る。
// アプリを更新すると置き場所が変わるので、開き直すときは SoundEffectLibrary.generatedURL(fileName:) が名前から探し直す。
// =====================================================================

enum SFXLibrary {
    static let filePrefix = "se_"

    static func fileName(for id: String) -> String {
        "\(filePrefix)\(id).m4a"
    }

    /// 同梱の効果音のファイル名か
    static func isBundledName(_ fileName: String) -> Bool {
        fileName.hasPrefix(filePrefix) && fileName.hasSuffix(".m4a") && fileName.count > filePrefix.count + 4
    }

    /// 効果音のファイル(アプリに入っていなければ nil)
    static func url(for item: SFXItem) -> URL? {
        url(forFileName: fileName(for: item.id))
    }

    /// 保存データのファイル名 → アプリに入っているファイル(なければ nil)
    static func url(forFileName fileName: String) -> URL? {
        guard isBundledName(fileName) else { return nil }
        let base = String(fileName.dropLast(4))
        return Bundle.main.url(forResource: base, withExtension: "m4a")
            ?? Bundle.main.url(forResource: base, withExtension: "m4a", subdirectory: "SFX")
    }

    /// 前の版(1.12.140 まで)で終わりまで使っていた効果音の、いまの長さ。自分で短くした音・同梱でない音は nil(変えない)。
    /// 前は iPhone がファイルの頭を 44 ミリ秒(2112 サンプル)捨てていて、そのぶん短い長さで保存されている。
    /// いまのファイル(tools/sfx/pack_m4a.py)は頭から鳴るので、保存した長さのままだと終わりの 44 ミリ秒が切れる
    static func restoredDuration(_ saved: Double, from sourceStart: Double, url: URL) -> Double? {
        guard isBundledName(url.lastPathComponent), let whole = SoundEffectLibrary.duration(of: url) else { return nil }
        let skipped = 2112.0 / 48000
        guard abs(sourceStart + saved + skipped - whole) < 0.001 else { return nil }
        return saved + skipped
    }

    /// ファイルがアプリに入っている効果音だけ(最初に一度だけ調べる)
    static let available: [SFXItem] = SFXCatalog.all.filter { url(for: $0) != nil }

    static func items(in category: SFXCategory) -> [SFXItem] {
        available.filter { $0.category == category }
    }

    /// 分類名または名前で探す(表示中の言語の名前と日本語の名前の両方。ひらがな・カタカナ、大文字・小文字、全角・半角は区別しない)
    static func search(_ text: String) -> [SFXItem] {
        search(text, in: available)
    }

    static func search(_ text: String, in sounds: [SFXItem]) -> [SFXItem] {
        let query = normalized(text)
        guard !query.isEmpty else { return [] }
        let categories = Set(SFXCategory.allCases.filter { normalized($0.title).contains(query) })
        return sounds.filter { item in
            categories.contains(item.category) || normalized(item.name).contains(query) || normalized(item.nameKey).contains(query)
        }
    }

    private static func normalized(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return folded.applyingTransform(.hiraganaToKatakana, reverse: false) ?? folded
    }
}
