import XCTest
@testable import VideoEditor

// =====================================================================
// 話した言葉から、言い直し・言いよどみを見つける(SpokenTidy)の検査(1.12.139)。動画も音声認識も使わない。
// 例文を、決まった速さで話したことにして(日本語は 1 文字 0.13 秒)、切ったあとに残る言葉を確かめる。
//   - 「|」は言葉の区切り、「_0.7」は 0.7 秒の間。2 つ目は、切ったあとに残る言葉(nil は、どこも切らない)
//   - 音声認識の時刻は、前後の間まで伸びたり、少しずれたりする。そのときも、余計な所を切らないこと
// 期待の答えは、同じ決まりを別に書いたもの(Python)で出してある。
// =====================================================================

final class SpokenTidyTests: XCTestCase {

    private static let cases: [(spec: String, want: String?)] = [
        ("今日|は|浅草|に、 _0.7 今日|は|浅草|に|来て|います。",
         "今日は浅草に来ています。"),
        ("この、 _0.5 この|お店|は|とても|人気|が|あります。",
         "このお店はとても人気があります。"),
        ("まずは|こちら|の、 _0.9 まずは|こちら|の|ラーメン|を|食べます。",
         "まずはこちらのラーメンを食べます。"),
        ("この|お店|の|おすすめ|は、 _1.2 この|お店|の|おすすめ|は、|しょうゆ|ラーメン|です。",
         "このお店のおすすめは、しょうゆラーメンです。"),
        ("着きました。 _1.0 店内|は、 _0.4 店内|は|とても|静か|です。",
         "着きました。店内はとても静かです。"),
        ("今日|は _0.5 今日|は|浅草|に _0.6 今日|は|浅草|に|来て|います。",
         "今日は浅草に来ています。"),
        ("明日|から|旅行|に _0.4 えっと _0.4 明日|から|旅行|に|行って|きます。",
         "明日から旅行に行ってきます。"),
        ("成田|空港 _0.6 成田|空港|に|着いて|います。",
         "成田空港に着いています。"),
        ("こちら|の|商品|は|ですね _0.5 こちら|の|商品|は|千円|で|買えます。",
         nil),
        ("えー|今日|は|京都|駅|に _0.8 今日|は|京都|駅|に|来ました。",
         "今日は京都駅に来ました。"),
        ("次|の|お店|は|浅草|の、 _0.5 次|の|お店|は|浅草|に|ある|カフェ|です。",
         "次のお店は浅草にあるカフェです。"),
        ("この|カメラ|の|特徴|わ、 _0.6 この|カメラ|の|特徴|は、|軽い|こと|です。",
         nil),
        ("本日|は|新しい|カメラ|の|しょうかい、 _0.4 ごめんなさい。 _0.8 本日|は|新しい|カメラ|を|紹介|します。",
         "本日は新しいカメラを紹介します。"),
        ("この|まち|の|歴史|は|三百年|です。 _0.6 あ、|間違えた。 _0.7 この|まち|の|歴史|は|四百年|です。",
         "このまちの歴史は四百年です。"),
        ("こんにちは、|えー|噛んだ。 _0.6 こんにちは、|今日|は|よろしく|お願い|します。",
         nil),
        ("それでは|始め _0.5 もう一回。 _1.0 それでは|始めて|いきます。",
         "それでは始めていきます。"),
        ("この|お店|は|母|の|しり、|しりあ、|知り合い|が _0.4 すみません|ちょっと _0.9 この|お店|は|母|の|知り合い|が|やって|います。",
         "このお店は母の知り合いがやっています。"),
        ("えーと|弟|の|しょ、|しょう、|将棋|の|先生|が|作った _0.5 すみません _0.9 弟|の|将棋|の|先生|が|作った|棚|です。",
         "弟の将棋の先生が作った棚です。"),
        ("So |this |camera |is |really _0.5 sorry, _0.6 this |camera |is |really |light.",
         "this camera is really light."),
        ("えーと、 _0.4 今日|は|晴れ|です。",
         "今日は晴れです。"),
        ("値段|は、 _0.3 えっと、 _0.4 八百円|です。",
         "値段は、八百円です。"),
        ("次|に|行く|の|は、 _0.5 うーん、 _0.6 上野|です。",
         "次に行くのは、上野です。"),
        ("この|お店|は、 _0.2 あのー、 _0.3 とても|人気|が|あります。",
         "このお店は、とても人気があります。"),
        ("味|は _0.6 なんか _0.7 不思議|な|感じ|です。",
         "味はなんか不思議な感じです。"),
        ("その|道 _0.2 えっと、 _0.3 あのー、 _0.4 この|坂|は|急|です。",
         "その道この坂は急です。"),
        ("この|カフェ|は|駅|から|近い|です。 _1.2 この|カフェ|は|駅|から|近い|です。 _0.6 中|は|広い|です。",
         "このカフェは駅から近いです。中は広いです。"),
        ("その _0.5 その|お店|は|休み|でした。",
         "そのお店は休みでした。"),
        ("え|ー _0.5 次|は|駅|に|行きます。",
         "次は駅に行きます。"),
        ("えーと|今日|は|晴れ|です。",
         "えーと今日は晴れです。"),
        ("はい、 _0.5 はい、|どうぞ。",
         "はい、はい、どうぞ。"),
        ("すごい、 _0.4 すごい|きれい|だ|ね。",
         "すごい、すごいきれいだね。"),
        ("もっと _0.4 もっと|上|に|上げて。",
         "もっともっと上に上げて。"),
        ("見て、 _0.5 見て|これ。",
         "見て、見てこれ。"),
        ("ポチ _0.5 ポチ|おいで。",
         "ポチポチおいで。"),
        ("太郎 _0.6 太郎|こっち|向いて。",
         "太郎太郎こっち向いて。"),
        ("これ|食べる _0.4 これ|食べる|よ。",
         "これ食べるこれ食べるよ。"),
        ("これ|食べる？ _0.4 これ|食べる|の|は|初めて。",
         "これ食べる？これ食べるのは初めて。"),
        ("おいしい。 _0.8 おいしい|です|これ。",
         "おいしい。おいしいですこれ。"),
        ("ありがとう|ございます。 _0.6 ありがとう|ございます|本当|に。",
         "ありがとうございます。ありがとうございます本当に。"),
        ("一つ|目|の|お店|は、 _0.6 二つ|目|の|お店|は|カフェ|です。",
         "一つ目のお店は、二つ目のお店はカフェです。"),
        ("朝|は|和食|で、 _0.5 夜|は|洋食|で|した。",
         "朝は和食で、夜は洋食でした。"),
        ("右|に|行く|と|駅|で、 _0.5 左|に|行く|と|公園|です。",
         "右に行くと駅で、左に行くと公園です。"),
        ("うーん _0.5 おいしい！",
         "うーんおいしい！"),
        ("んー！ _0.4 これ|は|いい。",
         "んー！これはいい。"),
        ("いち _0.4 に _0.4 さん _0.4 に _0.4 に",
         "いちにさんにに"),
        ("一 _0.5 二 _0.5 三 _0.5 一 _0.5 二",
         "一二三一二"),
        ("どんどん _0.4 どんどん|入れて|いきます。",
         "どんどんどんどん入れていきます。"),
        ("どき _0.12 どき|する。",
         "どきどきする。"),
        ("あの|人|は _0.5 有名|です。",
         "あの人は有名です。"),
        ("あの _0.2 お店|が|好き。",
         "あのお店が好き。"),
        ("まあ _0.3 いい|か。",
         "まあいいか。"),
        ("行って|きます。 _1.0 行って|らっしゃい。",
         "行ってきます。行ってらっしゃい。"),
        ("今日|は|雨|です。 _1.0 今日|は|家|で|過ごします。",
         "今日は雨です。今日は家で過ごします。"),
        ("すみません。 _0.8 これ|ください。",
         "すみません。これください。"),
        ("今日|は|天気|が|いい|です|ね。 _1.0 すみません。 _0.8 今日|は|何時|まで|です|か？",
         "今日は天気がいいですね。すみません。今日は何時までですか？"),
        ("このお店|は|安い|です。 _0.5 もう一回|来たい。 _0.6 この|道|を|まっすぐ|行きます。",
         "このお店は安いです。もう一回来たい。この道をまっすぐ行きます。"),
        ("そうなん|です|よ。 _0.5 そうなん|です|よ|ね。",
         "そうなんですよ。そうなんですよね。"),
        ("ちょっと _0.5 ちょっと|待って。",
         "ちょっとちょっと待って。"),
        ("いい|天気|だ|ね _0.6 いい|天気|だ|ね|本当|に。",
         "いい天気だねいい天気だね本当に。"),
        ("でも _0.5 でも|さ|これ|は|違う。",
         "でもでもさこれは違う。"),
        ("ご飯|が|できた|よ _0.6 ご飯|が|できた|よ|早く|おいで。",
         "ご飯ができたよご飯ができたよ早くおいで。"),
        ("赤い|の|が _0.4 青い|の|が|好き。",
         "赤いのが青いのが好き。"),
        ("大阪|に _3.0 大阪|に|戻り|ました。",
         "大阪に大阪に戻りました。"),
        ("ワン _0.3 ツー _0.3 ワン _0.3 ツー _0.3 スリー",
         "ワンツーワンツースリー"),
        ("はは _0.3 はは|は|面白い。",
         "ははははは面白い。"),
        ("どう|する|の _0.6 どう|する|の|これ。",
         "どうするのどうするのこれ。"),
        ("右足|を|前|に|出して。 _0.6 もう一回！ _0.6 右足|を|前|に|出して、|左足|を|後ろ|に。",
         "右足を前に出して。もう一回！右足を前に出して、左足を後ろに。"),
        ("いくよー！ _1.0 もう一回！ _0.8 いくよー|せーの！",
         "いくよー！もう一回！いくよーせーの！"),
        ("この|プリン|は|甘くて。 _0.6 ごめん|ね。 _0.6 この|プリン|は|あげない。",
         "このプリンは甘くて。ごめんね。このプリンはあげない。"),
        ("この|お店|は|安い|です。 _0.6 すみません。 _0.7 この|お店|は|予約|できます|か？",
         "このお店は安いです。すみません。このお店は予約できますか？"),
        ("赤い|ボタン|を|押します。 _0.8 青い|ボタン|を|押します。",
         "赤いボタンを押します。青いボタンを押します。"),
        ("春|は|桜|が、 _0.6 秋|は|紅葉|が|きれい|です。",
         "春は桜が、秋は紅葉がきれいです。"),
        ("これ|が|百円|で、 _0.5 これ|が|二百円|です。",
         "これが百円で、これが二百円です。"),
        ("ここ|に|塩|を、 _0.6 ここ|に|砂糖|を|入れます。",
         "ここに塩を、ここに砂糖を入れます。"),
        ("コタロウ _0.5 コタロウ|おいで。",
         "コタロウコタロウおいで。"),
        ("こんにちは _0.6 こんにちは|皆さん|元気|です|か？",
         "こんにちはこんにちは皆さん元気ですか？"),
        ("よろしく|お願い|します。 _0.8 よろしく|お願い|します。 _0.8 では|始めましょう。",
         "よろしくお願いします。よろしくお願いします。では始めましょう。"),
        ("こっち|来て _0.8 こっち|来て|よ。",
         "こっち来てこっち来てよ。"),
        ("えー、 _0.4 本当|に？",
         "えー、本当に？"),
        ("えー、 _0.5 すごい|ね。",
         "えー、すごいね。"),
        ("ポチ|が _0.6 えー _0.05 走って|いる。",
         "ポチがえー走っている。"),
        ("干し|芋 _0.4 干し|芋|みたい|な|味。",
         "干し芋干し芋みたいな味。"),
        ("Um, _0.3 so |today |we're _0.6 so |today |we're |going |to |visit, _0.3 uh, _0.4 the |old |town.",
         "so today we're going to visit,the old town."),
        ("I |think _0.4 I |think |we |should |go.",
         "I think we should go."),
        ("Thank |you. _0.5 Thank |you |so |much.",
         "Thank you.Thank you so much."),
        ("Come |here _0.5 come |here |boy.",
         "Come here come here boy."),
        ("Let's |go _0.5 let's |go |guys.",
         "Let's go let's go guys."),
        ("The |shop |opens |at |nine. _0.9 The |shop |opens |at |nine. _0.5 Let's |go |in.",
         "The shop opens at nine. Let's go in."),
        ("Buddy _0.5 Buddy |come |here.",
         "BuddyBuddy come here."),
        ("Wow, _0.4 wow |that's |big.",
         "Wow,wow that's big."),
        ("This |is |great! _0.5 This |is |great |food.",
         "This is great!This is great food."),
        // おわびの前に、自分に聞く「？」をはさんだ言い直し
        ("姉|の|せん、|せん|ぱ？ _0.4 先輩？ _0.4 が|撮って|くれた _0.5 ごめんなさい。 _0.7 姉|の|先輩|が|撮って|くれた|写真|です。",
         "姉の先輩が撮ってくれた写真です。"),
        ("この|駅|は、|何|線？ _0.5 銀座|線？ _0.4 の|駅|で _0.5 すみません|ちょっと _0.8 この|駅|は|銀座|線|の|駅|です。",
         "この駅は銀座線の駅です。"),
        // 言い終えた文を、おわびのあとにそっくり話し直した
        ("この|写真|は|姉|の|先輩|が|撮って|くれました。 _0.5 ごめんなさい。 _0.8 この|写真|は|姉|の|先輩|が|撮って|くれました、|お気に入り|の|一枚|です。",
         "この写真は姉の先輩が撮ってくれました、お気に入りの一枚です。"),
        ("This |camera |is |really |light |and |small. _0.5 sorry, _0.6 this |camera |is |really |light |and |small |too.",
         "this camera is really light and small too."),
        // 問いかけ・あやまり・声かけのあとの、似た言葉は残す
        ("この|パン|食べる？ _0.5 ごめん。 _0.6 この|パン|食べ|られない。", nil),
        ("この|席|は|空いて|います|か？ _0.5 すみません。 _0.6 この|席|は|空いて|います|か？", nil),
        ("いちご？ _0.4 と|メロン？ _0.5 すみません。 _0.6 いちご|と|メロン|ください。", nil),
        ("いちご？ _0.4 が|好き。 _0.5 ごめん。 _0.6 いちご|が|ない。", nil),
        ("腕|を|大きく|前|に|回して|いきます。 _0.6 もう一回。 _0.6 腕|を|大きく|前|に|回して|いきます。", nil),
        ("これ|おいしい？ _0.4 はい、 _0.5 ごめん。 _0.6 これ|おいしい|ね。", nil),
        ("明日|行く、 _0.4 いや、 _0.4 明後日|行く。", nil),
        ("本当|に、 _0.5 本当|に|おいしい。", nil)
    ]

