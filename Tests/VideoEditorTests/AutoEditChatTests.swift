import XCTest
@testable import VideoEditor

/// おまかせ編集の会話: 書いた文の読み取り(作品を使うテストは AutoEditChatProjectTests)
final class AutoEditChatTests: XCTestCase {
    private typealias Action = AutoEditChat.Action

    // MARK: 頼みを分ける

    func testPartsKeepQuotesAndNumbers() {
        XCTAssertEqual(AutoEditOrder.parts("30秒で、テンポよく。曲は明るく\n字幕も"), ["30秒で", "テンポよく", "曲は明るく", "字幕も"])
        XCTAssertEqual(AutoEditOrder.parts("タイトルは「海、山」で"), ["タイトルは「海、山」で"])
        XCTAssertEqual(AutoEditOrder.parts("1.5分で"), ["1.5分で"])
        XCTAssertEqual(AutoEditOrder.parts("Make it short, add captions."), ["Make it short", "add captions"])
        XCTAssertEqual(AutoEditOrder.parts(" 、。 "), [])
    }

    // MARK: 最初の頼み

    /// ふだんの頼みは、AI に頼まなくても作り始められる
    func testEverydayWishesNeedNoAI() {
        let wishes = [
            "おまかせで", "いい感じにまとめて", "いい感じにして", "かっこよくして", "おしゃれな感じで", "かわいい感じで", "楽しい感じにして", "エモい感じで",
            "旅行のVlogに", "沖縄旅行のVlog", "家族旅行の思い出", "子どもの誕生日", "結婚式の思い出を", "運動会の動画", "商品の紹介動画", "料理動画にして",
            "インスタ用に30秒で", "TikTok用に", "YouTubeに上げる動画", "ショート動画にして", "縦動画で", "リール用に15秒", "ドキュメンタリー風に",
            "テンポよく、明るい曲で", "ゆったりした感じで", "落ち着いた曲で", "BGMを付けて", "BGMなしで", "音楽はいらない", "曲はおしゃれに",
            "30秒で", "1分くらいで", "3分以内に", "短めに", "長めで", "全部使って", "2分半で",
            "見どころだけ", "いい所だけ", "いちばんいい所から始めて", "撮った順で", "笑顔の所を多めに", "話している所を中心に",
            "料理を多めに", "猫を中心に", "景色を多めに", "海を多めに",
            "字幕を付けて", "字幕も付けて", "テロップを入れて", "字幕はいらない", "言い直しを切って、字幕も付けて", "無言の所をカット", "間を詰めて", "えーとかを切って",
            "タイトルは「夏の思い出」", "色はそのままで", "明るくして", "曲は小さめで", "最初の5秒を切って",
            "Make it a 30 second short", "A travel vlog with happy music", "Make it snappy", "add captions", "no music", "a calm video of my trip",
            "Un vlog de viaje", "30 segundos, con música alegre", "sin música", "con subtítulos",
            "Um vlog de viagem", "30 segundos, com música alegre", "sem música", "com legendas",
        ]
        for wish in wishes {
            let reading = AutoEditOrder.reading(wish)
            XCTAssertEqual(reading.unread, [], wish)
            XCTAssertEqual(reading.unsupported, [], wish)
        }
    }

    /// 入力欄の例は、そのまま送っても読める
    func testExamplesAreUnderstood() {
        for example in AutoEditOrder.examples(aiCut: false) {
            let reading = AutoEditOrder.reading(example)
            XCTAssertEqual(reading.unread + reading.unsupported, [], example)
        }
        // 笑っている所を探せるのは AI だけなので、AI に頼めるときだけ見せる
        let content = AutoEditOrder.examples(aiCut: true).filter { !AutoEditOrder.reading($0).unread.isEmpty }
        XCTAssertEqual(content.count, 1)
        XCTAssertEqual(content.last, AutoEditOrder.examples(aiCut: true).last)
        for example in AutoEditChat.fixExamples {
            XCTAssertNotNil(AutoEditChat.actions(in: example), example)
        }
    }

