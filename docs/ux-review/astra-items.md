# Usability review 2026-12-21: items in Astra-owned files

Base: main 06c78d4. Each item was confirmed against the code by a second reviewer. Numbers are the shared item numbers.

## 1. Empty home leads with returning-user options; the main 'new project' button is third and two options above it dead-end
- File: FirstMovieChoices.swift:11  (severity high, size small, area first-launch)
- Scenario: A brand-new user opens the app with zero projects. Under the robot and the heading 「どこから始めますか？」 the order is: (1) 「写真アプリの完成動画から読み取る」, (2) 「いつもの動画から作る / 前の作品の字幕・色・音楽の設定を使えます」, (3) 「新しいプロジェクト」 (FirstMovieChoices.swift lines 11-15). The user has no 'usual video' or 'previous work' yet. Tapping (2) opens a sheet whose prominent button 「Video Mania で作った作品から選ぶ」 leads to 「選べる作品がありません」 (VideoPatternHome.swift line 196), and the list below says 「まだ型がありません」 (VideoPatternViews.swift line 338). This branch only renders when library.projects.isEmpty (ProjectLibraryView.swift line 267), so the 'pick from your works' path is always a dead end here. The one button that actually starts a first video is pushed down the screen.
- Suggested fix: In FirstMovieChoices.body move newButton() to directly under the heading; wrap VideoPatternHomeButton in `if !VideoPatternStore.shared.items.isEmpty { ... }` (same check as VM3SeriesButton, VM3Series.swift line 7); keep ReferenceCaptionButton below as the secondary option. Nothing is lost by hiding it, because the reference-video entry stays on the home.

## 2. 「写真アプリの完成動画から読み取る」 on the first screen does not say what is read or what the user gets
- File: ReferenceCaptionView.swift:19  (severity medium, size small, area first-launch)
- Scenario: On the empty home this is the very first button a new user sees. The label is only 「写真アプリの完成動画から読み取る」 with no subtitle. It does not say that the app copies the caption look, colour and pace of a finished video as a model, so a first-time user cannot tell whether it imports the video for editing or does something else. The neighbouring options have explanatory second lines (「前の作品の字幕・色・音楽の設定を使えます」, 「写真へのアクセスもポイントも使いません」); this one has none.
- Suggested fix: Replace the Label with an HStack(icon + VStack(alignment: .leading) { title; Text("お手本にしたい動画の字幕の見た目をまねします（ポイントは使いません）").font(.caption).foregroundStyle(.secondary) }), same form as SampleProjectButton (SampleProject.swift ~207-213). Add the new string to Localizable.xcstrings for en/es/pt-BR. The same button is reused inside VideoPatternHomeSheet (VideoPatternHome.swift 136), so check that it still fits there.

## 3. The same thing is called 「プロジェクト」, 「作品」 and is mixed with 「型」 on the home screen and its messages
- File: FirstMovieChoices.swift:17  (severity medium, size medium, area first-launch)
- Scenario: The home title is 「プロジェクト」 (ProjectLibraryView.swift line 369), with 「新しいプロジェクト」 (line 598) and 「最近のプロジェクト」 (line 285). But the options on the same screen say 「前の作品の…」 and 「Video Mania で作った作品から選ぶ」 (VideoPatternHome.swift lines 27, 128), the errors say 「新しい作品を開けませんでした。型と空き容量を確認してください。」 (FirstMovieChoices.swift line 17) and 「新しい作品を保存できませんでした」 (VideoPatternHome.swift line 92), and the series sheet says 「動画1本につき1作品」 (VM3Series.swift line 40). A non-technical user cannot tell that 作品 and プロジェクト are the same item, and the first error tells a first-day user to check a 「型」 they have never heard of.
- Suggested fix: Replace 「作品」 with 「プロジェクト」 in the user-visible strings of VideoPatternHome.swift (27, 92, 128, 196, 198, 230, 234, 271, 309), VM3Series.swift (40, 78), VideoPatternViews.swift (340) and change FirstMovieChoices.swift line 17 to 「新しいプロジェクトを作れませんでした。空き容量を確認してください。」. Each changed key needs its Localizable.xcstrings entry renamed (keys are the Japanese text, extractionState manual), which is why this is several files rather than a few lines; the translations themselves may already say 'project' and can be kept.

## 4. New-project sheet: the start buttons sit above the screen-ratio choice and close the sheet at once
- File: ProjectLibraryView.swift:993  (severity medium, size small, area first-launch)
- Scenario: The user taps 「新しいプロジェクト」. The sheet has no title; top to bottom it shows 「動画を選ぶ」 / 「写真を選ぶ」, 「動画と写真を一緒に選ぶ（撮影日時順）」, 「ファイル・カメラなどから始める」, the 「動画の置き場所: …」 menu, and only then 「画面の比率 9:16」 with the ratio tiles (lines 994-1028). Reading from the top, the user taps 「動画を選ぶ」, which calls onPick and closes the sheet immediately (lines 329-334) with whatever ratio was preselected. Someone who wanted a 16:9 YouTube video never sees that a choice existed, and must read the sheet bottom-to-top to use it correctly. Four start buttons plus a storage setting before the ratio is also a lot to parse for a first video.
- Suggested fix: Reorder the children of the VStack at line 993: first Text("画面の比率 …") and the LazyVGrid (currently 1015-1028), then the HStack with 動画を選ぶ / 写真を選ぶ (994-1009), the two secondary buttons (1010-1013), and mediaModeRow last. No logic or height change needed.

## 5. 「シリーズをまとめて作る」 is a bare text link at the top of the home and its sheet never says it has finished
- File: VM3Series.swift:8  (severity low, size small, area first-launch)
- Scenario: A returning user who has saved at least one pattern sees, as the first item on the home (ProjectLibraryView.swift line 276, above 「新しいプロジェクト」), an unstyled Menu("シリーズをまとめて作る"): plain tinted text about one text line high with no frame, icon or explanation, unlike every other entry on the screen which is a 44-64pt card. It is easy to miss and hard to tap. After picking videos and running it, when the job ends the code resets picks to [] (line 52), so the sheet goes back to the picker with a disabled 「選んだ動画から作る（0本）」 and only the line 「保存済み：N本」 (line 76). There is no 'finished' message and nothing says the new items are in the home list behind the sheet; the user has to guess to tap 「閉じる」.
- Suggested fix: In VM3SeriesButton use `Menu { … } label: { Label("シリーズをまとめて作る", systemImage: "square.stack.3d.up").frame(maxWidth: .infinity).frame(height: 44).background(...) }` styled like cameraProjectButton, and in ProjectLibraryView.swift move VM3SeriesButton() (line 276) below newProjectButton (line 278). In VM3Series, replace line 76 with: while job != nil keep 「保存済み：N本」; when job == nil && saved > 0 show 「N本できました。閉じるとプロジェクトの一覧に並んでいます。」 (new xcstrings entry).

## 6. 新規プロジェクトのシートで、比率を選ぶ前に「動画を選ぶ」を押すとそのまま確定してしまう
- File: ProjectLibraryView.swift:993  (severity medium, size small, area new-project)
- Scenario: 初めての人が「新しいプロジェクト」を押す。シートのいちばん上に大きな「動画を選ぶ」「写真を選ぶ」があり、比率のタイル(1015行以降)はその下にある。上から読んで「動画を選ぶ」を押すと onPick(selected, .videos) がすぐ走り、シートが閉じてプロジェクトが作られる。比率は初期値(9:16、ぼかし背景)のまま確定する。YouTube 用の横動画を作りたい人は、比率を選ぶ機会があったことに気づかないまま縦のキャンバスで編集が始まる。シートには見出しも「先に比率を選ぶ」という案内もない。
- Suggested fix: VStack の中身を並べ替える: 1015-1028行(「画面の比率」の見出しとタイルの LazyVGrid)を先頭に移し、その下に開始ボタン4つ(994-1013行)、最後に mediaModeRow。sheetHeight の計算は合計が同じなのでそのまま。見出しは「1. 画面の比率」「2. 素材を選ぶ」のように順番が分かる言葉にするとなお良い(新しい文字列は en/es/pt-BR の訳も追加)。

