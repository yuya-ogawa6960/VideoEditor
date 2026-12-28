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
        // つなぎの言葉だけの所は、頼みではない
        XCTAssertEqual(AutoEditOrder.parts("もっと暗く。あと、字幕も。お願いします"), ["もっと暗く", "字幕も"])
        // 「、」を打たずに続けて書いたとき
        XCTAssertEqual(AutoEditOrder.parts("字幕をつけて笑っている所を多めに"), ["字幕をつけて", "笑っている所を多めに"])
        XCTAssertEqual(AutoEditOrder.parts("30秒で明るい曲にして字幕もつけて"), ["30秒で明るい曲にして", "字幕もつけて"])
        XCTAssertEqual(AutoEditOrder.parts("最初の5秒を切ってもう少し短くして"), ["最初の5秒を切って", "もう少し短くして"])
        XCTAssertEqual(AutoEditOrder.parts("字幕をつけてはじめの5秒を切って"), ["字幕をつけて", "はじめの5秒を切って"])
        for whole in ["字幕をつけてください", "短くしてほしいです", "明るくしてもらえますか", "料理をしている所を残して", "曲を変えてみて", "タイトルは「元気にして行こう」", "どうして短いの",
                      "大切にしていた犬の動画", "撮影をしてきた動画", "字幕をつけておいて", "もっと楽しくしてもらって"] {
            XCTAssertEqual(AutoEditOrder.parts(whole), [whole])
        }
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
            "ツーリング動画", "釣りの動画を作って", "部活の動画にして", "犬の動画", "昨日撮った動画をまとめて", "自己紹介動画", "友達の結婚式のムービー",
            "音ハメして", "曲に合わせて", "音楽に合わせてカットして", "無駄な所を切って", "いらない部分をカットして", "つまらない所は切って", "手ブレしている所を切って",
            "しゃべってる所だけ残して", "喋っている所を中心に", "黙っている所を切って", "NGシーンをカットして", "もっと派手に", "盛り上げて", "笑えるように",
            "動画に合う曲にして", "いい曲で", "EDMで", "音を大きくして", "音なしで", "文字起こしして", "字幕をつけて30秒で", "タイトルなしで",
            "ピアノの発表会", "音楽フェスの思い出", "キャンプ", "友達とディズニー", "富士山に登った", "家族で海に行ったときの動画", "切り抜き動画にして", "USJ",
            "そこそこ短めに", "半分くらいの長さで", "上品に", "クールな感じで", "豪華にして", "爽やかに", "ほのぼのした感じで", "クラシックで", "怖い感じにして",
            "AIで作って", "AIに任せる", "曲を切って", "インスタに載せたい", "ここ最近の動画をまとめて",
            "a cooking video", "a video of my birthday", "cut the boring parts", "add subtitles", "un vídeo de mi perro", "um vídeo da viagem",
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

    /// 大きな問いかけは、言葉の途中で 2 行に分かれない
    func testBreaksTheQuestionBetweenWords() {
        XCTAssertEqual(AutoEditChat.twoLines("どんな動画にしますか？"), "どんな動画に\nしますか？")
        XCTAssertEqual(AutoEditChat.twoLines("この場面をどうしますか？"), "この場面を\nどうしますか？")
        XCTAssertEqual(AutoEditChat.twoLines("「カフェの日記」の型で作ります。"), "「カフェの日記」の\n型で作ります。")
        XCTAssertNil(AutoEditChat.twoLines("What kind of video do you want?"))
        XCTAssertNil(AutoEditChat.twoLines(""))
    }

    /// クリップ 1 つのときに変えられるのは、長さ・テンポ・残す所だけ。ほかの頼みは、編集画面でできると伝える
    func testReadsWishesForOneClip() {
        let wishes = AutoEditOrder.clipExamples + [
            "半分に", "もっと短く", "テンポよく", "3秒にして", "いい所だけ", "料理を多めに", "話を中心に", "ゆっくり見せて",
            "Mostly talking", "Make it 10 seconds", "Mostly faces", "More of the talking parts", "Half as long", "Just the best parts",
            "Sobre todo hablando", "Que dure 10 segundos", "Sobre todo rostros", "Más momentos hablando",
            "Principalmente falando", "Com 10 segundos", "Principalmente rostos", "Mais cenas com rostos",
        ]
        for wish in wishes {
            let reading = AutoEditOrder.reading(wish, inClip: true)
            XCTAssertEqual(reading.unread + reading.unsupported + reading.unclear, [], wish)
        }
        for wish in ["字幕をつけて", "字幕を消して", "BGMなしで", "曲を変えて", "ジャズっぽい曲に", "明るくして", "正方形にして", "タイトルは「夏」",
                     "最初の5秒を切って", "10秒から15秒を切って", "ここを切って", "言い直しを切って", "無言の所を切って", "トランジションを入れて",
                     "モザイクをかけて", "撮った順に並べて", "add captions", "no music", "Cut the first 5 seconds", "sin música", "con subtítulos",
                     "Corte os primeiros 5 segundos"] {
            XCTAssertEqual(AutoEditOrder.reading(wish, inClip: true).unsupported.count, 1, wish)
            XCTAssertTrue(AutoEditOrder.reading(wish, inClip: true).unread.isEmpty, wish)
        }
        XCTAssertEqual(AutoEditOrder.reading("字幕をつけて、半分に", inClip: true).unsupported, ["字幕をつけて"])
        XCTAssertEqual(AutoEditOrder.reading("笑っている所を多めに", inClip: true).scenes, ["笑っている所"])
        XCTAssertEqual(AutoEditChatSuggestion.chips(forClip: true), [.half, .snappy])
        XCTAssertEqual(AutoEditChatSuggestion.chips(forClip: false), [.short, .snappy])
    }

    /// 画面に出す例は、どの言語の訳でも読める(テストは 1 つの言語でしか動かないので、訳をそのまま書く)
    func testExamplesAreUnderstoodInEveryLanguage() {
        for example in ["A 1-minute trip recap", "Snappy, with happy music", "Cut the retakes, add captions",
                        "Recuerdos del viaje en 1 minuto", "Ritmo rápido, con música alegre", "Deja la última toma, con subtítulos",
                        "Memórias da viagem em 1 minuto", "Ritmo rápido, com música alegre", "Deixe só a última tomada, com legendas",
                        "30 seconds", "30 segundos", "Snappy", "Ágil"] {
            let reading = AutoEditOrder.reading(example)
            XCTAssertEqual(reading.unread + reading.unsupported + reading.unclear, [], example)
        }
        for example in ["More of the laughing parts", "Más momentos de risas", "Mais momentos de risada"] {
            XCTAssertEqual(AutoEditOrder.reading(example).scenes, [example])
        }
        let fixes: [(Action, [String])] = [
            (.song(nil), ["Change the song", "Cambia la música", "Troque a música"]),
            (.cut(.first(5)), ["Cut the first 5 seconds", "Quita los primeros 5 segundos", "Corte os primeiros 5 segundos"]),
            (.touch(.brighter), ["Make it brighter", "Más claro", "Mais claro"]),
            (.touch(.quieterMusic), ["Turn down the music", "Baja la música", "Abaixe a música"]),
            (.captions, ["Add captions", "Agrega subtítulos", "Adicione legendas"]),
            (.title(.set("Verano")), ["title “Verano”", "título “Verano”"]),
            (.cut(.between(10, 15)), ["cut from 10 to 15 seconds", "corta de 10 a 15 segundos", "corte de 10 a 15 segundos", "Remove 0:10 to 0:15",
                                      "Cut from 0:10 to 0:15", "cut from 10 seconds to 15 seconds", "quita de 0:10 a 0:15"]),
            (.restart, ["Start Over", "Empezar de nuevo", "Começar de novo"]),
            (.quick(.shorter), ["A bit shorter", "Un poco más corto", "Um pouco mais curto"]),
        ]
        for (action, wishes) in fixes {
            for wish in wishes { XCTAssertEqual(AutoEditChat.actions(in: wish), [action], wish) }
        }
        // 長さの話かもしれないものは、切る時刻として読まない
        XCTAssertNil(AutoEditChat.cut(in: "cut 10 to 15 seconds"))
        XCTAssertNil(AutoEditChat.cut(in: "cut the retakes"))
        // 切る時刻を、動画の長さとして読まない
        for wish in ["cut from 10 to 15 seconds", "cut from 10 seconds to 15 seconds", "corta de 10 a 15 segundos", "corte de 10 a 15 segundos"] {
            XCTAssertNil(AutoEditOrder.parseDuration(wish), wish)
            XCTAssertTrue(AutoEditOrder.hasSceneTime(wish), wish)
        }
        // 60 秒を超えないように、少し短めにする
        XCTAssertEqual(AutoEditOrder.parseDuration("between 30 and 60 seconds"), 55)
        XCTAssertEqual(AutoEditOrder.parseDuration("un video de 30 segundos"), 30)
    }

    /// 頼みの名前は、その言語の括弧で並べる
    func testNamesAreQuotedTogether() {
        let one = String(localized: "「\("a")」"), two = String(localized: "「\("b")」")
        XCTAssertEqual(AutoEditChat.quoted(["a"]), one)
        XCTAssertEqual(AutoEditChat.quoted(["a", "b"]), one.hasPrefix("「") ? one + two : one + ", " + two)
        XCTAssertEqual(AutoEditChat.quoted([]), "")
        XCTAssertFalse(AutoEditChat.quoted(["a", "b", "c", "d"]).contains("d"))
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
                     "手ブレを直して", "Blur the faces", "add a voice-over", "フェードアウトで終わって", "クリスマスっぽい曲に", "ジャズにして", "字幕をかわいくして", "字幕を下に",
                     "ロゴを入れて", "ピアノの曲にして", "スロー", "ここに矢印を入れて", "レトロな感じに", "顔をきれいにして", "写真を入れて"] {
            let reading = AutoEditOrder.reading(wish)
            XCTAssertEqual(reading.unsupported.count, 1, wish)
            XCTAssertEqual(reading.unread, [], wish)
        }
    }

    /// 読めなかった頼みの中の言葉(「笑って」)だけを拾って、作り直したことにしない
    func testUnreadWishesAreNotCountedAsChanges() {
        for wish in ["笑っている所を多めに", "モザイクをかけて", "ここを切って", "いい感じにして", "あと、お願いします"] {
            XCTAssertFalse(AutoEditOrder.reading(wish, isChange: true).changesSettings, wish)
        }
        for wish in ["顔を中心に", "30秒にして", "もっと楽しい感じに", "話している所を中心に", "料理を多めに", "30秒にして、笑っている所を多めに"] {
            XCTAssertTrue(AutoEditOrder.reading(wish, isChange: true).changesSettings, wish)
        }
    }

    /// 長さだけの頼みは、場面を選び直さずに、静かな所を詰めて合わせられる。ほかのことも書いてあれば作り直す
    func testKnowsAWishThatIsOnlyAboutTheLength() {
        for wish in ["15秒にして", "5分に収めて", "5分以内にして", "10秒短くして", "30秒くらいにして", "1分30秒で", "もっと短く", "全部使って",
                     "make it 15 seconds", "keep it under 5 minutes", "que dure 30 segundos", "deixe com 30 segundos"] {
            let reading = AutoEditOrder.reading(wish, isChange: true)
            XCTAssertTrue(reading.changesSettings, wish)
            XCTAssertFalse(reading.changesMore, wish)
            XCTAssertTrue(AutoEditOrder.parts(wish).allSatisfy(AutoEditOrder.onlyLength), wish)
        }
        for wish in ["テンポよく15秒にして", "15秒にして、もっと楽しい感じに", "顔を中心に30秒で", "30秒にして、言い直しは切らないで",
                     "トランジションなしで30秒に", "料理を多めに30秒で", "make it 30 seconds and fun"] {
            XCTAssertTrue(AutoEditOrder.reading(wish, isChange: true).changesMore, wish)
            XCTAssertFalse(AutoEditOrder.parts(wish).allSatisfy(AutoEditOrder.onlyLength), wish)
        }
        XCTAssertFalse(AutoEditOrder.onlyLength("笑っている所を多めに"))
        XCTAssertFalse(AutoEditOrder.onlyLength("最初の5秒を切って"))
        XCTAssertFalse(AutoEditOrder.onlyLength("もっと明るく"))
    }

    func testReadsCaptionsLooksAndCutsOfTheFirstWish() {
        XCTAssertEqual(AutoEditOrder.reading("字幕を付けて").captions, true)
        XCTAssertEqual(AutoEditOrder.reading("字幕はいらない").captions, false)
        XCTAssertNil(AutoEditOrder.reading("30秒で").captions)
        let reading = AutoEditOrder.reading("30秒で、曲は小さめに、最初の5秒を切って")
        XCTAssertEqual(reading.touches, [.quieterMusic])
        XCTAssertEqual(reading.cuts, [.first(5)])
        XCTAssertTrue(AutoEditOrder.reading("曲を変えて、30秒で").wantsSong)
        XCTAssertTrue(AutoEditOrder.reading("AIで作って").wantsAI)
        XCTAssertTrue(AutoEditOrder.reading("AIでいい感じにして").wantsAI)
        XCTAssertFalse(AutoEditOrder.reading("いい感じにして").wantsAI)
        // 「AIで」のあとの頼みも読む
        let smart = AutoEditOrder.reading("AIで笑っている所を多めに")
        XCTAssertTrue(smart.wantsAI)
        XCTAssertEqual(smart.scenes, ["笑っている所"])
        XCTAssertTrue(AutoEditOrder.reading("make it with AI").wantsAI)
        // 曲の雰囲気
        XCTAssertEqual(AutoEditOrder.musicMood("クラシックで"), .classical)
        XCTAssertEqual(AutoEditOrder.musicMood("怖い曲にして"), .horror)
        XCTAssertNil(AutoEditOrder.musicMood("怖い所を切って"))
    }

    /// 題名の中の言葉は、頼みとして読まない。字幕(subtitles)は題名ではない
    func testTitlesAreReadApartFromTheRest() async {
        XCTAssertEqual(AutoEditOrder.titleWish("タイトルは「3分クッキング」"), .set("3分クッキング"))
        XCTAssertEqual(AutoEditOrder.titleWish("タイトルを消して"), .remove)
        XCTAssertEqual(AutoEditOrder.titleWish("タイトルなしで"), .remove)
        XCTAssertEqual(AutoEditOrder.titleWish("remove the title"), .remove)
        XCTAssertEqual(AutoEditOrder.titleWish("タイトルを付けて"), .unclear)
        for other in ["字幕を付けて", "add subtitles", "pon subtítulos", "サブタイトル"] { XCTAssertNil(AutoEditOrder.titleWish(other), other) }
        let cooking = await AutoEditOrder.interpret("タイトルは「3分クッキング」、テンポよく", current: AutoEditSettings())
        XCTAssertEqual(cooking.settings.titleText, "3分クッキング")
        XCTAssertEqual(cooking.settings.targetDuration, AutoEditSettings().targetDuration)
        XCTAssertFalse(cooking.usesOrderLength)
        let subtitles = await AutoEditOrder.interpret("add subtitles", current: AutoEditSettings())
        XCTAssertEqual(subtitles.settings.addTitleCard, AutoEditSettings().addTitleCard)
    }

    /// 「ここ」がどこかは分からないので、時刻で書いてもらう
    func testPlacesWithoutATimeAreAsked() {
        for wish in ["ここを切って", "ここはいらない", "この場面を消して", "そこカットして", "今の所は残して", "cut this part"] {
            let reading = AutoEditOrder.reading(wish, isChange: true)
            XCTAssertEqual(reading.unclear.count, 1, wish)
            XCTAssertEqual(reading.unread + reading.unsupported, [], wish)
            XCTAssertNil(AutoEditChat.actions(in: wish), wish)
        }
    }

    // MARK: できあがりの直し

    func testFixesThatFinishOnTheSpot() {
        let table: [(Action, [String])] = [
            (.quick(.shorter), ["短く", "もう少し短く", "もっと短くして", "もうちょっと短くしてください", "短くできますか?", "長い", "長すぎる", "ちょっと長いかも", "短めがいいです", "無駄な所をもっと切って", "いらない部分を切って", "長くなりすぎ", "cut the boring parts",
                                "動画をもう少し短くしてほしい", "too long", "make it shorter please", "más corto", "mais curto"]),
            (.quick(.longer), ["長く", "もう少し長くして", "短い", "短すぎます", "もっと長い方がいい", "もっと長い", "短くしすぎ", "切りすぎです", "カットしすぎ", "make it longer", "más largo", "mais longo"]),
            (.quick(.faster), ["テンポよく", "テンポを上げて", "もっとテンポよくして", "テンポが悪い", "テンポが遅い", "間延びしてる", "だるい", "もっと速く", "faster", "más rápido"]),
            (.quick(.slower), ["ゆっくり", "もっとゆったりして", "速すぎる", "テンポが速すぎる", "慌ただしい", "slower", "mais devagar"]),
            (.undo, ["元に戻して", "戻して", "やっぱり戻して", "元に戻してください", "取り消して", "さっきの方がよかった", "前のがいい", "undo", "deshacer", "desfazer"]),
            (.export, ["保存", "保存して", "書き出して", "これでいい", "これでOK", "完成", "save it", "guardar", "salvar"]),
            (.cuts, ["切った場面を見せて", "切った場面", "show cut scenes"]),
            (.restart, ["やり直して", "作り直して", "もう一度作り直して", "最初からやり直して", "start over"]),
            (.captions, ["字幕を付けて", "字幕つけて", "テロップを入れて", "字幕ほしい", "add captions", "pon subtítulos", "coloca legendas"]),
            (.noCaptions, ["字幕を消して", "字幕はいらない", "字幕なしで", "remove the captions", "quita los subtítulos", "tira as legendas"]),
            (.song(nil), ["曲を変えて", "別の曲にして", "BGMを変えて", "曲が合わない", "違う曲がいい", "あと曲を変えて", "動画に合う曲にして", "曲を別のに変えて", "change the music", "another song", "cambia la música", "troca a música"]),
            (.song(.bright), ["もっと明るい曲に", "明るい曲に変えて", "もっと楽しい感じに"]),
            (.song(.calm), ["静かな曲がいい", "落ち着いた曲にして"]),
            (.noSong, ["曲を消して", "BGMなしで", "音楽はいらない", "BGMはいらない", "no music", "sin música", "sem música"]),
            (.touch(.brighter), ["明るくして", "もっと明るく", "暗い", "画面が暗すぎる", "make it brighter"]),
            (.touch(.darker), ["暗くして", "明るすぎる", "まぶしい"]),
            (.touch(.vivid), ["色を鮮やかにして", "もっと色を濃く", "more vivid"]),
            (.touch(.louder), ["音が小さい", "音を大きくして", "音量を上げて", "もう少し音を大きく", "louder"]),
            (.touch(.quieter), ["音が大きすぎる", "うるさい", "もっと静かに", "too loud"]),
            (.touch(.mute), ["音を消して", "動画の音を消して", "声を消して", "音なしにして", "無音にして", "mute"]),
            (.title(.set("夏の思い出")), ["タイトルは「夏の思い出」", "タイトルを「夏の思い出」に変えて", "タイトル『夏の思い出』を付けて"]),
            (.title(.set("3分クッキング")), ["タイトルは「3分クッキング」にして"]),
            (.title(.remove), ["タイトルを消して", "タイトルはいらない", "remove the title"]),
            (.title(.unclear), ["タイトルを付けて", "タイトルを変えて"]),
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

    /// 「雑音を消して」は、その動画に合わせて。「周りの音を消して」は声だけを、「演奏をきれいに」は演奏を残す
    func testSoundsAreCleanedInPlace() {
        let table: [(AutoEditChat.Touch, [String])] = [
            (.clean(nil), ["雑音を消して", "ノイズを消して", "雑音をもっと消して", "雑音がひどい", "まだノイズが入ってる", "ノイズを減らしてほしい", "周りの雑音を取って", "雑音を除去して",
                           "サーって音を消して", "「サー」を消して", "ブーンという音を取って", "風の音を消して", "風切り音がうるさい", "エアコンの音を消して", "ホワイトノイズをなくして",
                           "音をきれいにして", "動画の音をもっときれいに", "音をクリアにして", "音質を良くして", "音質が悪い", "音がこもってる",
                           "ノイズを軽減して", "ノイズ除去して", "ノイズなしで", "雑音はいらない", "マイクのノイズを取って", "ノイズキャンセリングして", "音をととのえて", "音質を整えて", "録画した音声をきれいな音声にして",
                           "聞きやすくして", "音が聞きづらい", "noise reduction", "Get rid of the noise", "Reduce el ruido de fondo", "Redução de ruído",
                           "remove the noise", "Remove background noise, please", "clean up the audio", "too noisy", "Quita el ruido", "Limpia el audio", "Tira o ruído", "Melhore o som"]),
            (.clean(.voice), ["周りの音を消して", "まわりの音がうるさい", "環境音を消して", "車の音を消して", "声だけ残して", "声をクリアにして", "声をもっとはっきりさせて", "声を聞き取りやすくして",
                              "話し声をきれいに", "make the voice clearer", "voz más clara", "voz mais clara",
                              "声だけにして", "人の声だけ残して", "声以外を消して", "声以外の音はいらない", "声が聞きづらい", "話を聞きやすくして", "声のノイズを消して", "声をととのえて", "背景音を消して", "ざわざわを消して",
                              "voice only", "Solo la voz", "Deixa só a voz"]),
            (.clean(.music), ["演奏をきれいにして", "生演奏をきれいに", "ピアノの音をきれいにして", "歌をもっときれいに", "ライブの音質を上げて", "ギターの音をクリアに",
                              "演奏だけ残して", "演奏だけにして", "歌声だけ残して", "演奏の雑音を消して", "ライブのノイズを減らして", "歌を聞きやすくして", "演奏をととのえて", "録画した演奏をきれいにして", "演奏以外の音を消して",
                              "Make the singing clearer"]),
        ]
        for (touch, wishes) in table {
            for wish in wishes {
                XCTAssertEqual(AutoEditChat.actions(in: wish), [.touch(touch)], wish)
                // 最初の頼みでも
                XCTAssertEqual(AutoEditOrder.reading(wish, isChange: false).touches, [touch], wish)
            }
        }
        XCTAssertEqual(AutoEditChat.actions(in: "雑音を消して明るくして"), [.touch(.clean(nil)), .touch(.brighter)])
        // ほめているだけ・ある時刻のこと・別のこと
        for wish in ["声が聞きやすい", "演奏がきれい", "声だけ大きくして", "声だけ消して", "話を整えて", "背景音楽を消して", "音だけにして", "歌だけ変えて", "曲だけにして", "声がきれい", "音がいい", "音がきれい", "ノイズが入っている所を切って", "0:45に雑音が入ってる", "音を消して", "曲をきれいに", "雑音は消さないで", "風の音を残して", "there's a noise 45 seconds in"] {
            let touches = (AutoEditChat.actions(in: wish) ?? []).filter { if case .touch(.clean) = $0 { return true } else { return false } }
            XCTAssertEqual(touches, [], wish)
        }
    }

    /// ふだんの言い方(同じことを、いろいろな言葉で頼まれる)
    func testMoreWaysToAskForTheSameFix() {
        let table: [(Action, [String])] = [
            (.quick(.shorter), ["無駄が多い", "いらない所を切って", "話が長い", "時間を短く", "会話が長すぎる", "もう少し時間を短くして", "動画の時間が長い", "長くしすぎ"]),
            (.quick(.longer), ["尺が足りない", "尺を伸ばして", "切りすぎ", "カットしすぎ", "もっと時間を長く", "短くなりすぎた"]),
            (.quick(.faster), ["テンポ上げて", "展開が遅い", "カットを増やして", "間が長い"]),
            (.quick(.slower), ["カットが多い", "カットを減らして", "切り替えが早すぎる", "余韻を残して", "もう少し間を空けて", "詰めすぎ", "せかせかしてる"]),
            (.tighten("無言の所を切って"), ["無言の所を切って"]),
            (.tighten("間を詰めて"), ["間を詰めて"]),
            (.tighten("cut the silences"), ["cut the silences"]),
            (.undo, ["さっきのに戻して", "一つ前に戻して", "やめて", "キャンセル", "never mind"]),
            (.export, ["投稿して", "インスタに投稿", "シェアして", "カメラロールに保存", "このまま保存", "share it"]),
            (.cuts, ["切った所を見せて", "さっき切った所を戻して", "大事な所が切れてる", "話が途中で切れてる", "show me what you cut", "bring back the cut parts"]),
            (.restart, ["もう一回作って", "全部やり直し", "start over"]),
            (.previousSong, ["さっきの曲に戻して", "前の曲がよかった", "go back to the previous song", "the old song was better"]),
            (.song(nil), ["もっといい曲ない?", "もっといい曲にして", "いい曲に変えて", "次の曲", "曲だけ変えて", "曲と合ってない", "I don't like the music", "cambia la música"]),
            (.song(.energetic), ["曲のテンポを上げて", "more energy"]),
            (.touch(.brighter), ["全体的に暗い", "明るさを上げて", "暗くしすぎ"]),
            (.touch(.darker), ["明るくしすぎ"]),
            (.touch(.vivid), ["彩度を上げて"]),
            (.touch(.quieterMusic), ["BGMのボリューム下げて", "turn down the music", "曲を大きくしすぎ"]),
            (.touch(.louderVoice), ["声を小さくしすぎ"]),
            (.touch(.mute), ["BGMだけにして", "no sound"]),
            (.touch(.shape(.portrait9x16)), ["インスタ用に縦で", "vertical"]),
            (.cut(.allBut(.first(30))), ["最初の30秒だけ残して", "only use the first 30 seconds"]),
            (.cut(.allBut(.last(30))), ["最後の30秒だけ使って"]),
            (.cut(.allBut(.between(120, 180))), ["2分から3分の所だけ残して"]),
            (.cut(.first(5)), ["最初の5秒は使わないで", "最初の5秒は残さなくていい", "just cut the first 5 seconds", "cut only the first 5 seconds", "só corte os primeiros 5 segundos"]),
            (.cut(.between(10, 20)), ["remove the part from 10 to 20 seconds", "cut out the part between 10 and 20 seconds", "quita la parte de 10 a 20 segundos"]),
            (.cut(.first(60)), ["最初の1分を切って"]),
            (.cut(.first(2)), ["頭を2秒切って", "頭の2秒を切って", "冒頭を2秒カット"]),
            (.cut(.last(3)), ["後ろを3秒切って", "終わりを3秒短く", "お尻を3秒カット", "最後の3秒を切って"]),
            (.cut(.last(60)), ["cut the last minute"]),
            (.cut(.first(30)), ["開始から30秒までを削って", "最初から30秒までカットして", "最初の30秒までを切って", "30秒より前を切って", "30秒より前はいらない", "30秒までを切って",
                                "cut everything before 30 seconds", "cut from the start to 0:30", "corta desde el principio hasta 0:30", "corte do início até 0:30"]),
            (.cut(.first(90)), ["冒頭から1分半までを切って"]),
            (.cut(.between(60, .infinity)), ["1分から最後まで切って", "1分以降を切って", "1分以降はいらない", "1分から後ろをカットして", "1分より後を消して", "1:00から先は全部いらない",
                                             "cut everything after 1 minute", "cut from 1 minute to the end", "cut from 1:00 to the end", "corta todo después de 1 minuto",
                                             "corta de 1:00 hasta el final", "corte tudo depois de 1 minuto", "corte de 1:00 até o fim"]),
            (.cut(.allBut(.between(60, .infinity))), ["1分以降だけ使って"]),
            (.cut(.between(60, 120)), ["cut from 1 minute to 2 minutes", "cut from 1 to 2 minutes"]),
            (.cut(.between(90, 120)), ["1分半から2分までカット"]),
            (.cut(.share(0.5, 1)), ["後半を切って", "後半はいらない", "最後の半分を切って", "cut the second half", "quita la segunda mitad", "corte a segunda metade"]),
            (.cut(.share(0, 0.5)), ["前半いらない", "remove the first half"]),
            (.cut(.allBut(.share(0, 0.5))), ["前半だけ使って", "keep only the first half"]),
            (.thanks, ["この曲いいね", "曲は気に入った", "いいじゃん", "that's perfect", "音がきれいになった", "演奏がすごくいい", "声がきれい", "声が聞きやすくなったね"]),
        ]
        for (action, wishes) in table {
            for wish in wishes {
                XCTAssertEqual(AutoEditChat.actions(in: wish), [action], wish)
            }
        }
        // まだ「無言の所を切る」設定が入っていない動画では、作り直す
        XCTAssertEqual(AutoEditChat.split("無言の所を切って", tightens: false).actions, [])
        // いまの曲をほめているだけのとき・違う曲名を言われたときは、曲を替えない
        XCTAssertEqual(AutoEditChat.actions(in: "いい曲だね"), [.thanks])
        XCTAssertEqual(AutoEditChat.actions(in: "いい動画になった"), [.thanks])
        XCTAssertEqual(AutoEditOrder.reading("曲を途中で変えて", isChange: true).unsupported.count, 1)
    }

    /// 「〜しすぎ」「〜くて疲れる」は、いまの動画への不満。反対に直す
    func testTooMuchIsTurnedBack() {
        let table: [(Action, [String])] = [
            (.quick(.slower), ["カットが早くて目が回る", "カットが多くて疲れる", "切り替えが速くて見づらい", "展開が早すぎてついていけない", "テンポを上げすぎ", "カットを増やしすぎ",
                               "間を詰めすぎて聞きづらい", "間がなくなった", "カットを長くして"]),
            (.quick(.faster), ["テンポが遅くて眠くなる", "カットが長くて退屈", "ゆっくりすぎて退屈", "カットを減らしすぎ", "間が空きすぎ"]),
            (.touch(.darker), ["明るさを上げすぎ"]),
            (.touch(.brighter), ["明るさを下げすぎ"]),
        ]
        for (action, wishes) in table {
            for wish in wishes { XCTAssertEqual(AutoEditChat.actions(in: wish), [action], wish) }
        }
        // ほめているとき・切り方の頼みではないとき
        XCTAssertNil(AutoEditChat.actions(in: "10秒に1回切り替えて"))
        XCTAssertEqual(AutoEditChat.actions(in: "テンポが速くていい感じ"), [.thanks])
    }

    /// 動画の中の一点や、一部だけの頼み。長さや、動画全体の字幕・曲の頼みとして読まない
    func testWishesForOneMomentLeaveTheRestAlone() async {
        for wish in ["0:45に変な音がする", "45秒に変な音がする", "0:45に咳が入ってるから切って", "45秒で切れてる", "remove the cough at 0:45", "there's a noise 45 seconds in",
                     "the part between 10 and 20 seconds is boring"] {
            let reading = AutoEditOrder.reading(wish, isChange: true)
            XCTAssertEqual(reading.unclear.count, 1, wish)
            XCTAssertEqual(reading.unread + reading.unsupported, [], wish)
            XCTAssertNil(AutoEditOrder.parseDuration(wish), wish)
            XCTAssertNil(AutoEditChat.actions(in: wish), wish)
        }
        for wish in ["最初の5秒に字幕を入れて", "最初の5秒に字幕を入れないで", "10秒から15秒の字幕を消して", "最初の5秒は曲なしで", "最後の10秒だけ曲を大きくして", "最初の5秒の音を消して",
                     "0:45で字幕がずれてる", "add captions to the first 5 seconds", "no music for the first 5 seconds",
                     "1分以降の字幕を消して", "45秒から後は無音にして", "2分より後は曲なしで", "後半にテロップを入れて", "前半は曲なしで", "no music after 1 minute",
                     "add captions to the second half", "mute everything after 30 seconds", "sin música después de 1 minuto", "sem música depois de 1 minuto"] {
            let reading = AutoEditOrder.reading(wish, isChange: true)
            XCTAssertEqual(reading.unsupported.count, 1, wish)
            XCTAssertNil(reading.captions, wish)
            XCTAssertFalse(reading.changesSettings, wish)
            XCTAssertFalse(AutoEditOrder.explicitlyRemovesMusic(wish), wish)
            XCTAssertNil(AutoEditChat.actions(in: wish), wish)
        }
        // ほかの頼みは、そのまま読む
        var settings = AutoEditSettings()
        settings.wantsMusic = true
        let mixed = await AutoEditOrder.interpret("30秒で、最初の5秒は曲なしで", current: settings)
        XCTAssertEqual(mixed.settings.targetDuration, 30)
        XCTAssertEqual(mixed.settings.wantsMusic, true)
        for wish in ["45秒に収めて", "1:30にまとめて", "30秒で字幕をつけて", "make it 1:30"] { XCTAssertNotNil(AutoEditTalk.followUpLength(wish, current: 60, footage: 600), wish) }
    }

    /// 「2倍」は、長さのこともある。速さや大きさの倍は、編集画面でする
    func testTimesTwo() {
        func length(_ text: String) -> Double? { AutoEditTalk.followUpLength(text, current: 100, footage: 300) }
        for wish in ["2倍にして", "動画を2倍の長さに", "make it twice as long"] { XCTAssertEqual(length(wish), 200, wish) }
        for wish in ["2倍速にして", "再生速度を2倍に", "音量2倍にして", "字幕を2倍に", "2x speed"] {
            XCTAssertNil(length(wish), wish)
            XCTAssertEqual(AutoEditOrder.reading(wish, isChange: true).unsupported.count, 1, wish)
        }
    }

    /// 出ているボタンの代わりに書いた返事。どちらとも取れる言葉では進めない(ポイントを使うのは「AIで」と書いたときだけ)
    func testRepliesInPlaceOfTheButtons() {
        let table: [(AutoEditChat.Answer, [String])] = [
            (.no, ["やめて", "やっぱりやめて", "キャンセル", "いいえ", "いや", "いらない", "もういいや", "取り消して", "中止して", "止めて", "作らないで", "作り直さなくていい",
                   "このままでいい", "そのままで", "今のままで", "直した所は残して", "直した所は消さないで", "残して", "no", "No thanks", "cancel", "never mind", "leave it", "não"]),
            (.yes, ["はい", "うん", "お願いします", "OK", "それでいい", "作り直していいよ", "はい、作って", "進めて", "構いません", "わかりました", "yes", "Yes, please", "go ahead", "sí", "vale", "sim"]),
            (.free, ["無料で", "無料で作って", "無料の方で", "free", "gratis"]),
            (.ai, ["AIで", "AIで作って", "AIにお願い", "AIに任せる", "with AI"]),
            (.again, ["もう一度", "もう一回", "もう一度やって", "もう一度作って", "try again", "retry"]),
            (.unclear, ["いいです", "いい", "大丈夫です", "どっちでもいい", "うーん"]),
        ]
        for (answer, texts) in table {
            for text in texts { XCTAssertEqual(AutoEditChat.answer(text), answer, text) }
        }
        // 頼みは、返事ではない
        for wish in ["短くして", "字幕はいらない", "BGMなしで", "30秒で", "はじめから作り直して", "曲はそのままで", "笑っている所を多めに", "いい曲にして", "AIっぽい感じに", "make it shorter", ""] {
            XCTAssertNil(AutoEditChat.answer(wish), wish)
        }
        XCTAssertTrue(AutoEditChat.cancels("やめて"))
        XCTAssertFalse(AutoEditChat.cancels("いいです"))
    }

    /// 編集画面の「5分に収める」から送る文は、どの言葉でも長さとして読める
    func testTheFitWishIsReadAsALengthInEveryLanguage() {
        for wish in ["5分に収めて", "Fit it into 5 minutes", "Que dure 5 minutos", "Deixe em 5 minutos"] {
            XCTAssertEqual(AutoEditTalk.followUpLength(wish, current: 320, footage: 900), 300, wish)
            XCTAssertEqual(AutoEditTalk.firstLength(wish, automatic: 60, footage: 900), 300, wish)
        }
        XCTAssertEqual(AutoEditTalk.followUpLength("10分に収めて", current: 700, footage: 900), 600)
    }

    /// できあがりがその長さを超えてはいけない頼みか。場面の時刻(「最初の30秒まで」)は、長さの頼みではない
    func testUpperLimitsAreUnderstood() {
        for wish in ["1分以内に", "3分以下で", "30秒まで", "5分に収めて", "5分におさめて", "最長1分で", "1分より長くしないで", "1分未満にして",
                     "Fit it into 5 minutes", "under a minute", "no more than 30 seconds", "menos de 1 minuto", "até 30 segundos"] {
            XCTAssertTrue(AutoEditTalk.hasCeiling(wish), wish)
        }
        for wish in ["1分にして", "1分くらいで", "最初の30秒まで使って", "もっと短く", "", "Make it 1 minute", "until the end",
                     "1分から2分までをカットして", "開始から30秒までを削って", "2秒以内の無言をカット", "1カット3秒以内で", "全部使って"] {
            XCTAssertFalse(AutoEditTalk.hasCeiling(wish), wish)
        }
    }

    /// ほかの言葉と一緒に書かれても、上限だと分かる(前は、「から」や「最初」があるだけで、ただの目標になっていた)
    func testUpperLimitsInsideOtherWishes() {
        for (wish, seconds) in [("インスタに上げるから30秒以内で", 30.0), ("1分以内にして、最初の5秒は残して", 60), ("1分以内で、最後は海で終わって", 60),
                                ("1:00以内で", 60), ("1分を超えないで", 60), ("マックス1分で", 60), ("長くても1分で", 60), ("1分未満で", 60),
                                ("Keep it under 30 seconds", 30), ("Under 2 minutes, with music", 120)] {
            XCTAssertEqual(AutoEditTalk.ceiling(in: wish), seconds, wish)
            XCTAssertEqual(AutoEditTalk.followUpLength(wish, current: 200, footage: 600), seconds, wish)
            XCTAssertNil(AutoEditTalk.statedLength(wish), wish)
        }
        for (wish, isLonger) in [("2分以内で長くして", true), ("もっと長く", true), ("長くても1分で", false), ("長くしないで", false), ("2分以内にして", false),
                                 ("make it longer", true), ("no longer than 1 minute", false)] {
            XCTAssertEqual(AutoEditTalk.wantsLonger(wish), isLonger, wish)
        }
    }

    /// 画面の向きは、ほかの頼みと一緒に書かれても読める
    func testShapesInsideOtherWishes() {
        for (wish, shape) in [("TikTok用に縦で30秒", CanvasAspect.portrait9x16), ("30秒の縦動画で、BGMは明るく", .portrait9x16), ("16:9で", .landscape16x9),
                              ("Instagram用に1:1で", .square), ("4:5で", .portrait4x5), ("a vertical video of my trip", .portrait9x16)] {
            let reading = AutoEditOrder.reading(wish)
            XCTAssertEqual(reading.touches, [.shape(shape)], wish)
            XCTAssertEqual(reading.unread + reading.unsupported + reading.unclear, [], wish)
        }
        // 撮った向きのこと
        for wish in ["縦に撮った動画をまとめて", "横に並んで歩いている所"] { XCTAssertEqual(AutoEditOrder.reading(wish).touches, [], wish) }
    }

    /// 会話ではできないことを頼まれたとき。画質は編集画面では変えられないので、書き出すときだと言う
    func testPointsToThePlaceWhereItCanBeDone() {
        for wish in ["画質が悪い", "4Kにして", "improve the quality"] {
            let names = AutoEditOrder.reading(wish, isChange: true).unsupported
            XCTAssertEqual(names.map(AutoEditChat.outside), [String(localized: "画質は、書き出すときに選べます。")], wish)
        }
        XCTAssertEqual(AutoEditChat.outside("顔にモザイク"), String(localized: "「\("顔にモザイク")」は、編集画面でできます。"))
    }

    /// 2 つ以上の頼みは、書いた順に行う
    func testSeveralFixesInOneMessage() {
        XCTAssertEqual(AutoEditChat.actions(in: "もう少し短く、字幕を付けて"), [.quick(.shorter), .captions])
        XCTAssertEqual(AutoEditChat.actions(in: "いいね。曲を変えて"), [.song(nil)])
        XCTAssertEqual(AutoEditChat.actions(in: "明るくして、BGMを小さくして、よろしくお願いします"), [.touch(.brighter), .touch(.quieterMusic)])
        XCTAssertEqual(AutoEditChat.actions(in: "短く、もっと短く"), [.quick(.shorter)])
        XCTAssertEqual(AutoEditChat.actions(in: "字幕をつけて曲を小さくして"), [.captions, .touch(.quieterMusic)])
    }

    /// その場で終わるものは先に済ませて、残りだけを作り直しに回す
    func testMixedFixesAreSplit() {
        let mixed = AutoEditChat.split("曲を変えて、笑っている所を多めに")
        XCTAssertEqual(mixed.actions, [.song(nil)])
        XCTAssertEqual(mixed.rest, "笑っている所を多めに")
        // 書き出しは、残りを直してから
        let export = AutoEditChat.split("30秒にして、保存して")
        XCTAssertEqual(export.actions, [])
        XCTAssertEqual(export.rest, "30秒にして")
        XCTAssertEqual(AutoEditChat.split("いいね、料理を多めに").actions, [])
    }

    /// 作り直しが要る頼みや、読めない頼みが 1 つでもあれば、その場では終わらせない
    func testOtherFixesAreNotFinishedOnTheSpot() {
        for wish in ["料理を多めに", "30秒にして", "1分に短くして", "あと10秒短く", "もう少し短く、笑っている所を多めに", "モザイクをかけて", "旅行のVlogに", "顔を多めに",
                     "タイトルは「夏」で30秒に", "犬の所を切って", "短くしすぎないで", "半分にして", "ビートルズの曲に変えて", "手ブレしている所を切って", "曲がいい", "", "、"] {
            XCTAssertNil(AutoEditChat.actions(in: wish), wish)
        }
    }

    /// ボタンの文は、そのまま書いても同じ意味になる
    func testButtonLabelsAreUnderstoodAsText() {
        for change in AutoEditTalk.QuickChange.allCases {
            XCTAssertEqual(AutoEditChat.actions(in: change.label), [.quick(change)], change.label)
        }
        // ほかの言葉で使っているときのボタン
        let labels: [(change: AutoEditTalk.QuickChange, texts: [String])] = [
            (.shorter, ["A bit shorter", "Un poco más corto", "Um pouco mais curto"]),
            (.longer, ["A bit longer", "Un poco más largo", "Um pouco mais longo"]),
            (.faster, ["Snappy", "Ágil"]), (.slower, ["Relaxed", "Relajado", "Tranquilo"]),
        ]
        for label in labels {
            for text in label.texts { XCTAssertEqual(AutoEditChat.actions(in: text), [.quick(label.change)], text) }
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

    func testShortRepliesToThingsThatAreNotWishes() {
        XCTAssertNotNil(AutoEditChat.reply(to: "こんにちは"))
        XCTAssertNotNil(AutoEditChat.reply(to: "使い方は?"))
        // 頼みとして読めた所があれば、質問の形でも作る
        XCTAssertNil(AutoEditChat.reply(to: "30秒にするにはどうすればいい?", isRead: true))
        XCTAssertNil(AutoEditChat.reply(to: "旅行の動画にして"))
    }

    /// 直しの文の長さ
    func testLengthsOfFixes() {
        func length(_ text: String) -> Double? { AutoEditTalk.followUpLength(text, current: 100, footage: 300) }
        XCTAssertEqual(length("半分にして"), 50)
        XCTAssertEqual(length("半分くらいの長さにして"), 50)
        XCTAssertNil(length("前半分にモザイク"))
        XCTAssertNil(length("短くしすぎないで"))
        XCTAssertEqual(length("短くしすぎないで、30秒にして"), 30)
        XCTAssertEqual(length("短くしすぎ"), 140)
        XCTAssertEqual(length("長すぎる"), 70)
        XCTAssertNil(length("音を半分にして"))
        XCTAssertNil(length("最後の場面を半分にして"))
        XCTAssertNil(length("無言を半分にして"))
        XCTAssertEqual(length("時間を半分にして"), 50)
        XCTAssertEqual(length("このクリップを半分にして"), 50)
        XCTAssertEqual(length("今のクリップを半分に"), 50)
        XCTAssertNil(length("クリップを半分にして"))
        XCTAssertNil(length("半分に分けて"))
        // 最初の頼みでは、おまかせの長さ(60 秒)から決める。「半分に」は素材の半分
        func first(_ text: String) -> Double? { AutoEditTalk.firstLength(text, automatic: 60, footage: 300) }
        XCTAssertEqual(first("短めに"), 42)
        XCTAssertEqual(first("長めで"), 84)
        XCTAssertEqual(first("半分くらいの長さで"), 150)
        XCTAssertNil(first("旅行の動画"))
    }

    /// 記録した明るさなどは、名前から元に戻せる(作り直したときに付け直すため)
    func testTouchesOnClipsAreRecordedByName() {
        for (name, touch) in AutoEditChat.Touch.onClips {
            XCTAssertEqual(touch.recordName, name)
            XCTAssertEqual(AutoEditChat.Touch(recorded: name), touch)
        }
        for touch in [AutoEditChat.Touch.quieterMusic, .louderMusic, .shape(.square)] { XCTAssertNil(touch.recordName) }
        XCTAssertNil(AutoEditChat.Touch(recorded: "?"))
    }

    // MARK: 「〜しないで」

    /// 「字幕は消さないで」は、することが無い。反対のこと(字幕を消す)をしない
    func testThingsToLeaveAloneAreNotChanged() {
        let wishes = [
            "字幕は消さないで", "字幕を消さないで", "字幕は消さずに", "字幕はそのままで", "テロップは消さないでほしい", "曲は変えないで", "BGMは消さないで", "音楽はそのままで",
            "色はそのままで", "色は変えないで", "明るさは変えないで", "明るくしないで", "暗くしないで", "白黒にしないで", "縦にしないで", "声を小さくしないで", "音を消さないで",
            "タイトルは消さないで", "タイトルは変えないで", "短くしないで", "これ以上短くしないで", "もう切らないで", "短くしすぎないで", "切りすぎないで", "長くしないで",
            "長さはそのままで", "テンポは変えないで", "順番は変えないで", "字幕は残して", "曲は残して", "話は切らないで", "言葉は切らないで", "このままで", "字幕は消したくない", "曲は変えちゃだめ",
            "Don't remove the captions", "don’t change the music", "Do not touch the colors", "Don't make it shorter", "never cut the voice", "Keep the music", "leave the captions",
            "don't change anything", "No quites los subtítulos", "no cambies la música", "sin cortar la voz", "no lo acortes", "Mantén los subtítulos",
            "Não tire as legendas", "não mude a música", "não corte a voz", "Mantenha as legendas",
        ]
        for wish in wishes {
            XCTAssertEqual(AutoEditOrder.refusal(in: wish), .leave, wish)
            XCTAssertNil(AutoEditChat.actions(in: wish), wish)
            let reading = AutoEditOrder.reading(wish, isChange: true)
            XCTAssertEqual(reading.leaves.count, 1, wish)
            XCTAssertEqual(reading.unread + reading.unsupported + reading.unclear, [], wish)
            XCTAssertNil(reading.captions, wish)
            XCTAssertNil(reading.title, wish)
            XCTAssertEqual(reading.touches, [], wish)
            XCTAssertEqual(reading.cuts, [], wish)
            XCTAssertFalse(reading.wantsSong, wish)
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 60, footage: 600), wish)
            XCTAssertFalse(AutoEditOrder.explicitlyRemovesMusic(wish), wish)
            // 最初の頼みでも、反対のことをしない
            let first = AutoEditOrder.reading(wish)
            XCTAssertEqual(first.unread + first.unsupported + first.unclear, [], wish)
            XCTAssertNil(first.captions, wish)
            XCTAssertNil(first.title, wish)
            XCTAssertEqual(first.touches, [], wish)
            XCTAssertEqual(first.cuts, [], wish)
            XCTAssertFalse(first.wantsSong, wish)
            XCTAssertNil(AutoEditOrder.musicMood(wish), wish)
        }
    }

    /// 「BGMは入れないで」「字幕は入れないで」は、付けない・外す頼み
    func testThingsToLeaveOutAreRemoved() async {
        let table: [(Action, [String])] = [
            (.noSong, ["BGMは入れないで", "曲は付けないで", "音楽を入れないで", "曲はかけないで", "Don't add music", "don't use any music", "no pongas música", "não coloque música"]),
            (.noCaptions, ["字幕は入れないで", "字幕を付けないで", "テロップは出さないで", "字幕を入れずに", "Don't add captions", "don’t show subtitles", "No pongas subtítulos",
                           "não coloque legendas"]),
            (.title(.remove), ["タイトルは入れないで", "タイトルを付けないで", "題名は出さないで", "Don't add a title", "no pongas título", "não coloque título"]),
        ]
        for (action, wishes) in table {
            for wish in wishes {
                XCTAssertEqual(AutoEditOrder.refusal(in: wish), .without, wish)
                XCTAssertEqual(AutoEditChat.actions(in: wish), [action], wish)
                let first = AutoEditOrder.reading(wish)
                XCTAssertEqual(first.unread + first.unsupported + first.unclear + first.leaves, [], wish)
            }
        }
        for wish in ["トランジションは入れないで", "切り替え効果は付けないで", "Don't use transitions", "no uses transiciones", "não use transições"] {
            var settings = AutoEditSettings()
            settings.addTransitions = true
            let result = await AutoEditOrder.interpret(wish, current: settings)
            XCTAssertFalse(result.settings.addTransitions, wish)
            XCTAssertEqual(AutoEditOrder.reading(wish).unread, [], wish)
        }
        let quiet = await AutoEditOrder.interpret("30秒で、BGMは入れないで", current: AutoEditSettings())
        XCTAssertEqual(quiet.settings.wantsMusic, false)
        XCTAssertEqual(quiet.settings.targetDuration, 30)
    }

    /// 「言い直しは切らないで」は、切る設定を外す
    func testCleanUpsCanBeRefused() async {
        var settings = AutoEditSettings()
        settings.cutRetakes = true
        settings.cutNonSpeech = true
        settings.cutLookups = true
        for wish in ["言い直しは切らないで", "テンポよく、言い直しは切らないで", "言い直しも残して", "don't cut the retakes"] {
            let result = await AutoEditOrder.interpret(wish, current: settings)
            XCTAssertFalse(result.settings.cutRetakes, wish)
            XCTAssertTrue(result.settings.cutNonSpeech, wish)
            XCTAssertTrue(AutoEditOrder.reading(wish, isChange: true).changesSettings, wish)
        }
        for wish in ["無言の所は切らないで", "間は詰めないで", "沈黙は切らないで", "don't cut the pauses"] {
            let result = await AutoEditOrder.interpret(wish, current: settings)
            XCTAssertFalse(result.settings.cutNonSpeech, wish)
            XCTAssertTrue(result.settings.cutRetakes, wish)
            XCTAssertEqual(AutoEditOrder.reading(wish, isChange: true).unread, [], wish)
        }
        // 何も切らないでほしいとき
        let whole = await AutoEditOrder.interpret("切らないで、字幕も付けて", current: settings)
        XCTAssertFalse(whole.settings.cutRetakes || whole.settings.cutNonSpeech || whole.settings.cutLookups)
        XCTAssertEqual(AutoEditOrder.reading("切らないで、字幕も付けて").captions, true)
        // 切る頼みは、今までどおり
        let cuts = await AutoEditOrder.interpret("言い直しは切って", current: AutoEditSettings())
        XCTAssertTrue(cuts.settings.cutRetakes)
    }

    /// 「最初の5秒は切らないで」は、切る頼みと読まない
    func testTimesToKeep() {
        for wish in ["最初の5秒は切らないで", "最初の5秒はカットしないで", "最初の5秒は残して", "冒頭5秒は消さないで", "Don't cut the first 5 seconds", "keep the first 5 seconds",
                     "no cortes los primeros 5 segundos", "não corte os primeiros 5 segundos"] {
            for isChange in [false, true] {
                let reading = AutoEditOrder.reading(wish, isChange: isChange)
                XCTAssertEqual(reading.keepTimes, [.first(5)], wish)
                XCTAssertEqual(reading.cuts, [], wish)
                XCTAssertEqual(reading.unread + reading.unsupported + reading.unclear, [], wish)
            }
            XCTAssertNil(AutoEditChat.actions(in: wish), wish)
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 60, footage: 600), wish)
        }
        XCTAssertEqual(AutoEditOrder.reading("10秒から15秒は切らないで").keepTimes, [.between(10, 15)])
        XCTAssertEqual(AutoEditOrder.reading("最後の3秒は残して").keepTimes, [.last(3)])
        XCTAssertEqual(AutoEditOrder.reading("2分以降は切らないで").keepTimes, [.between(120, .infinity)])
        XCTAssertEqual(AutoEditOrder.reading("後半は残して").keepTimes, [.share(0.5, 1)])
        // ほかを切る頼み
        XCTAssertEqual(AutoEditOrder.reading("最初の5秒だけ残して").keepTimes, [])
        XCTAssertEqual(AutoEditOrder.reading("最初の5秒を切って").keepTimes, [])
        XCTAssertEqual(AutoEditOrder.reading("最初の5秒を切って").cuts, [.first(5)])
    }

    /// 「くしゃみは切らないで」は、残してほしい場面
    func testScenesToKeep() {
        for (wish, name) in ["くしゃみは切らないで": "くしゃみ", "犬の所は切らないで": "犬の所", "笑っている所はカットしないで": "笑っている所", "乾杯の場面は消さないで": "乾杯の場面"] {
            XCTAssertEqual(AutoEditOrder.reading(wish).scenes, [name], wish)
            XCTAssertEqual(AutoEditOrder.reading(wish, isChange: true).scenes, [name], wish)
            XCTAssertNil(AutoEditChat.actions(in: wish), wish)
        }
        XCTAssertEqual(AutoEditOrder.reading("don't cut the dog scene").scenes, ["don't cut the dog scene"])
        // できるか分からない頼みは、「そのままにします」と答えない
        for wish in ["寂しくならないように", "途中で切らないで"] { XCTAssertEqual(AutoEditOrder.reading(wish, isChange: true).unread.count, 1, wish) }
        // どこのことか分からない
        XCTAssertEqual(AutoEditOrder.reading("ここは切らないで", isChange: true).unclear.count, 1)
    }

    /// 「〜しないで」と、ほかの頼みを、続けて書いたとき
    func testRefusalsAreSplitFromOtherWishes() {
        XCTAssertEqual(AutoEditOrder.parts("字幕は消さないで短くして"), ["字幕は消さないで", "短くして"])
        XCTAssertEqual(AutoEditOrder.parts("字幕は消さずに短くして"), ["字幕は消さずに", "短くして"])
        XCTAssertEqual(AutoEditOrder.parts("don't remove the captions but make it shorter"), ["don't remove the captions", "make it shorter"])
        for whole in ["字幕は消さないでください", "切らないでほしい", "消さないでね", "変えないでおいて", "寂しくならないようにして", "a song that is not too loud"] {
            XCTAssertEqual(AutoEditOrder.parts(whole), [whole])
        }
        XCTAssertEqual(AutoEditChat.actions(in: "字幕は消さないで短くして"), [.quick(.shorter)])
        XCTAssertEqual(AutoEditChat.actions(in: "曲はそのままで短くして"), [.quick(.shorter)])
        XCTAssertEqual(AutoEditChat.actions(in: "Don't remove the captions but make it shorter"), [.quick(.shorter)])
        let left = AutoEditChat.split("字幕は消さないで")
        XCTAssertTrue(left.leaves)
        XCTAssertEqual(left.actions, [])
        XCTAssertEqual(left.rest, "")
        let time = AutoEditChat.split("最初の5秒は切らないで、もう少し短く")
        XCTAssertEqual(time.keepTimes, [.first(5)])
        XCTAssertEqual(time.actions, [.quick(.shorter)])
        XCTAssertEqual(time.rest, "")
        // AI に頼むときは、「〜しないで」も一緒に伝える
        let mixed = AutoEditChat.split("笑っている所を多めに、曲は変えないで")
        XCTAssertEqual(mixed.actions, [])
        XCTAssertEqual(mixed.rest, "笑っている所を多めに\n曲は変えないで")
        // 「ありがとう」だけの所は、しないでほしいことがあれば出さない
        XCTAssertEqual(AutoEditChat.split("いいね、曲は変えないで").actions, [])
    }

    /// 題名の中の「〜しないで」や、題名を後ろに書いたとき
    func testTitlesMayContainRefusals() {
        for (wish, title) in ["タイトルは「行かないで」": "行かないで", "「夏の思い出」というタイトルを付けて": "夏の思い出", "「夏の思い出」のタイトルで": "夏の思い出"] {
            XCTAssertEqual(AutoEditOrder.titleWish(wish), .set(title), wish)
            XCTAssertNil(AutoEditOrder.refusal(in: wish), wish)
            XCTAssertEqual(AutoEditChat.actions(in: wish), [.title(.set(title))], wish)
        }
        XCTAssertNil(AutoEditOrder.titleWish("タイトルは消さないで"))
        XCTAssertEqual(AutoEditOrder.titleWish("タイトルは入れないで"), .remove)
    }

    /// 長さが 2 つ書いてあるときは、できあがりの方を読む
    func testReadsTheWantedLength() {
        let lengths: [String: Double?] = [
            "10分の動画を3分にまとめて": 180, "10分の動画を3分に": 180, "turn my 10 minute video into 3 minutes": 180, "3分にして、元は10分の動画です": 180,
            "10分ある動画を1分のショートに": 60, "resume este video de 10 minutos en 1 minuto": 60, "10分の動画を短くまとめて": nil,
            "10分あるけど短くして": nil, "10分あるので1分にして": 60, "20分撮ったけど3分にまとめて": 180, "三十秒で": 30, "half a minute": 30,
            "3分の動画": 180, "1分の動画を作って": 60, "30秒のショート動画": 30, "1分10秒の所を切って": nil, "最初の5秒に商品を見せて、全体は45秒で": 45,
        ]
        for (wish, length) in lengths { XCTAssertEqual(AutoEditOrder.parseDuration(wish), length, wish) }
        func length(_ text: String) -> Double? { AutoEditTalk.followUpLength(text, current: 100, footage: 300) }
        for wish in ["30秒がいい", "30秒の動画にして", "30秒くらいで", "30秒", "30秒でお願い", "make it 30 seconds", "que dure 30 segundos", "30 seconds please", "deixe com 30 segundos"] {
            XCTAssertEqual(length(wish), 30, wish)
        }
        XCTAssertEqual(length("あと10秒短く"), 90)
        XCTAssertEqual(length("20秒長くして"), 120)
        XCTAssertEqual(length("10秒足して"), 110)
        XCTAssertEqual(length("1分より長くしないで"), 60)
        XCTAssertEqual(length("全部使って"), 0)
        XCTAssertNil(length("30秒の所を切って"))
        XCTAssertNil(length("終わりの方を短く"))
        XCTAssertEqual(length("倍の長さにして"), 200)
        XCTAssertEqual(length("一分にして"), 60)
        // 最初の頼み
        func first(_ text: String) -> Double? { AutoEditTalk.firstLength(text, automatic: 60, footage: 300) }
        XCTAssertEqual(first("短くしないで"), 0)
        XCTAssertEqual(first("切らないで"), 0)
        XCTAssertEqual(first("あまり短くしないで"), 84)
        XCTAssertEqual(first("切りすぎないで"), 84)
        XCTAssertEqual(first("長くしないで"), 42)
        XCTAssertEqual(first("10秒短くして"), 290)
        XCTAssertNil(first("くしゃみは切らないで"))
        XCTAssertNil(first("字幕は消さないで"))
    }

    /// 続けて書いた長さは、1 行ずつ読んで、前の行の長さから数える
    func testLengthsWrittenOneAfterAnother() {
        func asked(_ text: String) -> AutoEditTalk.AskedLength { AutoEditTalk.askedLength(in: text, current: 40, footage: 120) }
        XCTAssertEqual(asked("30秒にして\n5秒短くして").length, 25)
        XCTAssertEqual(asked("5秒短くして\n弟の技だけ使って").length, 35)
        XCTAssertEqual(asked("5秒短くして\n30秒にして").length, 30)
        XCTAssertEqual(asked("全部使って\n半分にして").length, 60)
        XCTAssertEqual(asked("弟の技だけ使って\nもっと明るく"), AutoEditTalk.AskedLength())
        XCTAssertEqual(asked("30秒にして").stated, 30)
        XCTAssertNil(asked("30秒にして\n5秒短くして").stated)
        // 「30秒以内で」は、もっと短くしても残る。長くすると、残らない
        XCTAssertEqual(asked("30秒以内で").most, 30)
        XCTAssertEqual(asked("30秒以内で\nもっと短く").most, 30)
        XCTAssertNil(asked("30秒以内で\n1分にして").most)
        // もう収まっている上限は、覚えるだけ。上限だけを言い直したら、新しい上限にする
        XCTAssertEqual(asked("20秒にして\n30秒以内で"), .init(length: 20, stated: 20, most: 30))
        XCTAssertEqual(asked("もっと長くして\n1分以内で"), .init(length: 56, most: 60))
        XCTAssertEqual(asked("30秒以内で\n1分以内で"), .init(length: 60, most: 60))
        XCTAssertEqual(asked("40秒にして\nやっぱり30秒以内で"), .init(length: 30, most: 30))
        XCTAssertEqual(asked("30秒以内で\n20秒にして\n5秒短くして"), .init(length: 15, most: 30))
        XCTAssertTrue(asked("30秒以内で").isLimitOnly)
        XCTAssertFalse(asked("30秒以内で\n20秒にして").isLimitOnly)
        XCTAssertFalse(asked("もっと明るく").isLimitOnly)
        // できあがりがあって、作り方を替えるときは、いまの長さから(前は、元の動画の長さから数えていた)
        func made(_ text: String) -> Double? { AutoEditTalk.firstLength(text, automatic: 60, footage: 120, made: 30) }
        XCTAssertEqual(made("スノボ風にして、5秒短くして"), 25)
        XCTAssertEqual(made("スノボ風にして、10秒長くして"), 40)
        XCTAssertEqual(made("スノボ風にして、半分にして"), 15)
        XCTAssertEqual(made("スノボ風にして、短くしないで"), 30)
        XCTAssertEqual(made("スノボ風にして、切らないで"), 0)
        XCTAssertNil(made("スノボ風にして"))
        XCTAssertEqual(AutoEditTalk.firstLength("スノボ風にして、5秒短くして", automatic: 60, footage: 120), 115)
        // 新しく作る頼みを、改行して続けて書いたとき
        func new(_ text: String, after: AutoEditTalk.AskedLength = .init(), made: Double? = nil) -> AutoEditTalk.AskedLength {
            AutoEditTalk.askedLength(in: text, current: 60, footage: 120, after: after) {
                AutoEditTalk.firstLength($0, automatic: 60, footage: 120, made: made)
            }
        }
        XCTAssertEqual(new("30秒で\n弟の技だけ使って\n5秒短くして").length, 25)
        XCTAssertEqual(new("弟の技だけ使って\n5秒短くして").length, 115)
        XCTAssertEqual(new("弟の技だけ使って\n5秒短くして", made: 30).length, 25)
        XCTAssertEqual(new("弟の技だけ使って\n5秒短くして", after: .init(length: 40)).length, 35)
        XCTAssertEqual(new("弟の技だけ使って\n1分以内で"), .init(length: 60, most: 60))
        XCTAssertEqual(new("弟の技だけ使って\nもっと明るく", after: .init(length: 40, stated: 40)), .init(length: 40, stated: 40))
    }

    /// 「無言は2秒以内に」は、間の長さ(前は、これだけを頼むと、5 秒の動画になった)
    func testAPauseIsNotTheLengthOfTheVideo() {
        for wish in ["無言は2秒以内に", "無言の所は1秒までに", "間は1秒以内に", "間を2秒にして", "沈黙は3秒までで", "話していない所は2秒以内にして", "keep pauses under 2 seconds",
                     "pauses should be 2 seconds", "make the silences 1 second", "deja las pausas en 1 segundo", "as pausas em 2 segundos"] {
            XCTAssertNil(AutoEditOrder.parseDuration(wish), wish)
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), wish)
            XCTAssertNil(AutoEditTalk.ceiling(in: wish), wish)
        }
        for wish in ["無言は2秒以内に、全体は30秒で", "30秒で、無言は2秒以内に", "無言を切って30秒に", "間を詰めて30秒にして", "この動画は30秒で", "make it 30 seconds, pauses under 1 second"] {
            XCTAssertEqual(AutoEditOrder.parseDuration(wish), 30, wish)
        }
        // 「無言を2秒短くして」は、動画を短くする頼みではない
        for wish in ["無言を2秒短くして", "無言の時間を2秒短くして", "沈黙をもっと短くして", "間をもう1秒長くして", "make the pauses 1 second shorter",
                     "make all the silences a bit shorter", "haz las pausas más cortas", "deixe as pausas mais curtas"] {
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), wish)
        }
        XCTAssertEqual(AutoEditTalk.followUpLength("make the video 5 seconds shorter", current: 100, footage: 300), 95)
    }

    /// 「2秒より長い無言は切って」「1場面は3秒より短く」の秒は、動画の長さではない(前は、5 秒の動画になった)。
    /// 「長すぎる間を詰めて」「長くて退屈」を、逆に読まない
    func testTheLengthOfAPartIsNotTheLengthOfTheVideo() {
        let parts = phrases("""
            2秒より長い無言は切って
            2秒よりも長い無言は切って
            3秒より長い間を切って
            3秒を超える無言は全部カット
            3秒を超える間は詰めて
            3秒超えの沈黙をカット
            3秒超の無言を消して
            2秒以上の無言をカット
            2秒以上続く無言をカット
            2秒以上無言が続いたら切って
            2秒以上黙ってる所を切って
            2秒以上しゃべってない所を切って
            無言が2秒以上続いたら切って
            無言が2秒より長く続く所を切って
            間が2秒より長い所は切って
            間が3秒を超えたら切って
            沈黙が5秒を超える所は消して
            15秒より長い無言を切って
            20秒を超える沈黙はカット
            1秒以下の場面は消して
            1秒より短い場面は使わないで
            3秒未満のカットは避けて
            5秒より長いカットは短くして
            5秒より長い場面は短くして
            10秒を超えるカットはなしで
            10秒以上の場面は使わないで
            5秒より長い場面は切って
            15秒より長いカットは入れないで
            1場面は3秒より短く
            1カット3秒以内で
            ワンカット5秒まで
            カットは5秒以内
            場面は3秒ずつ
            長いカットはなしで
            短いカットはなし
            長すぎる間を詰めて
            長すぎる間を短くして
            長すぎる無言をカット
            長い無言を切って
            長い間を詰めて
            間が長すぎるので短くして
            無言が長すぎるから短くして
            最後の場面が長いから短くして
            字幕が長すぎるから短くして
            remove the longer pauses
            cut the longest silence
            drop pauses that are longer than two seconds
            trim gaps longer than half a second
            trim gaps longer than 1.5 seconds
            cut any silence that lasts longer than 2 seconds
            remove pauses lasting more than 2 seconds
            keep pauses shorter than 1 second
            make the pauses shorter than 1 second
            make the pauses 1 second shorter
            the pauses should be shorter
            cut silences that last 15 seconds
            cut pauses longer than 20 seconds
            no silences longer than 15 seconds
            make the last scene longer
            make the captions shorter
            make the intro shorter
            quita los silencios más largos que 2 segundos
            elimina las pausas más largas que 3 segundos
            corta los silencios de más de 2 segundos
            quita las pausas más cortas que un segundo
            quita los silencios que duran más de 2 segundos
            quita las pausas largas
            haz las escenas más largas
            haz la introducción más corta
            corta as pausas mais longas que 2 segundos
            tira os silêncios mais longos que 3 segundos
            remove as pausas maiores que 2 segundos
            remova silêncios que duram mais de 2 segundos
            """)
        for wish in parts {
            XCTAssertNil(AutoEditOrder.parseDuration(wish), wish)
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), wish)
            XCTAssertNil(AutoEditTalk.ceiling(in: wish), wish)
        }
        let videos: [(String, Double)] = [
            ("30秒より長い動画にして", 30),
            ("30秒より短い動画にして", 30),
            ("30秒より短くして", 30),
            ("30秒より長くして", 30),
            ("1分より短く", 60),
            ("1分を超えない動画にして", 60),
            ("無言を切って30秒にして", 30),
            ("間を詰めて1分に", 60),
            ("長い間を切って1分にまとめて", 60),
            ("2秒より長い無言は切って、30秒にして", 30),
            ("30秒にして、2秒より長い無言は切って", 30),
            ("30秒以内のショートにして", 30),
            ("30秒間の動画にして", 30),
            ("ワンカットで30秒の動画にして", 30),
            ("1分くらいの長さで、長い無言は切って", 60),
            ("場面を減らして30秒に", 30),
            ("カットを短くして30秒に", 30),
            ("最後の場面を長くして、全体は1分に", 60),
            ("make it longer than 30 seconds", 30),
            ("make it shorter than 30 seconds", 30),
            ("a video without pauses that lasts 30 seconds", 30),
            ("cut the pauses and make it last 30 seconds", 30),
            ("cut the long pauses and make it 1 minute", 60),
            ("cut the silences to 30 seconds", 30),
            ("haz el video más corto que 30 segundos", 30),
            ("haz un video sin pausas que dure 30 segundos", 30),
            ("deixe o vídeo mais curto que 1 minuto", 60),
            ("um vídeo sem pausas que dure 30 segundos", 30),
        ]
        for (wish, seconds) in videos {
            XCTAssertEqual(AutoEditOrder.parseDuration(wish), seconds, wish)
            XCTAssertEqual(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), seconds, wish)
        }
        let relative: [(Double, [String])] = [
            (0, phrases("""
            カットなしで
            カットはなしで
            この動画のカットはなしで
            ノーカットで
            """)),
            (AutoEditTalk.shorter(100), phrases("""
            長くて退屈
            ちょっと長くて飽きる
            長くて見てられない
            動画が長くて最後まで見てもらえない
            長すぎるから短くして
            長すぎ
            動画が長すぎるので短くして
            もっと短くていい
            短くてもいい
            今より短く
            場面を短くして、もっと短く
            a little shorter please
            make a shorter version
            make the video shorter but keep the longer scenes
            cut the pauses and make it shorter
            deja el video más corto
            una versión más corta
            """)),
            (AutoEditTalk.longer(100, footage: 300), phrases("""
            短くて物足りない
            短くてつまらない
            もっと長くていい
            長くてもいい
            前より長く
            make it a bit longer
            hazlo más largo
            deixa mais longo
            """)),
        ]
        for (length, wishes) in relative {
            for wish in wishes { XCTAssertEqual(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), length, wish) }
        }
        // 「30秒より短く」は、30 秒を超えない
        for wish in ["30秒より短くして", "30秒より短い動画にして", "30秒を超える動画はだめ", "make it shorter than 30 seconds",
                     "haz el video más corto que 30 segundos", "deixe o vídeo mais curto que 30 segundos"] {
            XCTAssertEqual(AutoEditTalk.ceiling(in: wish), 30, wish)
        }
        XCTAssertNil(AutoEditTalk.ceiling(in: "30秒より長くして"))
        XCTAssertFalse(AutoEditTalk.wantsLonger("長くて退屈"))
        XCTAssertFalse(AutoEditTalk.wantsLonger("無言が2秒より長く続く所を切って"))
        XCTAssertTrue(AutoEditTalk.wantsLonger("30秒より長くして"))
        XCTAssertTrue(AutoEditTalk.wantsLonger("もっと長くていいよ"))
    }

    /// 「タイトルは3秒で」「写真は1枚3秒で」「最初の場面を5秒に」は、その所の長さ(前は、5 秒の動画になった)
    func testTheLengthOfATitleOrAPhotoIsNotTheLengthOfTheVideo() {
        let parts = phrases("""
            タイトルは3秒で
            タイトルを5秒表示して
            タイトル3秒で
            タイトルは3秒くらい出して
            タイトルの長さは3秒
            字幕は3秒ずつ
            字幕を2秒長く出して
            テロップは5秒以内
            ロゴを最後に3秒
            写真は3秒ずつ
            写真は1枚3秒で
            写真1枚3秒で
            1枚3秒で
            1枚につき3秒
            3秒に1枚で
            3秒で1枚
            写真を5秒ずつ見せて
            写真は全部2秒で
            写真はそれぞれ4秒
            最初の場面を5秒にして
            最初の場面は3秒で
            最後の場面を10秒にして
            2つ目の場面を4秒に
            最後の写真は5秒で
            オープニングは5秒で
            オープニングを15秒にして
            エンディングは10秒
            イントロは8秒まで
            冒頭を5秒にして
            冒頭は3秒で
            スローは2秒だけ
            トランジションは1秒で
            フェードインは2秒
            曲を30秒にして
            BGMは1分で
            場面を5秒にして
            カットを3秒にして
            カットを2秒短くして
            前半を20秒にして
            the title should be 3 seconds
            show the title for 5 seconds
            show each photo for 3 seconds
            each photo 3 seconds
            3 seconds per photo
            3 seconds for each photo
            photos should be 4 seconds
            make the intro 5 seconds
            make the intro 5 seconds long
            keep the opening under 5 seconds
            make every clip 3 seconds
            captions should stay for 2 seconds
            make the first scene 10 seconds
            a 1 second transition
            el título de 3 segundos
            que el título dure 3 segundos
            cada foto 3 segundos
            3 segundos por foto
            la introducción de 5 segundos
            o título com 3 segundos
            cada foto por 3 segundos
            3 segundos para cada foto
            """)
        for wish in parts {
            XCTAssertNil(AutoEditOrder.parseDuration(wish), wish)
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), wish)
        }
        let videos: [(String, Double)] = [
            ("オープニングは3秒、全体は1分で", 60),
            ("タイトル3秒、全体30秒で", 30),
            ("全体は1分で、写真は3秒ずつ", 60),
            ("1枚3秒で、全体は1分に", 60),
            ("最初の場面は5秒で、全体は30秒にして", 30),
            ("写真を30秒の動画にして", 30),
            ("写真を1分にまとめて", 60),
            ("写真で30秒の動画を作って", 30),
            ("写真10枚で30秒の動画にして", 30),
            ("写真を10秒の動画にして", 10),
            ("写真を10秒にまとめて", 10),
            ("カットを10秒にまとめて", 10),
            ("場面を30秒にまとめて", 30),
            ("話を1分にまとめて", 60),
            ("見どころを15秒にまとめて", 15),
            ("最初から最後までを30秒に", 30),
            ("全部を30秒に", 30),
            ("この場面を30秒にして", 30),
            ("このカットを15秒にして", 15),
            ("この写真で10秒の動画", 10),
            ("字幕付きで30秒にして", 30),
            ("タイトルを入れて30秒にして", 30),
            ("タイトルつけて1分で", 60),
            ("曲に合わせて30秒で", 30),
            ("曲に合わせて15秒にして", 15),
            ("BGMをつけて30秒にして", 30),
            ("テロップ多めで15秒", 15),
            ("スローを入れて30秒に", 30),
            ("スロー多めで1分", 60),
            ("トランジションなしで30秒", 30),
            ("イントロなしで30秒", 30),
            ("オープニングなしで1分にして", 60),
            ("エンディングをつけて1分にして", 60),
            ("インスタ用に30秒", 30),
            ("ショート用に15秒で", 15),
            ("10秒の動画にして", 10),
            ("5秒のショート", 5),
            ("10秒にして", 10),
            ("make it 30 seconds with a 5 second intro", 30),
            ("30 seconds, 3 seconds per photo", 30),
            ("make the photos into a 30 second video", 30),
            ("turn the photos into 1 minute", 60),
            ("make a 30 second intro video", 30),
            ("make it 15 seconds with captions", 15),
            ("add a title and make it 30 seconds", 30),
            ("make this clip 15 seconds", 15),
            ("make a 10 second reel", 10),
            ("make it 10 seconds", 10),
            ("un video de 30 segundos con las fotos", 30),
            ("hazlo de 30 segundos con título", 30),
            ("um vídeo de 30 segundos com as fotos", 30),
            ("deixe com 30 segundos e legendas", 30),
            ("make this 20 seconds", 20),
            ("make the video 45 seconds", 45),
            ("I want 30 seconds", 30),
            ("quiero 30 segundos", 30),
        ]
        for (wish, seconds) in videos {
            XCTAssertEqual(AutoEditOrder.parseDuration(wish), seconds, wish)
            XCTAssertEqual(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), seconds, wish)
        }
        XCTAssertEqual(AutoEditTalk.followUpLength("もう10秒長く", current: 100, footage: 300), 110)
        XCTAssertEqual(AutoEditTalk.followUpLength("5秒だけ伸ばして", current: 100, footage: 300), 105)
    }

    /// 「着地は3秒くらい見せて」「転んだ所は2秒で」「助走を短く」は、その場面のこと(前は、5 秒の動画になったり、全体が短くなったりした)。
    /// 「3分の1にして」は、3 分の動画ではない
    func testTheLengthOfATrickIsNotTheLengthOfTheVideo() {
        let parts = phrases("""
            着地は3秒くらい見せて
            着地を2秒見せて
            着地を長く見せて
            着地のあとを長く
            着地のあと2秒残して
            技のあとは1秒残して
            技のあと1秒残して
            技の前は2秒くらい
            技を1つ5秒くらいで
            技ごとに3秒
            1人5秒ずつ
            1つ3秒くらいでつないで
            場面ごとに3秒
            ジャンプは5秒くらいのスローで
            ジャンプを長く見せて
            転んだ所は2秒で
            転んだ所は短く
            転んだ所を短くして
            失敗は1秒ずつ
            失敗は短くていい
            助走は短くして
            助走を短く
            助走を長く見せて
            助走が長い
            助走が長くて退屈
            助走が長いから短くして
            リプレイは3秒で
            滑ってる所を長めに
            滑ってる所は10秒以上使って
            最後に2秒残して
            3秒止めて
            字幕の表示時間を長くして
            曲が短いから長くして
            カットをもっと短く
            カットをもう少し長く
            カットが短すぎる
            カットが長すぎる
            30秒の前後を切って
            画面の3分の1に
            音を3分の1に
            show the landing for 3 seconds
            hold the landing for 2 seconds
            make the landings longer
            make the tricks shorter
            """)
        for wish in parts {
            XCTAssertNil(AutoEditOrder.parseDuration(wish), wish)
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), wish)
        }
        let videos: [(String, Double)] = [
            ("間を残しつつ1分にして", 60),
            ("字幕を残しつつ30秒にして", 30),
            ("曲は残しながら1分にして", 60),
            ("テンポを上げつつ1分にして", 60),
            ("30秒前後", 30),
            ("30秒前後で", 30),
            ("1分前後の動画にして", 60),
            ("30秒弱で", 30),
            ("30秒強で", 30),
            ("1分ちょっとにして", 60),
            ("30秒あたりで", 30),
            ("全体は8秒で", 8),
            ("動画は8秒で", 8),
            ("これを8秒にして", 8),
            ("旅行を8秒にまとめて", 8),
            ("8秒の動画にして", 8),
            ("8秒にして", 8),
            ("長さは8秒", 8),
            ("5秒だけ残して", 5),
            ("60秒に収まらないから短くして", 60),
            ("1分を超えてるから短くして", 60),
            ("1分を超えちゃうから縮めて", 60),
            ("間を詰めて1分に", 60),
            ("keep it under 8 seconds", 8),
            ("show the video in 30 seconds", 30),
        ]
        for (wish, seconds) in videos {
            XCTAssertEqual(AutoEditOrder.parseDuration(wish), seconds, wish)
            XCTAssertEqual(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), seconds, wish)
        }
        let relative: [(String, Double)] = [
            ("滑りをもっと長く", 140),
            ("もっと長く見たい", 140),
            ("もう少し長く見せて", 140),
            ("3分の1にして", 33),
            ("3分の2の長さに", 67),
            ("4分の1くらいに", 25),
            ("動画を3分の1に縮めて", 33),
            ("前より短く", 70),
        ]
        for (wish, seconds) in relative {
            XCTAssertNil(AutoEditOrder.parseDuration(wish), wish)
            XCTAssertEqual(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), seconds, wish)
        }
        // 「1分を超えてるから」「60秒に収まらないから」は、そこまでに収める
        for wish in ["60秒に収まらないから短くして", "1分を超えてるから短くして", "1分を超えちゃうから縮めて"] { XCTAssertEqual(AutoEditTalk.ceiling(in: wish), 60, wish) }
    }

    /// 「1分以上にして」は 1 分を下回らないように、「30秒から1分くらい」は 1 分を超えないように(できあがりは、拍に合わせて少し前後する)。
    /// 「短い動画にして」「もう5秒ほしい」も読む
    func testMoreWaysToSayTheLength() {
        let others = phrases("""
            10秒以上の場面は使わないで
            1分以上の動画は使わないで
            10秒から15秒を消して
            10秒から20秒だけ使って
            10秒から15秒の字幕を消して
            短い動画に合う曲にして
            短いのに見やすい
            テンポが速いのでゆっくりに
            テンポが遅いので早くして
            曲が静かなので変えて
            """)
        for wish in others {
            XCTAssertNil(AutoEditOrder.parseDuration(wish), wish)
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), wish)
        }
        let videos: [(String, Double)] = [
            ("30秒だけ使って", 30),
            ("1分オーバーしないで", 60),
            ("3分以上の動画にして", 196),
            ("30秒から1分くらい", 55),
            ("30秒〜1分くらいで", 55),
            ("30秒から1分で", 55),
            ("2、3分で", 166),
            ("1分か2分で", 120),
            ("20-30秒で", 28),
            ("30〜40秒くらいがいい", 37),
            ("45秒〜1分で", 55),
            ("30秒〜1分", 55),
            ("旅行2026、30秒で", 30),
            ("パート2、30秒で", 30),
            ("summer 2026, 30 seconds", 30),
            ("2分から30秒にして", 30),
            ("30秒から1分にして", 60),
            ("30秒から1分に伸ばして", 60),
            ("1分から30秒に短くして", 30),
            ("shorten it from 2 minutes to 30 seconds", 30),
            ("extend it from 30 seconds to 1 minute", 60),
            ("30秒間がいい", 30),
            ("1分間くらいで", 60),
            ("1分がちょうどいい", 60),
            ("30秒→15秒", 15),
            ("12/24、30秒で", 30),
            ("2026-10-25、30秒で", 30),
            ("1分30で", 90),
            ("30秒くらいの静かな動画にして", 30),
            ("30秒で1カット", 30),
            ("ダイジェストは8秒で", 8),
            ("30秒間に見どころを詰めて", 30),
            ("make it 30 to 60 seconds", 55),
            ("between 30 and 60 seconds", 55),
            ("de 30 a 60 segundos", 55),
            ("写真は3秒、1分で", 60),
            ("1枚3秒、30秒で", 30),
            ("長い動画だから30秒に", 30),
            ("6秒のループ動画", 6),
            ("15秒の縦動画", 15),
        ]
        for (wish, seconds) in videos {
            XCTAssertEqual(AutoEditOrder.parseDuration(wish), seconds, wish)
            XCTAssertEqual(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), seconds, wish)
        }
        let relative: [(String, Double)] = [
            ("もう5秒ほしい", 105),
            ("あと10秒ほしい", 110),
            ("5秒足りない", 105),
            ("3秒オーバーしてる", 97),
            ("10秒オーバーしてるから切って", 90),
            ("短い動画にして", 70),
            ("短い動画がいい", 70),
            ("短いのがいい", 70),
            ("長い動画にして", 140),
            ("長いのがいい", 140),
            ("長い動画を短くして", 70),
            ("半分くらい短く", 50),
            ("半分カットして", 50),
            ("10秒間短くして", 90),
            ("cut at least 5 seconds", 95),
            ("10秒間伸ばして", 110),
            ("10秒間切って", 90),
        ]
        for (wish, seconds) in relative { XCTAssertEqual(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), seconds, wish) }
        // はじめて作るときの長さだけを読む文
        let first: [(String, Double)] = [
            ("1分以上にして", 65), ("最低1分はほしい", 65), ("1分は超えたい", 65), ("at least 1 minute", 65), ("少なくとも1分", 65), ("せめて30秒", 33),
            ("1〜2分で", 110), ("1分30秒〜2分で", 110), ("between 1 and 2 minutes", 110),
            ("30秒 無言カット", 30), ("1分くらい無言カットで", 60), ("30秒以内のクリップを作って", 30), ("30秒の1カット動画", 30),
            ("no captions 30 seconds", 30), ("slow motion 30 seconds", 30), ("sin título 30 segundos", 30), ("Osaka 2026, 1 minute reel", 60),
            ("part 2 - 30 seconds", 30), ("top 10, 15 seconds", 15),
        ]
        for (wish, seconds) in first { XCTAssertEqual(AutoEditOrder.parseDuration(wish), seconds, wish) }
        // 「1分以上」「30秒から1分」は、もうその中なら、いまの長さのまま。足りないときの一言は、いちばん短い長さから
        let ranges: [(String, Double, Double, Double)] = [
            ("1分以上にして", 100, 100, 60), ("1分以上にして", 40, 65, 60), ("最低1分はほしい", 80, 80, 60),
            ("30秒から1分くらい", 45, 45, 30), ("30秒から1分くらい", 100, 55, 30), ("30秒から1分くらい", 20, 55, 30),
            ("1〜2分で", 100, 100, 60), ("1〜2分で", 30, 110, 60),
            ("30秒から1分の間で", 100, 55, 30), ("30秒から1分の間にして", 45, 45, 30), ("1分から2分の間にして", 30, 110, 60),
            ("長さは30秒から1分", 100, 55, 30), ("尺は1分〜2分", 30, 110, 60), ("1分の間に見どころをまとめて", 100, 60, 60),
            ("make it at least 1 minute", 40, 65, 60), ("entre 30 y 60 segundos", 100, 55, 30), ("al menos 1 minuto", 80, 80, 60),
        ]
        for (wish, current, length, stated) in ranges {
            XCTAssertEqual(AutoEditTalk.followUpLength(wish, current: current, footage: 300), length, "\(wish) \(current)")
            XCTAssertEqual(AutoEditTalk.statedLength(wish), stated, wish)
        }
        // 動画のはじめや終わりの長さ・無言の長さは、動画の長さではない
        let parts = phrases("""
            頭の2秒を切って
            ラストの5秒を消して
            お尻の3秒を切って
            後ろの3秒を切って
            終わりの4秒はいらない
            出だしの3秒をカット
            真ん中の10秒だけ使って
            3秒間の無言を切って
            3秒間あけて
            5秒間黙ってる所を切って
            間を20秒にして
            0.5秒でパッパッと切り替えて
            the pause goes on for 20 seconds
            quita los 20 segundos de silencio
            corta os 20 segundos de silêncio
            """)
        for wish in parts { XCTAssertNil(AutoEditOrder.parseDuration(wish), wish) }
    }

    /// わけと頼みが続く文(「長くて退屈だから30秒にして」)は、頼みの方を読む。前は、わけだけを読んで、30 秒を聞き落としていた
    func testAReasonIsReadWithItsWish() {
        let lengths: [(String, Double)] = [
            ("長くて退屈だから30秒にして", 30), ("長くて見てもらえないから15秒に", 15), ("長くてインスタに載らないから60秒に", 60), ("動画が長くて飽きるから半分にして", 50),
            ("短くて物足りないから1分にして", 60), ("長くて退屈だから、10秒短くして", 90), ("長くてストーリーに載せられないから15秒で", 15), ("短すぎてわからないから45秒に", 45),
            ("短くて物足りないので、1分にして", 60), ("長いから、30秒にして", 30), ("長いから半分にして", 50), ("短すぎるので倍の長さに", 200), ("長い旅だったから3分にして", 180),
            ("カットが長くて飽きるから30秒にして", 30), ("テンポが遅いから30秒にして", 30), ("テンポが遅いから半分にして", 50), ("テンポが悪いから30秒にして", 30),
            ("長すぎる。10秒短くして", 90), ("長い。30秒にして", 30), ("短すぎる。1分にして", 60),
            ("too long, make it 30 seconds", 30), ("too long, cut 10 seconds", 90), ("it's too short, make it a minute", 60), ("it's too long so cut it to 30 seconds", 30),
            ("es muy largo, déjalo en 30 segundos", 30),
            ("長いので30秒にして", 30), ("長すぎるから、弟の技だけで1分にして", 60),
        ]
        for (wish, seconds) in lengths {
            let split = AutoEditChat.split(wish)
            XCTAssertEqual(split.actions, [], wish)
            XCTAssertEqual(AutoEditTalk.followUpLength(split.rest, current: 100, footage: 300), seconds, wish)
        }
        // 長さやテンポは、わけだけ: 頼まれたことだけをする
        let others = phrases("""
            長くて退屈だから最後の5秒を切って
            長くて退屈だから字幕を入れて
            長くて退屈だから曲を入れて
            長すぎるから字幕を減らして
            長いから、弟の所だけ使って
            短くて物足りないから曲を足して
            説明が長くてつまらないので曲を入れて
            テンポが悪いから曲を変えて
            遅いから曲を変えて
            テンポが悪いから最後を切って
            短くて重要な所だけ使って
            長くて飽きない
            長くても飽きない
            長くてすみません
            長くて大変そう
            短くていいね
            短くても伝わるように
            """)
        for wish in others {
            let split = AutoEditChat.split(wish)
            XCTAssertFalse(split.actions.contains { if case .quick = $0 { return true } else { return false } }, "\(wish) \(split.actions)")
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), wish)
        }
        let table: [(Action, [String])] = [
            (.quick(.shorter), ["長くて退屈", "長くて飽きる", "長くて退屈だから短くして", "長くて退屈だから直して", "長くて退屈だから、直して", "飽きるから短くして", "見てもらえないから短くして",
                                "だるいから短く", "長すぎるから切って", "長いから直して", "長いから切って", "it's too long so fix it", "長い。もっと短く",
                                "長くて退屈だから見やすくして", "話が長くて退屈だから切って", "話が長いから短くして", "長いので見やすくして", "ちょっと長いのでまとめて",
                                "長すぎるから適当にカットして", "長すぎるので編集し直して", "長すぎるから見どころだけにして", "長すぎるので、いい所だけにして", "長くて退屈だから面白い所だけ使って", "長すぎるのでうまく切って",
                                "長すぎるからサクッとまとめて", "テンポが悪いので短くして", "テンポが悪いので、短くして", "短いのでいいよ", "もう少し短いのでお願いします",
                                "長くてだらだらしてる", "長くてグダグダ", "長くて冗長", "長くて単調", "長くてテンポが悪い", "長くて余計な所が多い", "長くて残念", "長くて楽しくない",
                                "it's a bit too long", "it's way too long", "長い。直して", "長すぎる。何とかして", "長くて間に合わない",
                                "too long, fix it", "too long and boring", "es muy largo, acórtalo", "é muito longo e chato"]),
            (.quick(.longer), ["短くて物足りない", "短くて物足りないから長くして", "短くて物足りないので、もう少し長くして", "短い。もう少し長く", "短いから直して", "動画が短くて物足りない",
                               "短いので見やすくして", "短くてもの足りない", "短くてもったいない", "短くて中途半端", "短くて説明不足", "短くてがっかり", "短くて内容が薄い", "短くてすぐ終わる",
                               "短くて面白くない"]),
            (.quick(.faster), ["退屈だからテンポよくして", "眠くなるから速くして", "テンポが悪くて眠くなる", "長いのでテンポよくして", "テンポが悪い。直して", "遅い。もっとテンポよく", "too slow, make it faster",
                               "場面が長くて飽きる", "場面が長すぎる", "ひとつの場面が長い", "ひとつひとつのカットが長い", "ワンシーンを短めに", "一つ一つの場面は短く", "切り替えを増やして", "está muito lento",
                               "テンポが遅いから直して", "too boring, make it faster", "it’s too long so make it faster",
                               "間延びしてるので見やすくして", "間延びしてるので、見やすくして", "遅いから眠くなる", "その3、テンポよく", "パート2、もっとテンポよく",
                               "退屈", "眠くなる", "見てて飽きる", "退屈だから何とかして", "つまらないから直して", "飽きるから面白くして"]),
            (.quick(.slower), ["速すぎる。もう少しゆっくり", "テンポが速くて疲れるから、ゆっくりにして", "切り替えが多すぎるから減らして", "カットが多い。減らして", "展開が早いから、もっとゆっくりにして",
                               "テンポが速いから直して", "切り替えが多いから切り替えを減らして", "カットが多くて疲れるからカットを減らして"]),
            (.thanks, ["短くてわかりやすい", "短くて助かる", "長くて感動した", "長くて見応えがある", "感動した", "めっちゃ感動した", "楽しかった",
                       "短くて見やすい", "長くて飽きない", "長いけどいいね", "短いけど面白い"]),
            // わけのあとの、ほかの頼みも、その場でする(前は、AI に頼むことにしていた)
            (.cut(.last(5)), ["長くて退屈だから最後の5秒を切って", "長いから最後の5秒を切って", "長いから、最後の5秒を切って", "it's too long so cut the last 5 seconds"]),
            (.cut(.first(3)), ["出だしの3秒をカット", "長いから出だしの3秒を切って"]),
            (.song(nil), ["曲が暗いから変えて", "曲が静かなので変えて", "BGMが合わないから別のにして", "遅いから曲を変えて", "テンポが悪いから曲を変えて", "長くて退屈だから曲を入れて",
                          "短くて物足りないから曲を足して", "曲もつけて", "pon música"]),
            (.noSong, ["曲はほしくない", "BGMは欲しくない", "音楽はほしくないです", "曲を入れるのはやめて", "BGMを入れるのはなしで"]),
            (.captions, ["長くて退屈だから字幕を入れて"]),
        ]
        for (action, wishes) in table {
            for wish in wishes { XCTAssertEqual(AutoEditChat.actions(in: wish), [action], wish) }
        }
        // ほめているのではなく、頼み・困っていること・質問
        for wish in ["短くてかっこいい動画にして", "短くてわかりやすくして", "短くて見やすくして", "短くて面白くして", "短くてかっこよく", "短くて見やすくお願いします",
                     "テンポが良くて見やすくして", "短くて見やすくない", "短くて見やすいですか"] {
            XCTAssertNotEqual(AutoEditChat.actions(in: wish), [.thanks], wish)
        }
        for wish in ["短くてわかりやすくして", "短くて見やすくして", "短くて面白くして", "短くてかっこよく", "短くて見やすくお願いします", "短いのでお願いします"] {
            XCTAssertEqual(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), 70, wish)
        }
        // 「〜してから」「〜し、」「〜けど」でつないだ 2 つの頼みは、どちらもする(前は、先の方を、わけだと思って落としていた)
        let pairs: [(String, [String])] = [
            ("間を詰めてから、もう少し短くして", ["間", "短く"]), ("もう少し短くしてから、テンポを上げて", ["短く", "テンポ"]), ("無言をカットし、テンポを上げて", ["間", "テンポ"]),
            ("もっと短くし、テンポよくして", ["短く", "テンポ"]), ("テンポを上げてほしいけど、もう少し短くして", ["テンポ", "短く"]), ("間を詰めてから、字幕を入れて", ["間", "字幕"]),
            ("too long and add music", ["短く", "曲"]), ("it's too slow and make it shorter", ["テンポ", "短く"]), ("曲を変えてから、短くして", ["曲", "短く"]),
        ]
        for (wish, wanted) in pairs {
            let names = (AutoEditChat.actions(in: wish) ?? []).map { action -> String in
                switch action {
                case .tighten: return "間"
                case .quick(.shorter): return "短く"
                case .quick(.faster): return "テンポ"
                case .captions: return "字幕"
                case .song: return "曲"
                default: return "\(action)"
                }
            }
            XCTAssertEqual(names, wanted, wish)
        }
        // 「長いけど、このままでいい」は、何もしない
        for wish in ["ちょっと長いけど、このままでいい", "長いけど、切らないで", "少し短いけど、変えないで", "長いから、そのままで", "長いけどこのままで", "短いけど変えないで",
                     "短くするのはやめて", "変えるのはなしで"] {
            let split = AutoEditChat.split(wish)
            XCTAssertEqual(split.actions, [], wish)
            XCTAssertEqual(split.rest, "", wish)
            XCTAssertTrue(split.leaves, wish)
        }
        XCTAssertEqual(AutoEditChat.split("長くて退屈だから、字幕は残して短くして").actions, [.quick(.shorter)])
        let pauses = phrases("""
            間が長いから切って
            間が長すぎるので詰めて
            間が長いから、詰めて
            話の間をもう少し詰めて
            話と話の間を短く
            誰も話してない所を切って
            15秒くらい誰も話してない所を切って
            the pauses are too long, cut them
            las pausas son muy largas
            """)
        for wish in pauses {
            let actions = AutoEditChat.actions(in: wish) ?? []
            XCTAssertEqual(actions.count, 1, wish)
            XCTAssertTrue(actions.allSatisfy { if case .tighten = $0 { return true } else { return false } }, "\(wish) \(actions)")
        }
        // 「もっと短く。テンポよく」は、どちらもする
        for wish in ["もっと短く。テンポよく", "もっと短く、テンポよく", "短くしてテンポも上げて"] {
            XCTAssertEqual(AutoEditChat.actions(in: wish), [.quick(.shorter), .quick(.faster)], wish)
        }
        // わけの所を、読み取れない頼みとして数えない(前は、「「長いから」は、AIなら…」と、料金を見せていた)
        let clear = phrases("""
            長いから、30秒にして
            長くて退屈だから、30秒にして
            テンポが悪いから、30秒にして
            長い。30秒にして
            長い。直して
            too long, make it 30 seconds
            it's too long, make it 30 seconds
            es muy largo, déjalo en 30 segundos
            é muito longo, deixe em 30 segundos
            パート2、30秒で
            part 2, 30 seconds
            summer 2026, 30 seconds
            長いから見やすくして
            """)
        for wish in clear {
            for isChange in [true, false] where wish != "長い。直して" || isChange {
                let reading = AutoEditOrder.reading(AutoEditChat.split(wish).rest, isChange: isChange)
                XCTAssertEqual(reading.unread + reading.unsupported + reading.unclear, [], "\(wish) \(isChange)")
            }
        }
        XCTAssertEqual(AutoEditOrder.reading("長いから、弟の所だけ使って", isChange: true).unread, ["弟の所"])
        XCTAssertNotNil(AutoEditOrder.reading("add the title summer 2026").title)
        // 場面のことを、わけだと思って落とさない
        XCTAssertEqual(AutoEditOrder.reading("眠ってる所、食べてる所を多めに", isChange: true).unread, ["眠ってる所", "食べてる所"])
        for place in ["眠ってる赤ちゃん", "眠ってる所", "疲れた顔", "つまらない所", "最後まで見せて", "眠ってる赤ちゃんから始めて", "飽きた顔の弟を使って", "長い廊下から始めて", "早い時間から始めて",
                      "退屈そうな犬を使って", "短い動画だから字幕を大きくして"] {
            XCTAssertEqual(AutoEditChat.withoutReason(place), place)
        }
        // 会話ではできないこと。動画ぜんぶのテンポを変えたり、字幕を付けたりしない
        for wish in ["着地をゆっくり見せて", "技をもっとゆっくり", "転んだ所をゆっくり", "長すぎるから字幕を減らして", "テロップを増やして", "字幕が読めないから長くして"] {
            let split = AutoEditChat.split(wish)
            XCTAssertEqual(split.actions, [], wish)
            let reading = AutoEditOrder.reading(split.rest, isChange: true)
            XCTAssertEqual(reading.unsupported.count, 1, wish)
            XCTAssertFalse(reading.changesSettings, wish)
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), wish)
        }
        XCTAssertEqual(AutoEditTalk.followUpLength("技をゆっくり見せて30秒にして", current: 100, footage: 300), 30)
    }

    /// わけがいくつ続いても、読むのに時間がかからない(1 つずつ読み直すと、続くほど何倍にもなる)
    func testManyReasonsAreReadQuickly() {
        let began = Date()
        XCTAssertEqual(AutoEditChat.actions(in: String(repeating: "長くて退屈だから", count: 12) + "短くして"), [.quick(.shorter)])
        XCTAssertEqual(AutoEditTalk.followUpLength(String(repeating: "長いから", count: 12) + "直して", current: 100, footage: 300), 70)
        XCTAssertEqual(AutoEditTalk.followUpLength(String(repeating: "長いから、", count: 12) + "30秒にして", current: 100, footage: 300), 30)
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
    }

    /// できあがりを見て、ふつうに書きそうな感想や頼み
    func testEverydayFeedback() {
        let tables: [(AutoEditChat.Action, [String])] = [
            (.quick(.shorter), ["この動画は長い", "この動画は時間が長い", "この動画長くない？", "ちょっと長くない?", "長くないですか？", "説明が長い", "解説が長くて眠い", "長いし退屈", "見どころだけにして", "面白い所だけ使って",
                                "いい所だけ残して", "もう少し短くしたい", "短くしたけど、まだ長い", "いいけど長い", "いい感じだけど長い", "いい感じ。でも長い", "曲はいいけど、長い", "テンポはいいけど長い",
                                "もう少し短いといいな", "もう少し短かったら嬉しい", "長くないほうがいい", "前より長くなった", "さっきより長い", "i like it but it's too long", "it's good but a bit long", "me gusta pero es muy largo",
                                "it's a bit long", "a bit long", "it's long", "es un poco largo", "está um pouco longo"]),
            (.quick(.longer), ["この動画は短い", "短くない？", "it's a bit short"]),
            (.quick(.faster), ["テンポいまいち", "テンポだけ上げて", "全体的にいいけどテンポが悪い", "見てて眠くなる", "退屈。眠くなる", "退屈じゃない？", "退屈。直して", "曲はいいけど、退屈", "いいけど見てて飽きる", "もう少しテンポがほしい", "テンポがもう少し速いといいな", "it's boring", "it's a bit slow"]),
            (.quick(.slower), ["ちょっと早くない？", "テンポだけ下げて", "テンポを落として", "テンポをもう少し落として", "疲れるから、テンポを落として", "it's a bit fast"]),
            (.touch(.brighter), ["この動画は暗い", "夜だから明るくして", "もう少し明るいと嬉しい", "暗いから明るくして", "暗いから、明るくして", "暗くない？", "暗くて見えない", "暗くて顔がよく見えない", "画面が暗いので直して", "画面が見づらいから明るくして", "曲を変えたけど、まだ暗い",
                                 "いい感じだけど暗い", "it's too dark to see", "the video is dark", "está muy oscuro", "o vídeo está um pouco escuro"]),
            (.touch(.darker), ["明るすぎて見えない", "まぶしいから暗くして"]),
            (.touch(.quieterMusic), ["曲がうるさいから小さくして", "曲がうるさいから、小さくして", "曲がうるさい。小さくして", "曲が大きいので下げて", "曲がうるさくて声が聞こえない", "音楽が大きすぎて話が聞き取れない",
                                     "字幕があるから、曲は小さくして", "the music is a bit loud", "la música está muy alta"]),
            (.touch(.louderVoice), ["声が小さくて聞こえない", "声が小さいから大きくして", "声がもう少し大きいといいな", "何を言ってるか分からない", "聞こえない", "i can't hear him"]),
            (.touch(.louder), ["音が小さいから大きくして", "音が小さすぎて聞こえない", "音小さくない？"]),
            (.touch(.quieter), ["うるさいから下げて", "うるさくない？"]),
            (.touch(.mute), ["音がうるさいから消して"]),
            (.noSong, ["曲がうるさいから消して", "曲が邪魔だから、消して"]),
            (.song(nil), ["暗いから曲を変えて", "暗いから、曲を変えて", "曲も合わない", "keep it as it is but change the music", "曲が合わないから、変えて", "曲が暗いので、変えて", "曲が静かだから、変えて", "曲がうるさいから変えて"]),
            (.noCaptions, ["曲があるから、字幕はいらない", "曲はいいけど字幕はいらない"]),
            (.undo, ["長すぎる。元に戻して", "元に戻したい"]),
            (.export, ["これでいいから書き出して", "これで十分", "これで大丈夫です"]),
            (.thanks, ["ちょっと長いけど大丈夫", "短いけど面白い", "長いけどいいね", "楽しいし、いい感じ", "暗いけどいい感じ", "この動画はすごくいい"]),
        ]
        for (action, wishes) in tables {
            for wish in wishes { XCTAssertEqual(AutoEditChat.actions(in: wish), [action], wish) }
        }
        // 2 つとも直す
        let pairs: [(String, [AutoEditChat.Action])] = [
            ("長いし、暗い", [.quick(.shorter), .touch(.brighter)]), ("長いし、テンポも悪い", [.quick(.shorter), .quick(.faster)]), ("長いしテンポも悪い", [.quick(.shorter), .quick(.faster)]),
            ("字幕を入れてから明るくして", [.captions, .touch(.brighter)]), ("曲を小さくしてから、声を大きくして", [.touch(.quieterMusic), .touch(.louderVoice)]), ("短いし、曲も合わない", [.quick(.longer), .song(nil)]),
            ("長くない？曲も変えて", [.quick(.shorter), .song(nil)]), ("暗いし、音も小さい", [.touch(.brighter), .touch(.louder)]),
        ]
        for (wish, actions) in pairs { XCTAssertEqual(AutoEditChat.actions(in: wish), actions, wish) }
    }

    /// 2 つの頼みを続けて書いたら、どちらもする。「長いから、〜」のわけは、しない(組み合わせを全部ためす)
    func testEveryPairOfWishes() {
        let wishes: [(String, AutoEditChat.Action, Int)] = [
            ("曲を変えて", .song(nil), 0), ("字幕を消して", .noCaptions, 1), ("もっと明るくして", .touch(.brighter), 2), ("もっと短くして", .quick(.shorter), 3), ("テンポよくして", .quick(.faster), 4),
            ("縦にして", .touch(.shape(.portrait9x16)), 5), ("最後の5秒を切って", .cut(.last(5)), 6), ("音を大きくして", .touch(.louder), 7),
        ]
        for first in wishes {
            for second in wishes where second.2 != first.2 {
                for joint in ["、", "。あと", ""] {
                    let said = first.0 + joint + second.0
                    XCTAssertEqual(AutoEditChat.actions(in: said), [first.1, second.1], said)
                }
            }
        }
        let troubles: [(String, AutoEditChat.Action, Int)] = [("長い", .quick(.shorter), 3), ("テンポが悪い", .quick(.faster), 4), ("暗い", .touch(.brighter), 2), ("曲が合わない", .song(nil), 0)]
        for (trouble, cure, kind) in troubles {
            for wish in wishes where wish.2 != kind {
                XCTAssertEqual(AutoEditChat.actions(in: trouble + "。" + wish.0), [cure, wish.1], trouble + "。" + wish.0)
                XCTAssertEqual(AutoEditChat.actions(in: trouble + "から、" + wish.0), [wish.1], trouble + "から、" + wish.0)
                XCTAssertEqual(AutoEditChat.actions(in: trouble + "から" + wish.0), [wish.1], trouble + "から" + wish.0)
            }
            for praise in ["いい感じ。でも", "いいけど、", "全体的にいいけど"] { XCTAssertEqual(AutoEditChat.actions(in: praise + trouble), [cure], praise + trouble) }
            for fix in ["から直して", "から、直して", "。直して"] { XCTAssertEqual(AutoEditChat.actions(in: trouble + fix), [cure], trouble + fix) }
            // 「テンポが悪いけど、もっと明るくして」の、うしろの頼みを落とさない
            for wish in wishes where wish.2 != kind { XCTAssertEqual(AutoEditChat.actions(in: trouble + "けど、" + wish.0)?.last, wish.1, trouble + "けど、" + wish.0) }
        }
    }

    /// 「曲がうるさいから、もっと明るくして」の「明るく」は、曲のことではない。「小さくして」は、曲のこと
    func testReasonsAboutThings() {
        let wishes: [(String, AutoEditChat.Action)] = [
            ("もっと明るくして", .touch(.brighter)), ("もっと短くして", .quick(.shorter)), ("もう少し長くして", .quick(.longer)), ("テンポよくして", .quick(.faster)), ("もっとゆっくりにして", .quick(.slower)),
            ("縦にして", .touch(.shape(.portrait9x16))), ("元に戻して", .undo), ("書き出して", .export), ("字幕を消して", .noCaptions), ("タイトルを「夏」にして", .title(.set("夏"))),
        ]
        for reason in ["曲がうるさい", "曲が合わない", "音が小さい", "声が小さい", "画面が暗い"] {
            for (wish, action) in wishes where !(reason == "画面が暗い" && action == .touch(.brighter)) {
                for joint in ["から、", "から", "ので、"] { XCTAssertEqual(AutoEditChat.actions(in: reason + joint + wish), [action], reason + joint + wish) }
            }
            XCTAssertEqual(AutoEditChat.split(reason + "から弟は残して").rest, "弟は残して")
            XCTAssertEqual(AutoEditChat.split(reason + "からこのままでいい").actions, [], reason)
        }
        for (said, action) in [("曲がうるさい。小さくして", AutoEditChat.Action.touch(.quieterMusic)), ("曲が合わない。変えて", .song(nil)), ("字幕が邪魔。消して", .noCaptions), ("画面が暗い。明るくして", .touch(.brighter)),
                               ("声が小さい。大きくして", .touch(.louderVoice)), ("曲が寂しいから、明るくして", .song(.bright)), ("声が小さいから聞こえない", .touch(.louderVoice))] {
            XCTAssertEqual(AutoEditChat.actions(in: said), [action], said)
        }
    }

    /// 「あと」「やっぱり」は、頼みの名前に入れない。「あと10秒長くして」の「あと」は、残す
    func testLeadingWordsAreNotPartOfTheWish() {
        for opening in ["曲を変えて。あと", "やっぱり", "でも、やっぱり", "それと"] {
            XCTAssertEqual(AutoEditChat.split(opening + "弟は残して").rest, "弟は残して", opening)
        }
        XCTAssertEqual(AutoEditOrder.parts("あと10秒長くして"), ["あと10秒長くして"])
        XCTAssertEqual(AutoEditOrder.parts("あとは残して"), ["あとは残して"])
        XCTAssertEqual(AutoEditOrder.parts("あとは弟を多めに"), ["弟を多めに"])
        XCTAssertEqual(AutoEditOrder.reading("弟だけ", isChange: true).scenes, ["弟"])
        XCTAssertEqual(AutoEditOrder.reading("写真だけ使って", isChange: true).scenes, [])
    }

    /// 題名の「」の前後でも、頼みを分ける。「」の中では分けない
    func testWishesAroundQuotes() {
        XCTAssertEqual(AutoEditChat.actions(in: "タイトルを「夏」にして曲を変えて"), [.title(.set("夏")), .song(nil)])
        XCTAssertEqual(AutoEditChat.actions(in: "曲を変えてタイトルを「夏」にして"), [.song(nil), .title(.set("夏"))])
        XCTAssertEqual(AutoEditChat.actions(in: "このままタイトルを「夏」にして"), [.title(.set("夏"))])
        XCTAssertEqual(AutoEditOrder.parts("「字幕を消して曲を変えて」って言ってる所を使って字幕も入れて"), ["「字幕を消して曲を変えて」って言ってる所を使って", "字幕も入れて"])
    }

    /// 英語などで続けて書いた頼みも、どちらもする
    func testPairsOfWishesInOtherLanguages() {
        let languages: [(joint: String, wishes: [(String, AutoEditChat.Action, Int)])] = [
            (" and ", [("change the music", .song(nil), 0), ("add captions", .captions, 1), ("remove the captions", .noCaptions, 1), ("make it brighter", .touch(.brighter), 2), ("make it shorter", .quick(.shorter), 3),
                       ("cut the last 5 seconds", .cut(.last(5)), 4), ("make it vertical", .touch(.shape(.portrait9x16)), 5)]),
            (" y ", [("cambia la música", .song(nil), 0), ("añade subtítulos", .captions, 1), ("hazlo más claro", .touch(.brighter), 2), ("hazlo más corto", .quick(.shorter), 3), ("corta los últimos 5 segundos", .cut(.last(5)), 4)]),
            (" e ", [("troca a música", .song(nil), 0), ("adicione legendas", .captions, 1), ("deixa mais claro", .touch(.brighter), 2), ("deixa mais curto", .quick(.shorter), 3), ("corta os últimos 5 segundos", .cut(.last(5)), 4)]),
        ]
        for (joint, wishes) in languages {
            for first in wishes {
                for second in wishes where second.2 != first.2 {
                    XCTAssertEqual(AutoEditChat.actions(in: first.0 + joint + second.0), [first.1, second.1], first.0 + joint + second.0)
                }
            }
        }
        // わけの「it's too slow」を、「ゆっくり」の頼みと読まない
        XCTAssertEqual(AutoEditChat.actions(in: "it's too slow but add captions"), [.quick(.faster), .captions])
        XCTAssertEqual(AutoEditChat.actions(in: "it's too dark so change the music"), [.song(nil)])
        XCTAssertEqual(AutoEditChat.actions(in: "the music is too loud so turn it down"), [.touch(.quieterMusic)])
        XCTAssertEqual(AutoEditChat.actions(in: "it's too dark. fix it"), [.touch(.brighter)])
        // 場面のことは、分けない
        for whole in ["the part where we sing and cut the cake", "show my dog and my cat", "keep the beginning and the end", "make it short and sweet"] {
            XCTAssertEqual(AutoEditOrder.parts(whole), [whole])
        }
    }

    /// 「このまま曲だけ変えて」は、曲を変える。「曲が合わないけど、このままでいい」は、何もしない
    func testKeepingTheRestAsItIs() {
        let wishes: [(String, [AutoEditChat.Action])] = [
            ("このままBGMだけ変えて", [.song(nil)]), ("今のままで曲だけ変えて", [.song(nil)]), ("このままの長さで曲を変えて", [.song(nil)]), ("このままで字幕を入れて", [.captions]),
            ("そのままでいいから字幕だけ足して", [.captions]), ("このままでもう少し短くして", [.quick(.shorter)]), ("テンポよくしたいけど、短くはしないで", [.quick(.faster)]),
            ("it's a bit long but keep it as it is", []), ("leave it as is, just add captions", [.captions]), ("長い。このままでいい", []),
            ("曲が合わないけど、このままでいい", []), ("曲が合わないけどこのままでいい", []), ("切るのはやめて", []), ("カットするのは嫌", []), ("このままでいい", []), ("短くはしないで", []),
        ]
        for (wish, actions) in wishes {
            let split = AutoEditChat.split(wish)
            XCTAssertEqual(split.actions, actions, wish)
            XCTAssertTrue(split.leaves, wish)
            XCTAssertEqual(split.rest, "", wish)
            XCTAssertNil(AutoEditTalk.followUpLength(wish.contains("もう少し") ? "" : wish, current: 60, footage: 300), wish)
        }
        XCTAssertEqual(AutoEditChat.split("長くてすみません、30秒にして").rest, "30秒にして")
        XCTAssertEqual(AutoEditChat.split("何度もごめんね。もう少し短くして").actions, [.quick(.shorter)])
    }

    /// 「曲が〜から」の「から」が、場所のとき。人や動物の、短い名前
    func testReasonsAreNotPlaces() {
        XCTAssertEqual(AutoEditOrder.parts("音が鳴った所から、始めて"), ["音が鳴った所から", "始めて"])
        XCTAssertEqual(AutoEditOrder.parts("声が弾んで、楽しそうな所を使って").count, 2)
        for (wish, name) in [("弟は残して", "弟"), ("でも弟は残して", "弟"), ("弟だけ残して", "弟"), ("犬は残して", "犬"), ("妹は消して", "妹")] {
            XCTAssertEqual(AutoEditOrder.reading(wish, isChange: true).scenes, [name], wish)
        }
        for wish in ["後半が退屈だから短くして", "前置きが長いから切って", "何もしゃべってない時間が長いからカットして", "字幕が読めないから、長くして", "写真が早くて見えないから、長くして", "そんなに長くない", "長く回してる所だけ使って", "長くしゃべってる場面を切って"] {
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 60, footage: 300), wish)
        }
        XCTAssertFalse(AutoEditOrder.reading("前置きが長いから切って", isChange: true).unclear.isEmpty)
        // 「短くしたいから」は、わけ。「間が長いから詰めて」は、間のこと
        for wish in ["短くしたいから、無言を切って", "何もしゃべってない時間が長いからカットして", "間が長いから詰めて", "間が長いから、詰めて"] {
            guard case .tighten? = AutoEditChat.actions(in: wish)?.first else { XCTFail(wish); continue }
            XCTAssertEqual(AutoEditChat.actions(in: wish)?.count, 1, wish)
        }
        let loose = AutoEditChat.split("間が長いから詰めて", tightens: false)
        XCTAssertEqual(loose.actions, [])
        XCTAssertEqual(loose.rest, "間が長いから詰めて")
    }

    /// 「長すぎる。音が聞き取れない」: 2 つ目の困りごとを、黙って落とさない
    func testASecondComplaintIsNotDropped() {
        for (wish, word) in [("長すぎる。音が聞き取れない", "音"), ("長すぎる。最後がつまらない", "最後"), ("長い。弟が映ってない", "弟")] {
            let split = AutoEditChat.split(wish)
            XCTAssertEqual(split.actions, [.quick(.shorter)], wish)
            XCTAssertTrue(split.rest.contains(word), "\(wish) \(split.rest)")
        }
        XCTAssertEqual(AutoEditChat.actions(in: "長すぎる。いい感じにして"), [.quick(.shorter)])
        XCTAssertEqual(AutoEditChat.actions(in: "長すぎる。見やすくして"), [.quick(.shorter)])
    }

    /// 「2秒より長い無言は切って」「長すぎる間を詰めて」は、作り直さずに、間を詰める
    func testLongPausesAreTightened() async {
        let wishes = phrases("""
            2秒より長い無言は切って
            3秒より長い間を切って
            3秒を超える間は詰めて
            2秒以上の無言をカット
            2秒以上続く無言をカット
            無言が2秒以上続いたら切って
            2秒以上無言が続いたら切って
            2秒以上黙ってる所を切って
            2秒以上しゃべってない所を切って
            長すぎる間を詰めて
            長い無言を切って
            長い沈黙は消して
            間が長い所を詰めて
            沈黙が長い所をカット
            間が2秒より長い所は切って
            無言の所を切って
            間を詰めて
            もう少し間を詰めて
            間が空いてる所を詰めて
            無言の時間を短くして
            話してない所を全部カット
            cut the long pauses
            remove pauses longer than 2 seconds
            cut silences over 2 seconds
            trim the gaps
            remove all the silences
            cut the silences
            shorten the pauses
            remove silences of 3 seconds or more
            quita los silencios largos
            quita los silencios de más de 2 segundos
            elimina las pausas más largas que 3 segundos
            quita los silencios
            corta as pausas mais longas que 2 segundos
            remova os silêncios
            remova silêncios que duram mais de 2 segundos
            無言が長すぎるから短くして
            間が長すぎるので詰めて
            間が長いから切って
            間が3秒を超えたら切って
            無言が2秒以上なら切って
            無言が多いから減らして
            make the pauses shorter
            make the pauses a bit shorter
            keep the pauses under 1 second
            haz las pausas más cortas
            deixe as pausas mais curtas
            """)
        for wish in wishes { XCTAssertEqual(AutoEditChat.actions(in: wish), [.tighten(AutoEditOrder.shortName(wish))], wish) }
        let others = phrases("""
            間を詰めすぎ
            間が消えてる
            無言の所だけ使って
            長い間話してる所を使って
            無言の所を残して
            間を空けて
            静かな曲を消して
            cut the video
            remove the music
            trim the ending
            quita la música
            長い場面を切って
            2秒の所を切って
            間違えた所を切って
            人間が映る所を切って
            無音の所だけ使って
            make the video shorter
            keep the pauses
            make it shorter
            間がいい
            """)
        for wish in others {
            let tightens = (AutoEditChat.actions(in: wish) ?? []).contains { if case .tighten = $0 { return true } else { return false } }
            XCTAssertFalse(tightens, wish)
        }
        // 「間を詰めて1分に」は、長さも聞く
        let both = AutoEditChat.split("間を詰めて1分に", tightens: true)
        XCTAssertEqual(both.actions, [.tighten("間を詰めて")])
        XCTAssertEqual(both.rest, "1分に")
        // 最初の頼みでも、間を切る(「shorten」は、ショート動画のことではない)
        for wish in ["cut the pauses", "remove the long pauses", "shorten the pauses", "quita las pausas largas", "corta as pausas"] {
            let reading = AutoEditOrder.reading(wish, isChange: false)
            XCTAssertTrue(reading.unread.isEmpty, wish)
            XCTAssertTrue(AutoEditOrder.cutsTalk(wish), wish)
            var settings = AutoEditSettings()
            settings.cutNonSpeech = false
            settings.styleIsExplicit = false
            let read = await AutoEditOrder.interpret(wish, current: settings)
            XCTAssertTrue(read.settings.cutNonSpeech, wish)
            XCTAssertFalse(read.settings.styleIsExplicit, wish)
        }
        XCTAssertTrue(AutoEditOrder.explicitlyRemovesMusic("quita la música"))
        XCTAssertTrue(AutoEditOrder.explicitlyRemovesMusic("tira a música de fundo"))
        XCTAssertFalse(AutoEditOrder.explicitlyRemovesMusic("cambia la música"))
        for wish in ["長くて退屈", "ちょっと長くて飽きる", "動画が長くて最後まで見てもらえない"] { XCTAssertEqual(AutoEditChat.actions(in: wish), [.quick(.shorter)], wish) }
        for wish in ["短くて物足りない", "ちょっと短くてつまらない"] { XCTAssertEqual(AutoEditChat.actions(in: wish), [.quick(.longer)], wish) }
    }

    /// 10 秒より長い無言も、動画の長さではない(「無言が30秒くらい続くので切って」で、30 秒の動画にしない)
    func testALongPauseIsNotTheLengthOfTheVideo() {
        let pauses = phrases("""
            途中で無言が20秒くらい続くのでカットして
            途中で無言が20秒くらい続くところがあるのでカットして
            無言が20秒くらい続く所を切って
            無言が15秒続く所を切って
            無音が30秒くらい続くから切って
            沈黙が20秒ある所をカット
            間が15秒くらい空いてる所を切って
            間が20秒空いてるので詰めて
            無言が1分ある所を切って
            無言が1分くらい続くので切って
            無言が10秒くらい続く所を切って
            最後に無言が20秒あるので切って
            there's a pause of 15 seconds, cut it
            cut the pause of 20 seconds
            the silence is 30 seconds long, cut it
            there is a gap of 20 seconds in the middle, remove it
            hay una pausa de 15 segundos, quítala
            quita la pausa de 20 segundos
            hay un silencio de 30 segundos en medio, córtalo
            hay un silencio de 20 segundos al final, córtalo
            tem um silêncio de 20 segundos no final, corte
            tire a pausa de 20 segundos
            corte o silêncio de 15 segundos
            無言を30秒カットして
            無言は2秒以内に
            30秒くらい無言が続く所を切って
            30秒くらい無言の所があるので切って
            20秒の無言を切って
            20秒くらいの無言がある所を切って
            20秒くらい間が空いてる所を切って
            無言が30秒も続くので切って
            会議の動画。途中で無言が30秒くらい続くのでカットして
            話してない所が20秒くらいあるので切って
            話してない時間が20秒くらいあるので切って
            黙ってる時間が30秒くらいあるのでカットして
            静かな所が20秒続くので切って
            無言が20秒続くから飛ばして
            無言が長くて20秒くらいあるので切って
            無言の所が20秒続くので切って
            無音が15秒くらい入ってるので消して
            間が12秒空いてる
            無言が30秒以上続く所を切って
            無言は20秒以内に
            無言は15秒までにして
            間は15秒以内で
            無言を15秒以内にして
            keep pauses under 15 seconds
            pauses should be under 20 seconds
            no silences longer than 15 seconds
            cut pauses longer than 20 seconds
            cut pauses over 15 seconds
            silences over 20 seconds should go
            remove silences longer than 2 seconds
            cut pauses longer than a second
            corta las pausas de más de 15 segundos
            corta los silencios de más de 20 segundos
            corte as pausas de mais de 15 segundos
            there is a 20 second silence at the end, cut it
            cut the 20 second pause at the end
            sin silencios de más de 2 segundos
            """)
        for wish in pauses {
            XCTAssertNil(AutoEditOrder.parseDuration(wish), wish)
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 100, footage: 300), wish)
        }
        let videos: [(String, Double)] = [
            ("無言を切って30秒に", 30),
            ("無言をカットして30秒に", 30),
            ("cut the silences to 30 seconds", 30),
            ("cut the pauses to 1 minute", 60),
            ("quita los silencios a 30 segundos", 30),
            ("sin pausas en 30 segundos", 30),
            ("sem pausas em 30 segundos", 30),
            ("un video sin silencios de 30 segundos", 30),
            ("un video sin pausas de 1 minuto", 60),
            ("um vídeo sem silêncios de 30 segundos", 30),
            ("無言を詰めて1分に", 60),
            ("間を詰めて30秒に", 30),
            ("間を詰めて30秒くらいに", 30),
            ("無言が多いので30秒にカットして", 30),
            ("無言がある所を切って30秒に", 30),
            ("無言が続く所を切って1分にして", 60),
            ("会話の間を切って30秒で", 30),
            ("間の悪い所を切って1分で", 60),
            ("仲間が30秒くらい滑ってる動画を1分に", 60),
            ("30秒で無言は切って", 30),
            ("30秒、無言はカット", 30),
            ("30 seconds, no pauses", 30),
            ("30 seconds without pauses", 30),
            ("a 30 second video without silences", 30),
            ("make a 30-second pause-free video", 30),
            ("1分で、間が空いてる所は切って", 60),
            ("無言をなくして1分に", 60),
            ("3秒以上の無言を切って1分に", 60),
            ("no pauses longer than 2 seconds, 30 seconds", 30),
        ]
        for (wish, seconds) in videos { XCTAssertEqual(AutoEditOrder.parseDuration(wish), seconds, wish) }
    }

    /// 「3日間を1分で」「夏の間を1分で」の「間」は、無言の間のことではない(前は、長さを読まなかった)
    func testAPeriodIsNotAPause() {
        let wishes: [(String, Double)] = [
            ("3日間を1分で", 60), ("旅行の2日間を1分にまとめて", 60), ("1ヶ月間を1分で", 60), ("2ヶ月間を2分にまとめて", 120), ("1年間を3分で", 180),
            ("10分間を1分に", 60), ("30分間を1分にまとめて", 60), ("夏の間を1分で", 60), ("夏の間を10秒で", 10), ("冬休みの間を1分にまとめて", 60),
            ("練習の合間に30秒で", 30), ("この間の旅行を1分で", 60), ("cut the silences to 30 seconds", 30), ("un video sin silencios de 30 segundos", 30),
        ]
        for (wish, seconds) in wishes { XCTAssertEqual(AutoEditOrder.parseDuration(wish), seconds, wish) }
    }

    /// その場では直せなかったときに作り直す長さ。短すぎる動画・もう全部使っている動画では、作り直さない
    func testLengthsForRemaking() {
        XCTAssertEqual(AutoEditTalk.remakeLength(.shorter, current: 60, footage: 600), 42)
        XCTAssertEqual(AutoEditTalk.remakeLength(.shorter, current: 6, footage: 600), 5)
        XCTAssertNil(AutoEditTalk.remakeLength(.shorter, current: 5.5, footage: 600))
        XCTAssertNil(AutoEditTalk.remakeLength(.shorter, current: 4, footage: 600))
        XCTAssertEqual(AutoEditTalk.remakeLength(.faster, current: 50, footage: 600), 44)
        XCTAssertEqual(AutoEditTalk.remakeLength(.longer, current: 50, footage: 600), 70)
        XCTAssertEqual(AutoEditTalk.remakeLength(.longer, current: 50, footage: 55), 55)
        XCTAssertNil(AutoEditTalk.remakeLength(.longer, current: 50, footage: 50.4))
        XCTAssertNil(AutoEditTalk.remakeLength(.slower, current: 50, footage: 600))
    }

    /// 数字で頼まれた長さ(届かなかったら伝える)。「短めに」や「1分以内」は、短くてもよい
    func testStatedLengths() {
        for (text, seconds) in [("1分にして", 60.0), ("30秒で", 30), ("BGMなしで2分にして", 120), ("make it 45 seconds", 45), ("10分の動画を3分に", 180)] {
            XCTAssertEqual(AutoEditTalk.statedLength(text), seconds, text)
        }
        for text in ["短めに", "もう少し長く", "1分以内に", "1分より長くしないで", "最大1分にして", "under 1 minute", "10秒短くして", "全部使って", "もっと明るく", ""] {
            XCTAssertNil(AutoEditTalk.statedLength(text), text)
        }
    }

    // MARK: 切る時刻

    /// 時刻や「後半」が書いてあっても、切る頼みではないもの・どちらとも取れるもの
    func testTimesThatAreNotCuts() {
        for wish in ["前半をもっと短く", "後半の無音を切って", "1分以降の無音をカット", "後半にテロップを入れて", "1分以降の字幕を消して", "1分以降を早送りにして", "30秒より短くして", "1分までは使って",
                     "最後の30秒まで切って", "30秒まで切って", "30秒までカットして", "cut 1 to 2 minutes", "cut 1 minute and 30 seconds", "make the second half faster"] {
            XCTAssertNil(AutoEditChat.cut(in: wish), wish)
        }
        // どちらとも取れるので、時刻で書いてもらう(AI に頼むことではない)
        for wish in ["30秒まで切って", "30秒までカットして", "最後の30秒まで切って"] {
            let reading = AutoEditOrder.reading(wish)
            XCTAssertEqual(reading.unclear, [wish])
            XCTAssertEqual(reading.others, [], wish)
        }
        for wish in ["1分まで切り詰めて", "1分まで縮めて", "1分までに切って"] { XCTAssertEqual(AutoEditOrder.parseDuration(wish), 60, wish) }
        // 一部だけのテンポは、全部に効かせない。場面を選び直すこと(AI)として出す
        for wish in ["後半はテンポよく", "前半はゆっくり見せて", "最後の10秒だけテンポよく", "1分以降はテンポよく", "make the second half faster", "slow down the first half"] {
            let reading = AutoEditOrder.reading(wish, isChange: true)
            XCTAssertEqual(reading.others.count, 1, wish)
            XCTAssertFalse(reading.changesSettings, wish)
            XCTAssertNil(AutoEditChat.actions(in: wish), wish)
        }
        // 切る所の時刻を、できあがりの長さとは読まない
        for wish in ["1分以降を切って", "30秒より前を切って", "30秒までは切って", "開始から30秒までを削って", "1分から最後まで切って", "cut everything after 1 minute", "cut everything before 30 seconds",
                     "cut from 1 minute to the end", "corta de 1 minuto hasta el final", "corta todo después de 1 minuto", "cut from the start to 0:30"] {
            XCTAssertNil(AutoEditOrder.parseDuration(wish), wish)
            XCTAssertNil(AutoEditTalk.followUpLength(wish, current: 200, footage: 600), wish)
            let reading = AutoEditOrder.reading(wish)
            XCTAssertEqual(reading.cuts.count, 1, wish)
            XCTAssertEqual(reading.unread + reading.unsupported + reading.unclear, [], wish)
        }
    }

    func testCutRangesStayInsideTheMovie() {
        XCTAssertEqual(AutoEditChat.Cut.first(5).range(in: 30).map { [$0.start, $0.end] }, [0, 5])
        XCTAssertEqual(AutoEditChat.Cut.last(5).range(in: 30).map { [$0.start, $0.end] }, [25, 30])
        XCTAssertEqual(AutoEditChat.Cut.between(10, 60).range(in: 30).map { [$0.start, $0.end] }, [10, 30])
        XCTAssertEqual(AutoEditChat.Cut.between(10, .infinity).range(in: 30).map { [$0.start, $0.end] }, [10, 30])
        XCTAssertEqual(AutoEditChat.Cut.share(0.5, 1).range(in: 30).map { [$0.start, $0.end] }, [15, 30])
        // 何も残らない・もう無い所
        XCTAssertNil(AutoEditChat.Cut.first(30).range(in: 30))
        XCTAssertNil(AutoEditChat.Cut.first(29.5).range(in: 30))
        XCTAssertNil(AutoEditChat.Cut.between(40, 50).range(in: 30))
        XCTAssertNil(AutoEditChat.Cut.between(40, .infinity).range(in: 30))
        // 「10秒から20秒だけ使って」: そこのほかを、全部切る
        func left(_ cut: AutoEditChat.Cut) -> [[Double]] { AutoEditChat.Cut.allBut(cut).ranges(in: 30).map { [$0.start, $0.end] } }
        XCTAssertEqual(left(.between(10, 20)), [[0, 10], [20, 30]])
        XCTAssertEqual(left(.first(20)), [[20, 30]])
        XCTAssertEqual(left(.last(20)), [[0, 10]])
        XCTAssertEqual(left(.share(0, 0.5)), [[15, 30]])
        XCTAssertEqual(left(.first(60)), [])
        XCTAssertEqual(left(.between(40, 50)), [])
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

    /// できあがりに出すのは、できなかったことだけ(多くても 2 つ)
    func testRowsShowOnlyWhatWasMissed() {
        func request(_ text: String, _ result: AutoEditReport.Request.Result) -> AutoEditReport.Request {
            AutoEditReport.Request(request: text, result: result, note: "")
        }
        let rows = AutoEditChat.rows([
            request("長さ", .done), request("テンポ", .read), request("笑っている所", .notDone), request("字幕を付ける", .done), request("犬", .partly), request(" ", .notDone),
        ])
        XCTAssertEqual(rows.map(\.text), ["笑っている所", "犬"])
        XCTAssertEqual(AutoEditChat.rows([request("テンポ", .read), request("長さ", .done)]), [])
        XCTAssertEqual(AutoEditChat.rows((1...4).map { request("場面\($0)", .notMine) }).count, 2)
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

    // MARK: スケボー・スノボ

    /// 1 行に 1 つずつ書いた文
    private func phrases(_ text: String) -> [String] { text.split(separator: "\n").map(String.init) }

    /// 「元に戻して」「書き出して」は、いまのできあがりのこと。作り方を選んであっても、新しい頼みに足さない
    func testCommandsAreAboutTheFinishedVideo() {
        let commands = phrases("""
            元に戻して
            書き出して
            切った場面を見せて
            最初から作り直して
            ありがとう
            いいね
            undo
            """)
        for text in commands { XCTAssertTrue(AutoEditChat.isCommand(text), text) }
        let wishes = phrases("""
            もう少し短く
            曲を小さくして
            元に戻して、笑っている所を多めに
            スケボー風にして
            30秒にして、保存して
            曲は変えないで
            """)
        for text in wishes { XCTAssertFalse(AutoEditChat.isCommand(text), text) }
        XCTAssertFalse(AutoEditChat.isCommand(""))
    }

    /// 「スケボー風に」「スノボの動画にして」: 作り方を文で選ぶ
    func testBoardStylesAreChosenByWords() {
        let skate = phrases("""
            スケボーの動画
            スケボーの動画を30秒で
            友だちとスケボーした日
            スケボーの練習
            スケボー練習中
            公園でスケボーの練習をした動画
            スケートボードの大会
            スラッシャーマガジンでよくみるようなエフェクトをかけたい
            スケボーの練習をしている風景などをテンポよくカットしたい
            スケボーのかっこいい動画を作りたい
            skateの動画
            skate動画
            my skateboard session
            skateboard tricks at the park
            a skate clip with music
            vídeo de skate de hoy
            スケボーのパーク練習
            スケートの練習動画、スケートボードの方
            スケボー、テンポよく、20秒
            スケボーの動画にして
            スケボー風に
            スケボー
            スラッシャーマガジンみたいな編集をしたい
            ストリートスケートの動画を30秒で
            スケートの動画
            make it like Thrasher magazine
            a 30 second skate edit
            un video de skate
            犬の動画をスケボー風にして
            うちの犬がスケボーしてる動画。スケボー風に
            make my dog clips skateboard style
            旅行の動画をスケボー風にして
            スケボーの動画をエフェクトなしで
            スケボーの動画だけど、テンポよくして
            スケボーの場面を多めに、30秒で
            スケボーの場面だけで作って
            スケボーしてる所をかっこよく
            スケボーの場面を短くつないで
            スケボーのカットをテンポよく
            スケボーの動画。転んだ所は少なめに
            スケボーで滑ってる所をテンポよく
            more of the skateboard scenes
            manobras no skate park
            meu primeiro dia no skate park
            coloca música no vídeo de skate
            um dia no skate park com 30 segundos
            スケボーの技も入れて30秒で
            スケボーの失敗も入れて30秒で
            夏休みのスケボーのシーンをまとめて
            スケボーの場面を抜き出してつないで
            スケボーの場面を切って30秒に
            Edit some skate clips into a 30 second video
            Here are a few skate clips, make a 30 second video
            Put some skateboarding clips together
            Edit my skate clips from the summer holidays
            Edit My Skateboard Clips From The Summer Holidays
            make a video with some skateboard clips
            家族の動画。スケボーの場面だけで作って
            弟の動画。スケボーの場面を多めに
            スケボーの一番いい場面を最後に
            """)
        for text in skate { XCTAssertEqual(AutoEditOrder.board(in: text, isChange: false), .skate, text) }
        let snow = phrases("""
            スノボの動画
            スノボに行った日
            スノボのジャンプをまとめて
            グラトリ動画
            ゲレンデでスノボした動画
            友達とスノボ
            snowboard day
            snowboarding with my friends
            un día de snowboard
            スノボの動画にして
            グラトリの動画を1分で
            スノーボードの1日をまとめて
            snowboarding video
            スケボーじゃなくてスノボの動画
            meu primeiro dia no snowboard
            スノボで滑ってる所をつないで
            スノボの思い出を1分で
            グラトリの場面を多めに
            冬休みのスノボの場面をまとめて
            キャンプで撮ったスノボのシーンをまとめて
            スノボのジャンプも使って
            """)
        for text in snow { XCTAssertEqual(AutoEditOrder.board(in: text, isChange: false), .snow, text) }
        // 氷の上のスケート・旅行や紹介の動画・「〜じゃなくて」・タイトルに出す文字
        let others = phrases("""
            家族でスケート
            子どもとアイススケート
            フィギュアスケートの大会
            ローラースケートの動画
            スケートリンクの動画
            スケボーじゃなくてサーフィンの動画
            スケボーのレビュー動画
            スケボーショップの紹介
            スノボ旅行の動画
            カフェの動画
            スキーの動画
            犬がスケボーに乗っている動画
            タイトルを「スケボー日記」にして
            見出しは「スノボ2026」
            ice skating with friends
            how to skateboard
            my snowboard trip
            アイスリンクでのスケートの動画
            フィギュアのスケートの動画
            スラッシャー映画っぽく
            ホラーのスラッシャー風に
            スケボーとカフェの休日
            スノボ帰りの温泉とごはん
            スケボーの動画だけど、スケボー風にはしないで
            スケボーとスノボの動画
            スケボーの選び方を解説する動画
            a talk about skateboards
            すべり台で遊んだ日
            旅行の動画にして
            スケボー風にはしたくないけど、もっと短く
            スケボー風にしたくない
            スケボーっぽくならないように
            don’t make it like a skateboard video
            I don’t want a skateboard video
            que no sea estilo skate
            não quero que fique estilo skate
            旅行の動画。スノボの動画はなしで
            カフェとスケボーの動画を作って
            """)
        for text in others { XCTAssertNil(AutoEditOrder.board(in: text, isChange: false), text) }
        // ほかの動画の一部としてだけ出てくるとき(前は、結婚式の動画がスケボー風になった)
        let scenes = phrases("""
            結婚式の動画。スケボーの場面も入れて
            冬の思い出を1分で。スノボの場面は少なめに
            運動会の動画にして。最後にスケボーのシーンも
            家族の動画。スノボも入れて
            スノボの場面は少なめに
            夏休みの思い出。スケボーの場面を多めに
            誕生日の動画、スケボーしてる所も少し入れて
            スケボーの場面はカットして
            a wedding video. include the skateboard scenes too
            birthday video with some skateboard clips
            less of the snowboarding scenes please
            make a christmas video and include the snowboard parts
            un video de mi cumpleaños, también las escenas de skate
            vídeo de aniversário com algumas cenas de skate
            no skateboard style please
            make it normal and no skate style
            no quiero estilo skate
            pero no skate
            家族の動画。スケボーしてる所を多めに
            子どもの成長の動画。スケボーの場面を最後に
            彼女との動画。スノボのシーンを入れて
            学校の動画。スノボの場面を最後に
            my son growing up, end with the skateboard scene
            a video of our summer, skateboard clips at the end
            Skateboard Clips at the End, the Rest is Our Summer
            キャンプのスケボーの場面も入れて
            スケボーの場面を切って、もっとテンポよく
            add some skate clips
            スケボーも入れて30秒で
            """)
        for text in scenes { XCTAssertNil(AutoEditOrder.board(in: text, isChange: false), text) }
        XCTAssertEqual(AutoEditOrder.board(in: "snowboard edit, triple cork at the end", isChange: false), .snow)
    }

    /// ほかのことの動画だと言っていて、板はその一部のとき(「誕生日の動画。プレゼントはスケボー」)と、
    /// いつ・だれと滑ったかを言っているだけのとき(「冬休み、家族でスノボ」)
    func testAMovieAboutSomethingElseIsNotABoardMovie() {
        // 話の動画・ほかの日の動画に、スケボーの言葉が少し出てくるだけ
        let mentions = phrases("""
            スケボーの解説動画の無言をカットして
            スケボーの解説動画をカット編集して
            スケボーの解説動画を切り抜いて
            スケボー解説の無音をカットして
            スケボーの話の無音をカットして
            スケボーの話を30秒に切り抜いて
            スケボー選手のインタビューを1分に切り抜いて
            スケボー選手のインタビュー動画の無言を切って
            スケボーの説明のいらない所を切って
            スケボーの始め方を説明してる動画の間を切って
            スケボーについて話してる動画を切り抜いて
            スノボの解説動画の無言をカット
            スノボの解説をカット編集して
            スケボー選手のインタビュー。無言を切って
            Cut my interview with a skateboarder to 1 minute
            Cut the interview with the skateboarder to 60 seconds
            Cut my talk about skateboarding to 1 minute
            corte a entrevista de skate
            スケボーの話をカットして
            スノボのトーク動画、話が長い所を短く
            スケボーの作り方を解説。いらない所は切って
            夏休みの動画。スケボーの動画を最後に
            夏休みの動画。スケボーの動画も入れて
            夏休みの動画。スケボーの動画を入れて
            夏休みの思い出。最後にスケボーを少し
            夏の思い出。スケボーも入れて
            家族の動画。最後にスケボー
            家族の動画。スケボーの動画も最後に
            冬休みの動画。スノボは少しだけ
            冬の思い出動画。スノボも少し
            正月の動画。スノボの動画を最初に
            1年の思い出。スケボーは最後に少し
            子どもの成長。スケボーも入れて
            夏休み。スケボーの動画を最後に
            夏休み。スケボーの動画も入れて
            My summer. Add some skateboarding at the end
            Summer video. Include a bit of skateboarding
            Family video. Add my skateboard clip at the end
            My year. Some snowboarding in the middle
            Christmas video. Add some snowboarding
            our summer video with some snowboarding
            vídeo de las vacaciones. Añade algo de skate
            vídeo das férias. Inclua um pouco de snowboard
            結婚式、二人はスノボで出会いました
            結婚式の動画。二人はスノボで出会いました
            誕生日の動画。プレゼントはスケボー
            誕生日会の動画。スケボーをもらった
            息子の誕生日。プレゼントはスケボー
            運動会の動画。スケボーの場面も入れて
            卒業式の動画。スケボーもちょっと
            Birthday video. He got a skateboard
            My son's birthday. He got a new skateboard
            Wedding video. We met snowboarding
            Birthday party. New skateboard
            vídeo do aniversário. Ganhou um skate
            クリスマス。プレゼントのスケボーを開ける
            娘の誕生日の動画。スケボーに乗ってる
            弟の卒業ムービー。スケボーで転んだ所も入れて
            Christmas morning. She opens her new snowboard
            unboxing de zapatillas de skate
            tienda de skate
            corta la charla de skate
            スケボーの開封動画
            スノボの板の手入れ
            skate shoes unboxing on my skateboard channel
            """)
        for text in mentions { XCTAssertNil(AutoEditOrder.board(in: text, isChange: false), text) }
        // スケボー・スノボの動画に、ほかのことも書いてある
        let boards = phrases("""
            スケボーの動画。話してる所は切って
            スケボーの動画。話している所はカットして
            スケボーの動画。しゃべってる所はいらない
            スケボーの動画。喋ってるとこは消して
            スケボーの動画。話は切って
            スケボーの動画。話はいらない
            スケボーの動画、トークなしで
            スケボーの動画。おしゃべりはカット
            スケボーの動画。会話は消して
            スケボーの動画。話し声は消して
            スノボの動画。話してる部分は全部カットして
            スノボの動画、話し声なしで
            スケボーの動画。インタビューは切って
            スケボーの動画。説明の所は切って
            スケボーの動画。友達の話はカットして
            スケボーの動画。話してる時間はカットして
            スケボーの動画。友達としゃべってる所は全部切って
            Skateboard video, no talking
            Skateboard video. Cut the talking
            Snowboard video without the talking parts
            Skateboard video, cut out all the talking please
            Skateboard video. Remove the talking
            video de skate sin hablar
            vídeo de skate sem falar
            スケボーの動画に曲を入れて。夏休みに撮った
            スケボーの動画に曲を入れて、夏の思い出
            スケボーの動画に字幕を入れて。夏休みの思い出
            スケボーの動画に字幕を入れて。キャンプで撮った
            スノボの動画に曲を入れて。正月に撮った
            スノボの動画を少し明るくして。冬休みに撮った
            スノボの動画を少し短めに。冬休みの思い出
            スノボの動画の最後に文字を入れて。正月に行った
            スケボーの技を少しスローに。夏の思い出
            スケボーの技は最後にいちばんいいのを。夏休み
            最後にスケボーの大技。夏の思い出
            スケボーと仲間たち。夏の思い出
            最初は転んでばかりのスケボー、1年で上達
            夏休みの動画。友達とスケボー
            冬の思い出。スノボに曲を付けて
            Add music to my snowboard video, winter 2026
            Add music to my skateboard video. Summer holidays
            Add captions to my skateboard video. My first year
            Some snowboarding, winter 2026
            end with my best skateboarding trick. summer 2026
            un poco de snowboard, vacaciones 2026
            My new snowboard, first day out. Winter 2026
            誕生日、友達とスケボー
            誕生日に、息子とスケボー
            20歳の誕生日。スケボーで初めてオーリー
            スケボーの練習。息子の誕生日に撮った
            スケボーの技まとめ。誕生日に撮った
            卒業記念。みんなでスノボ
            高校卒業。友達とスノボ
            結婚記念日。夫婦でスノボ
            誕生日に友達とスケボーした
            My birthday, skateboarding with friends
            Birthday session, skateboarding with the boys
            Skateboarding with my friends, party music
            Snowboarding. Party music
            Skateboarding on my birthday
            aniversário, snowboard com os amigos
            wedding anniversary, snowboarding with my wife
            スケボーの動画。誕生日の記念に
            vídeo de skate sem conversa
            video de skate sin charlas
            スケボーの動画。会話の所はカットで
            夏休みに撮ったスケボーの動画。最後に文字を入れて
            スノボの動画を最後に暗くして。正月に撮った
            """)
        for text in boards { XCTAssertNotNil(AutoEditOrder.board(in: text, isChange: false), text) }
        let others = phrases("""
            夏休みの動画。スケボーを少し入れて
            家族の動画。スケボーしてる息子も入れて
            学校の動画。最後にスケボー
            運動会とスケボーの動画
            子どもの成長の動画。スケボーもやってる
            誕生日の動画。プレゼントはスケボー
            クリスマスの動画、プレゼントのスケボーを開ける所を最初に
            北海道の思い出。スノボとスープカレー
            家族の動画。スケボーは少しだけ
            弟の成長記録。スケボーは最後に
            a video of our summer, include some skateboarding
            our family video with some snowboarding at the end
            A birthday video, he got a skateboard
            Christmas video. My son opens his new snowboard
            our wedding video, start with him skateboarding
            graduation party, some friends are skateboarding
            夏休み、最後にスケボー
            夏休み、スケボーと花火
            家族の動画。途中でスノボもする
            結婚式、二人はスノボで出会いました
            友達の結婚式の動画。スノボの写真も入れて
            夏休みの動画。スケボーの動画を最後に
            誕生日にスケボーをもらった。その日の動画
            キャンプの動画、スケボーもした
            un video de cumpleaños, con un poco de skate
            vídeo de família, e um pouco de snowboard no final
            正月の動画。スノボもちょっとだけ
            卒業式の動画。最後にみんなでスケボー
            家族の動画の最後にスケボーを入れて
            学校の動画、スケボーの場面は少しだけ
            a video of my daughter's birthday, she opens her new skateboard
            """)
        for text in others { XCTAssertNil(AutoEditOrder.board(in: text, isChange: false), text) }
        let skate = phrases("""
            夏休み、友達とスケボー
            Summer holidays. Skateboarding with my brother
            夏休み。スケボーしてるところをまとめて
            家族の動画。スケボーの練習
            スケボーの動画。息子の誕生日に撮った
            Skate clips from my birthday party
            make a little skate clip of my brother
            make a little skateboard clip out of these
            edita mis clips de skate en 30 segundos
            clips de skate en el parque
            videos de skate
            vídeos de skate com os amigos
            mi sesión de skate
            sessão de skate com os amigos
            vídeo do meu filho andando de skate
            manobras de skate em 30 segundos
            trucos de skate en 30 segundos
            video de mis trucos en skate
            vídeo de skate com meus amigos
            スケボーの動画。話してる所は切って
            スケボーの動画。話はいらない
            スケボーの動画、しゃべってる所はカット
            スケボーの動画で、話してる所はなしで
            Skate video, no talking
            Skate video, cut the talking
            Skateboard video without the talking parts
            video de skate sin hablar
            夏休みに友達と近くの公園で撮ったスケボーのシーンをつないで
            夏休みに友達と撮ったスケボーのシーンをつないで
            息子のスケボーの動画を30秒で
            スケボーの場面を集めて30秒に
            スケボーしてる所だけつないで
            スケボーの一番いい場面を最初に
            スケボー編集おねがい
            子どものスケボー大会の動画
            My son's SKATEBOARD clips, 30 seconds
            SKATE EDIT PLEASE
            skateboarding with my daughter
            夏休みのスケボー。30秒で
            キャンプ、スケボーの練習
            スケボーの練習動画。最初は失敗、最後に成功
            新しいスケボーで初めて滑った
            買ったばかりのスケボーで練習
            誕生日にもらったスケボーで初めて滑った
            友達とスケボー。最後にジャンプ
            春休みのスケボー、最後にいちばんいい技
            Summer 2026. New skate edit
            Last summer. Some skate clips, 30 seconds
            new skateboard video of my son, start with his best trick
            新しく買ったスケボーで滑った
            夏休みに撮ったスケボーの動画
            クリスマスの日にスケボーの練習。最後に技が決まった
            """)
        for text in skate { XCTAssertEqual(AutoEditOrder.board(in: text, isChange: false), .skate, text) }
        let snow = phrases("""
            冬休み、家族でスノボ
            冬の思い出、家族でスノボ
            今年の思い出。スノボ
            今年の思い出。スノボの動画
            正月休み、スノボ30秒で
            お正月のスノボ
            vacaciones, snowboard con amigos
            スノボの動画。家族で行った
            Snowboarding day with my family, 1 minute
            Snowboard clips from our Christmas holidays
            Snowboard clips from our Christmas
            スノボの動画、BGMは激しめ
            家族でスノボに行った日の動画
            スノボの思い出
            video de snowboard con mis amigos
            mi hija haciendo snowboard
            minha filha fazendo snowboard
            冬休みに撮ったスノボの動画、短めに
            スノボとグラトリの動画
            """)
        for text in snow { XCTAssertEqual(AutoEditOrder.board(in: text, isChange: false), .snow, text) }
        // 場面を切る頼み(「カフェの場面は切って」)や、滑っている所の様子(「in front of the shop」)は、ほかのことの動画ではない
        let rides = phrases("""
            スケボーの動画、いい感じに組み立てて
            スノボのクリップを組み立てて1本にして
            スケボーの動画、最後に拍手入れて
            スケボーの動画、板の手入れの所は切って
            skateboarding in my new shoes
            skateboarding outside the store
            snowboarding video, in front of the shop
            andando en skate, con mis zapatillas nuevas
            andando en skate frente a la tienda
            andando de skate com meu tênis novo
            andando de skate na frente da loja
            スケボーの練習動画。話し声とか消して
            スケボーの練習動画。会話や雑談は切って
            スケボーの練習動画。話してる人の声は消して
            スケボーの練習動画。話してる場面とかいらない
            スケボーの練習動画。ただ話してるだけの場面は切って
            スケボーの練習動画。話してるクリップは使わないで
            スケボーのトーク部分は全部なし
            my skateboard clips, cut the talking to make it shorter
            誕生日プレゼントのスケボーで初めて滑った
            夏休みの練習。スケボーの技も増えた
            スケボーの動画、結婚式で流す
            スケボーの動画。カフェの場面は切って
            スケボーの動画。買い物の所はいらない
            スノボの動画、ごはんの場面は全部カット
            スノボの動画。温泉の所は使わないで
            スケボーの動画。友達が話してる所は消して
            スケボーの動画。犬が映ってる所は切って
            skateboard video near the shop
            skating outside my shop, skateboard video
            Skateboard video. No talking please
            スケボーの動画。準備してる所は切って
            スノボの動画。リフトの場面は切って
            スノボの動画。リフトで話してる所は切って
            クリスマスプレゼントのスケボーで練習した動画
            新しいスケボーで初めて滑った動画
            """)
        for text in rides { XCTAssertNotNil(AutoEditOrder.board(in: text, isChange: false), text) }
        let subjects = phrases("""
            スケボーの組み立て動画
            スケボーを組み立てる動画
            板を組み立ててスケボーを始めるまでの動画
            スケボーの手入れの動画
            スケボーの板の手入れ
            スケボーショップの紹介動画
            スノボショップで買い物した動画
            My new skateboard shoes review
            skate shoes unboxing
            skateboard shop tour with talking
            unboxing my new snowboard
            review de mis zapatillas de skate
            review da loja de skate
            スケボーの話の無音をカットして
            スケボーについて話してる動画の間を切って
            旅行の動画。スケボーの所は短く
            誕生日の動画。プレゼントはスケボー
            誕生日会の動画。スケボーをもらった
            友達との会話。スケボーの話が中心
            旅行の動画。スケボーの技も入れて
            家族の動画。スケボーの場面も入れて
            結婚式の動画。二人はスノボで出会った
            スケボー選手のインタビュー。無言を切って
            Cut my talk about skateboarding to 1 minute
            interview with a skateboarder, cut to 60 seconds
            夏休みの動画。スケボーも少し入れて
            """)
        for text in subjects { XCTAssertNil(AutoEditOrder.board(in: text, isChange: false), text) }
    }

    /// できあがってからは、作り方を変える頼みだけ。前は「スノボの風の音を小さくして」でも、全部を作り直していた
    func testAFinishedVideoChangesItsStyleOnlyWhenAsked() {
        let skate = phrases("""
            スケボー風にして
            スケボーの動画にして
            もっとスケボーっぽく
            スラッシャーみたいにして
            make it a skate video
            スケボー風に編集して
            スケボー動画にして
            スケボーの編集にして
            スケボーっぽい編集にして
            スケボーっぽい感じで
            スケボーっぽい感じにして
            スケボー風の動画にして
            スラッシャーマガジンみたいな編集にして
            スラッシャーマガジンみたいな編集をしたい
            スラッシャー風で
            スケボーで作って
            スケボーでお願い
            スケボーにして
            スケボーに変えて
            スケボーのスタイルに変えて
            作り方をスケボーに変えて
            スケボー風でお願いします
            スケートボードの動画に作り直して
            スケボーの動画みたいにして
            スケボー
            スケボー動画
            スケボー風に15秒で
            15秒のスケボー動画にして
            ストリートスケートっぽくして
            スケボー編集にして
            スケボーの作品にして
            スケボーのやつにして
            turn it into a skateboard video
            make it like a skate video
            make this look like a skate edit
            make it more like a skateboard video
            make it skateboard style
            skate style
            in skate style please
            a skate video please
            I want a skate edit
            make a skate video
            change it to a skateboard edit
            like Thrasher magazine
            make it look like Thrasher
            make this into a skate edit
            estilo skate
            hazlo como un video de skate
            conviértelo en un video de skate
            haz un video de skate
            faça um vídeo de skate
            deixe isso estilo skate
            transforme isso em um vídeo de skate
            スケボー風じゃなくてスラッシャー風にして
            make it a 30 second skate edit
            make this a cool skate edit
            スケボーのかっこいい動画にして
            use the skate style
            やっぱりスケボー風がいい
            作り方をスケボーに
            haz un video de skate de 30 segundos
            make my dog clips skateboard style
            犬の動画をスケボー風にして
            うちの犬がスケボーしてる動画。スケボー風に
            旅行の動画をスケボー風にして
            スケボー風にして、弟の技だけ使って
            スケボー風に編集してほしい
            スケボー風にしたいんだけど
            スケボー風に作り直してください
            もっと短くして、スケボー風に
            この動画をスケボーっぽくして
            スケボー風のかっこいい編集にして
            スケボーの方がいい
            スラッシャーマガジンでよくみるようなエフェクトをかけたい
            スケボー風にテンポよく
            スケボーの編集のほうがよかった
            スケボー風で30秒
            スケボー風の縦の動画にして
            TikTok用にスケボー風にして
            縦でスケボー風に
            make it a vertical skate edit
            スケボー風、30秒で
            30秒でスケボー風に
            テンポよくスケボー風に
            もう少しスケボー風に
            ちょっとスケボーっぽくして
            やっぱりスケボーの動画にして
            これスケボー風にできる?
            スケボー風にできますか
            スケボー風にしてもらえる?
            スケボー風にしてほしいです
            スケボー風にもっとテンポよくして
            全体をスケボー風に
            スケボー風にして!
            スケボーの動画を作って
            スケボーの動画をお願いします
            スケボーっぽい動画がいいな
            スノボ風じゃなくて、スケボー風で
            can you make it a skate video?
            please make it look like a skateboard video
            make it a skate video with my best tricks
            try the skate style
            """)
        for text in skate { XCTAssertEqual(AutoEditOrder.board(in: text, isChange: true), .skate, text) }
        let snow = phrases("""
            スノボの動画にして
            スノボ風に
            スノボっぽくして
            グラトリの動画にして
            グラトリっぽく
            スノーボードの動画にして
            スノボの編集で
            スノボで作り直して
            スノボの動画に変えて
            スケボーじゃなくてスノボの動画にして
            スケボー風じゃなくてスノボ風にして
            make it a snowboard video
            turn this into a snowboarding edit
            snowboard style
            haz un video de snowboard
            turn it into a 30 second snowboard video
            switch to the snowboard style
            スノボ風にしてみて
            スケボー風はやめてスノボ風にして
            make it a snowboard edit instead
            quiero un video de snowboard
            """)
        for text in snow { XCTAssertEqual(AutoEditOrder.board(in: text, isChange: true), .snow, text) }
        let others = phrases("""
            スケボーの所を切って
            スケボーの音を消して
            スケボーの所をもっと長く
            スケボーの動画の最初を切って
            cut the skateboard part
            スケボーの動画を明るくして
            スケボーの動画、BGMを消して
            スケボーの曲にして
            スケボーの動画のタイトルを変えて
            スケボーの動画を15秒にして
            スケボーの動画をもう少し長く
            スケボーの場面だけにして
            スケボーの所だけにして
            スケボーの部分に効果音を入れて
            スケボー風の文字を入れて
            スケボー風のタイトルにして
            スケボーっぽい字幕にして
            スケボーの動画をインスタに載せたい
            スケボーの車輪の音を大きく
            スケボーが映っている所を残して
            スケボーの動画なので明るくして
            スケボーの動画だけどもっとゆっくりにして
            スケボーの動画の色を変えて
            スケボーの板をアップにして
            スケボーの動画に写真を足して
            スケボーの動画に戻して
            スノボのゴーグルの反射を消して
            スノボのジャンプの所をスローにして
            スノボの動画の風の音を消して
            スノボの動画を縦にして
            スノボの動画に日付を入れて
            スノボウェアの色を変えて
            make the snowboard part slower
            turn down the skateboard sound
            make it shorter, it's a skateboard video
            the skate part is too long
            change the music of the skate video
            keep the skateboard scenes
            is this a skate video?
            zoom in on the skateboard
            make the skate video 15 seconds
            delete the snowboard scene
            pon música al video de skate
            corta el video de skate
            coloque música no vídeo de skate
            スケボー風にしないで
            スケボーみたいにしないで
            スケボーじゃない
            スケボー編集はいらない
            not a skate video
            sin estilo skate
            スノボの風の音を小さくして
            スノボの風景をもっと入れて
            スケボーの動画に字幕を付けて
            スケボーの動画にBGMを付けて
            スケボーっぽい曲にして
            スケボーの編集、もう少し短く
            スケボーの編集をもう少し短く
            スケボーの動画に合う曲にして
            スケボーの映像に合わせて明るくして
            友達のスケボーみたいに速くして
            タイトルは「スケボー編集」にして
            スノボの映像に「初すべり」と入れて
            スケボーの部分をスローにして
            the snowboard video is too long
            Add captions to the skateboard video
            make the skateboarding video shorter
            make the skateboard video brighter
            Make this skateboard video 15 seconds
            add music to my snowboard video
            put a title on my snowboard video
            don't make it like a skateboard video
            I don't want the skateboard style
            agrega subtítulos al video de skate
            deixe o vídeo de skate mais curto
            スケボーの動画がいいね
            スノボの動画がいい感じになった
            スケボーの動画がいい感じなので、もう少し短くして
            スノボの雰囲気が良いので、曲だけ変えて
            スケボーの動画を作ってくれてありがとう
            スケボーでやっと成功した所を長く
            スノボでやったジャンプをもっと見せて
            サムネをスケボーにして
            最初の場面をスケボーにして
            スノボの映像を作り直さないで
            スノボの雰囲気に変えたくない
            スケボーの動画に変な音が入ってる
            スケボーの動画に、字幕をつけて
            スノボの動画にたのしい曲をつけて
            スノボの動画になってるけど、音が小さい
            字幕をスケボー風にして
            曲をスケボーっぽくして
            make the captions skate style
            use a skateboard-style font
            me gusta el estilo skate
            música estilo skate
            スケボー風にはしたくないけど、もっと短く
            スケボー風にしたくない
            スケボーっぽくならないように
            スノボ風にするのやめて
            スケボー風になってしまった
            que no sea estilo skate
            quita el estilo skate
            não quero que fique estilo skate
            don’t make it like a skateboard video
            I don’t want a skateboard video
            スケボーの編集をもう少し短くして
            スケボーの動画をかっこよくして
            スケボーの動画の音楽を変えて
            最後のスケボーの映像を長くして
            文字の色をスケボーっぽくして
            I like the skate style
            the skate style is nice
            love the snowboard video
            スケボーの動画で、曲だけ変えて
            スケボーの動画。もう少し短くして
            make the font skateboard style
            スケボーの動画がよかった
            スケボー風がいいね
            スケボーの編集がいい感じ
            スケボー風で満足
            スケボー風になって嬉しい
            スケボー風が気に入った
            スケボー風の動画、最高
            スケボーの所がいい
            スノボのジャンプがいい
            スケボーの動画を友達に送りたい
            スケボーの動画ができた
            スケボーの動画を見せて
            スケボーの動画を保存して
            スケボーの動画を書き出して
            2つ目の動画をスケボー風にして
            スケボーの動画って長くない?
            """)
        for text in others { XCTAssertNil(AutoEditOrder.board(in: text, isChange: true), text) }
    }

    /// 「スケボー風にしないで」「スケボー風じゃなくて普通にして」: 作り方を外す
    func testABoardStyleCanBeRefused() {
        let refusals = phrases("""
            スケボー風にしないで
            スケボー風じゃなくて普通にして
            スケボーっぽくしないで
            スケボーっぽいのはやめて
            スケボー風はやめて
            スケボーじゃなくて普通の動画に戻して
            スノボ風をやめて元に戻して
            スケボー編集はいらない
            スケボー風じゃない方がいい
            don't make it like a skateboard video
            スケボーじゃなくていつもの編集にして
            スケボー風にはしたくないけど
            スケボー風にしたくない
            スケボーっぽくならないように
            スノボ風にするのやめて
            スケボー風になってしまったので戻して
            que no sea estilo skate
            quita el estilo skate
            não quero que fique estilo skate
            don’t make it like a skateboard video
            remove the skate style
            スケボー風やめて
            """)
        for text in refusals {
            XCTAssertTrue(AutoEditOrder.leavesBoard(text), text)
            let found = AutoEditOrder.reading(text, isChange: true)
            XCTAssertTrue(found.unread.isEmpty && found.unsupported.isEmpty && found.unclear.isEmpty, "\(text): \(found)")
        }
        let others = phrases("""
            スケボーじゃなくて自転車の所を使って
            スケボーの音はいらない
            スケボー風にして
            スケボーの動画に音楽はいらない
            スケボー風じゃなくてカフェ風にして
            スケボーの所はいらない
            スケボーの動画
            スケボーの動画をもっと短く
            make it a skate video
            """)
        for text in others { XCTAssertFalse(AutoEditOrder.leavesBoard(text), text) }
    }

    /// 技を探してつなぐのは、作り方の仕事。AI に頼むか聞かない
    func testABoardStyleNeedsNoAIForItsOwnWork() {
        let known = phrases("""
            スケボーの動画にして
            スラッシャーマガジンみたいな編集をしたい
            スケボーの練習風景をテンポよくカットして
            失敗も入れて
            技をつないで
            スノボのジャンプをまとめて
            スケボーの技だけ集めて
            もっとスケボーっぽく
            make a skate video
            put the tricks together
            スケボーの練習をしている風景などをテンポよくカットしたい
            スラッシャーマガジンでよくみるようなエフェクトをかけたい
            技をたくさん見せて
            いちばんの技を最後に
            最後にいちばんの技を見せて
            転んだところも入れて
            スケボー
            スケボー風
            スノボっぽくして
            滑っている所をつないで
            滑っているところをまとめて
            ジャンプをたくさん入れて
            技を曲に合わせてつないで
            スケボーをかっこよく編集して
            迫力のあるスケボー動画に
            スケボーの練習
            友だちとスケボーした日
            公園でスケボーの練習をした動画
            make it like Thrasher magazine
            skateboarding practice
            a 30 second skate edit
            show all the tricks
            string my best tricks together
            un video de skate
            vídeo de skate
            junta todos los trucos
            スノボの1日をまとめて
            グラトリの動画を1分で
            スケボー動画を作って
            技をテンポよく見せて
            失敗したところも見せて
            練習の様子をまとめて
            make it more like a skate video
            技を短くつないで
            トリック集にして
            技の動画にして
            """)
        for text in known {
            let found = AutoEditOrder.reading(text, onBoard: true)
            XCTAssertTrue(found.unread.isEmpty && found.unsupported.isEmpty && found.unclear.isEmpty, "\(text): \(found)")
        }
        // 決まった所だけ・誰かの技だけ・順番などは、自動では選べない。黙って、できたことにしない
        let others = phrases("""
            成功した技だけ使って
            2回目のジャンプの所を使って
            転んだ所は切って
            only the tricks I landed
            友達が滑っている所だけにして
            失敗を減らして
            最初にジャンプを見せて
            スケボーのあとのごはんの場面を入れて
            start with the biggest jump
            use the tricks my brother did
            技の名前を入れて
            効果音を入れて
            技の所で効果音を入れて
            スケボー風の文字を入れて
            the jump at the red ramp
            いちばん最初の技を使って
            滑っている所だけ
            スケボーの所だけにして
            練習の前の準備も入れて
            スケボーの動画に写真を足して
            失敗は少しだけ
            技を最初に見せて
            いちばん高いジャンプから始めて
            弟の技を最後にして
            転んでいる所だけ集めて
            練習の所は短く
            my friend's tricks at the start
            転んだ所を使わないで
            失敗は入れないで
            no falls
            without the bails
            ジャンプをスローで
            失敗はカットして
            失敗なしで
            転んだ所はカットして
            転ぶ所はなしで
            cut the falls
            スケボーの動画をエフェクトなしで
            エフェクトはいらない
            効果は付けないで
            エフェクトは付けないで
            エフェクトを入れないで
            don't add effects
            失敗した所は切って
            ジャンプはカットして
            技の所は使わないで
            no effects
            without the bails
            sin las caídas
            sem efeitos
            """)
        for text in others {
            let found = AutoEditOrder.reading(text, onBoard: true)
            XCTAssertFalse(found.unread.isEmpty && found.unsupported.isEmpty && found.unclear.isEmpty, "\(text): \(found)")
        }
        XCTAssertTrue(AutoEditOrder.reading("スケボーの練習をテンポよく30秒で", onBoard: true).changesSettings)
        // いっしょに頼んだことは、落とさない
        XCTAssertEqual(AutoEditOrder.reading("スケボーの動画に字幕をつけて", onBoard: true).captions, true)
        XCTAssertFalse(AutoEditOrder.reading("スケボーの動画を縦で30秒", onBoard: true).touches.isEmpty)
    }

    /// 作り方を選ぶだけの文を、「自動では読み取れません」と言わない。ほかの頼みが混ざっていたら、読み落とさない
    func testChoosingAStyleIsNotAMissedWish() {
        let only = phrases("""
            スケボー風に
            スケボー風にして
            もっとスケボーっぽく
            作り方をスケボーに変えて
            スケボーの動画にして
            スノボの動画
            弟の動画をスケボー風にして
            use the skate style
            make a skate video
            estilo skate
            スケボー風の編集がしたい
            スケボー風にしていただけますか
            スラッシャーマガジンでよくみるようなエフェクトをかけたい
            make it skateboard style please
            """)
        for text in only {
            XCTAssertTrue(AutoEditOrder.onlyAsksBoard(text), text)
            let found = AutoEditOrder.reading(text)
            XCTAssertTrue(found.unread.isEmpty && found.unsupported.isEmpty && found.unclear.isEmpty, "\(text): \(found)")
        }
        let others = phrases("""
            make it a skate video of my brother only
            弟だけの動画をスケボー風にして
            スケボーの動画に字幕をつけて
            make it like a skate video with captions
            スケボーの曲にして
            友達とスケボー
            スケボー風に弟の技だけ使って
            スケボー風にして字幕もつけて
            """)
        for text in others { XCTAssertFalse(AutoEditOrder.onlyAsksBoard(text), text) }
        let both = AutoEditOrder.reading("スケボー風にして、弟の技だけ使って", onBoard: true)
        XCTAssertEqual(both.unread, ["弟の技だけ使って"])
    }

    /// 「スノボの動画はなしで」は、その場面を使わないでほしいということ。ふつうの動画で、黙って分かったことにしない
    func testScenesOfTheSportCanBeLeftOut() {
        let scenes = phrases("""
            スノボの動画はなしで
            スケボーの映像はいらない
            no skateboarding
            sem snowboard
            スケボーはいらない
            """)
        for text in scenes {
            XCTAssertFalse(AutoEditOrder.refusesBoardStyle(text), text)
            for isChange in [false, true] {
                let found = AutoEditOrder.reading(text, isChange: isChange)
                XCTAssertFalse(found.unread.isEmpty && found.unsupported.isEmpty && found.unclear.isEmpty, "\(text): \(found)")
            }
        }
        let style = phrases("""
            スケボー風にしないで
            スケボーじゃなくて普通にして
            スケボー編集はいらない
            don't make it like a skateboard video
            sin estilo skate
            not a skate video
            """)
        for text in style { XCTAssertTrue(AutoEditOrder.refusesBoardStyle(text), text) }
        // 作り方を外したところなら、作り方のこと
        XCTAssertTrue(AutoEditOrder.reading("スケボーはいらない", isChange: true, leftBoard: true).unread.isEmpty)
        // 断っていない方の種目は、そのまま
        XCTAssertFalse(AutoEditOrder.leavesBoard("スノボ風にはしないで", .skate))
        XCTAssertTrue(AutoEditOrder.leavesBoard("スノボ風にはしないで", .snow))
    }
}