    /// 認識した言葉の時刻の付き方
    private enum Style {
        /// 音のとおり
        case exact
        /// 間を、前の言葉が飲み込む
        case previous
        /// 間を、次の言葉が飲み込む
        case next
    }

    /// 決まった乱数(毎回同じ)
    private struct Dice {
        var state: UInt64
        mutating func next() -> Double {
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z = z ^ (z >> 31)
            return Double(z >> 11) / 9_007_199_254_740_992.0
        }
        mutating func between(_ range: Double) -> Double { (next() * 2 - 1) * range }
    }

    private struct Talk {
        /// ほんとうの時刻
        var truth: [TimedToken] = []
        /// 認識した時刻(style・ずれ)
        var words: [TimedToken] = []
        var quiet: [ClosedRange<Double>] = []
        var end = 0.0
    }

    private func makeTalk(_ spec: String, style: Style = .exact, shift: Double = 0, dice: inout Dice) -> Talk {
        var result = Talk()
        var t = 0.3
        result.quiet.append(0.0...0.3)
        // 「_0.7」と、そのほかに分ける
        var pieces: [String] = []
        var current = ""
        for character in spec {
            let isPause = current.hasPrefix("_")
            if character == "_" || (isPause && !(character.isNumber || character == ".")) {
                pieces.append(current)
                current = ""
            }
            current.append(character)
        }
        pieces.append(current)
        for piece in pieces {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("_") {
                let length = Double(trimmed.dropFirst()) ?? 0
                result.quiet.append(t...(t + length))
                t += length
                continue
            }
            for word in trimmed.split(separator: "|").map(String.init) {
                let count = Double(max(1, SpokenTidy.normalized(word).count))
                let length = SpokenTidy.hasJapanese(word) ? 0.13 * count : 0.07 * count + 0.05
                result.truth.append(TimedToken(text: word, start: t, end: t + length))
                t += length
            }
        }
        result.quiet.append(t...(t + 0.5))
        result.end = t + 0.5
        result.words = result.truth
        let count = result.words.count
        switch style {
        case .exact:
            break
        case .previous:
            for k in 0..<max(0, count - 1) { result.words[k].end = result.words[k + 1].start }
        case .next:
            for k in stride(from: 1, to: count, by: 1) { result.words[k].start = result.words[k - 1].end }
        }
        if shift > 0 {
            for k in 0..<count {
                result.words[k].start += dice.between(shift)
                result.words[k].end = max(result.words[k].start + 0.03, result.words[k].end + dice.between(shift))
            }
            for k in stride(from: 1, to: count, by: 1) {
                result.words[k].start = max(result.words[k].start, result.words[k - 1].start + 0.01)
                result.words[k].end = max(result.words[k].end, result.words[k].start + 0.03)
            }
        }
        return result
    }