## 7. 「ファイル・カメラなどから始める」を押しても何も開かず、空の画面でもう一度選び直しになる
- File: ProjectLibraryView.swift:1012  (severity medium, size medium, area new-project)
- Scenario: シートで「ファイル・カメラなどから始める」を押す。onPick(selected, nil) で picker が nil のまま編集画面が開き、ContentView.swift 8412行の firstPicker の処理は何もしない。出てくるのは空の画面で、中央の大きなボタンは「動画を追加」(ContentView.swift 1079行)。ファイルやカメラは下の小さな灰色の文字(「ファイル」「カメラ」)にしかなく、押したボタンの名前と行き先がつながらない。同じ選択を2回することになる。
- Suggested fix: この入口から開いたときだけ、編集画面が開いた直後に「何を追加しますか?」の一覧を自動で出す。例: onPick / onOpen / ContentView.init に Bool(showSourceListFirst)を1つ足し、ContentView.swift 8412行の分岐の隣に「フラグが立っていて project.isEmpty で busy でなければ requestMediaAdd(appendAtEnd: true)(kind なし → mediaKindQuestion が出る)」を足す。canStartPicker と同じ条件・ScreenPresentation.isPresentingSomething の再試行をそのまま使う。ProjectLibraryView・アプリのルート・ContentView の3か所に手が入るが、各数行。

## 9. 「動画の置き場所: アプリに取り込む」が何のことか説明がなく、初日の人には選べない
- File: ProjectLibraryView.swift:1072  (severity low, size small, area new-project)
- Scenario: 新規プロジェクトのシートに「動画の置き場所: アプリに取り込む ⌃⌄」という小さな行が出る。押すとメニューに「アプリに取り込む」「写真ライブラリから参照」の2つだけが出て、どちらが何に良いのかの説明がない。説明が出るのは「写真ライブラリから参照」を選んだあとの注意(1073行)だけで、初期値の「アプリに取り込む」側には、容量を使うこと・写真アプリで消しても編集を続けられることが書かれていない。初めての人はここで手が止まるか、意味が分からないまま変えてしまう。
- Suggested fix: 1072行の if を if/else にして、appCopy のときも1行出す: 「iPhone の容量を使います。写真アプリで元の動画を消しても編集を続けられます(おすすめ)」。photoLibrary 側の文は頭に「容量を使いません。ただし」を足す。行が1つ増えるので 988行の sheetHeight の 270 を 300 にそろえる(三項演算をやめて常に 300)。新しい文字列は en/es/pt-BR の訳も追加。

## 17. Library prompt for shared media is vague and offers no way to add to an existing project, contradicting the share sheet's promise
- File: ProjectLibraryView.swift:307  (severity medium, size small, area import-files)
- Scenario: User shares 3 videos from Photos to Video Mania. The share sheet says "Video Mania を開くと、新しいプロジェクトで編集するか、開いているプロジェクトに追加するかを選べます" (ShareExtension/ShareViewController.swift:662). They open the app on the project list and get an alert titled only "3件を編集しますか?" with buttons "新しく作る" and "あとで" and no message. It does not say these are the shared items, and there is no visible way to add them to an existing project. The only route is the non-obvious one: tap "あとで", open the project, then answer a second alert there. A user who wanted to add to an existing project either creates an unwanted new project or thinks the shared files are lost.
- Suggested fix: Change the title to "共有で受け取った動画・写真が \(incomingPromptCount)件あります", rename the button to "新しいプロジェクトで編集", and add `message: { Text("いまあるプロジェクトに追加するときは「あとで」を押して、そのプロジェクトを開いてください。") }`. Add the three new strings to the en/es/pt-BR catalog.

## 21. App Store版では選択肢が1つしかない「作り方を選んでください」画面で必ず1回止まる
- File: AutoEditViews.swift:1588  (severity high, size medium, area autoedit-entry)
- Scenario: おまかせ編集を開く → 依頼を書く(または空のまま)→「これでお願いする」。startTalk は必ず talk.isChoosingMethod = true にするので「作り方を選んでください」が出る。ところが AICutEditor.isAvailable は CloudAIGateway.usesPoints && AdsManager.usesTestAds (Sources/Engine/AICutEditor.swift:100) なので、TestFlight 以外では AutoEditTalkViews.swift:132 の paidMethod が出ず、カードは「かんたん自動・無料」1枚だけ。選ぶものが無いのに「無料で進む」を押さないと進めない。その後さらに質問が最大3つ(どんな動画に / 長さ / 必ず残す場面)あり、「これで作る」まで最短でも6タップかかる。CapCut の自動カットは1タップなので、初日に「面倒」と感じる所。
- Suggested fix: 1588行の直後で、!canUseCutAI かつ !talk.isFollowUp なら beginMethod(false) を呼んで作り方の画面を飛ばす(beginMethod は自分の talkTask を cancel するが、その後 await が無いので問題ない)。これだけだと戻る操作で同じ1枚カードの画面に戻ってしまうので、returnToMethods (1515行) も直す: !canUseCutAI かつ !talk.isFollowUp のときは isChoosingMethod = true にせず、goBack の 1838-1842行と同じ処理(restoreCheckpoint(0)、talk = AutoEditTalk())で依頼の入力に戻す。飛ばすと「読み取れたのは…」の吹き出し (talk.understandingText) が見えなくなるので、飛ばすときは talkNotice に talk.understandingText を入れて、質問の上に出す。

## 22. 最初の入力欄に「空のままでも作れる」と書いていないので、初めての人が何を書けばいいかで止まる
- File: AutoEditTalkViews.swift:116  (severity medium, size small, area autoedit-entry)
- Scenario: 初めておまかせ編集を開くと、「どんな動画にしますか? ひとことで大丈夫です。」の吹き出しと、空の入力欄、「この例を使う」、「これでお願いする」だけが出る。実際は空のまま押しても startTalk (AutoEditViews.swift:1539) は動き、「おまかせで作って」として進む (AutoEditTalkViews.swift:283) が、画面のどこにもそう書いていない。AI が使えない版では 116行の説明文も出ないので、入力欄の下は何も無い。「おまかせ」を押したのに文章を求められた、と感じて手が止まる。
- Suggested fix: 116行の if aiAvailable の前に、いつも出す1行を足す: caption(String(localized: "何も書かなくても作れます。そのまま下のボタンを押してください。"))。423行のボタンの文字を、request が空白だけのときは「おまかせで作る」、それ以外は今の「これでお願いする」にする。新しい文は en / es / pt-BR の翻訳も足す。

## 23. 「料金を確認してAIで進む」を押した後の「残高を確認しています」と失敗の理由が、押したボタンから離れた上の方に灰色の小さい字で出る
- File: AutoEditTalkViews.swift:288  (severity medium, size small, area autoedit-entry)
- Scenario: 作り方の画面で、縦に長い「AI が中身を見る・ポイント」カードのいちばん下の「料金を確認してAIで進む」を押す。selectMethod (AutoEditViews.swift:1604) は talkNotice に「ポイント残高を確認しています」を入れて isConfirming = true にし、画面全体が .disabled になる (AutoEditViews.swift:507)。その一言は 288行で、2枚のカードより上(自分の吹き出しのすぐ下)に caption(灰色の小さい字)で出る。自動スクロールは talk が変わったときだけ (71行) なので、talkNotice が変わっても動かない。押した人には、ボタンが反応せず画面が固まったように見える。失敗したときの「残高を確認できません。ポイントは使っていません。」「料金または素材が変わりました。もう一度確認してください。」「質問とカットの上限分が足りません。」も同じ場所に出るので気づかず、何度も押すことになる。
- Suggested fix: 288行の条件を talk.phase != .summary && talk.phase != .choosingMethod にして、作り方の画面では上に出さない。代わりに methodSelection の中、paidMethod の「料金を確認してAIで進む」ボタン (232行) のすぐ上に if let notice { Text(notice).font(.caption).foregroundStyle(.orange) } を置く(aiAvailable が false のときは freeMethod の下に出す)。ボタンの文字は、canBuild が false で notice があるときは ProgressView 付きにする。AutoEditTalkViews.swift だけで直せる。