    /// 中身を見ないと選べない頼みは、AI に頼むかを選んでもらう
    func testWishesAboutTheContentAreNotSkipped() {
        let scenes = [
            "笑っている所を多めに": "笑っている所", "犬が走っている所を多めに": "犬が走っている所", "おばあちゃんが話している所は残して": "おばあちゃんが話している所",
            "転んだシーンを最初に": "転んだシーン", "くしゃみを切って": "くしゃみ", "乾杯の場面だけ": "乾杯の場面",
        ]
        for (wish, name) in scenes {
            XCTAssertEqual(AutoEditOrder.reading(wish).scenes, [name], wish)
            XCTAssertEqual(AutoEditOrder.reading(wish).others, [], wish)
        }
        for wish in ["おばあちゃんに見せる用に", "彼女へのプレゼントにする", "先生に送るので真面目に"] {
            XCTAssertEqual(AutoEditOrder.reading(wish).others.count, 1, wish)
            XCTAssertEqual(AutoEditOrder.reading(wish).scenes, [], wish)
        }
        let mixed = AutoEditOrder.reading("30秒で、笑っている所を多めに、字幕も付けて")
        XCTAssertEqual(mixed.scenes, ["笑っている所"])
        XCTAssertEqual(mixed.others, [])
        XCTAssertTrue(mixed.wantsCaptions)
    }

    /// 会話ではできない編集は、AI に頼めるようには見せない
    func testEditsOutsideTheChatAreNamed() {
        for wish in ["モザイクをかけて", "スローモーションにして", "2倍速にして", "効果音を付けて", "文字を入れて", "字幕を大きくして", "字幕の色を変えて", "英語の字幕を付けて",
                     "手ブレを直して", "Blur the faces", "add a voice-over"] {
            let reading = AutoEditOrder.reading(wish)
            XCTAssertEqual(reading.unsupported.count, 1, wish)
            XCTAssertEqual(reading.unread, [], wish)
        }
    }

    func testReadsCaptionsLooksAndCutsOfTheFirstWish() {
        XCTAssertEqual(AutoEditOrder.reading("字幕を付けて").captions, true)
        XCTAssertEqual(AutoEditOrder.reading("字幕はいらない").captions, false)
        XCTAssertNil(AutoEditOrder.reading("30秒で").captions)
        let reading = AutoEditOrder.reading("30秒で、曲は小さめに、最初の5秒を切って")
        XCTAssertEqual(reading.touches, [.quieterMusic])
        XCTAssertEqual(reading.cuts, [.first(5)])
    }

    // MARK: できあがりの直し