    /// 切ったあとに残る言葉。言葉の途中で切っていたら失敗にする
    private func rest(_ talk: Talk, _ drops: [SpokenTidy.Drop], _ note: String) -> String {
        var kept: [String] = []
        for word in talk.truth {
            let middle = (word.start + word.end) / 2
            var isGone = false
            for drop in drops {
                if min(word.end, drop.end) - max(word.start, drop.start) > 0.02 {
                    XCTAssertTrue(word.start >= drop.start - 0.02 && word.end <= drop.end + 0.02,
                                  "「\(word.text)」の途中で切った: \(note)")
                }
                if middle >= drop.start - 0.02, middle <= drop.end + 0.02 { isGone = true }
            }
            if !isGone { kept.append(word.text) }
        }
        return SpokenTidy.normalized(kept.joined())
    }

    private struct Score {
        var right = 0
        var tooMuch: [String] = []
        var missed: [String] = []
    }

    private func score(style: Style, shift: Double = 0) -> Score {
        var result = Score()
        var dice = Dice(state: 7)
        for item in Self.cases {
            let talk = makeTalk(item.spec, style: style, shift: shift, dice: &dice)
            let drops = SpokenTidy.find(words: talk.words, quiet: talk.quiet, lower: 0, upper: talk.end)
            let left = rest(talk, drops, item.spec)
            let want = SpokenTidy.normalized(item.want ?? talk.truth.map { $0.text }.joined())
            if left == want {
                result.right += 1
            } else if left.count < want.count {
                result.tooMuch.append("\(item.spec) → \(left)")
            } else {
                result.missed.append("\(item.spec) → \(left)")
            }
        }
        return result
    }