## 24. 依頼を読み取れなかったときの一言が、次に何をすればいいかを言っていない(無料では依頼の文が使われないことも伝わらない)
- File: AutoEditTalk.swift:212  (severity medium, size small, area autoedit-entry)
- Scenario: 「オチのところを残して面白くして」のような、かんたん自動では読み取れない依頼を書いて「これでお願いする」を押す。作り方の画面の最初の吹き出しが「具体的な設定はまだ読み取れませんでした。依頼の文章は残してあります。」になる。「残してあります」と言われるので反映されると思うが、無料で進むとこの文は使われない (isUnread)。それが分かるのは、質問に3つ答えたあとの「こう作ります」のオレンジの注意 (AutoEditViews.swift:1746-1747「この依頼は、かんたん自動では反映できません。」) が初めて。最初の動画が頼んだ通りにならず、理由も分かりにくい。
- Suggested fix: 212行の文を「この依頼の内容は、かんたん自動では反映できません。長さや雰囲気は、次の質問で選べます。」に変える(この画面で作り方を選ぶ前に出るので、AI の有無に関係ない言い方にする。AI が使える版では、すぐ下の有料カードの説明が補う)。あわせて AutoEditTalkViews.swift:149 の if の else 側に、talk.request が空でなく talk.understood が空のとき、同じ内容をオレンジの caption で出すと確実。翻訳も差し替える。

## 25. ポイントが足りないときの「上限まであと ○pt」が何のことか分からず、同じ機能の呼び名も3通りある
- File: AutoEditTalkViews.swift:207  (severity low, size small, area autoedit-entry)
- Scenario: 残高が足りない状態で作り方の画面を開く。「残高 50pt・上限まであと 120pt」とオレンジで出て、「料金を確認してAIで進む」は押せない (240-241行)。「上限まであと」は「あと120pt足りない」の意味だが、「上限まで余裕がある」とも読めるので、なぜ押せないのかが伝わらない。さらに、この画面では有料の作り方を「AI が中身を見る」と呼んでいるのに、失敗したときのアラートは「AI カットができませんでした」「AI カットには、いったん ○pt が必要です」(AutoEditViews.swift:261, 2187)、注意書きは「AI編集を開始できません」(AutoEditViews.swift:1430) で、同じものだと分からない。無料の方も、カードでは「話の意味は見分けられません」と言いながら、こだわり設定の見出しは「AI がやること」(AutoEditViews.swift:1114) になっている。
- Suggested fix: まず 207行だけ直す: Text("ポイントが \(totalLimit - balance)pt 足りません(残高 \(balance)pt・必要 \(totalLimit)pt)").font(.caption).foregroundStyle(.orange)。呼び名は AutoEditViews.swift の文字だけを置き換える: 261行「『AI が中身を見る』編集ができませんでした」、2187行「『AI が中身を見る』編集には、いったん ○pt が必要です…」、1430行「…『AI が中身を見る』編集を開始できません。」、1114行「自動でやること」。どれも文字の変更だけだが、翻訳カタログの差し替えが必要。

## 26. AIカットの待ち時間中、進み具合が22%で止まったまま何分も説明が出ない
- File: AutoEditViews.swift:2289  (severity high, size small, area autoedit-progress)
- Scenario: おまかせ編集でAIカットを選び「これで作る」を押す。作業カードは「自動編集を作成中 22%」まで進んだあと、AIの答えを待つ間(AICutEditor.request の待ち時間は静止画で最大240秒、動画で最大480秒。AICutEditor.swift 458行)ずっと22%のまま動かない。report(0.22) の次は答えが届いたあとの report(0.4) だけで、カードの文も「自動編集を作成中」1種類(2252行)。初めての人は固まったと思ってキャンセルするか、アプリを閉じてしまう。
- Suggested fix: ClipFXProgress.title は var(ClipFXPanels.swift 26行)なので、2276行の前で analysis.progress?.title =「AI に見せる場面を用意しています」、2289行の前で「AI が動画を見て考えています(数分かかることがあります)」、2293行のあとで「自動編集を作成中」に戻す。あわせて待ち時間中に 0.22→0.38 へ少しずつ進める小さなタイマー(数秒ごとに report)を入れると固まって見えない。新しい文は4言語のカタログにも足す。

## 27. AIカットの失敗の知らせに、ポイントがどうなったか・どうすれば足りるかが書かれていない
- File: AutoEditViews.swift:2532  (severity medium, size small, area autoedit-progress)
- Scenario: AIカットの途中で失敗すると「AI カットができませんでした」(261行)が出るが、本文は「ポイントが足りません。」(2536行)や「通信エラー: …」「サーバーがエラーを返しました(500)」(AICutEditor.swift 471・497行)だけ。ポイントが引かれたのか戻ったのかが分からない(答えは届いたのに中身が使えなかった場合は、502行で残高を更新したあとに失敗になる)。ボタンは「かんたん自動(無料)で作る」と「やめる」の2つだけで、ポイント不足のときにポイントを手に入れる道も、同じ内容でもう一度試す道も無い。送る前の不足の知らせ(2187行)も同じアラートなので、必要な数は分かっても増やし方に進めない。
- Suggested fix: aiCutFailureNote の返す文の最後に1文足す。ポイント不足(2536行):「ポイントが足りません。ポイントは使っていません。下の『ポイントを追加』で増やせます。」通信・サーバーのエラー(2543行): error.localizedDescription のあとに「使わなかったポイントは戻ります。『やめる』のあと、もう一度『これで作る』で試せます。」2320行にも「使わなかったポイントは戻ります(残高 ◯pt)」を足す(AccountService.shared.points)。実際にサーバーが戻す動きと文が合っているかは、サーバー側を見て確かめてから文を決める。

## 28. 作成中に止めても・裏で止まっても何も言わず、ナビの「閉じる」は1回押すだけで確認なしに中止される
- File: AutoEditViews.swift:222  (severity medium, size medium, area autoedit-progress)
- Scenario: (1) 作成中、作業カードは画面の中身だけを覆うので、ナビバーの「閉じる」(222〜227行)は押せるまま。押すと確認なしに analysis.cancel() してシートも閉じる。AIに送ったあと(ポイントを確保したあと)でも同じで、何分も待った作業が1回の押し間違いで消える。(2) カードの「キャンセル」(208〜211行)も、カードが消えるだけで「止めました」「ポイントは使っていません/戻ります」といった文が出ない。(3) ホームに戻って iOS が処理を打ち切ったとき(MaskPanels.swift 129〜132行の onExpire → cancel())も同じで、戻ってくるとカードが消えた要約画面があるだけ。完成したのか失敗したのか分からない。
- Suggested fix: 222行の「閉じる」: analysis.isRunning のときは confirmationDialog「作成を止めますか?」(止める/続ける)を出し、「止める」を選んだときだけ cancel と dismiss。209行のキャンセルのあとに talkNotice =「作成を止めました。作品は変えていません。」を入れ、AIカットのときは AccountService.shared.refresh() を呼んで「使わなかったポイントは戻ります」を足す。onExpire 用には EditorAnalysisRunner に「打ち切られた」ことを伝える小さなコールバック(または wasExpired のフラグ)を足し、シート側で「アプリを閉じている間に止まりました。もう一度『これで作る』を押してください。」を出す。

## 29. 同じ機能・同じボタンの呼び名が画面ごとに違う(おまかせ編集/自動編集/かんたん自動/標準のおまかせ編集、「作成」/「これで作る」)
- File: AutoEditViews.swift:2181  (severity low, size small, area autoedit-progress)
- Scenario: 画面の題は「おまかせ編集」(215行)なのに、作業カードは「自動編集を作成中」(2086・2252行)。無料の作り方は、失敗のアラートでは「かんたん自動(無料)で作る」(262行)、クリップ数の上限の知らせでは「標準のおまかせ編集を使ってください」(AICutEditor.swift 81行)。料金の上限が変わったときは「もう一度作成を押してください」(2181行)と出るが、画面に「作成」というボタンは無く、あるのは「これで作る」/「これで作り直す」(AutoEditTalkViews.swift 454行)。初めての人はどのボタンのことか迷う。
- Suggested fix: 文だけ直す。2181行 →「…表示された料金を確認して、もう一度『これで作る』を押してください。」(作り直しのときは『これで作り直す』)。Engine/AICutEditor.swift 81行の「標準のおまかせ編集」→「かんたん自動(無料)」。2086・2252行 →「おまかせ編集で作成中」。4言語のカタログも同じ鍵で更新する。