    func testFixesThatFinishOnTheSpot() {
        let table: [(Action, [String])] = [
            (.quick(.shorter), ["短く", "もう少し短く", "もっと短くして", "もうちょっと短くしてください", "短くできますか?", "長い", "長すぎる", "ちょっと長いかも", "短めがいいです",
                                "動画をもう少し短くしてほしい", "too long", "make it shorter please", "más corto", "mais curto"]),
            (.quick(.longer), ["長く", "もう少し長くして", "短い", "短すぎます", "もっと長い方がいい", "もっと長い", "make it longer", "más largo", "mais longo"]),
            (.quick(.faster), ["テンポよく", "テンポを上げて", "もっとテンポよくして", "テンポが悪い", "テンポが遅い", "間延びしてる", "だるい", "もっと速く", "faster", "más rápido"]),
            (.quick(.slower), ["ゆっくり", "もっとゆったりして", "速すぎる", "テンポが速すぎる", "慌ただしい", "slower", "mais devagar"]),
            (.undo, ["元に戻して", "戻して", "やっぱり戻して", "元に戻してください", "取り消して", "さっきの方がよかった", "前のがいい", "undo", "deshacer", "desfazer"]),
            (.export, ["保存", "保存して", "書き出して", "これでいい", "これでOK", "完成", "save it", "guardar", "salvar"]),
            (.cuts, ["切った場面を見せて", "切った場面", "show cut scenes"]),
            (.restart, ["やり直して", "作り直して", "もう一度作り直して", "最初からやり直して", "start over"]),
            (.captions, ["字幕を付けて", "字幕つけて", "テロップを入れて", "字幕ほしい", "add captions", "pon subtítulos", "coloca legendas"]),
            (.noCaptions, ["字幕を消して", "字幕はいらない", "字幕なしで", "remove the captions", "quita los subtítulos", "tira as legendas"]),
            (.song(nil), ["曲を変えて", "別の曲にして", "BGMを変えて", "曲が合わない", "違う曲がいい", "change the music", "another song", "cambia la música", "troca a música"]),
            (.song(.bright), ["もっと明るい曲に", "明るい曲に変えて", "もっと楽しい感じに"]),
            (.song(.calm), ["静かな曲がいい", "落ち着いた曲にして"]),
            (.noSong, ["曲を消して", "BGMなしで", "音楽はいらない", "no music", "sin música", "sem música"]),
            (.touch(.brighter), ["明るくして", "もっと明るく", "暗い", "画面が暗すぎる", "make it brighter"]),
            (.touch(.darker), ["暗くして", "明るすぎる", "まぶしい"]),
            (.touch(.vivid), ["色を鮮やかにして", "もっと色を濃く", "more vivid"]),
            (.touch(.mono), ["白黒にして", "モノクロで", "black and white"]),
            (.touch(.quieterMusic), ["曲を小さくして", "BGMがうるさい", "曲が大きすぎる", "BGMの音量を下げて", "音楽は小さめに", "the music is too loud"]),
            (.touch(.louderMusic), ["曲を大きくして", "BGMが小さい", "BGMの音量を上げて"]),
            (.touch(.louderVoice), ["声を大きくして", "声が聞こえない", "声が小さい", "声が聞き取りにくい"]),
            (.touch(.shape(.portrait9x16)), ["縦にして", "縦向きにして", "縦動画にして", "動画を縦にして", "make it vertical"]),
            (.touch(.shape(.landscape16x9)), ["横にして", "横向きに", "landscape"]),
            (.touch(.shape(.square)), ["正方形にして", "make it square"]),
            (.cut(.first(5)), ["最初の5秒を切って", "最初の5秒はいらない", "冒頭5秒をカットして", "最初の5秒くらいを消して", "cut the first 5 seconds", "quita los primeros 5 segundos",
                               "corte os primeiros 5 segundos"]),
            (.cut(.last(3)), ["最後の3秒を切って", "ラスト3秒カット", "終わりの3秒を削って", "cut the last 3 seconds"]),
            (.cut(.between(70, 80)), ["1分10秒から1分20秒を切って", "1分10秒から1分20秒までを消して", "1:10から1:20をカット", "1分10秒〜1分20秒を切って"]),
            (.cut(.between(10, 15)), ["10秒から15秒を切って", "10秒〜15秒を消して", "10秒から15秒までカットして"]),
            (.thanks, ["ありがとう", "いいね", "いい感じ!", "最高です", "OK", "great", "gracias", "obrigado"]),
        ]
        for (action, wishes) in table {
            for wish in wishes {
                XCTAssertEqual(AutoEditChat.actions(in: wish), [action], wish)
            }
        }
    }

    /// 2 つ以上の頼みは、書いた順に行う
    func testSeveralFixesInOneMessage() {
        XCTAssertEqual(AutoEditChat.actions(in: "もう少し短く、字幕を付けて"), [.quick(.shorter), .captions])
        XCTAssertEqual(AutoEditChat.actions(in: "いいね。曲を変えて"), [.song(nil)])
        XCTAssertEqual(AutoEditChat.actions(in: "明るくして、BGMを小さくして、よろしくお願いします"), [.touch(.brighter), .touch(.quieterMusic)])
        XCTAssertEqual(AutoEditChat.actions(in: "短く、もっと短く"), [.quick(.shorter)])
    }

    /// 作り直しが要る頼みや、読めない頼みが 1 つでもあれば、その場では終わらせない
    func testOtherFixesAreNotFinishedOnTheSpot() {
        for wish in ["料理を多めに", "30秒にして", "1分に短くして", "あと10秒短く", "もう少し短く、笑っている所を多めに", "モザイクをかけて", "旅行のVlogに", "顔を多めに",
                     "タイトルは「夏」", "犬の所を切って", "短くしすぎないで", "", "、"] {
            XCTAssertNil(AutoEditChat.actions(in: wish), wish)
        }
    }

    /// ボタンの文は、そのまま書いても同じ意味になる
    func testButtonLabelsAreUnderstoodAsText() {
        for change in AutoEditTalk.QuickChange.allCases {
            XCTAssertEqual(AutoEditChat.actions(in: change.label), [.quick(change)], change.label)
        }
    }

    func testQuestionsAreToldApartFromWishes() {
        for text in ["どうやって保存するの?", "これは何ですか?", "いくらかかりますか?", "使い方は?", "How do I save it?", "¿Cómo lo guardo?", "Como eu salvo?"] {
            XCTAssertTrue(AutoEditChat.isQuestion(text), text)
        }
        for text in ["短くできますか?", "もう少し短くしてもらえますか?", "明るくなりませんか?", "30秒にできる?", "短くして", "Can you make it shorter?"] {
            XCTAssertFalse(AutoEditChat.isQuestion(text), text)
        }
    }