    /// 言葉の時刻が正しいとき・間を前後の言葉が飲み込んだときは、全部の例文が思ったとおりになる
    func test01_everySentenceIsTidiedAsExpected() {
        for style in [Style.exact, .previous, .next] {
            let result = score(style: style)
            XCTAssertEqual(result.tooMuch, [], "切ってはいけない言葉を切った(\(style))")
            XCTAssertEqual(result.missed, [], "切るはずの所が残った(\(style))")
            XCTAssertEqual(result.right, Self.cases.count)
        }
    }

    /// 言葉の時刻がずれても、切ってはいけない言葉は切らない(見つけられない所が少し増えるのはよい)
    func test02_shiftedTimesNeverCutTooMuch() {
        let trials: [(style: Style, shift: Double, allowed: Int)] = [
            (style: .exact, shift: 0.08, allowed: 1), (style: .previous, shift: 0.08, allowed: 2),
            (style: .next, shift: 0.08, allowed: 1), (style: .exact, shift: 0.15, allowed: 4),
            (style: .previous, shift: 0.15, allowed: 6)
        ]
        for trial in trials {
            let result = score(style: trial.style, shift: trial.shift)
            XCTAssertEqual(result.tooMuch, [], "切ってはいけない言葉を切った(\(trial.style)・\(trial.shift) 秒)")
            XCTAssertLessThanOrEqual(result.missed.count, trial.allowed, "\(trial.style)・\(trial.shift) 秒: \(result.missed)")
        }
    }