## 30. 「冒頭のテロップを3案から選ぶ」を押しても何も出ないことがある
- File: VM3Hook.swift:40  (severity medium, size small, area autoedit-result)
- Scenario: できあがり画面で「冒頭のテロップを3案から選ぶ」を押して案を開く (opened = true)。そのまま「もう少し短く」や「戻す」をすると字幕が変わり、42行目の条件 source == project.subtitles が外れて案の一覧が黙って消える。もう一度ボタンを押すと、source は更新されるが opened.toggle() で false になるので何も表示されない。利用者には「押しても反応しないボタン」に見え、2回押してやっと出る。
- Suggested fix: ボタンの中で、今見えているかを先に調べる: let visible = opened && source == project.subtitles; source = project.subtitles; choices = VM3Hook.ideas(...); opened = !visible。

## 31. できあがり画面を開き直すと、冒頭テロップが差し替わらず2枚重なる
- File: VM3Hook.swift:54  (severity medium, size medium, area autoedit-result)
- Scenario: 案を1つ選ぶと冒頭にテロップが入る。画面の説明は「選び直すと差し替わります」。ところが、どれを入れたかは @State selected (32行目) にしか覚えていないので、できあがり画面を閉じて開き直す、または作品を開き直してから別の案を選ぶと、58-60行目の append に進み、同じ位置 (x 0.5, y 0.28)・同じ0秒に2枚目のテロップが重なって入る。説明と動きが違い、重なった文字を消す方法もこの画面にはない (選択中の案をもう一度押しても 55行目で何も起きない)。
- Suggested fix: selected が nil、または project.textClips に無いときは、project.textClips から start == 0 かつ center が (0.5, 0.28) で、text が choices に含まれるものを探して差し替え対象にする (チェック印の判定も同じ探し方にする)。確実にするなら TextClip に「冒頭テロップ」の印を持たせる方法もあるが、その場合は保存形式に触るので large。

## 32. 「手直しを守る」の説明が長く、専門的で何が起きるか分からない
- File: AutoEditReportViews.swift:597  (severity medium, size small, area autoedit-result)
- Scenario: できあがり画面で「新しい希望を書いて作り直す」の欄を見る。スイッチ「手直しを守る」の説明は入力欄の下に小さな字で1段落: 「今の作品から作り直し、手直しした字幕・文字とカットの境界を守ります。比較記録がない作品はすべて保護します。削った場面は戻りません。保護中はかんたん自動だけを使います。」。「比較記録」「カットの境界」「かんたん自動」は初めての人には意味が分からず、AI を使った作り直しができなくなる (= ポイントを使う高品質な方が選べない) ことも読み取れない。スイッチを切った側も「素材は共有するため削除しないでください」と意味が取りにくい。またスイッチは見出し「新しい希望を書いて作り直す」より上にあり (603-604行目)、何のスイッチか分かりにくい。
- Suggested fix: 597行の文を短くする。入: 「直した字幕・文字と、自分で切った位置はそのまま残します。AIカットは使いません。削った場面は下の「戻す」で戻してください。」/ 切: 「元の動画から作り直します。直した字幕や足した文字は消えます。今の作品はホームに控えとして残ります。」。あわせて 603行の Toggle を見出し (604行) の下、TextField の前へ移し、説明文をスイッチのすぐ下に置く。4言語の文言カタログも更新する。

## 33. 「話す人」の学習まわりに説明がなく、押した結果も見えない
- File: VM3Retake.swift:64  (severity medium, size small, area autoedit-result)
- Scenario: (1) できあがり画面の「カットした場面」の上に、飾りのない文字ボタン「話す人 1：言い直しのカットはこれでよい」が出る。押すと 66-67行目で記録してボタンが消えるだけで、「覚えました」などの返事がなく、何のために押したのか、何が変わるのかが分からない。(2) おまかせ編集の設定側 (AutoEditViews.swift 1134行目) では「言い直しは最後だけ残す」を入にすると、タイルの並びの中に Picker「話す人」(学習しない / 話す人 1〜8) と、ラベルなしの一語「標準」「控えめ」「強め」(VM3Retake.swift 49行目)、「この人の学習を消す」(確認なし) が現れる。何を学習するのか、「標準」が何の強さなのかの説明が一切ない。
- Suggested fix: VM3RetakeVote: 文言を「言い直しのカットはこれでOK (次回からの切り方に反映)」にし、押したあとはボタンの代わりに「覚えました。次回から言い直しの切り方に反映します」を表示する (voted が true の間だけ。前から記録済みの作品では今までどおり何も出さない)。VM3SpeakerPicker: Picker の下に「話す人ごとに、言い直しの切り方の好みを覚えます」を1行足し、49行の一語を「言い直しを切る強さ: 標準」の形にする。「この人の学習を消す」は確認を1回はさむ。

## 34. 「もう少し長く」「ゆったり」を読み込み中に押すと、待っても何も起きない
- File: AutoEditReportViews.swift:491  (severity low, size small, area autoedit-result)
- Scenario: 写真ライブラリの元動画をまだ読み込んでいる間に「もう少し長く」または「ゆったり」を押すと、オレンジ色で「元の動画を読み込んでいます…」と出て return する (490-495行目)。読み込みが終わっても (loadCutVideos, 365行目) この文は消えず、調整も始まらない。進み具合の表示もないので、利用者は待ち続けるか、もう一度押す必要があることに気づけない。逆に、読み込みに失敗したあとも古い「読み込んでいます…」が残り続ける。
- Suggested fix: quickMessage に固定の文を入れるのをやめる。quickEditSection (422行の近く) で、!cutVideosToLoad.isEmpty のとき finishedLoading を直接見て「元の動画を読み込んでいます…」(ProgressView 付き) または「元の動画の一部が見つからないため、場面を戻せません。」を表示し、その間は 449行の disabled に「.longer / .slower かつ !cutVideosToLoad.isEmpty」を足す。最小の直しなら loadCutVideos の defer (367行) で quickMessage = nil にするだけでもよい。

## 49. AI仕上げ・訳付けの間、進み具合が「100%」のまま止まって見える
- File: TranscriptionService.swift:988  (severity medium, size small, area captions-create)
- Scenario: 初日の利用者が「自動で字幕を作る」を押す。文字起こしが終わると、AI仕上げ(988行)と「＋訳」の訳付け(959行)がどちらも progress: 1 で始まる。作業カードは SubtitleEditorView.swift 503行で transcriber.progress をそのまま渡すので、見出しが「字幕を作っています 100%」になったまま、仕上げが終わるまで(長い動画では数十秒〜数分)バーが満タンで動かない。下の小さな文字だけが「AIで字幕を仕上げ中…」に変わる。利用者は「100%なのに終わらない=固まった」と思い、キャンセルして、できていた文字起こしを捨ててしまう。同じ問題は Whisper の準備では既に直してある(737行のコメント「ずっと100%のまま止まって見えた」)が、仕上げの段階には残っている。
- Suggested fix: TranscriptionService に private(set) var isFinishing: Bool を足し、959行と988行の updateUI の直前で true にする(updateUI の running == false の所、1771行の並びで false に戻す)。SubtitleEditorView.swift 503行を fraction: (transcriber.isPreparingModel || transcriber.isFinishing) ? nil : transcriber.progress にする。% とバーが消え、「字幕を作っています」+「AIで字幕を仕上げ中…」だけになる。

## 50. 既定の Apple 音声認識で、初回のモデルのダウンロード中が「0%」のまま動かない
- File: TranscriptionService.swift:1430  (severity medium, size small, area captions-create)
- Scenario: 方式の既定は Apple 音声認識(AppSettings.swift 309行)。iOS 26 の端末で初めて「自動で字幕を作る」を押すと、1429〜1431行で言語モデルを downloadAndInstall() する。この間は status を「音声認識モデルをダウンロード中…」にするだけで progress は 0 のまま、isPreparingModel も立てない(Whisper のときだけ立てる。726行)。そのため作業カードは「字幕を作っています 0%」で、ロボットも字幕を打つ絵のまま、ダウンロードが終わるまで何も進まない。通信が遅いと数分かかり、初日の最初の字幕づくりで「動いていない」と見える。どれくらい待つかも、Wi‑Fi がいるかも分からない。
- Suggested fix: 1430行の前で await MainActor.run { isPreparingModel = true; isDownloadingModel = true } とし、downloadAndInstall() の後(成功・失敗・キャンセルのどれでも。defer か catch の両方)で false に戻す。状態文を「音声認識モデルをダウンロード中…(初回だけ)」にする。余裕があれば request.progress.fractionCompleted を 1 秒おきに読んで状態文に % を入れる。

