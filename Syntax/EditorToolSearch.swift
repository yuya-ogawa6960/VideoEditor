import SwiftUI

// =====================================================================
// 機能を探す(上部バーの 🔍)。
// 下のツールバーの項目(グループ・「その他」の中も含む)を一覧にし、名前と別名
// (CapCut の呼び方・ふだんの言葉・英語)で絞り込む。選ぶとその機能を実行するか、
// 写真を選ぶ機能などはツールバーをその場所まで開く。
// =====================================================================

struct EditorToolSearchEntry: Identifiable {
    let id: String
    let item: EditorToolItem
    /// 見つけた場所(「カラー補正 › HSL セカンダリ」の左側)
    let breadcrumb: String
    /// ツールバーでこの項目を表示するために開くグループ ID の並び
    let groupPath: [String]
    /// 何も選んでいないとき(全体の編集)の機能か
    let isRoot: Bool
    /// 実行する前に選択するクリップ(何も選んでいないときに出す、再生位置のクリップの機能)
    let selectsClipID: UUID?
}

enum EditorToolSearchIndex {
    /// ツールバーの項目を平らに並べる(グループは中身だけ、小見出しは除く。タップで開くメニューの項目も入れる)
    static func flatten(_ items: [EditorToolItem], isRoot: Bool, contextTitle: String,
                        selectsClipID: UUID? = nil) -> [EditorToolSearchEntry] {
        var result: [EditorToolSearchEntry] = []
        func walk(_ list: [EditorToolItem], path: [String], crumbs: [String]) {
            for item in list {
                switch item.kind {
                case .section:
                    continue
                case .group(let children):
                    walk(children, path: path + [item.id], crumbs: crumbs + [item.title])
                default:
                    let crumb = ([contextTitle] + crumbs).joined(separator: " › ")
                    let key = (isRoot ? "root/" : "ctx/") + (path + [item.id]).joined(separator: "/")
                    result.append(EditorToolSearchEntry(id: key, item: item, breadcrumb: crumb,
                                                        groupPath: path, isRoot: isRoot,
                                                        selectsClipID: selectsClipID))
                    guard item.menuOnTap else { continue }
                    // タップで開くメニューの項目も探せるようにする(「動画を選ぶ」は「追加」にも「オーバーレイ」にもあるので、場所に親の名前を入れる)
                    let menuCrumb = crumb + " › " + item.title
                    for menuEntry in item.menu {
                        let menuItem = EditorToolItem(menuEntry.title, systemImage: menuEntry.systemImage,
                                                      id: item.id + "/" + menuEntry.id,
                                                      enabled: item.isEnabled, disabledReason: item.disabledReason,
                                                      action: menuEntry.action)
                        result.append(EditorToolSearchEntry(id: key + "/" + menuEntry.id, item: menuItem, breadcrumb: menuCrumb,
                                                            groupPath: path, isRoot: isRoot,
                                                            selectsClipID: selectsClipID))
                    }
                }
            }
        }
        walk(items, path: [], crumbs: [])
        return result
    }

