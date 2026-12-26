import Foundation

// =====================================================================
// CaptionCleanup の検査(XCTest を使わない小さな本体。run.sh でコンパイルして実行する)。
// 1.12.76 までの不具合(31 分の動画で同じ文が 2 回続く・0.2 秒の「ご視聴ありがとうございました」が次の字幕と重なる)
// を再現する入力で、取り除かれること・重なりが残らないことを確かめる。
// 本当の繰り返し(「ハ」「ハ」「ハ」・長さ 0 の「20」「20」・「すごい！」「すごい！」)を消さないことも確かめる
// =====================================================================

@main
struct CaptionCleanupTests {
    static var failures = 0
    static var checks = 0

    static func expect(_ condition: Bool, _ message: String, file: String = #file, line: Int = #line) {
        checks += 1
        if !condition {
            failures += 1
            print("FAIL \(URL(fileURLWithPath: file).lastPathComponent):\(line): \(message)")
        }
    }

    static func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String,
                                          file: String = #file, line: Int = #line) {
        expect(actual == expected, "\(message) — got \(actual), expected \(expected)", file: file, line: line)
    }

    static func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.0001) -> Bool { abs(a - b) <= tolerance }

    static func cue(_ start: Double, _ end: Double, _ text: String, words: Bool = false) -> SubtitleCue {
        var result = SubtitleCue(start: start, end: end, text: text)
        if words {
            let middle = (start + end) / 2
            result.words = [SubtitleWord(text: String(text.prefix(2)), start: start, end: middle),
                            SubtitleWord(text: String(text.dropFirst(2)), start: middle, end: end)]
        }
        return result
    }

    /// 重なりが無く、時刻順で、どれも minimumDuration 以上か
    static func hasNoOverlap(_ cues: [SubtitleCue]) -> Bool {
        for i in cues.indices {
            if cues[i].end - cues[i].start < CaptionCleanup.minimumDuration - 0.0001 { return false }
            if i + 1 < cues.count, cues[i].end > cues[i + 1].start - CaptionCleanup.minimumGap + 0.0001 { return false }
        }
        return true
    }

    static func main() {
        testCommonMistakeMatching()
        testHallucinationsRemoved()
        testDuplicatesMerged()
        testShortRepeatsKept()
        testOverlapsResolved()
        testDuplicateTokens()
        testReportedScenario()
        testSameStartPair()
        testSortIsStable()
        testSoundAnnotations()
        testOutroInMiddle()
        print("\(checks - failures)/\(checks) checks passed")
        if failures > 0 {
            exit(1)
        }
    }

    // MARK: 定型文

    static func testCommonMistakeMatching() {
        expect(CaptionIssueCheck.isCommonMistake("ご視聴ありがとうございました"), "定型文そのもの")
        expect(CaptionIssueCheck.isCommonMistake("ご視聴ありがとうございました。"), "句点付き")
        expect(CaptionIssueCheck.isCommonMistake("Thanks for watching!"), "英語・大文字小文字と記号")
        expect(CaptionIssueCheck.isCommonMistake("チャンネル登録お願いします"), "少し付いていても定型文")
        expect(!CaptionIssueCheck.isCommonMistake("今日は皆さんにご視聴ありがとうございましたと伝えたくて動画を撮りました"),
               "長い文の中に含まれるだけなら定型文ではない")
        expect(!CaptionIssueCheck.isCommonMistake("おはようございます"), "ふつうの文")
        expect(!CaptionIssueCheck.isCommonMistake("   "), "空")
    }

    static func testHallucinationsRemoved() {
        let input = [
            cue(0.0, 2.0, "おはようございます"),
            cue(306.2, 306.4, "ご視聴ありがとうございました"),      // 0.2 秒 → 捨てる
            cue(306.45, 310.0, "今日は天気がいいですね"),
            cue(320.0, 330.0, "ご視聴ありがとうございました"),      // 長くて重ならない → 残す(要確認のまま)
            cue(340.0, 346.0, "ご視聴ありがとうございました"),      // 長いが次と重なる → 捨てる
            cue(340.5, 343.0, "次の話題です"),
        ]
        let (result, removed) = CaptionCleanup.removeHallucinations(input)
        expectEqual(removed, 2, "0.2 秒のものと重なるものを捨てる")
        expectEqual(result.map { $0.text },
                    ["おはようございます", "今日は天気がいいですね", "ご視聴ありがとうございました", "次の話題です"],
                    "残る字幕")
        expect(near(result[2].start, 320.0), "長くて重ならない定型文は残す")

        // 定型文でない短い字幕は捨てない(短すぎるのは要確認で知らせるだけ)
        let short = [cue(1.0, 1.2, "はい")]
        expectEqual(CaptionCleanup.removeHallucinations(short).removed, 0, "定型文でなければ短くても捨てない")
    }

    // MARK: 続く同じ文

    static func testDuplicatesMerged() {
        let input = [
            cue(0.0, 1.5, "おはようございます"),
            cue(1.5, 3.0, "おはようございます"),       // 直後 → ひとつに
            cue(10.0, 11.0, "12時39分です"),
            cue(11.3, 12.0, "12時39分です。"),        // 0.3 秒後・句点だけ違う → ひとつに
            cue(20.0, 21.0, "はい"),
            cue(22.0, 23.0, "はい"),                  // 1 秒空く → 別の字幕
            cue(30.0, 30.5, "あ"),
            cue(30.5, 31.0, "あ"),                    // 短い文(4 文字未満)は比べない
        ]
        let (result, removed) = CaptionCleanup.mergeDuplicates(input)
        expectEqual(removed, 2, "続く同じ文の数")
        expectEqual(result.count, 6, "残る字幕の数")
        expect(near(result[0].start, 0.0) && near(result[0].end, 3.0), "ひとつにした字幕は前の始まり〜遅い方の終わり")
        expectEqual(result[0].text, "おはようございます", "前の文を使う")
        expect(near(result[1].start, 10.0) && near(result[1].end, 12.0), "句点だけ違う文もひとつにする")
        expectEqual(result[1].text, "12時39分です", "前の文を使う(句点なし)")
        expectEqual(result[2].text, "はい", "間が空いた同じ文は残る")
        expectEqual(result[3].text, "はい", "間が空いた同じ文は残る")

        // 単語の時刻・要確認の言葉は前のものを引き継ぐ
        var first = cue(0.0, 1.0, "田中さんです", words: true)
        first.doubtfulWords = ["田中"]
        var second = cue(1.1, 2.0, "田中さんです")
        second.doubtfulWords = ["田中", "さん"]
        let merged = CaptionCleanup.mergeDuplicates([first, second]).cues
        expectEqual(merged.count, 1, "ひとつになる")
        expectEqual(merged[0].id, first.id, "前の字幕の id を保つ")
        expectEqual(merged[0].words.count, 2, "前の単語時刻を保つ")
        expectEqual(merged[0].doubtfulWords, ["田中", "さん"], "要確認の言葉は合わせる")
    }

    /// 短い本当の繰り返し(「すごい！」「すごい！」)は、0.5 秒以内に続いてもひとつにしない
    static func testShortRepeatsKept() {
        let input = [
            cue(40.0, 40.8, "すごい！"),
            cue(41.0, 41.8, "すごい！"),              // 0.2 秒後 → 本当に 2 回言った(3 文字)
            cue(42.0, 42.6, "やばい！"),
            cue(42.6, 43.2, "やばい！"),              // 直後 → 本当に 2 回言った(3 文字)
        ]
        let (result, removed) = CaptionCleanup.mergeDuplicates(input)
        expectEqual(removed, 0, "4 文字未満の文はひとつにしない")
        expectEqual(result.map { $0.text }, ["すごい！", "すごい！", "やばい！", "やばい！"], "短い繰り返しは残る")

        // 4 文字以上でも、「！」「？」で終わる短い声を続けて上げたものは残す
        let shouts = [cue(50.0, 50.8, "おいしい！"), cue(50.8, 51.6, "おいしい！"), cue(52.0, 52.6, "ほんとに？"), cue(52.7, 53.3, "ほんとに？")]
        expectEqual(CaptionCleanup.mergeDuplicates(shouts).removed, 0, "続けて上げた声は残る")
        // 時間が重なっている・印が無い・長い文は、同じ音を 2 度書き出したものとしてひとつにする
        expectEqual(CaptionCleanup.mergeDuplicates([cue(50.0, 50.8, "おいしい！"), cue(50.4, 51.2, "おいしい！")]).removed, 1, "重なっている声")
        expectEqual(CaptionCleanup.mergeDuplicates([cue(50.0, 50.8, "おいしい"), cue(50.8, 51.6, "おいしい！")]).removed, 1, "片方だけの印")
        expectEqual(CaptionCleanup.mergeDuplicates([cue(50.0, 52.0, "今日は本当に楽しかった！"), cue(52.0, 54.0, "今日は本当に楽しかった！")]).removed, 1, "長い文")
        expectEqual(CaptionCleanup.mergeDuplicates([cue(29.0, 29.9, "本当ですか？"), cue(30.0, 30.9, "本当ですか？")]).removed, 1, "窓の継ぎ目の、長めの問いかけ")
        // 言い終わる前に同じことをもう一度言った「声」は、2 度書き出したもの(字幕にした後では、重なりが見えない)
        let seam = [TimedToken(text: "行きます！", start: 29.0, end: 29.8), TimedToken(text: "行きます！", start: 29.6, end: 30.4)]
        expectEqual(CaptionCleanup.removeDuplicateTokens(seam).count, 1, "少し重なった同じ言葉")
        let twice = [TimedToken(text: "行きます！", start: 29.0, end: 29.8), TimedToken(text: "行きます！", start: 29.75, end: 30.5)]
        expectEqual(CaptionCleanup.removeDuplicateTokens(twice).count, 2, "続けて言った同じ言葉")

        let (cleaned, report) = CaptionCleanup.clean(input)
        expectEqual(cleaned.count, 4, "clean() でも残る")
        expectEqual(report, CaptionCleanup.Report(), "取り除いた数は 0")
    }

    // MARK: 重なり

    static func testOverlapsResolved() {
        // 同時に始まる 2 つの字幕(以前は前を 0.2 秒に縮めるだけで、重なったまま残っていた)
        let sameStart = [cue(312.0, 312.2, "ご視聴ありがとうございました"), cue(312.0, 313.5, "それでは始めます", words: true)]
        let resolved = CaptionCleanup.resolveOverlaps(sameStart)
        expect(hasNoOverlap(resolved), "重なりが残らない: \(resolved.map { ($0.start, $0.end) })")
        expectEqual(resolved.map { $0.text }, ["ご視聴ありがとうございました", "それでは始めます"], "順番を保つ")
        expect(near(resolved[0].end, 312.2), "前は最短表示まで")
        expect(near(resolved[1].start, 312.25), "次は前の終わり + 間から始まる")
        expect(near(resolved[1].end, 313.5), "次の終わりはそのまま")
        expect(resolved[1].words.allSatisfy { $0.start >= 312.25 - 0.0001 }, "ずらした字幕の単語も範囲に収める")

        // ふつうの重なり: 前を縮めるだけ
        let simple = [cue(0.0, 2.0, "最初の文"), cue(1.5, 3.0, "次の文")]
        let trimmed = CaptionCleanup.resolveOverlaps(simple)
        expect(near(trimmed[0].end, 1.45) && near(trimmed[1].start, 1.5), "前の終わりを次の始まりの手前まで縮める")

        // 重なっていなければ何も変えない
        let apart = [cue(0.0, 1.0, "一"), cue(2.0, 3.0, "二"), cue(4.0, 5.0, "三")]
        expectEqual(CaptionCleanup.resolveOverlaps(apart), apart, "重なりが無ければそのまま")

        // 3 つが同時に始まる・順番が入れ替わる場合も重なりが残らない
        let triple = [cue(10.0, 10.3, "一"), cue(10.0, 10.1, "二"), cue(10.1, 12.0, "三"), cue(10.0, 11.0, "四")]
        let tripleResolved = CaptionCleanup.resolveOverlaps(triple)
        expect(hasNoOverlap(tripleResolved), "3 つ以上の同時開始でも重なりが残らない: \(tripleResolved.map { ($0.start, $0.end) })")
        expectEqual(tripleResolved.count, 4, "字幕は減らない")
        expectEqual(Set(tripleResolved.map { $0.text }), Set(["一", "二", "三", "四"]), "文は失わない")

        // 時刻順に並べ直す
        let unsorted = [cue(5.0, 6.0, "後"), cue(1.0, 2.0, "先")]
        expectEqual(CaptionCleanup.resolveOverlaps(unsorted).map { $0.text }, ["先", "後"], "時刻順に並ぶ")
    }

    // MARK: 単語

    static func testDuplicateTokens() {
        let tokens = [
            TimedToken(text: "おはよう", start: 0.0, end: 0.5),
            TimedToken(text: "ございます", start: 0.5, end: 1.0),
            TimedToken(text: "おはよう", start: 0.05, end: 0.55),     // 窓の継ぎ目で同じ音声をもう一度 → 捨てる
            TimedToken(text: "ございます", start: 0.55, end: 1.0),
            TimedToken(text: "おはよう", start: 5.0, end: 5.5),       // 本当にもう一度言った → 残す
            TimedToken(text: "はい", start: 8.0, end: 8.0),
            TimedToken(text: "はい", start: 8.02, end: 8.02),         // 長さの無い単語は重なりで見分けられない → 残す
            TimedToken(text: "はい", start: 9.0, end: 9.0),
        ]
        let result = CaptionCleanup.removeDuplicateTokens(tokens)
        expectEqual(result.map { $0.text }, ["おはよう", "ございます", "おはよう", "はい", "はい", "はい"], "重なる同じ単語だけを捨てる")
        expect(zip(result, result.dropFirst()).allSatisfy { $0.start <= $1.start }, "時刻順")

        // 違う単語は重なっていても残す(Whisper の単語時刻はしばしば重なる)
        let different = [TimedToken(text: "今日", start: 0.0, end: 0.4), TimedToken(text: "は", start: 0.3, end: 0.5)]
        expectEqual(CaptionCleanup.removeDuplicateTokens(different).count, 2, "違う単語は残す")

        // 1 文字の単語は重なっていても比べない(笑い声の「ハ」「ハ」「ハ」など)
        let laugh = [TimedToken(text: "ハ", start: 2.0, end: 2.3), TimedToken(text: "ハ", start: 2.1, end: 2.4),
                     TimedToken(text: "ハ", start: 2.2, end: 2.5)]
        expectEqual(CaptionCleanup.removeDuplicateTokens(laugh).map { $0.text }, ["ハ", "ハ", "ハ"], "1 文字の単語は残す")

        // 長さの無い同じ単語が続いても残す(Whisper の単語時刻では、続けて言った「20」「20」がこうなることがある)
        let zeroLength = [TimedToken(text: "20", start: 10.0, end: 10.0), TimedToken(text: "20", start: 10.02, end: 10.02),
                          TimedToken(text: "年", start: 10.04, end: 10.3)]
        expectEqual(CaptionCleanup.removeDuplicateTokens(zeroLength).map { $0.text }, ["20", "20", "年"], "長さの無い同じ単語は残す")
    }

    // MARK: 報告された事例

    static func testReportedScenario() {
        // 31 分の動画(1.12.72〜1.12.76)で出た字幕を再現。時刻は 5:06.2 = 306.2 秒
        let input = [
            cue(0.0, 1.8, "おはようございます"),
            cue(1.8, 3.4, "おはようございます"),
            cue(3.5, 5.0, "12時39分です"),
            cue(5.0, 6.2, "12時39分です"),
            cue(6.3, 9.0, "今日の予定を話します"),
            cue(306.2, 306.4, "ご視聴ありがとうございました"),
            cue(306.45, 309.0, "ここからが本題です"),
            cue(312.0, 312.2, "ご視聴ありがとうございました"),
            cue(312.0, 313.5, "まず一つ目"),
        ]
        let (cues, report) = CaptionCleanup.clean(input)
        expectEqual(report.duplicates, 2, "同じ文 2 組")
        expectEqual(report.hallucinations, 2, "定型文 2 つ")
        expectEqual(report.total, 4, "合計")
        expectEqual(cues.map { $0.text },
                    ["おはようございます", "12時39分です", "今日の予定を話します", "ここからが本題です", "まず一つ目"],
                    "残る字幕")
        expect(hasNoOverlap(cues), "重なりが残らない: \(cues.map { ($0.start, $0.end) })")
        expect(near(cues[0].end, 3.4), "ひとつにした字幕は後ろの終わりまで")
        expect(near(cues[4].start, 312.0) && near(cues[4].end, 313.5), "本当の字幕の時刻は変わらない")

        // 問題のない字幕はまったく変えない
        let fine = [cue(0.0, 1.0, "一つ"), cue(1.2, 2.0, "二つ"), cue(2.5, 4.0, "三つ")]
        let (unchanged, none) = CaptionCleanup.clean(fine)
        expectEqual(unchanged, fine, "問題が無ければそのまま")
        expectEqual(none, CaptionCleanup.Report(), "取り除いた数は 0")
    }

    /// 同時に始まる定型文と本当の字幕(SubtitleSegmenter.segment() が返す形)。どちらが先に並んでも、
    /// 定型文だけを捨て、本当の字幕の始まりは変えない
    static func testSameStartPair() {
        let outro = "ご視聴ありがとうございました"
        // 定型文が先: adjustTiming が定型文を 0.2 秒に縮めている
        let outroFirst = [cue(312.0, 312.2, outro), cue(312.0, 313.5, "まず一つ目")]
        // 本当の字幕が先: adjustTiming が本当の字幕を 0.2 秒に縮め、定型文を読む時間ぶん延ばしている
        // (本当の字幕は 0.2 秒のまま残る。延ばすには SubtitleSegmenter の側で adjustTiming の前に定型文を捨てる必要がある)
        let realFirst = [cue(312.0, 312.2, "まず一つ目"), cue(312.0, 313.5, outro)]
        for (name, input) in [("定型文が先", outroFirst), ("本当の字幕が先", realFirst)] {
            let (cues, report) = CaptionCleanup.clean(input)
            expectEqual(report.hallucinations, 1, "\(name): 定型文を捨てる")
            expectEqual(cues.map { $0.text }, ["まず一つ目"], "\(name): 本当の字幕だけが残る")
            expect(cues.first.map { near($0.start, 312.0) } ?? false, "\(name): 本当の字幕の始まりは変わらない")
            expect(hasNoOverlap(cues), "\(name): 重なりが残らない: \(cues.map { ($0.start, $0.end) })")
        }
    }

    // MARK: 音の注釈(1.12.106 まで「音楽)」「楽)」「一同)」が字幕に残っていた)

    static func tokens(_ texts: [String]) -> [TimedToken] {
        texts.enumerated().map { index, text in
            TimedToken(text: text, start: Double(index), end: Double(index) + 0.5)
        }
    }

    static func texts(_ tokens: [TimedToken]) -> [String] { tokens.map { $0.text } }

    static func testSoundAnnotations() {
        // 開き括弧が単語 1 つで出て、中身が離れた単語に分かれている
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["今日は", "(", "音", "楽", ")", "行きます"]))),
                    ["今日は", "行きます"], "分かれた (音楽) を消す")
        // 1 つの単語の中の注釈
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["(笑)", "そうですね"]))),
                    ["そうですね"], "(笑) を消す")
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["(音楽)次", "へ"]))),
                    ["次", "へ"], "注釈のあとの文字は残す")
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["［音楽］", "（拍手）", "【歓声】", "はい"]))),
                    ["はい"], "全角・角括弧の注釈も消す")
        // 続く注釈と本文(報告された「一口の音)一同)正義」)
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["(", "一口の音", ")", "(", "一同", ")", "正義"]))),
                    ["正義"], "続く注釈を全部消す")
        // 開き括弧の無い閉じ括弧(前のピースで開いていた)
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["楽)", "こんにちは"]))),
                    ["こんにちは"], "閉じ括弧だけ残った注釈を消す")
        // 閉じないまま長く続くものは注釈ではない(開き括弧だけ消す)
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["(", "これは", "とても", "長い", "文章なので", "注釈ではない"]))),
                    ["これは", "とても", "長い", "文章なので", "注釈ではない"], "閉じない括弧は開き括弧だけ消す")
        // 文の途中の、注釈の言葉でない括弧は、話した言葉なので残す
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["あの店（駅前店）は", "休みです"]))),
                    ["あの店（駅前店）は", "休みです"], "話した言葉の括弧は残す")
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["会場は", "(", "二階", ")", "です"]))),
                    ["会場は", "(", "二階", ")", "です"], "分かれて届いた括弧も残す")
        // 文の途中でも、音や様子・話した人の名札は消す
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["それでね(笑い声)", "今日は(スタッフ)", "(ドアの音)", "おわり"]))),
                    ["それでね", "今日は", "おわり"], "文の途中の注釈を消す")
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["Okay [laughter]", "(speaking in foreign language)", "let's go"]))),
                    ["Okay", "let's go"], "英語の注釈を消す")
        // 文の始まりの括弧は、知らない音の注釈のことが多いので消す
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["そうです。", "(どんどん)", "はい"]))),
                    ["そうです。", "はい"], "文の始まりの括弧は消す")
        // 閉じ括弧だけが残っていて、前が長いときは、括弧だけを消す
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["駅前のお店は)", "休みです"]))),
                    ["駅前のお店は", "休みです"], "長い言葉は、閉じ括弧だけを消す")
        // ♪ は消して、歌詞は残す
        expectEqual(texts(CaptionCleanup.removeSoundAnnotations(tokens(["♪", "ラララ", "♪"]))),
                    ["ラララ"], "♪ を消す")
        // 括弧の無いトークンはそのまま(もともと句読点だけのトークンも残す)
        let plain = tokens(["はい", "、", "そうです", "。"])
        expectEqual(CaptionCleanup.removeSoundAnnotations(plain), plain, "括弧が無ければそのまま")
        // 時刻・自信度はそのまま
        var withConfidence = TimedToken(text: "(笑)はい", start: 3.0, end: 3.8)
        withConfidence.confidence = 0.9
        let kept = CaptionCleanup.removeSoundAnnotations([withConfidence])
        expect(kept.count == 1 && kept[0].text == "はい" && near(kept[0].start, 3.0) && near(kept[0].end, 3.8)
               && kept[0].confidence == 0.9, "残ったトークンの時刻と自信度は変えない")
    }

    // MARK: 動画の途中の締めの定型文

    static func testOutroInMiddle() {
        let input = [
            cue(0.0, 2.0, "おはようございます"),
            cue(351.4, 353.1, "ご視聴ありがとうございました"),   // 途中で 1.7 秒・重ならない → 捨てる
            cue(354.7, 360.2, "カフェオガワはメルボルンにあります"),
            cue(400.0, 403.0, "チャンネル登録お願いします"),     // 途中でも言うので残す
            cue(640.0, 652.0, "それではまた"),
            cue(652.5, 654.0, "ご視聴ありがとうございました"),   // 最後の 30 秒の中 → 残す
        ]
        let (result, removed) = CaptionCleanup.removeHallucinations(input)
        expectEqual(removed, 1, "途中の「ご視聴ありがとうございました」だけ捨てる")
        expectEqual(result.map { $0.text },
                    ["おはようございます", "カフェオガワはメルボルンにあります", "チャンネル登録お願いします",
                     "それではまた", "ご視聴ありがとうございました"], "残る字幕")
        expect(CaptionIssueCheck.isOutroMistake("ご視聴ありがとうございました。"), "締めの定型文")
        expect(!CaptionIssueCheck.isOutroMistake("チャンネル登録お願いします"), "チャンネル登録は締めの定型文ではない")
    }

    static func testSortIsStable() {
        let a = cue(1.0, 2.0, "A")
        let b = cue(1.0, 2.0, "B")
        let c = cue(0.5, 0.8, "C")
        expectEqual(CaptionCleanup.sortedByStart([a, b, c]).map { $0.text }, ["C", "A", "B"], "同じ始まりは元の順を保つ")
    }
}