## 51. ポイントが途中で足りなくなったときの知らせに「OK」しか無く、ポイントを増やす画面へ行けない
- File: CloudTranscriber.swift:567  (severity medium, size medium, area captions-create)
- Scenario: クラウドAIで長い動画の字幕を作り、途中でポイントが尽きる。563〜567行のアラート「ポイントが足りなくなりました … ポイントを増やしてもう一度作ると、途中だったクリップから作り直します。」が出るが、ボタンは「OK」だけ。1 件もできなかったときは SubtitleEditorView.swift 1012行で「アカウントとポイント」ボタンが付くのに、途中まで進んだときだけ行き先が無い。利用者は字幕の画面を閉じ、どこでポイントを増やすのかを自分で探すことになる。さらにこの直後に「字幕ができました」の完了表示(SubtitleEditorView.swift 1203行)も出るので、成功したのか止まったのか分かりにくい。
- Suggested fix: notifyStopped の reason == nil(ポイント不足)の側に、ボタン「アカウントとポイント」を足し、押したら Notification を投げる。SubtitleEditorView で .onReceive して showsAccountSheet = true にする(417行のシートは既にある)。あわせて showCaptionDone で transcriber.lastUnfinishedRanges が空でなければ、完了表示に「途中まで作りました。残りはもう一度作ると続きから作ります」の 1 行を足し、題も「字幕を途中まで作りました」にする。

## 52. エラーの案内が「自動で作る」と言うが、その名前のボタンは画面に無い
- File: SubtitleEditorView.swift:1115  (severity low, size small, area captions-create)
- Scenario: 初めての人が「自動で字幕を作る」を押し、音声認識の許可で「許可しない」を選ぶ(または通信エラーなどで失敗する)。アラートは「…もう一度「自動で作る」を押してください。」と言う(1115・1214・1229・1412行)。ところが実際のボタンは、字幕がまだ無いとき「自動で字幕を作る」、あるとき「自動で作り直す」(958行)で、「自動で作る」というボタンはどこにも無い。設定アプリから戻ってきた利用者が、言われた名前のボタンを探して迷う。
- Suggested fix: ボタン名を返す変数(project.subtitles.isEmpty なら「自動で字幕を作る」、そうでなければ「自動で作り直す」)を 1 つ作り、958行のボタンと 1115・1214・1229・1412行の文の両方で使う(文は「もう一度「\(name)」を押してください。」の形にし、en/es/pt-BR の訳も直す)。

## 53. Whisper のダウンロード確認が説明不足で、「Apple の音声認識で作る」を押すと方式の設定が黙ってずっと変わる
- File: SubtitleEditorView.swift:393  (severity low, size small, area captions-create)
- Scenario: 精度を上げたくて方式を OpenAI Whisper にした人(または 837行の「large-v3 turbo にする」を押した人)が「自動で字幕を作る」を押す。確認の題は「large-v3 turbo(約630MB)をダウンロードします」、説明は「Wi-Fi 推奨。」だけ(399行)で、何のためのダウンロードか、初回だけか、ポイントを使うかが書かれていない。急いで「Apple の音声認識で作る」を押すと、394行で AppSettings.shared.transcriptionEngine = .apple と設定そのものが書き換わり、次回からも Apple のままになる(知らせは無い)。一方、作業カードの「Apple 音声認識で今すぐ作る」(AIWorkingOverlay.swift 558行)は「この回だけ」で、Whisper は次から使う。似た名前の 2 つのボタンで結果が逆になり、名前も「Apple の音声認識」と「Apple 音声認識」で揃っていない。
- Suggested fix: いちばん小さい直し: 393行のボタン名を「Apple 音声認識に切り替えて作る」にし、399行の説明を「字幕の精度を上げるためのデータです。初回だけで、ポイントは使いません。Wi‑Fi 推奨。」にする。設定を変えずこの回だけ Apple にしたい場合は、transcribe に一回かぎりの方式指定を足す必要があり、中くらいの直しになる。

## 54. 字幕の文をタップしても直せない(その場で直すモードが既定でオフ、「…」メニューの中にあり、開くたびに戻る)
- File: SubtitleEditorView.swift:267  (severity high, size small, area captions-edit)
- Scenario: 自動字幕を作ったあと、聞き間違いの言葉を直そうとして一覧の字幕の文をタップする。tapCueRow(2459-2484行)では行全体が「再生位置へ移動」のボタンなので、プレビューが動くだけで文字は打てない。直すには右端の小さな鉛筆(2489行)に気づくか、見出し右の「…」メニュー(2110-2115行)から「一覧でそのまま直す」を見つける必要がある。しかも inlineEditing は @State で初期値 false のため、「字幕を一覧で直す」以外の入口から開くと毎回オフに戻り、1か月使っても覚えてくれない。字幕直しはいちばん多い作業なのに、CapCut の「タップしてそのまま直す」より手数が多い。
- Suggested fix: 267行を `@AppStorage("captionEditor.inlineEditing") private var inlineEditing: Bool = true` に変える(既定でタップしてそのまま直せる。メニューで切り替えた選択は次回も残る)。630行の `inlineEditing = true` はそのままでよいが、オフを選んだ人の設定を上書きしたくなければ、その行を消して既定値に任せる。

## 55. 文字起こし編集の「削除」が映像と声もカットすることを、押す前にどこにも書いていない
- File: TranscriptEditView.swift:111  (severity high, size small, area captions-edit)
- Scenario: 「文字起こし編集」を開くと、上の説明(111行)は選び方と長押し再生だけ、下の赤いボタンは「削除」(205行)、選択中の表示は「◯秒を選択中」(220行)だけ。初めての人は字幕の文字を消す画面だと思って言葉を選び「削除」を押すが、実際は deleteSelection(336行 removeOutputRanges)で動画のその時間ごと切られる。分かるのは押したあとの「◯か所・◯秒を削除しました」の知らせ(6秒で消える)だけで、字幕の文字だけ直したかった人は動画が短くなったことに気づかないまま閉じてしまう。
- Suggested fix: 111行の説明の先頭に「選んだ言葉を削除すると、その部分の映像と声もカットされます。」を足す。205行のラベルを「カット」(または「映像ごと削除」)に、220行を「◯秒をカットします」に変える。3つの文言は en/es/pt-BR の訳も足す。

## 56. 翻訳が終わって「OK」を押すと、訳文が動画に出ないままで、出し方の案内がない
- File: SubtitleEditorView.swift:1266  (severity medium, size small, area captions-edit)
- Scenario: 「翻訳」→「英語に翻訳」を押す。終わると「翻訳しました / ◯件の字幕を翻訳しました。」のアラートに「両方で表示」と「OK」が出る(1265-1267行、AI翻訳は1669-1671行)。何のボタンか説明がないのでふつう「OK」を押すが、表示モードは原文のままなのでプレビューには訳文が出ない。あとから切り替える場所は「デザイン」→「細かく調整」を開いたいちばん下の「表示」(1954-1958行)で、初めての人は見つけられず「翻訳したのに動画に出ない」となる。
- Suggested fix: 1266行と1670行のメッセージに 1 文足す:「動画にも訳文を出すには「両方で表示」を押してください。」。あわせて翻訳の欄(1503行のあと、translationSection の中)に `if hasAnyTranslation { CaptionDisplayModePicker(selection: $project.subtitleStyle.displayMode) }` を足すと、翻訳を開いたその場で原文/訳文/両方を選べる(1954-1958行と同じ部品を使うだけ)。