    /// 切る所の時刻: 音の始まり・終わりと、前後の音の端
    func test03_dropTimes() throws {
        var dice = Dice(state: 1)
        let talk = makeTalk("着きました。 _1.0 店内|は、 _0.4 店内|は|とても|静か|です。", dice: &dice)
        let drops = SpokenTidy.find(words: talk.words, quiet: talk.quiet, lower: 0, upper: talk.end)
        XCTAssertEqual(drops.count, 1)
        let drop = try XCTUnwrap(drops.first)
        XCTAssertEqual(drop.kind, .retake)
        XCTAssertEqual(drop.before, talk.quiet[1].lowerBound, accuracy: 0.001)
        XCTAssertEqual(drop.start, talk.quiet[1].upperBound, accuracy: 0.001)
        XCTAssertEqual(drop.end, talk.quiet[2].lowerBound, accuracy: 0.001)
        XCTAssertEqual(drop.after, talk.quiet[2].upperBound, accuracy: 0.001)
    }

    /// 探すものは選べる。何も読めていない・音のない所が分からないときは、何も切らない
    func test04_optionsAndEmptyInput() {
        var dice = Dice(state: 1)
        let talk = makeTalk("えーと、 _0.4 今日|は _0.5 今日|は|晴れ|です。", dice: &dice)
        func kinds(_ options: SpokenTidy.Options) -> [SpokenTidy.Drop.Kind] {
            SpokenTidy.find(words: talk.words, quiet: talk.quiet, lower: 0, upper: talk.end, options: options).map { $0.kind }
        }
        XCTAssertEqual(kinds(.init(retakes: false, fillers: true)), [.filler])
        XCTAssertEqual(kinds(.init(retakes: true, fillers: false)), [.retake])
        XCTAssertEqual(kinds(.init(retakes: false, fillers: false)), [])
        // 続いた言いよどみと言い直しは、1 つにまとめる
        XCTAssertEqual(kinds(.init()), [.retake])
        XCTAssertEqual(SpokenTidy.find(words: [], quiet: talk.quiet, lower: 0, upper: talk.end), [])
        XCTAssertEqual(SpokenTidy.find(words: talk.words, quiet: [], lower: 0, upper: talk.end), [])
    }

