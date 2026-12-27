import Foundation
import CoreText

// =====================================================================
// アプリに同梱しているフォント(Google Fonts の SIL Open Font License / Apache License 2.0 のもの、
// けいふぉんと(Do-Font、Apache License 2.0))。
// ファイルは Sources/Resources/Fonts。ライセンス文は同じフォルダの FONTS.txt / OFL.txt / LICENSE-APACHE.txt / LICENSE-MPLUS.txt。
// 起動時に registerAll() でこのアプリ内だけに登録する。
// =====================================================================

enum BundledFonts {
    struct Entry {
        /// PostScript 名(UIFont(name:) で使う名前)
        let name: String
        /// 一覧に出す名前の翻訳のキー(日本語の名前。英語の名前はそのまま)
        let labelKey: String

        init(name: String, label: String) {
            self.name = name
            self.labelKey = label
        }

        /// 一覧に出す名前(端末の言語。前は英語などの画面でも日本語のまま出ていた)
        var label: String {
            String(localized: String.LocalizationValue(labelKey))
        }
    }

    /// 日本語(かわいい・ポップ・手書き)
    static let japanese: [Entry] = [
        // 自作。かな・英数字・記号は一から描き、漢字は OFL のデラゴシックを丸く作り直したもの(tools/font、FONTS.txt)
        Entry(name: PuffyCaption.fontName, label: "ぷにまるポップ"),
        Entry(name: "Keifont", label: "けいふぉんと"),
        Entry(name: "HachiMaruPop-Regular", label: "はちまるポップ"),
        Entry(name: "YuseiMagic-Regular", label: "油性マジック"),
        Entry(name: "MochiyPopOne-Regular", label: "もっちりポップ"),
        Entry(name: "KiwiMaru-Medium", label: "キウイ丸"),
        Entry(name: "ZenMaruGothic-Bold", label: "Zen丸ゴシック"),
        Entry(name: "RoundedMplus1c-Bold", label: "M PLUS Rounded"),
        Entry(name: "KosugiMaru-Regular", label: "小杉丸ゴシック"),
        Entry(name: "Yomogi-Regular", label: "よもぎ(手書き)"),
        Entry(name: "KleeOne-SemiBold", label: "クレー(手書き)"),
        Entry(name: "ZenKurenaido-Regular", label: "Zen紅道(筆)"),
        Entry(name: "PottaOne-Regular", label: "ポッタ(筆ポップ)"),
        Entry(name: "RocknRollOne-Regular", label: "ロックンロール"),
        Entry(name: "DelaGothicOne-Regular", label: "デラゴシック(極太)"),
        Entry(name: "DotGothic16-Regular", label: "ドットゴシック")
    ]

    /// 英語(かわいい・丸い・手書き)
    static let english: [Entry] = [
        // Instagram ストーリーの「Poster」(太い装飾セリフ。Instagram 専用で配布なし)に近いもの
        Entry(name: "Fraunces-Black", label: "Poster風 Fraunces"),
        Entry(name: "PlayfairDisplay-Black", label: "Poster風 Playfair"),
        Entry(name: "GravitasOne", label: "Poster風 Gravitas"),
        Entry(name: "Pacifico-Regular", label: "Pacifico"),
        Entry(name: "Fredoka-SemiBold", label: "Fredoka"),
        Entry(name: "Baloo2-Bold", label: "Baloo 2"),
        Entry(name: "Quicksand-Bold", label: "Quicksand"),
        Entry(name: "Comfortaa-Bold", label: "Comfortaa"),
        Entry(name: "Sniglet-ExtraBold", label: "Sniglet"),
        Entry(name: "Chewy-Regular", label: "Chewy"),
        Entry(name: "BubblegumSans-Regular", label: "Bubblegum Sans"),
        Entry(name: "Lobster-Regular", label: "Lobster"),
        Entry(name: "Caveat-Bold", label: "Caveat"),
        Entry(name: "PatrickHand-Regular", label: "Patrick Hand"),
        Entry(name: "GochiHand-Regular", label: "Gochi Hand"),
        Entry(name: "IndieFlower-Regular", label: "Indie Flower"),
        Entry(name: "AmaticSC-Bold", label: "Amatic SC")
    ]

    static var all: [Entry] { japanese + english }

    private static let lock = NSLock()
    private static var registered = false

    /// 名前のファイルだけを先に登録する(アプリの画面の文字に使うもの。最初の画面を描く前に要る)
    static func register(files: [String]) {
        for file in files {
            guard let url = Bundle.main.url(forResource: file, withExtension: "ttf")
                ?? Bundle.main.url(forResource: file, withExtension: "ttf", subdirectory: "Fonts") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// 同梱フォントをこのアプリ内に登録する(何度呼んでも 1 回だけ)
    static func registerAll() {
        lock.lock()
        if registered {
            lock.unlock()
            return
        }
        registered = true
        lock.unlock()
        let urls: [URL] = (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [])
            + (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? [])
        for url in urls {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}