## 57. エラーの案内が、画面に無いボタン名「自動で作る」を押すように言う
- File: SubtitleEditorView.swift:1229  (severity medium, size small, area captions-edit)
- Scenario: 字幕作りが失敗する(通信エラー、音声認識が未許可など)と、アラートに『もう一度「自動で作る」を押してください』と出る(1115, 1214, 1229, 1412行)。しかし実際のボタンは「自動で字幕を作る」か「自動で作り直す」(958行)で、字幕がすでにあるときはそのボタン自体が「自動字幕」チップ(1974行)の中にたたまれている。前回の結果の取り込み(1412行)で失敗したときは作成の欄が開いていないので、言われた名前のボタンが画面のどこにも無く、次に何を押せばよいか分からない。
- Suggested fix: 4か所(1115, 1214, 1229, 1412行)の「自動で作る」を、実際の名前に合わせて「自動字幕」→「自動で字幕を作る」(字幕があるときは「自動で作り直す」)に変える。1412行は showAlert の前に `if !project.subtitles.isEmpty { expandedTool = .autoCaption }` を入れて、ボタンが見える状態でアラートを出す。訳(en/es/pt-BR)も合わせて直す。

## 58. 一覧の鉛筆・要確認・調整ボタンと、文字起こし編集の単語が小さすぎて押し間違える
- File: SubtitleEditorView.swift:2489  (severity medium, size small, area captions-edit)
- Scenario: 一覧の行で鉛筆(2486-2492行)を押そうとすると、的はアイコンの大きさ(.title3、約24pt)しかなく、すぐ左が行全体の「再生位置へ移動」ボタンなので、少しずれるとプレビューが動くだけで編集画面が開かない。鉛筆には読み上げ用の名前も無い。その場で直す行では緑の「問題なし」(2393-2401行)と「時刻や分割を直す」(2404-2410行)が同じ約24ptで 8pt 間隔に並び、押し間違えると要確認の印が消える。同じ問題が文字起こし編集にもあり、TranscriptEditView.swift 479-480行の単語チップは余白が横1pt・縦2ptだけで、日本語の1文字の助詞は約17×24ptしかなく、隣の言葉を選んでそのまま映像を切ってしまいやすい。
- Suggested fix: SubtitleEditorView.swift: 2489-2490行の鉛筆、2396-2399行の「問題なし」、2407-2408行の調整アイコンのラベルに `.frame(width: 44, height: 44).contentShape(Rectangle())` を付け、鉛筆のボタン(2492行のあと)に `.accessibilityLabel("字幕を編集")` を足す。TranscriptEditView.swift: 480行の `.padding(.vertical, 2)` を 5 に上げ、419行の spacingY を 6 から 0 にする(行の間隔は同じまま、縦の的が約24ptから約30ptになる)。

## 65. 「文字・スタイル」の「配置」タブに位置がなく、位置は別の場所(モーション>位置・サイズ)にある
- File: TextPanels.swift:479  (severity medium, size small, area text-telop)
- Scenario: 1) テキストを下に動かしたい初心者が「文字・スタイル」を開く。2) タブ「配置」を押す。3) 出てくるのは 行ぞろえ・字間・行間・縦書き・曲げる(1008〜1036 行)だけで、位置を変えるものがない。実際の位置は、ツールバーの「モーション」グループの中の「位置・サイズ」(ContentView.swift 4452 行)と、「テキスト」タブの下の方の「端に置く」(736 行)に分かれている。「配置」という名前から位置を探しに来た人は行き止まりになる。
- Suggested fix: 479 行のタブ名を中身に合う「行・字間」に変え、Localizable.xcstrings に en/es/pt-BR の訳を足す(例: Spacing)。あわせて layoutTab の先頭(1009 行の VStack の最初)に TextPanelHint を 1 行入れる。「文字・スタイル」を開いたままプレビューのドラッグが効くかは実機で確かめ、効くなら「位置はプレビューの文字をドラッグで動かせます」、効かないなら「位置は『モーション』の『位置・サイズ』で変えられます」にする。

## 66. 「定型テロップ」と「スタイル 保存…」が同じ画面に別名で 2 つあり、定型テロップは保存の手応えと説明がない
- File: VM2Telop.swift:51  (severity medium, size small, area text-telop)
- Scenario: 「テキスト」タブには、上に「定型テロップ」ボタン(TextPanels.swift 688 行)、下に「スタイル:コピー/貼り付け/すべてのテキストに適用/保存…」(752 行、マイスタイル)がある。どちらも「いつもの見た目を残す」機能だが、違い(定型テロップは文字と位置も、保存…は見た目だけ)がどこにも書かれていない。さらに定型テロップでは: 1) テキストを足した直後(文字が空)に開くと「今の文字・位置・見た目を保存」が理由なしに押せず(54 行)、一覧も空で見出し「選択中の文字を置き換えます。」だけが出る。2) 文字を入れて保存を押しても、一覧に行が増えるだけで「保存しました」が出ず、シートも閉じない。続けて押すと同じものが 2 つ入る。3) 消し方(行を左にスワイプ)の案内がない。1 か月使い込んで「自分の好み」を残す場面で迷う。
- Suggested fix: VM2Telop.swift の中だけで直す。(1) 保存ボタンを Section に入れ、footer に「文字・位置・見た目をまとめて残します。見た目だけ残すなら『スタイル』の『保存…』」、文字が空のときは「先に文字を入れてください」を出す。(2) 保存のとき、list に同じ saved.text かつ同じ見た目のものがあれば追加しない。(3) list が空のときは一覧の代わりに「保存した定型テロップはまだありません」を出し、空でなければ footer に「左にスワイプで削除」を足す。新しい文言は Localizable.xcstrings に en/es/pt-BR を足す。保存後にシートを閉じる必要はない(行が見えるほうが手応えになる)。

## 67. スライダーの数字が内部の値のまま(0.012、+0.004、0.35、60 など)で意味が分からない
- File: TextPanels.swift:973  (severity low, size small, area text-telop)
- Scenario: 1) 「文字・スタイル」>「縁・影・背景」で影をオンにする。2) 「ぼかし」は「0.012」(973 行)、「ずれ」は「+0.004」(977 行)と小数 3 桁で出る。背景の「余白」「角丸」は「0.35」(996、1000 行)、「配置」の字間は「+0.05」、行間は「1.20」(1024、1028 行)、文字サイズは比率を 1000 倍した「60」(667 行)。同じ画面の「太さ」「濃さ」は % 表示(955、969 行)で、単位がばらばら。エンジニアでない利用者は数字を手がかりにできず、前と同じ見た目に合わせることもできない。
- Suggested fix: display の文字列だけ変える(保存する値は変えない)。ぼかし: textPanelPercent(radius / 0.03)。ずれ: offsetY / 0.02 を符号つきの % に。余白・角丸・曲げる: 範囲が 0...1 なので textPanelPercent をそのまま使う(曲げるの「直線」は残す)。字間: letterSpacing × 100 を符号つきの整数に。行間: String(format: "%.1f") に「倍」を付ける(訳を足す。en は ×)。文字サイズは変えない。

## 74. 同じ位置で「追加」を2回押すと同じ効果音が重なり、表示も変わらない
- File: SoundEffectPanel.swift:331  (severity medium, size small, area sfx)
- Scenario: 再生位置を動かさずに行の「追加」を押す。下の小さな灰色の文字が「0:03.2 に「◯◯」を追加しました。」になる。気づかずもう一度押すと、同じ文面のままなので画面は何も変わらない(振動だけ)。add() は同じ音・同じ開始位置のクリップがあるかを調べず(331-358行)、insert() が毎回 append する(372行)ため、同じ音が同じ位置に2つ重なって音量が倍になる。入ったか不安で連打した初日のユーザーほど起きやすい。
- Suggested fix: add() で errorText を消した直後に、project.narration に url.lastPathComponent が同じで abs(start の差) < 0.05 のクリップがあるか調べ、あれば追加せず resultText を「この位置にはもう「◯◯」が入っています」にして return する。押した行で結果が見えるよう、@State で直前に追加した item.id を持ち、その行の「追加」ラベルを1秒ほど「追加済み」(checkmark)に変える。

## 75. 星を押しても登録されず「セットを管理」だけのメニューが出る(初回は登録まで6手)
- File: SoundEffectPanel.swift:287  (severity high, size medium, area sfx)
- Scenario: 気に入った効果音の星を押す。セットがまだ無いので、メニューには「セットを管理」1項目だけが出る(288-295行)。押すとシートが開き、セット名を入力して「セットを作る」を押すとシートが閉じる(VM2SoundBank.swift 58-61行)が、さっき星を押した音は登録されていない。もう一度その行を探し、星を押し、セット名を選んでやっと登録される。星1回でお気に入りになると思った人には、何も起きなかったように見える。
- Suggested fix: セットが0個のときは Menu ではなく Button にし、押したら「お気に入り」という名前の VM2SoundBank を ids: [item.id] で作って banks に保存する(星が塗りつぶしになる)。セットが1個のときも Button にして VM2SoundBank.toggled でそのまま登録/解除する。Menu は2個以上のときだけ出す。