    /// 使う範囲の外の言葉は見ない(トリミングした外側に、前の回がある)
    func test05_onlyInsideTheRange() {
        var dice = Dice(state: 1)
        let talk = makeTalk("今日|は|浅草|に、 _0.7 今日|は|浅草|に|来て|います。", dice: &dice)
        let from = talk.quiet[1].lowerBound + 0.2
        XCTAssertEqual(SpokenTidy.find(words: talk.words, quiet: talk.quiet, lower: from, upper: talk.end), [])
        XCTAssertEqual(SpokenTidy.find(words: talk.words, quiet: talk.quiet, lower: 0, upper: talk.end).count, 1)
    }

    /// 文字になっていない長い音は、言い直しの途中にあっても黙って切らない
    func test06_unreadSoundIsKept() {
        var dice = Dice(state: 1)
        var talk = makeTalk("この|お店|は|安い|です。 _0.6 あ、|間違えた。 _0.7 この|お店|は|高い|です。", dice: &dice)
        XCTAssertEqual(SpokenTidy.find(words: talk.words, quiet: talk.quiet, lower: 0, upper: talk.end).count, 1)
        // 前の回の言葉が、頭の 2 語しか読めていない
        talk.words.removeSubrange(2..<5)
        XCTAssertEqual(SpokenTidy.find(words: talk.words, quiet: talk.quiet, lower: 0, upper: talk.end), [])
    }

    /// 長い話を分ける所: 音のない所の真ん中。無ければ上限ちょうど
    func test07_partsEndInQuietPlaces() {
        let quiet: [ClosedRange<Double>] = [20.0...20.4, 35.0...35.6, 41.0...42.0, 49.0...49.3, 90.0...91.0]
        let parts = SpokenTidy.parts(from: 0, to: 120, limit: 50, quiet: quiet)
        XCTAssertEqual(parts.map { $0.start }, [0, 41.5, 90.5])
        XCTAssertEqual(parts.map { $0.end }, [41.5, 90.5, 120])
        let plain = SpokenTidy.parts(from: 10, to: 130, limit: 50, quiet: [])
        XCTAssertEqual(plain.map { $0.start }, [10, 60, 110])
        XCTAssertEqual(plain.map { $0.end }, [60, 110, 130])
        XCTAssertEqual(SpokenTidy.parts(from: 0, to: 30, limit: 50, quiet: quiet).count, 1)
        // 0.3 秒に満たない残りは読まない
        XCTAssertEqual(SpokenTidy.parts(from: 0, to: 50.2, limit: 50, quiet: []).count, 1)
        XCTAssertTrue(SpokenTidy.parts(from: 5, to: 5, limit: 50, quiet: []).isEmpty)
    }