    /// 別名(CapCut の呼び方・ふだんの言葉・英語)。キーはツールバーの表示名
    static let synonyms: [String: [String]] = [
        // 旧名(スプリット・リップル削除・ボリューム など)は別名に残し、前の言葉で探しても見つかるようにする
        String(localized: "分割"): [String(localized: "スプリット"), String(localized: "カット"), String(localized: "切る"), String(localized: "レーザー"), String(localized: "編集点"), "split", "cut"],
        String(localized: "削除"): [String(localized: "リップル削除"), String(localized: "消す"), String(localized: "詰める"), "delete"],
        String(localized: "トランジション"): [String(localized: "ビデオトランジション"), String(localized: "ディゾルブ"), String(localized: "クロスディゾルブ"), String(localized: "暗転"), String(localized: "切り替え"), String(localized: "つなぎ"), "transition", "dissolve"],
        String(localized: "速度"): [String(localized: "速度・デュレーション"), String(localized: "スピード"), String(localized: "早送り"), String(localized: "スロー"), String(localized: "倍速"), String(localized: "長さ"), "speed"],
        String(localized: "タイムリマップ"): [String(localized: "速度カーブ"), String(localized: "なめらか変速"), String(localized: "スピードランプ"), "curve"],
        String(localized: "音量"): [String(localized: "ボリューム"), String(localized: "音の大きさ"), String(localized: "ミュート"), "volume",
                                   String(localized: "フェードイン"), String(localized: "フェードアウト"), String(localized: "音をなめらかに"), "fade"],
        String(localized: "分割を戻す"): [String(localized: "つなぎ直す"), String(localized: "結合"), String(localized: "つなげる"), String(localized: "分割"), "rejoin", "merge", "join"],
        String(localized: "音声効果"): [String(localized: "オーディオエフェクト"), String(localized: "雑音"), String(localized: "ノイズ"), String(localized: "イコライザー"), "EQ", String(localized: "ピッチ"), String(localized: "声"), "audio"],
        String(localized: "カラープリセット"): [String(localized: "フィルタ"), String(localized: "フィルター"), String(localized: "色味"), String(localized: "ルック"), "filter",
                                       String(localized: "映画風"), String(localized: "エモい"), String(localized: "透明感"), String(localized: "夕陽"), String(localized: "白黒")],
        String(localized: "カラー補正"): ["Lumetri", String(localized: "色調整"), String(localized: "色"), String(localized: "明るさ"), String(localized: "コントラスト"), String(localized: "彩度"), String(localized: "カラー"), "color"],
        String(localized: "HSL セカンダリ"): ["HSL", String(localized: "色ごと"), String(localized: "特定の色")],
        "LUT": ["cube", String(localized: "カラーLUT"), String(localized: "色の設定ファイル")],
        String(localized: "カラースコープ"): [String(localized: "スコープ"), String(localized: "波形"), String(localized: "ヒストグラム")],
        String(localized: "カラーマッチ"): [String(localized: "色合わせ"), String(localized: "色をそろえる")],
        String(localized: "自動補正"): [String(localized: "オート"), String(localized: "自動"), "auto"],
        String(localized: "描画モード"): [String(localized: "ブレンド"), String(localized: "乗算"), String(localized: "スクリーン"), "blend"],
        String(localized: "フレーム保持"): [String(localized: "フリーズ"), String(localized: "静止画"), String(localized: "止める"), "freeze"],
        String(localized: "スタビライザー"): ["warp", String(localized: "手ぶれ補正"), String(localized: "ブレ"), String(localized: "安定"), "stabilize"],
        String(localized: "位置・クロップ"): [String(localized: "モーション・クロップ"), String(localized: "切り抜き"), String(localized: "回転"), String(localized: "トリミング"), String(localized: "クロップ"), String(localized: "反転"), "crop", "rotate", "flip"],
        String(localized: "置き換え"): [String(localized: "フッテージを置き換え"), String(localized: "差し替え"), "replace"],
        String(localized: "字幕"): [String(localized: "キャプション"), String(localized: "テロップ"), "subtitle", "caption"],
        String(localized: "自動字幕"): [String(localized: "キャプションを作成"), String(localized: "文字起こし"), String(localized: "字幕"), "Whisper", "AI"],
        String(localized: "字幕一覧"): [String(localized: "キャプションを一覧で直す"), String(localized: "一覧で直す"), String(localized: "字幕を直す"), String(localized: "まとめて直す"), String(localized: "字幕の抜けを探す"), "caption list"],
        String(localized: "文字起こし編集"): [String(localized: "文字起こしで編集"), String(localized: "文字で切る"), String(localized: "テキスト編集"), String(localized: "言い間違いを消す"), String(localized: "文字起こし"),
                                          String(localized: "文字ベース編集"), String(localized: "言いよどみ"), "Descript", "transcript", "text based editing"],
        String(localized: "字幕デザイン"): [String(localized: "キャプションのデザイン"), String(localized: "キャプションのスタイル"), String(localized: "字幕のスタイル"), String(localized: "字幕の見た目"), String(localized: "フォント"),
                                        String(localized: "カラオケ"), String(localized: "テンプレート"), String(localized: "文字の色"), String(localized: "文字サイズ"),
                                        String(localized: "ぷっくり"), String(localized: "泡の音"), String(localized: "ぽこぽこ")],
        String(localized: "ナレーション"): [String(localized: "ボイスオーバー録音"), String(localized: "ボイスオーバー"), String(localized: "録音"), String(localized: "声を入れる"), String(localized: "アフレコ")],
        String(localized: "AI読み上げ"): [String(localized: "読み上げ"), String(localized: "音声合成"), "TTS"],
        String(localized: "効果音"): ["SE", "SFX", "sound effect", String(localized: "サウンドエフェクト"), String(localized: "効果"),
                                   String(localized: "泡"), String(localized: "泡の音"), String(localized: "ぽこぽこ"), String(localized: "ぷくぷく"), "bubble"],
        String(localized: "音声抽出"): [String(localized: "音を取り出す"), String(localized: "動画から音"), "extract"],
        String(localized: "音量そろえ"): [String(localized: "ラウドネスを自動一致"), String(localized: "ラウドネス"), String(localized: "音量を合わせる"), String(localized: "聞きやすくする"), String(localized: "ノーマライズ"), "loudness"],
        String(localized: "無音カット"): [String(localized: "無音部分を削除"), String(localized: "無音"), String(localized: "間を詰める"), String(localized: "ジェットカット"), "silence"],
        String(localized: "BGM・音量"): ["BGM", String(localized: "音楽"), String(localized: "曲"), String(localized: "ミュージック"), "music",
                                       String(localized: "元の音声の音量"), String(localized: "泡の音"), String(localized: "ぽこぽこ"),
                                       String(localized: "ぷくぷく")],
        String(localized: "BGMを置き換え"): [String(localized: "曲を変更"), String(localized: "曲を変える"), String(localized: "音楽を変える"), "replace music"],
        String(localized: "オーバーレイ"): [String(localized: "重ねる"), String(localized: "ワイプ"), String(localized: "Bロール"), String(localized: "ピクチャインピクチャ"), "PiP", "overlay"],
        String(localized: "ステッカー"): [String(localized: "絵文字"), String(localized: "スタンプ"), String(localized: "矢印"), String(localized: "吹き出し"),
                                       String(localized: "キラキラ"), String(localized: "動くステッカー"), "sticker",
                                       "GIF", String(localized: "ジフ"), String(localized: "動く画像")],
        String(localized: "モザイク"): [String(localized: "ぼかし"), String(localized: "顔を隠す"), "mosaic", "blur"],
        String(localized: "音をきれいに"): [String(localized: "スピーチを強調"), String(localized: "雑音"), String(localized: "ノイズ"), String(localized: "声"),
                                       String(localized: "音声分離"), String(localized: "生演奏"), "ライブ", String(localized: "風の音"),
                                       "AI", "noise", "denoise", "wind"],
        String(localized: "カラー"): [String(localized: "色"), String(localized: "フィルタ"), "color"],
        String(localized: "モーション"): [String(localized: "動き"), String(localized: "位置"), String(localized: "回転"), "motion"],
        String(localized: "エフェクト"): [String(localized: "効果"), "effect"],
        String(localized: "映像エフェクト"): [String(localized: "エフェクト"), String(localized: "効果"), String(localized: "揺れ"), "VHS", String(localized: "グリッチ"),
                                         String(localized: "キラキラ"), String(localized: "光漏れ"), String(localized: "ストロボ"), String(localized: "分割画面"), "effect", "glitch", "shake"],
        String(localized: "オーディオ"): [String(localized: "音"), String(localized: "音楽"), "audio"],
        String(localized: "背景を消す"): [String(localized: "背景除去"), String(localized: "切り抜き"), String(localized: "人物切り抜き"), String(localized: "背景透過"), "remove background", "cutout"],
        String(localized: "クロマキー"): [String(localized: "グリーンバック"), String(localized: "ブルーバック"), String(localized: "合成"), "chroma key", "green screen"],
        String(localized: "被写体フラッシュ"): [String(localized: "光らせる"), String(localized: "人物を光らせる"), String(localized: "グロー"), "glow", "flash"],
        String(localized: "顔モザイク"): [String(localized: "顔に自動モザイク"), String(localized: "顔"), String(localized: "モザイク"), String(localized: "顔を隠す"), String(localized: "自動")],
        String(localized: "テキスト"): [String(localized: "文字"), String(localized: "タイトル"), "text"],
        String(localized: "名前テロップ"): [String(localized: "ローワーサード"), String(localized: "名前"), String(localized: "肩書き")],
        String(localized: "章タイトル"): [String(localized: "チャプター"), String(localized: "見出し"), String(localized: "タイトルカード")],
        String(localized: "トラッキング"): [String(localized: "追従"), String(localized: "追いかける"), String(localized: "動きに合わせる"), "tracking"],
        String(localized: "キーフレーム"): [String(localized: "動きをつける"), String(localized: "アニメーション"), "keyframe"],
        String(localized: "アニメーション"): [String(localized: "登場"), String(localized: "出てくる動き"), String(localized: "イン"), String(localized: "アウト")],
        String(localized: "マスク"): [String(localized: "切り抜き"), String(localized: "形"), "mask"],
        String(localized: "オートリフレーム"): [String(localized: "中央に"), String(localized: "縦動画"), String(localized: "人物を中央"), "reframe"],
        String(localized: "画質補正"): [String(localized: "画質アップ"), String(localized: "きれいにする"), String(localized: "美肌"), String(localized: "ノイズ除去")],
        String(localized: "3Dズーム"): [String(localized: "立体"), String(localized: "パララックス"), String(localized: "奥行き")],
        String(localized: "ズーム・パン"): ["Ken Burns", String(localized: "ケン・バーンズ"), String(localized: "ゆっくりズーム"), String(localized: "パン"), String(localized: "ズーム")],
        String(localized: "比率"): [String(localized: "縦横"), "9:16", "16:9", String(localized: "正方形"), String(localized: "アスペクト")],
        String(localized: "表示ガイド"): [String(localized: "セーフゾーン"), String(localized: "ボタンに隠れる"), String(localized: "隠れる"), String(localized: "SNS"),
                                       "TikTok", "Reels", "Shorts", "safe zone", "guide"],
        String(localized: "全体の仕上げ"): [String(localized: "ドキュメンタリー"), String(localized: "シネマ"), String(localized: "黒帯"), String(localized: "フィルム"), String(localized: "粒子")],
        String(localized: "マーカー"): [String(localized: "目印"), String(localized: "印"), "marker"],
        String(localized: "ロゴ・透かし"): [String(localized: "ウォーターマーク"), String(localized: "ロゴ"), String(localized: "透かし")],
        String(localized: "サムネ"): [String(localized: "表紙"), String(localized: "サムネイル"), String(localized: "カバー"), "thumbnail"],
        String(localized: "パーツ"): [String(localized: "お決まりパーツ"), String(localized: "フォーマット"), String(localized: "テンプレート"), String(localized: "オープニング")],
        String(localized: "字幕を翻訳"): [String(localized: "キャプションを翻訳"), String(localized: "翻訳"), String(localized: "英語"), "translate"],
        String(localized: "終了画面"): [String(localized: "エンドスクリーンの余白"), String(localized: "エンドスクリーン"), String(localized: "余白"), String(localized: "次の動画"), "end screen"],
        String(localized: "吹き替え"): [String(localized: "翻訳音声"), String(localized: "ダビング"), String(localized: "吹替"), "dubbing", "dub"],
        String(localized: "前回と比較"): [String(localized: "比較"), String(localized: "ビフォーアフター")],
        String(localized: "カメラで撮る"): [String(localized: "カメラ"), String(localized: "撮影"), String(localized: "録画"), String(localized: "テレプロンプター"),
                                         String(localized: "台本を見ながら撮る"), "camera", "record"],
        String(localized: "手書き"): [String(localized: "描く"), String(localized: "ペン"), String(localized: "落書き")],
        String(localized: "複製"): [String(localized: "コピー"), "duplicate"],
        String(localized: "カラーをコピー"): [String(localized: "調整をコピー"), String(localized: "同じ見た目にする"), String(localized: "色味をコピー"), String(localized: "フィルタをコピー"), String(localized: "調整を写す"), "copy look", "copy color"],
        String(localized: "カラーを貼り付け"): [String(localized: "調整を貼り付け"), String(localized: "調整をペースト"), String(localized: "色味を貼り付け"), String(localized: "同じ調整"), "paste look", "paste color"],
        String(localized: "全体に適用"): [String(localized: "調整を全クリップに適用"), String(localized: "全クリップに適用"), String(localized: "まとめて適用"), String(localized: "一括適用"), String(localized: "全部に同じ色味"), "apply to all"],
        String(localized: "文字・スタイル"): [String(localized: "スタイルをコピー"), String(localized: "スタイルを貼り付け"), String(localized: "マイスタイル"), String(localized: "保存したスタイル"), String(localized: "テキストのスタイル"), String(localized: "すべてのテキストに適用"), "text style"],
        String(localized: "元の長さに戻す"): [String(localized: "トリミング"), String(localized: "トリミングを解除"), String(localized: "元の長さ"), String(localized: "リセット"), "reset"],
        String(localized: "書き出し"): [String(localized: "保存"), String(localized: "エクスポート"), String(localized: "共有"), String(localized: "投稿"), String(localized: "カメラロール"),
                                     String(localized: "完成"), "export", "save", "share"],
        String(localized: "ファイル"): [String(localized: "ファイルから追加"), String(localized: "Google ドライブ"), "iCloud Drive", String(localized: "追加"), "files",
                                      String(localized: "音声"), String(localized: "音声ファイル"), "WAV", "MP3", "M4A"],
        String(localized: "方眼紙の背景"): [String(localized: "方眼紙"), String(localized: "グリッド"), "grid"],
        String(localized: "逆再生"): [String(localized: "リバース"), String(localized: "巻き戻し"), "reverse"],
        String(localized: "マルチカメラ"): [String(localized: "複数カメラ"), String(localized: "カメラ切り替え"), "multicam"],
        String(localized: "複数選択"): [String(localized: "まとめて"), String(localized: "一括"), String(localized: "選択")],
        String(localized: "ビート合わせ"): [String(localized: "ビートに合わせる"), String(localized: "ビート"), String(localized: "リズム"), String(localized: "音楽に合わせる")],
        String(localized: "J/Lカット"): [String(localized: "音のずらし"), String(localized: "音を先行"), String(localized: "Jカット"), String(localized: "Lカット")],
        String(localized: "おまかせ編集"): [String(localized: "自動編集"), String(localized: "AI編集")],
        String(localized: "編集チェック"): [String(localized: "中だるみ・編集チェック"), String(localized: "中だるみ"), String(localized: "チェック"), String(localized: "テンポ"), String(localized: "離脱"), "YouTube", String(localized: "アドバイス"), String(localized: "診断")],
        String(localized: "追加"): [String(localized: "動画・写真を追加"), String(localized: "動画"), String(localized: "写真"), String(localized: "素材"), String(localized: "読み込み"), String(localized: "インポート"), "add", "import"],
    ]