## 76. 同じ機能に「セット」「定番の効果音」「星」「一覧」と名前が4つあり、最初に目に入るのが「セットを管理」
- File: VM2SoundBank.swift:36  (severity medium, size small, area sfx)
- Scenario: 効果音パネルを開くと、検索欄より上の一番左に、チップの形ではない素の文字ボタン「セットを管理」が出る(36行)。何のセットか説明がない。開いたシートの題名は「定番の効果音」(73行)、ボタンは「セットを作る」、説明は「一覧の星から効果音を登録できます。」(63行)、星の読み上げ名は「定番の効果音」(SoundEffectPanel.swift 299行)。初日のユーザーは「セット」「定番」「星」が同じものだと分からず、一番目立つ場所が使わない機能でふさがる。
- Suggested fix: 呼び名を「お気に入り」にそろえる(題名「お気に入りの効果音」、欄「お気に入りの名前」、ボタン「お気に入りを作る」、説明「効果音の ☆ を押すと登録できます」、星の読み上げ名「お気に入りに登録」、メニュー項目「お気に入りを管理」)。VM2SoundBar の管理ボタンは HStack の最後に移し、VM2SoundBank.read(data) が空のあいだはバー全体を出さない。文言は4言語のカタログも直す。

## 77. 検索が名前にしか当たらず、分類名で探すと「合う効果音はありません」で行き止まり
- File: SFXLibrary.swift:46  (severity low, size small, area sfx)
- Scenario: 検索欄「効果音を探す」に、チップに出ている分類の言葉(例:場面転換の分類名や「拍手」「笑い」のような種類)を入れる。search() は音の名前(name と nameKey)しか見ない(46-48行)ので、分類名では0件になり「合う効果音はありません」(SoundEffectPanel.swift 170行)だけが出る。次に何をすればよいかの案内がなく、検索中はチップも全部未選択の見た目になる。
- Suggested fix: 47行の条件に || normalized(item.category.title).contains(query) を足す。SoundEffectPanel.swift 170行の文を「合う効果音はありません。別の言葉にするか、上の分類から選んでください」に変える(分類チップは一覧の上にあるので「下」ではなく「上」)。

## 78. 星のタップ範囲が幅32ptと小さく、すぐ隣の試聴ボタンと押し間違えやすい
- File: SoundEffectPanel.swift:298  (severity low, size small, area sfx)
- Scenario: 行の左に試聴ボタン(44×44)と星(32×40、contentShape なし)が spacing 8 で並ぶ(275-299行)。星は絵の部分しか反応しにくく、親指で押すと隣の試聴が鳴るか、何も起きない。同じファイルの検索欄の消去ボタンも 32×32(253行)。Apple の目安は 44pt。
- Suggested fix: 298行を .frame(width: 44, height: 44).contentShape(Rectangle()) にする(行の幅を保つなら 275行の spacing を 8 から 4 に)。253行の消去ボタンも .frame(width: 44, height: 44) にする(検索欄は minHeight 40 なので高さが 44 になる)。

## 80. 「場面ごとの声の音量をそろえる」が素のテキストボタンで、押しにくく、言葉もほかと違う
- File: VM4Voice.swift:56  (severity medium, size small, area audio-tools)
- Scenario: クリップを選んで「音量」パネルを開く。ピル型の「全クリップに適用」と「リセット」の下に、スタイルなしの Button("場面ごとの声の音量をそろえる") が文字だけで並ぶ(58 行)。高さは文字 1 行分(約 20pt)で、すぐ下のフェードのスライダーと近く、押し間違えやすい。押すと ProgressView と素の「中止」ボタン(56 行)になるが、アプリのほかの場所はすべて「キャンセル」(AudioToolPanels.swift:41、ビート検出など)で、ここだけ「中止」。終わったあとの「調整前の音量に戻す」(60 行)も同じく小さい文字ボタン。さらにパネルを閉じると onDisappear(70 行)で測定が黙って止まり、何も伝えない。
- Suggested fix: 56-60 行の 3 つの Button を EditorPillButton(title:systemImage:action:) に替える(例: waveform / xmark / arrow.uturn.backward)。「中止」は String(localized: "キャンセル") にする。ProgressView の下に Text("このパネルを閉じると測定は止まります").font(.caption).foregroundStyle(.secondary) を 1 行足す。新しい文言は Localizable.xcstrings に 3 言語の訳を足す。

## 95. 「GIF を読み込む」がステッカーを開いた最初の画面(絵文字)に出ない
- File: TextPanels.swift:425  (severity medium, size small, area overlays)
- Scenario: 1) 「ステッカー」を開く。category の初期値は nil(397行)なので絵文字の一覧が出る。2) GIFImportMenu は `if let category` の中(425-427行)にしか無く、絵文字タブでは出ない。動くステッカーのカテゴリのチップを押して初めて現れる。3) 一方、GIF を普通の素材として入れたときのお知らせ(ContentView.swift:6483)は『「ステッカー」の「GIF を読み込む」から重ねてください』と案内する。言われたとおりステッカーを開いても、そのボタンが見当たらず行き止まりになる。4) 見つけても、ボタンは 13pt の文字 + 上下 7pt の余白(GIFImportMenu.swift:35-38)で高さ約 30pt しかなく、押しにくい。
- Suggested fix: TextPanels.swift 425-431行で、GIFImportMenu(...) を `if let category` の外(チップの横スクロールのすぐ下)へ出し、絵文字タブでも常に出す。GIFImportMenu.swift:39 の .background の後に .frame(minHeight: 44).contentShape(Rectangle()) を足す。

## 112. おまかせ編集のポイントの欄: 「ポイント」「pt」「料金」が混ざり、ボタン名が「ポイントを追加」(ほかは「ポイントを増やす」)
- File: AutoEditTalkViews.swift:216  (severity low, size small, area plans-points)
- Scenario: はじめて AI でおまかせ編集を作る人が確認の欄を読む。198 行「最大 20 ポイントを含みます」、200・202 行「料金がかかります」「追加の質問料金」、207・210 行「残高 120pt・上限まであと 80pt」と、同じものが 3 通りの言い方で出る。「料金」は円で請求されるように読める。足りないときに押す「ポイントを追加」は買う画面に見えるが、開くのは「アカウントとポイント」(毎日のボーナス・広告。見出しは「ポイントを増やす」)で、足りないときのエラー文(AccountService.swift:751)も「ポイントを増やしてください」。同じ行き先に 2 つの名前がある。
- Suggested fix: 216 行を「ポイントを増やす」に。198 行を「最大 \(askCost)pt を含みます。質問がなければ質問分は使いません。」、200 行を「…質問を飛ばしても、作成済みの質問のポイントは使います。」、202 行を「…追加のポイントは使いません。」、235 行を「ポイントを確認してAIで進む」に。AutoEditViews.swift:2181 は「設定の変更で使うポイントの上限が変わりました。表示されたポイントを確認して…」に。変えた文字列は Localizable.xcstrings の en / es / pt-BR も直す。

## 113. サインイン中に自分の OpenAI キーを保存しても使われず、ポイントが減り続ける
- File: TranscriptionSettingsView.swift:514  (severity high, size small, area settings)
- Scenario: サインイン済みで「ポイントで使う」になっている人が、設定 →「文字起こしとAI仕上げ」→「自分の OpenAI キー」を開き、キーを貼り付けて「保存」を押す。「保存しました / API キーをこの端末の Keychain に保存しました。」と出るので、これで自分のキーに切り替わったと思う。しかし saveKey() は settings.openAIKey を書くだけで AccountService.source は .points のまま(切り替えは別画面 AccountPointsView.swift:281 の「クラウド AI の使い方」だけ)。CloudAIGateway.credential (AccountService.swift:739) は usesPoints の間はセッショントークンを使うので、その後もポイントが引かれる。切り替えが必要だという案内はこの画面のどこにも無い。
- Suggested fix: saveKey() の成功時、account.isSignedIn && account.source == .points なら、アラート本文を「キーを保存しました。今は「ポイントで使う」設定です。自分のキーで使うには「アカウントとポイント」→「クラウド AI の使い方」で切り替えてください。」に変える。あわせて ownKeyRows の API キーの行の下に、usesPoints のとき「今はポイントで使っています」を footnote で 1 行出す。勝手に source を切り替えるのは、ポイント専用の機能(AI カット、Google の声)が使えなくなるので避ける。