    // MARK: 切る時刻

    func testCutRangesStayInsideTheMovie() {
        XCTAssertEqual(AutoEditChat.Cut.first(5).range(in: 30).map { [$0.start, $0.end] }, [0, 5])
        XCTAssertEqual(AutoEditChat.Cut.last(5).range(in: 30).map { [$0.start, $0.end] }, [25, 30])
        XCTAssertEqual(AutoEditChat.Cut.between(10, 60).range(in: 30).map { [$0.start, $0.end] }, [10, 30])
        // 何も残らない・もう無い所
        XCTAssertNil(AutoEditChat.Cut.first(30).range(in: 30))
        XCTAssertNil(AutoEditChat.Cut.first(29.5).range(in: 30))
        XCTAssertNil(AutoEditChat.Cut.between(40, 50).range(in: 30))
    }

    // MARK: 会話に出す文

    func testConversationKeepsOneResultAtTheBottom() {
        var chat = AutoEditChat()
        chat.say("30秒で", as: .user)
        chat.say("できました。")
        chat.showResult()
        chat.say("もう少し短く", as: .user)
        chat.say("短くしました。")
        chat.showResult()
        XCTAssertEqual(chat.lines.filter { $0.speaker == .result }.count, 1)
        XCTAssertEqual(chat.lines.last?.speaker, .result)
        XCTAssertEqual(chat.stage, .result)
        chat.hideResult()
        XCTAssertFalse(chat.lines.contains { $0.speaker == .result })
        XCTAssertEqual(chat.lines.count, 4)
    }

    func testDoesNotRepeatTheSameTrouble() {
        var chat = AutoEditChat()
        chat.say("通信できませんでした。", as: .trouble)
        chat.say("通信できませんでした。", as: .trouble)
        XCTAssertEqual(chat.lines.count, 1)
        // 同じ頼みは、2 回書いてもそのまま出す
        chat.say("もう少し短く", as: .user)
        chat.say("もう少し短く", as: .user)
        XCTAssertEqual(chat.lines.count, 3)
        chat.say("  ")
        XCTAssertEqual(chat.lines.count, 3)
    }

    func testRobotFaceIsShownOncePerTurn() {
        var chat = AutoEditChat()
        chat.say("30秒で", as: .user)
        chat.say("動画を送れませんでした。", as: .trouble)
        chat.say("ポイントは使っていません。")
        chat.say("もう一度", as: .user)
        chat.say("できました。")
        XCTAssertEqual(chat.lines.filter { $0.speaker != .user }.map { chat.startsTurn($0) }, [true, false, true])
    }

    func testRowsShowWhatWasMissedFirst() {
        func request(_ text: String, _ result: AutoEditReport.Request.Result) -> AutoEditReport.Request {
            AutoEditReport.Request(request: text, result: result, note: "")
        }
        let rows = AutoEditChat.rows([
            request("長さ", .done), request("テンポ", .read), request("笑っている所", .notDone), request("字幕を付ける", .done), request("犬", .partly), request(" ", .notDone),
        ])
        XCTAssertEqual(rows.map(\.text), ["笑っている所", "犬", "長さ"])
        XCTAssertEqual(AutoEditChat.rows([request("テンポ", .read)]), [])
    }

    func testWorkingTextFollowsTheRealSteps() {
        XCTAssertNotEqual(AutoEditChat.workingText(fraction: 0, usesAI: false), AutoEditChat.workingText(fraction: 0.2, usesAI: false))
        XCTAssertNotEqual(AutoEditChat.workingText(fraction: 0.3, usesAI: true), AutoEditChat.workingText(fraction: 0.3, usesAI: false))
        XCTAssertEqual(AutoEditChat.workingText(fraction: 0.6, usesAI: true), AutoEditChat.workingText(fraction: 0.6, usesAI: false))
        XCTAssertEqual(AutoEditChat.workingText(fraction: 0.9, usesAI: true, title: "字幕を作っています。"), "字幕を作っています。")
        // AI の答えを待っている間は、進み具合を出さない
        XCTAssertNil(AutoEditChat.shownFraction(0.3, usesAI: true))
        XCTAssertEqual(AutoEditChat.shownFraction(0.3, usesAI: false), 0.3)
        XCTAssertEqual(AutoEditChat.shownFraction(0.5, usesAI: true), 0.5)
        XCTAssertNil(AutoEditChat.shownFraction(nil, usesAI: false))
    }
}