    /// いろいろな言葉・間の並びで 3,000 通り探しても、切る所は順に並び、音のない所から音のない所までになっている
    func test08_manyTalksGiveCleanDrops() {
        var dice = Dice(state: 2026)
        let pool = ["今日|は", "今日|は|浅草|に", "えーと、", "えっと", "あのー", "ごめんなさい。", "間違えた。", "もう一回。", "この|お店|は",
                    "この|お店|は|とても|人気|です。", "はい、", "すごい！", "そして|次|に", "そして", "駅|から", "駅|から|近い|です。", "うーん",
                    "so |this |is ", "um, ", "so |this |is |good."]
        for trial in 0..<3000 {
            var spec = ""
            let count = 3 + Int(dice.next() * 10)
            for _ in 0..<count {
                spec += pool[min(pool.count - 1, Int(dice.next() * Double(pool.count)))]
                spec += String(format: " _%.2f ", 0.1 + dice.next() * dice.next() * 2.5)
            }
            let talk = makeTalk(spec, shift: trial % 2 == 0 ? 0 : 0.1, dice: &dice)
            let level = trial % 3 - 1
            let drops = SpokenTidy.find(words: talk.words, quiet: talk.quiet, lower: 0, upper: talk.end,
                                        options: SpokenTidy.Options(level: level))
            var edge = 0.0
            for drop in drops {
                XCTAssertGreaterThanOrEqual(drop.before, edge - 0.001, spec)
                XCTAssertGreaterThanOrEqual(drop.start, drop.before, spec)
                XCTAssertGreaterThan(drop.end, drop.start, spec)
                XCTAssertGreaterThanOrEqual(drop.after, drop.end, spec)
                XCTAssertLessThan(drop.after, talk.end - 0.05, "あとに話が無いのに切った: \(spec)")
                // 端は、音のない所の端と同じ
                XCTAssertTrue(talk.quiet.contains { abs($0.upperBound - drop.start) < 0.001 }, spec)
                XCTAssertTrue(talk.quiet.contains { abs($0.lowerBound - drop.end) < 0.001 }, spec)
                edge = drop.after
            }
            _ = rest(talk, drops, spec)
            // 決めきれない所も、順に並び、音のない所から音のない所までで、多くても 3 つ
            let doubts = SpokenTidy.doubts(words: talk.words, quiet: talk.quiet, lower: 0, upper: talk.end, level: level)
            XCTAssertLessThanOrEqual(doubts.count, 3, spec)
            var last = 0.0
            for doubt in doubts {
                XCTAssertGreaterThanOrEqual(doubt.start, last, spec)
                XCTAssertGreaterThanOrEqual(doubt.length, 1, spec)
                XCTAssertTrue(doubt.before <= doubt.start && doubt.start < doubt.end && doubt.end <= doubt.after, spec)
                XCTAssertLessThan(doubt.after, talk.end - 0.05, "あとに話が無い所を聞いた: \(spec)")
                XCTAssertTrue(talk.quiet.contains { abs($0.upperBound - doubt.start) < 0.001 }, spec)
                XCTAssertTrue(talk.quiet.contains { abs($0.lowerBound - doubt.end) < 0.001 }, spec)
                last = doubt.after
            }
        }
    }

    private func doubts(_ spec: String, level: Int = 0) -> [SpokenTidy.Doubt] {
        var dice = Dice(state: 1)
        let talk = makeTalk(spec, dice: &dice)
        return SpokenTidy.doubts(words: talk.words, quiet: talk.quiet, lower: 0, upper: talk.end, level: level)
    }