## 114. 「前回の文字起こし結果を消す」が確認なしで即実行され、消すとポイントがもう一度かかることも書かれていない
- File: TranscriptionSettingsView.swift:182  (severity medium, size small, area settings)
- Scenario: 「文字起こしとAI仕上げ」の一番下にある赤い「前回の文字起こし結果を消す」をタップすると、確認なしで TranscriptCache.shared.removeAll() が走り、件数が 0 になるだけで終わる(取り消しも完了の表示も無い)。フッターは「同じクリップは前回の結果を使い、音声を送り直しません。」だけで、消すと次回は同じ動画でも音声を送り直し、クラウドAIならポイント(または OpenAI の料金)がもう一度かかることが分からない。同じ画面の Whisper モデル削除やキー削除には確認があるのに、ここだけ無い。
- Suggested fix: @State showsCacheDeleteConfirmation を足し、ボタンはそれを true にするだけにする。既存の showsDeleteConfirmation と同じ形の confirmationDialog を追加: 題「前回の文字起こし結果を消しますか?」、本文「次に同じ動画を文字起こしすると、やり直しになります。クラウドAIではポイント(自分のキーでは OpenAI の料金)がもう一度かかります。」、ボタン「消す」(destructive。ここで removeAll() と cachedTranscriptCount = 0)/「キャンセル」。

## 117. キーが正しくなくても「保存しました」と出て、使えるかどうかは文字起こしを始めるまで分からない
- File: TranscriptionSettingsView.swift:517  (severity medium, size small, area settings)
- Scenario: 「自分の OpenAI キー」で「貼り付け」を押すと、クリップボードの中身がそのまま入る(直前にコピーしたのが URL や別の文章でも同じ。SecureField なので中身は見えない)。「保存」を押すと、sk- で始まらなくても保存され、アラートの題は成功と同じ「保存しました」。本文に小さく「通常「sk-」で始まります。キーが正しいか確認してください」とあるだけ。保存後の表示は openAIKeyHint (AppSettings.swift:481) がいつも「sk-…」を頭に付けるので、間違った文字列でも「sk-…abcd」と正しいキーのように見える。間違いに気づくのは、あとで文字起こしが失敗したとき。
- Suggested fix: saveKey() で、trimmed が "sk-" で始まらないときは保存せず(settings.openAIKey を書かず、keyDraft と isEditingKey もそのまま)、showAlert(題「キーを確認してください」、本文「OpenAI の API キーは「sk-」で始まります。コピーし直して、もう一度貼り付けてください。」)にする。「貼り付け」(364 行) で UIPasteboard.general.string が nil か空のときは showAlert(題「貼り付けできません」、本文「コピーしたキーがありません。」)を出す。

## 132. Caption list: the pencil (edit) button is a small unlabeled icon
- File: SubtitleEditorView.swift:2489  (severity medium, size small, area accessibility)
- Scenario: First day: the user makes auto captions, opens the caption list and wants to fix one wrong word. Each row has a wide tap area that only jumps playback (line 2459) and, at the right edge, a bare `Image(systemName: "pencil.circle").font(.title3)` with no frame, no contentShape and no accessibilityLabel (lines 2486-2492). The tappable glyph is about 24pt, so a thumb often lands on the row instead and the video just seeks, which looks like 'tapping does not open editing'. VoiceOver users hear only the symbol's default name, not what it edits. The play/pause button in the same screen (line 701, 44x32, no label) has the same gap.
- Suggested fix: At line 2489-2490 add to the Image: `.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())`, and after `.buttonStyle(.borderless)` at 2492 add `.accessibilityLabel("この字幕を編集")`. At line 703 change `.frame(width: 44, height: 32)` to `.frame(width: 44, height: 44).contentShape(Rectangle())` and add `.accessibilityLabel(player.isPlaying ? "一時停止" : "再生")` on the button. Add the new strings to the en/es/pt-BR catalog.

## 140. 字幕を一覧で直すとき、小さいiPhoneではキーボードとプレビューに挟まれて入力欄がほとんど見えない
- File: SubtitleEditorView.swift:694  (severity high, size small, area layout-devices)
- Scenario: 自動字幕を作ったあと「字幕」画面の一覧で文をタップして直す(初日に必ず通る操作)。画面上部の previewHeader は高さ220pt固定(縦動画は max(220, 40%))+再生ボタン行で約260ptあり、キーボードが出ても縮まない(editorContent の VStack で Form の上に固定、580行目)。iPhone SE(高さ667pt)では シート約637 − ナビ約56 − プレビュー約260 − 日本語キーボード約260 = 一覧に残るのは約60pt。1件の行は時刻行+入力欄+操作行で100pt以上あるので、打っている文が1行見えるかどうかになる。さらに入力欄は axis: .vertical なので改行キーでは閉じず、focusedInlineField を nil にするボタンもキーボードの「完了」も無い(2414-2424行目)。閉じるには約60ptの帯をスクロールするしかない。
- Suggested fix: 694行目の高さを focusedInlineField != nil のとき小さくする(例: let editing = focusedInlineField != nil を先に値で取り、editing ? 110 : (portrait ? max(220, (length * 0.4).rounded()) : 220))。582行目の Form に .scrollDismissesKeyboard(.interactively) と .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完了") { focusedInlineField = nil } } } を足す。

## 141. できあがり画面で直しの希望を書いている間、キーボードのすぐ上に「これで編集へ」が出て押し間違えると文が消える
- File: AutoEditReportViews.swift:306  (severity medium, size small, area layout-devices)
- Scenario: おまかせ編集の後の「できあがり」画面で「ほかの直しを書く」(608行目)をタップして希望を打つ。下の大きな「これで編集へ」は safeAreaInset(edge: .bottom) なのでキーボードの真上に上がってくる(高さ約66pt)。送るボタンは入力欄の右の小さな矢印だけ。打ち終えて一番目立つ「これで編集へ」を押すと画面が閉じ、followUp は @State なので書いた文は送られずに消える。小さいiPhoneではこのバーの分だけ入力欄と説明文の見える範囲も狭くなる。
- Suggested fix: @FocusState private var followUpFocused: Bool を足し、608行目の TextField に .focused($followUpFocused) を付ける。304-317行目の「これで編集へ」ボタンを if !followUpFocused { ... } で囲み、入力中は出さない(restoredBar はそのまま)。

## 144. 初めて開いたホーム画面が、小さいiPhoneでは「素材なしで試す」などが画面の外になり、先頭が2回目以降の人向けのボタン
- File: FirstMovieChoices.swift:11  (severity low, size small, area layout-devices)
- Scenario: 初めてアプリを開く(プロジェクト0件)。上から ロボット(高さ170pt)→「どこから始めますか？」→「写真アプリの完成動画から読み取る」→「いつもの動画から作る(前の作品の…設定を使えます)」→「新しいプロジェクト」→「カメラで撮る/台本から作る」→「素材なしで試す(サンプル)」の順に並ぶ(FirstMovieChoices.swift 9-16行目)。iPhone SE(667pt)では大きいタイトルと下のバナー広告枠を引くと見えるのは約495pt で、「新しいプロジェクト」がぎりぎり入り、カメラ・台本・サンプルはスクロールしないと見えない(概算)。しかも最初に目に入る2つは、まだ作品が無い初日の人には使えない入口。写真を許可せずに試せるサンプルが一番下に隠れる。
- Suggested fix: FirstMovieChoices の VStack の並びを Text →newButton() → ReferenceCaptionButton → VideoPatternHomeButton に入れ替える(11-15行目)。ProjectLibraryView.swift 274行目の SampleProjectButton を 270-272行目の FirstMovieChoices の直後、273行目のカメラ/台本の行の前へ移す。どちらも並べ替えだけ。