    static func matches(_ entry: EditorToolSearchEntry, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        let title = entry.item.title
        if title.localizedCaseInsensitiveContains(q) { return true }
        if entry.breadcrumb.localizedCaseInsensitiveContains(q) { return true }
        let alias = entry.item.id == "clip-ai-autoedit" ? String(localized: "おまかせ編集") : entry.item.id
        let words = synonyms[title] ?? synonyms[alias] ?? []
        for word in words where word.localizedCaseInsensitiveContains(q) || q.localizedCaseInsensitiveContains(word) {
            return true
        }
        return false
    }
}

struct EditorToolSearchSheet: View {
    let contextEntries: [EditorToolSearchEntry]
    let contextTitle: String
    let rootEntries: [EditorToolSearchEntry]
    /// 2 つ目の区切りの見出し(ふだんは「全体の編集」。何も選んでいないときは再生位置のクリップの機能を出す)
    var rootTitle: String = String(localized: "全体の編集")
    let onPick: (EditorToolSearchEntry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    /// 結果から選んだ(閉じたときに「見つからなかった」として数えない)
    @State private var didPick = false

    var body: some View {
        NavigationStack {
            VMList {
                let context = contextEntries.filter { EditorToolSearchIndex.matches($0, query: query) }
                let root = rootEntries.filter { EditorToolSearchIndex.matches($0, query: query) }
                if context.isEmpty && root.isEmpty {
                    Text("見つかりませんでした。別の言葉で探してみてください。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if !context.isEmpty {
                    Section(contextTitle) {
                        ForEach(context) { entry in
                            row(entry)
                        }
                    }
                }
                if !root.isEmpty {
                    Section(rootTitle) {
                        ForEach(root) { entry in
                            row(entry)
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: String(localized: "機能の名前・やりたいこと"))
            .navigationTitle("機能を探す")
            .navigationBarTitleDisplayMode(.inline)
            // 使い勝手の計測: 探したのに見つからなかった(検索語そのものは送らず、長さだけ)
            .onDisappear {
                let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !didPick, !trimmed.isEmpty else { return }
                let found = contextEntries.contains { EditorToolSearchIndex.matches($0, query: query) }
                    || rootEntries.contains { EditorToolSearchIndex.matches($0, query: query) }
                Analytics.shared.track(found ? "search_abandon" : "search_no_result",
                                       ["length": Analytics.countBucket(trimmed.count)])
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
        .vmScheme()
    }

    private func row(_ entry: EditorToolSearchEntry) -> some View {
        Button {
            didPick = true
            Analytics.shared.track("search_pick", ["tool": entry.item.id, "icon": entry.item.systemImage])
            onPick(entry)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: entry.item.systemImage.isEmpty ? "square" : entry.item.systemImage)
                    .frame(width: 28)
                    .foregroundStyle(entry.item.isDestructive ? Color.red : VM.Palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.item.title)
                        .foregroundStyle(entry.item.isEnabled ? Color.primary : Color.secondary)
                    Text(entry.breadcrumb)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