    /// 言葉を探しながら話して、同じ出だしに戻った所・言葉を探しているだけの所は、黙って切らずに聞く
    func test09_placesToAskAbout() throws {
        let again = "この|お菓子|は|京都|で|買った _0.5 えっと、 _0.4 何だっけ、 _0.6 何て|いう|んだっけ、 _0.8 あの、 _0.5 この|お菓子|は|京都|で|買った|生|八つ橋|です。"
        let first = try XCTUnwrap(doubts(again).first)
        XCTAssertEqual(doubts(again).map { $0.kind }, [.again])
        XCTAssertEqual(first.start, 0.3, accuracy: 0.01)
        XCTAssertEqual(first.after, 6.87, accuracy: 0.01)
        XCTAssertTrue(first.text.hasPrefix("このお菓子は京都で買った"), first.text)
        // 話そのもの(戻る前の回)は、自動では切らない
        var dice = Dice(state: 1)
        let talk = makeTalk(again, dice: &dice)
        let sure = SpokenTidy.find(words: talk.words, quiet: talk.quiet, lower: 0, upper: talk.end)
        XCTAssertEqual(Set(sure.map { $0.kind }), [.filler])

        let search = doubts("この|お菓子|の|名前|は _0.6 何|だっけ、 _0.8 出てこない、 _1.2 えーと、 _0.9 生|八つ橋|です。")
        XCTAssertEqual(search.map { $0.kind }, [.search])
        XCTAssertEqual(try XCTUnwrap(search.first).start, 2.07, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(search.first).after, 6.53, accuracy: 0.01)

        // 切り方が 1 つ強ければ言い直しとみる所。強めの人には、もう切ってあるので聞かない
        XCTAssertEqual(doubts("コタロウ _0.5 コタロウ|おいで。").map { $0.kind }, [.retake])
        XCTAssertEqual(doubts("コタロウ _0.5 コタロウ|おいで。", level: 1), [])
        XCTAssertEqual(doubts("The |name |of |this |place |is _0.5 what |was |it, _0.8 i |can't |remember, _1.0 um, _0.6 the |name |of |this |place |is |Riverside |Park.").map { $0.kind },
                       [.again])
    }

    /// ふつうの話には、聞く所を作らない
    func test10_ordinaryTalkIsNotAskedAbout() {
        XCTAssertEqual(doubts("今日|は|晴れ|です。 _1.0 ここ|が|入口|です。 _0.6 右|に|曲がります。"), [])
        XCTAssertEqual(doubts("あれ、|何だっけ。 _0.4 思い出した、|水族館|です。"), [])
        XCTAssertEqual(doubts("すごい、 _0.4 すごい|きれい|だ|ね。"), [])
        XCTAssertEqual(doubts(""), [])
        XCTAssertEqual(SpokenTidy.doubts(words: [], quiet: [0...1], lower: 0, upper: 5), [])
    }

    /// 声の区間から漏れた短い音のうち、言葉がかかっている所だけを、声として返す
    func test11_shortSpokenSounds() {
        let words = [TimedToken(text: "パン", start: 1.0, end: 1.6), TimedToken(text: "を", start: 1.6, end: 2.4),
                     TimedToken(text: "食べます", start: 3.0, end: 4.0)]
        // 1.6–1.9 秒と 2.2–3.0 秒は音がない。間の 1.9–2.2 秒に「を」、4.6–4.9 秒に物音がある
        let quiet: [ClosedRange<Double>] = [0...1.0, 1.6...1.9, 2.2...3.0, 4.0...4.6, 4.9...6.0]
        let sound: [ClosedRange<Double>] = [1.0...1.6, 3.0...4.0]
        let found = SpokenTidy.spokenIslands(words: words, quiet: quiet, sound: sound, lower: 0, upper: 6)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.lowerBound ?? 0, 1.9, accuracy: 0.001)
        XCTAssertEqual(found.first?.upperBound ?? 0, 2.2, accuracy: 0.001)
        // もう声に入っている所・言葉がない所・何も読めていないときは、何も足さない
        XCTAssertTrue(SpokenTidy.spokenIslands(words: words, quiet: quiet, sound: sound + [1.9...2.2], lower: 0, upper: 6).isEmpty)
        XCTAssertTrue(SpokenTidy.spokenIslands(words: [], quiet: quiet, sound: sound, lower: 0, upper: 6).isEmpty)
        XCTAssertTrue(SpokenTidy.spokenIslands(words: words, quiet: [], sound: sound, lower: 0, upper: 6).isEmpty)
        // 使う範囲の外は見ない
        XCTAssertTrue(SpokenTidy.spokenIslands(words: words, quiet: quiet, sound: sound, lower: 2.3, upper: 6).isEmpty)
    }
}
