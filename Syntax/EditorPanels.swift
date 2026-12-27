import SwiftUI
import UIKit
import Combine
import Observation

// =====================================================================
// CapCut 風の小さな下部パネル(ツールバーの位置に差し替えて表示する)
// =====================================================================

/// 下部パネルの種類
enum EditorPanel: Hashable {
    case speed(UUID)
    case volume(UUID)
    case filter(UUID)
    case textEdit(UUID)
    case subtitleStyle(UUID)
    case aspect
    case bgmVolume
    /// ドキュメンタリー風の全体演出
    case documentary
    /// 章タイトル 1 件の編集(+一覧)
    case titleCard(UUID)
    /// テロップ 1 件の編集(+一覧)
    case lowerThird(UUID)
    /// クリップの J カット / L カット(音声の先出し・後残し)
    case jlCut(UUID)
    /// クリップの色調整(露出・色温度など)
    case colorAdjust(UUID)
    /// オーバーレイの配置(プリセット・位置・サイズ・不透明度・フェード)
    case overlayPlacement(UUID)
    /// オーバーレイのケン・バーンズ(ゆっくりしたズーム / パン)
    case overlayKenBurns(UUID)
    /// オーバーレイ(動画)の音量
    case overlayVolume(UUID)
    /// オーバーレイ(動画)の速度
    case overlaySpeed(UUID)
    /// オーバーレイのフィルタ
    case overlayFilter(UUID)
    /// ナレーション 1 件の音量
    case narrationVolume(UUID)
    /// ナレーションの録音(ルートツールバーから開く)
    case narrationRecord

    // ---- 第3弾: クリップ ----
    /// スリップ(長さはそのままで、元の動画のどこを使うかをずらす)
    case slip(UUID)
    /// クリップの終わりから次のクリップへのトランジション
    case transition(UUID)
    /// クリップのイン・アウト アニメーション
    case clipAnimation(UUID)
    /// 切り抜き / 回転 / 反転 / ズーム
    case geometry(UUID)
    /// 速度カーブ
    case speedCurve(UUID)
    /// 音声効果(EQ・ピッチ・ボイス)
    case audioEffects(UUID)
    /// 音をきれいに(残したい音を選ぶ)
    case soundClean(UUID)
    /// ビート検出
    case beatDetect(UUID)
    /// HSL(色相帯ごとの調整)
    case hsl(UUID)
    /// LUT(.cube)
    case lut(UUID)
    /// 色合わせ(別クリップを基準に色を寄せる)
    case colorMatch(UUID)

    // ---- 第3弾: テキスト・ステッカー ----
    /// テキストレイヤー 1 件の文字・スタイル
    case textStyle(UUID)
    /// テキストレイヤーのアニメーション
    case textAnimation(UUID)
    /// テキストレイヤーの配置(位置・大きさ・回転)
    case textPlacement(UUID)
    /// テキストレイヤーのキーフレーム
    case textKeyframes(UUID)
    /// 絵文字ステッカーの選択(ルート)
    case sticker
    /// カラーの画面(単色の静止画クリップ)を差し込む
    case colorScreen

    // ---- 第3弾: オーバーレイ ----
    case overlayKeyframes(UUID)
    case overlayBlend(UUID)
    case overlayTransition(UUID)
    case overlayOpacity(UUID)

    // ---- 第3弾: ナレーション ----
    case narrationEffects(UUID)
    /// 追加した音・分けた音をきれいに
    case narrationClean(UUID)

    // ---- 第3弾: 手書き ----
    /// 新しい手書きを描いている最中(プレビューにキャンバスを重ねる)
    case drawingCanvas
    case drawingStyle(UUID)
    case drawingTiming(UUID)

    // ---- 第3弾: マーカー ----
    case markerName(UUID)
    case markerKind(UUID)

    // ---- 第3弾: 字幕テンプレート ----
    case captionTemplate

    // ---- 第3弾: ルート ----
    case watermark
    case formatKit
    case textToSpeech

    // ---- 第4弾: クリップ ----
    /// マスク(形・大きさ・ぼかし。中心はプレビュー上でドラッグ)
    case mask(UUID)
    /// 自動リフレーム(人物追尾の解析と設定)
    case autoReframe(UUID)
    /// 手ぶれ補正(解析と強さ)
    case stabilize(UUID)
    /// 画質(ノイズ除去・美肌・簡易高画質化)
    case enhance(UUID)
    /// 静止画クリップの 3D ズーム(奥行き視差)
    case parallax(UUID)
    /// 人物・被写体だけパッと光らせる
    case subjectFlash(UUID)
    /// レタッチ(小顔・目・メイク・体型)
    case retouch(UUID)
    /// メインクリップのキーフレーム(位置・大きさ・回転・不透明度。ClipKeyframePanel.swift)
    case clipKeyframes(UUID)

    // ---- 第4弾: オーバーレイ ----
    case overlayMask(UUID)
    case overlayParallax(UUID)
    /// 背景を消す / クロマキー(BackgroundRemovalPanel.swift)。クリップ用とオーバーレイ用
    case backgroundRemoval(UUID)
    case overlayBackgroundRemoval(UUID)

    // ---- 第4弾: トラッキング(プレビューで対象を囲む → キーフレーム) ----
    case textTracking(UUID)
    case overlayTracking(UUID)

    /// モザイク / ぼかしの種類・形・強さ・大きさ
    case mosaic(UUID)

    /// 中だるみチェックの結果
    case pacing

    // ---- 第4弾: ルート ----
    /// おまかせ編集のテンプレート一覧
    case autoEditTemplates
    /// 吹き替え(キャプションを訳して声にする。DubbingPanel.swift)
    case dubbing
    /// 内蔵の効果音(SoundEffectPanel.swift)
    case soundEffects
    /// 映像エフェクトを選んで追加する(ルート。VideoEffectPanel.swift)
    case videoEffectAdd
    /// 選んだ映像エフェクトの種類・強さ
    case videoEffect(UUID)

    var title: String {
        switch self {
        case .speed: return String(localized: "速度")
        case .volume: return String(localized: "音量")
        case .filter: return String(localized: "カラープリセット")
        case .textEdit: return String(localized: "文字を直す")
        case .subtitleStyle: return String(localized: "この字幕のデザイン")
        case .aspect: return String(localized: "比率")
        case .bgmVolume: return String(localized: "BGM の音量")
        case .documentary: return String(localized: "全体の仕上げ")
        case .titleCard: return String(localized: "章タイトル")
        case .lowerThird: return String(localized: "名前テロップ")
        case .jlCut: return String(localized: "J/Lカット")
        case .colorAdjust: return String(localized: "カラー補正")
        case .overlayPlacement: return String(localized: "位置・サイズ")
        case .overlayKenBurns: return String(localized: "ズーム・パン")
        case .overlayVolume: return String(localized: "音量")
        case .overlaySpeed: return String(localized: "速度")
        case .overlayFilter: return String(localized: "カラープリセット")
        case .narrationVolume: return String(localized: "音量")
        case .narrationRecord: return String(localized: "ナレーション")
        case .slip: return String(localized: "スリップ")
        case .transition: return String(localized: "トランジション")
        case .clipAnimation: return String(localized: "アニメーション")
        case .geometry: return String(localized: "位置・クロップ")
        case .speedCurve: return String(localized: "タイムリマップ")
        case .audioEffects: return String(localized: "音声効果")
        case .soundClean, .narrationClean: return String(localized: "音をきれいに")
        case .beatDetect: return String(localized: "ビート合わせ")
        case .hsl: return String(localized: "HSL セカンダリ")
        case .lut: return String(localized: "LUT")
        case .colorMatch: return String(localized: "カラーマッチ")
        case .textStyle: return String(localized: "文字・スタイル")
        case .textAnimation: return String(localized: "アニメーション")
        case .textPlacement: return String(localized: "位置・サイズ")
        case .textKeyframes: return String(localized: "キーフレーム")
        case .sticker: return String(localized: "ステッカー")
        case .colorScreen: return String(localized: "カラーの画面")
        case .overlayKeyframes: return String(localized: "キーフレーム")
        case .overlayBlend: return String(localized: "描画モード")
        case .overlayTransition: return String(localized: "トランジション")
        case .overlayOpacity: return String(localized: "不透明度")
        case .narrationEffects: return String(localized: "音声効果")
        case .drawingCanvas: return String(localized: "手書き")
        case .drawingStyle: return String(localized: "色・太さ")
        case .drawingTiming: return String(localized: "表示する時間")
        case .markerName: return String(localized: "マーカーの名前")
        case .markerKind: return String(localized: "色・種類")
        case .captionTemplate: return String(localized: "字幕全体のデザイン")
        case .watermark: return String(localized: "ロゴ・透かし")
        case .formatKit: return String(localized: "パーツ")
        case .textToSpeech: return String(localized: "AI読み上げ")
        case .mask, .overlayMask: return String(localized: "マスク")
        case .autoReframe: return String(localized: "オートリフレーム")
        case .stabilize: return String(localized: "スタビライザー")
        case .enhance: return String(localized: "画質補正")
        case .parallax, .overlayParallax: return String(localized: "3Dズーム")
        case .backgroundRemoval, .overlayBackgroundRemoval: return String(localized: "背景を消す")
        case .subjectFlash: return String(localized: "被写体フラッシュ")
        case .retouch: return String(localized: "レタッチ")
        case .clipKeyframes: return String(localized: "キーフレーム")
        case .textTracking, .overlayTracking: return String(localized: "トラッキング")
        case .mosaic: return String(localized: "モザイク")
        case .pacing: return String(localized: "編集チェック")
        case .autoEditTemplates: return String(localized: "おまかせテンプレ")
        case .dubbing: return String(localized: "吹き替え")
        case .soundEffects: return String(localized: "効果音")
        case .videoEffectAdd, .videoEffect: return String(localized: "映像エフェクト")
        }
    }

    /// パネルが編集する対象(タイトルに「速度 – クリップ2」のように出す)。全体設定のパネルは nil
    var targetSelection: EditorSelection? {
        switch self {
        case .speed(let id), .volume(let id), .filter(let id), .jlCut(let id), .colorAdjust(let id),
             .slip(let id), .transition(let id), .clipAnimation(let id), .geometry(let id), .speedCurve(let id),
             .audioEffects(let id), .soundClean(let id), .beatDetect(let id), .hsl(let id), .lut(let id), .colorMatch(let id),
             .mask(let id), .autoReframe(let id), .stabilize(let id), .enhance(let id), .parallax(let id), .subjectFlash(let id),
             .retouch(let id):
            return .clip(id)
        case .backgroundRemoval(let id):
            return .clip(id)
        case .clipKeyframes(let id):
            return .clip(id)
        case .overlayBackgroundRemoval(let id):
            return .overlay(id)
        case .textEdit(let id), .subtitleStyle(let id):
        return .subtitle(id)
        case .overlayPlacement(let id), .overlayKenBurns(let id), .overlayVolume(let id),
             .overlaySpeed(let id), .overlayFilter(let id), .overlayKeyframes(let id), .overlayBlend(let id), .overlayTransition(let id), .overlayOpacity(let id),
             .overlayMask(let id), .overlayParallax(let id), .overlayTracking(let id):
            return .overlay(id)
        case .narrationVolume(let id), .narrationEffects(let id), .narrationClean(let id):
            return .narration(id)
        case .textStyle(let id), .textAnimation(let id), .textPlacement(let id), .textKeyframes(let id),
             .textTracking(let id), .mosaic(let id):
            return .text(id)
        case .drawingStyle(let id), .drawingTiming(let id):
            return .drawing(id)
        case .markerName(let id), .markerKind(let id):
            return .marker(id)
        case .bgmVolume:
            return .bgm
        case .videoEffect(let id):
            return .videoEffect(id)
        case .videoEffectAdd:
            return nil
        case .captionTemplate, .aspect, .documentary, .titleCard, .lowerThird,
             .narrationRecord, .sticker, .colorScreen, .drawingCanvas, .watermark, .formatKit, .textToSpeech,
             .autoEditTemplates, .pacing, .dubbing, .soundEffects:
            return nil
        }
    }

    /// ✕「キャンセル」(開いたときの状態に戻す)を出すか。
    /// 選ぶとすぐ追加される・録音するなど、入口として使うパネルでは出さない
    var supportsCancel: Bool {
        switch self {
        case .sticker, .colorScreen, .narrationRecord, .textToSpeech, .autoEditTemplates, .formatKit, .pacing, .dubbing, .soundEffects:
            return false
        case .backgroundRemoval, .overlayBackgroundRemoval:
            return true
        case .clipKeyframes:
            return true
        case .videoEffectAdd:
            return false
        case .videoEffect:
            return true
        case .speed, .volume, .filter, .textEdit, .subtitleStyle, .aspect, .bgmVolume, .documentary,
             .titleCard, .lowerThird, .jlCut, .colorAdjust, .overlayPlacement, .overlayKenBurns,
             .overlayVolume, .overlaySpeed, .overlayFilter, .narrationVolume, .transition, .clipAnimation,
             .geometry, .speedCurve, .audioEffects, .soundClean, .beatDetect, .hsl, .lut, .colorMatch, .textStyle,
             .textAnimation, .textPlacement, .textKeyframes, .overlayKeyframes, .overlayBlend, .overlayTransition, .overlayOpacity,
             .narrationEffects, .narrationClean, .drawingCanvas, .drawingStyle, .drawingTiming, .markerName, .markerKind,
             .captionTemplate, .watermark, .mask, .autoReframe, .stabilize, .enhance, .parallax, .subjectFlash, .retouch,
             .overlayMask, .overlayParallax, .textTracking, .overlayTracking, .mosaic, .slip:
            return true
        }
    }

    var height: CGFloat {
        switch self {
        case .filter, .overlayFilter: return 300
        case .documentary, .titleCard, .lowerThird: return 300
        case .colorAdjust, .overlayPlacement: return 320
        case .overlayKenBurns, .narrationRecord: return 280
        case .jlCut: return 250
        case .textStyle, .formatKit, .autoEditTemplates, .dubbing, .soundEffects: return 360
        case .mask, .overlayMask: return 340
        case .backgroundRemoval, .overlayBackgroundRemoval: return 360
        case .clipKeyframes: return 360
        case .videoEffectAdd, .videoEffect: return 340
        case .slip: return 350
        case .mosaic: return 300
        case .pacing: return 340
        case .overlayOpacity: return 170
        // キャプションのデザイン(テンプレート・色・サイズ・位置・フォントを 1 つにまとめた)
        case .subtitleStyle, .captionTemplate: return 360
        case .geometry, .speedCurve, .audioEffects, .hsl, .textPlacement, .textKeyframes,
             .overlayKeyframes, .watermark, .textToSpeech, .sticker,
             .autoReframe, .enhance, .subjectFlash, .retouch: return 320
        case .colorScreen: return 260
        case .transition, .overlayTransition, .clipAnimation, .beatDetect, .lut, .colorMatch, .textAnimation,
             .narrationEffects, .drawingStyle, .drawingCanvas,
             .stabilize, .parallax, .overlayParallax, .textTracking, .overlayTracking: return 280
        // 比率: 比率のタイル + 収め方の見本(高さ約 102)が切れずに見える高さ
        case .aspect: return 280
        // ボリューム(クリップ・ナレーション)はフェードイン・フェードアウトのスライダーぶん高い
        case .volume, .narrationVolume, .soundClean, .narrationClean: return 330
        case .speed, .textEdit, .bgmVolume, .overlayVolume,
             .overlaySpeed, .overlayBlend, .drawingTiming, .markerName, .markerKind:
            return 220
        }
    }

    /// 選択状態が変わったときにこのパネルを開いたままにしてよいか
    func isCompatible(with selection: EditorSelection?) -> Bool {
        switch self {
        case .speed(let id), .volume(let id), .filter(let id), .jlCut(let id), .colorAdjust(let id),
             .slip(let id), .transition(let id), .clipAnimation(let id), .geometry(let id), .speedCurve(let id),
             .audioEffects(let id), .soundClean(let id), .beatDetect(let id), .hsl(let id), .lut(let id), .colorMatch(let id),
             .mask(let id), .autoReframe(let id), .stabilize(let id), .enhance(let id), .parallax(let id), .subjectFlash(let id),
             .retouch(let id):
            return selection == .clip(id)
        case .backgroundRemoval(let id):
            return selection == .clip(id)
        case .clipKeyframes(let id):
            return selection == .clip(id)
        case .overlayBackgroundRemoval(let id):
            return selection == .overlay(id)
        case .textEdit(let id), .subtitleStyle(let id):
        return selection == .subtitle(id)
        case .captionTemplate:
        return selection?.subtitleID != nil
        case .aspect:
            return true
        case .bgmVolume:
            return selection == .bgm
        case .overlayPlacement(let id), .overlayKenBurns(let id), .overlayVolume(let id),
             .overlaySpeed(let id), .overlayFilter(let id), .overlayKeyframes(let id), .overlayBlend(let id), .overlayTransition(let id), .overlayOpacity(let id),
             .overlayMask(let id), .overlayParallax(let id), .overlayTracking(let id):
            return selection == .overlay(id)
        case .narrationVolume(let id), .narrationEffects(let id), .narrationClean(let id):
            return selection == .narration(id)
        case .textStyle(let id), .textAnimation(let id), .textPlacement(let id), .textKeyframes(let id),
             .textTracking(let id), .mosaic(let id):
            return selection == .text(id)
        case .drawingStyle(let id), .drawingTiming(let id):
            return selection == .drawing(id)
        case .markerName(let id), .markerKind(let id):
            return selection == .marker(id)
        case .videoEffect(let id):
            return selection == .videoEffect(id)
        case .videoEffectAdd:
            return selection == nil
        case .pacing:
            return true
        case .formatKit:
            // ルートからも、クリップ選択中(選択範囲を保存)からも開ける
            return selection == nil || selection?.clipID != nil
        case .sticker:
            // ステッカーは続けて選べるように、入れたステッカー(テキストの仲間)が選択されても開いたままにする
            // (1.12.115 までは 1 個入れるたびにパネルが閉じていた)。✓ で閉じる
            return selection == nil || selection?.textID != nil
        case .documentary, .titleCard, .lowerThird, .narrationRecord,
             .colorScreen, .drawingCanvas, .watermark, .textToSpeech, .autoEditTemplates, .dubbing, .soundEffects:
            // ルート(何も選択していない)ツールバーから開くパネル
            return selection == nil
        }
    }
}

/// 時刻表示(m:ss)
enum EditorTimeFormat {
    static func short(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(max(0, seconds).rounded(.down))
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }

    /// 0:05.2(停止中の表示。0.1 秒単位)
    static func tenths(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00.0" }
        let scaled: Double = max(0, seconds) * 10
        let tenthsTotal: Int = Int(scaled.rounded(.down))
        let minutes: Int = tenthsTotal / 600
        let restTenths: Int = tenthsTotal % 600
        let secs: Int = restTenths / 10
        let fraction: Int = restTenths % 10
        return "\(minutes):" + String(format: "%02d", secs) + ".\(fraction)"
    }
}

// MARK: - 共通部品

/// パネルの外枠(✕「キャンセル」+タイトル+✓ボタン+中身)
struct EditorPanelContainer<Content: View>: View {
    let title: String
    let height: CGFloat
    /// nil 以外なら左上に ✕「キャンセル」(開いたときの状態に戻して閉じる)を出す
    var onCancel: (() -> Void)? = nil
    let onClose: () -> Void
    /// nil 以外ならヘッダーに「比較」(押している間だけ元の色・元の音。LookComparePreview.swift)を出す
    var onCompare: ((Bool) -> Void)? = nil
    var compareLabel = String(localized: "押している間、元の色を表示")
    @ViewBuilder let content: () -> Content

    /// キーボードが出ている間はヘッダーに「キーボードを閉じる」を出す(パネルの中の入力欄には閉じる手段がないため)
    @State private var isKeyboardVisible = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if let onCancel {
                    Button {
                        EditorHaptics.tap()
                        onCancel()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .bold))
                            Text("キャンセル")
                                .font(VM.Font.fixed(12))
                        }
                        .foregroundStyle(VM.Palette.textSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("キャンセル")
                }
                Text(title)
                    .font(VM.Font.panelTitle)
                    .lineLimit(1)
                    // 文字を大きくしていても「字幕デザ…」と切れないように
                    .minimumScaleFactor(0.6)
                    .truncationMode(.tail)
                    .padding(.leading, onCancel == nil ? 10 : 0)
                Spacer(minLength: 4)
                if let onCompare {
                    LookCompareHeaderButton(label: compareLabel, onCompare: onCompare)
                }
                if isKeyboardVisible {
                    Button {
                        EditorHaptics.tap()
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("キーボードを閉じる")
                }
                Button {
                    EditorHaptics.tap()
                    onClose()
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .bold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("完了")
            }
            .padding(.horizontal, 6)
            .padding(.top, 2)

            // 中身が切れていることがわかるよう、スクロールバーを出し、開いたときに一度ちらっと見せる
            ScrollView(.vertical) {
                content()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
            .scrollIndicators(.visible)
            .scrollIndicatorsFlash(onAppear: true)
        }
        .foregroundStyle(VM.Palette.ink)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(VM.Palette.panel,
                    in: UnevenRoundedRectangle(topLeadingRadius: BrandStyle.Radius.sheet,
                                               topTrailingRadius: BrandStyle.Radius.sheet))
        .background(VM.Palette.base,
                    in: UnevenRoundedRectangle(topLeadingRadius: BrandStyle.Radius.sheet,
                                               topTrailingRadius: BrandStyle.Radius.sheet))
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
    }
}

/// 選択肢チップ
struct EditorChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            EditorHaptics.tap()
            action()
        } label: {
            Text(title)
                .font(VM.Font.fixed(13, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isSelected ? VM.Palette.onAccent : VM.Palette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                // 選んでいるものは白く塗る(チップは小さいので枠だけだと見分けにくい)。角丸はアプリ共通
                .background(isSelected ? VM.Palette.accent : BrandStyle.surfaceStrong,
                            in: RoundedRectangle(cornerRadius: BrandStyle.Radius.chip, style: .continuous))
                // 見た目はそのままで、押せる範囲だけ上下に広げる(高さ 44pt 相当)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
                .padding(.vertical, -7)
        }
        .buttonStyle(.plain)
        // VoiceOver でも、どのチップを選んでいるかを読む(見た目の白い塗りと同じ)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 対象が見つからないとき
struct EditorMissingPanelContent: View {
    var body: some View {
        Text("対象が見つかりません")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 24)
    }
}

/// パネル内の小見出し(第3弾のパネル共通)
struct EditorSectionTitle: View {
    let title: String
    var body: some View {
        Text(title)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

/// ラベルつきのテキスト入力(第3弾のパネル共通)
struct EditorTextFieldRow: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var multiline: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            EditorSectionTitle(title: title)
            if multiline {
                TextField(placeholder, text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .padding(8)
                    .background(VM.Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
            } else {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .padding(8)
                    .background(VM.Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }
}

/// カプセル型の小さなボタン(第3弾のパネル共通)
struct EditorPillButton: View {
    let title: String
    let systemImage: String
    /// nil なら、いつもの文字の色
    var tint: Color?
    var prominent: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            EditorHaptics.tap()
            action()
        } label: {
            Label(title, systemImage: systemImage)
                .font(VM.Font.pill)
                .lineLimit(1)
                .foregroundStyle(prominent ? VM.Palette.onAccent : tint ?? VM.Palette.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(prominent ? VM.Palette.accent : (tint ?? VM.Palette.wash).opacity(0.15), in: VM.pill)
                // 見た目はそのままで、押せる範囲だけ上下に広げる(高さ 44pt 相当)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
                .padding(.vertical, -5)
        }
        .buttonStyle(.plain)
    }
}

/// 名前と時間の 1 行(第3弾のパネル共通)
struct EditorItemHeaderRow: View {
    let systemImage: String
    let name: String
    let start: Double
    let end: Double

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(name)
                .font(.subheadline)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text("\(MediaTimeText.precise(start)) – \(MediaTimeText.precise(end))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

/// ラベル+値表示つきのスライダー行
struct EditorSliderRow<Value: BinaryFloatingPoint>: View where Value.Stride: BinaryFloatingPoint {
    let title: String
    @Binding var value: Value
    let range: ClosedRange<Value>
    let display: String
    /// 動かし始めた(true)・離した(false)
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.caption)
                Spacer()
                Text(display)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range, onEditingChanged: onEditingChanged)
                .tint(VM.Palette.control)
                // VoiceOver: スライダー自身に名前と、画面に出ている値(「-3 dB」など)を読ませる
                .accessibilityLabel(Text(title))
                .accessibilityValue(Text(display))
        }
    }
}

// MARK: - 速度

/// 速度・タイムリマップのパネルで、値を変えるたびに「最初に変える直前の状態」から計算し直すための控え。
/// 前は値を変えるたびに直前の状態から字幕などを動かしていたので、試しに 4x にしてから 1x に戻すと、
/// 途中の速さで 0.2 秒より短くなった字幕・ステッカーなどが消えたまま戻らなかった
/// (タイムラインのトリミングで、つかんだときの配置から動かし直すのと同じ考え方)
struct SpeedTrialBase {
    /// 最初に変える直前の状態と、そのときのクリップの配置
    let snapshot: ProjectSnapshot
    let layout: ClipLayoutSnapshot
    /// 最後に書き込んだ直後の状態(今と違えば、元に戻す・タイムラインの編集などが入ったので控えを取り直す)
    var last: ProjectSnapshot

    /// クリップ clipID を、控えの状態から change で変えた状態にする。字幕・テキスト・オーバーレイなどは控えの状態から動かし直し、
    /// ナレーション・効果音は長さを保って位置だけ動かす。戻り値を呼び出し側の @State に入れ直す
    static func apply(_ base: SpeedTrialBase?, project: EditorProject, clipID: UUID,
                      change: (inout Clip) -> Void) -> SpeedTrialBase? {
        guard let i = project.index(of: clipID) else { return base }
        let current = project.snapshot()
        var trial: SpeedTrialBase
        if let existing = base, existing.last == current {
            trial = existing
            project.restoreTimelineItems(from: existing.snapshot)
        } else {
            trial = SpeedTrialBase(snapshot: current, layout: project.captureClipLayout(), last: current)
        }
        var updated = trial.snapshot.clips.first(where: { $0.id == clipID }) ?? project.clips[i]
        change(&updated)
        project.clips[i] = updated
        project.rippleTimelineItems(from: trial.layout, keepingAudioLength: true)
        trial.last = project.snapshot()
        return trial
    }
}

extension EditorProject {
    /// rippleTimelineItems が動かす部品(字幕・章タイトル・テロップ・テキスト・手書き・映像エフェクト・マーカー・
    /// オーバーレイ・ナレーション)だけを snapshot の状態に戻す(クリップはそのまま。変わっていないものは書かない)
    func restoreTimelineItems(from snapshot: ProjectSnapshot) {
        if subtitles != snapshot.subtitles { subtitles = snapshot.subtitles }
        if titleCards != snapshot.titleCards { titleCards = snapshot.titleCards }
        if lowerThirds != snapshot.lowerThirds { lowerThirds = snapshot.lowerThirds }
        if textClips != snapshot.textClips { textClips = snapshot.textClips }
        if drawings != snapshot.drawings { drawings = snapshot.drawings }
        if videoEffects != snapshot.videoEffects { videoEffects = snapshot.videoEffects }
        if markers != snapshot.markers { markers = snapshot.markers }
        if overlays != snapshot.overlays { overlays = snapshot.overlays }
        if narration != snapshot.narration { narration = snapshot.narration }
        // 一部だけに流している BGM の範囲も rippleTimelineItems が動かす(流す所が無くなれば曲ごと外す)ので、一緒に戻す。
        // 前は戻していなかったので、速度のスライダーを動かすたびに、もう動いた範囲がさらに動いてずれていった
        if audio.bgmURL != snapshot.audio.bgmURL { audio.bgmURL = snapshot.audio.bgmURL }
        if audio.bgmName != snapshot.audio.bgmName { audio.bgmName = snapshot.audio.bgmName }
        if audio.bgmSourceStart != snapshot.audio.bgmSourceStart { audio.bgmSourceStart = snapshot.audio.bgmSourceStart }
        if audio.bgmStart != snapshot.audio.bgmStart { audio.bgmStart = snapshot.audio.bgmStart }
        if audio.bgmEnd != snapshot.audio.bgmEnd { audio.bgmEnd = snapshot.audio.bgmEnd }
    }
}

struct EditorSpeedPanel: View {
    let project: EditorProject
    @Binding var clip: Clip

    /// 速さを試している間の控え(SpeedTrialBase)
    @State private var trial: SpeedTrialBase? = nil

    /// 8x から上は早送り・タイムラプス用(前は 4x までで、16 倍や 60 倍の早送りができなかった)
    private let presets: [Double] = [0.25, 0.5, 1, 1.5, 2, 3, 4, 8, 16, 32, 60, 100]

    /// いちばん速い速度
    private static let maxSpeed: Double = 100

    /// このクリップで選べるいちばん速い速度。出力の長さが 0.2 秒より短くならない所まで(4x までは前と同じく常に選べる)
    private var speedLimit: Double {
        let trimmed = clip.trimmedDuration
        guard trimmed.isFinite, trimmed > 0 else { return 4 }
        return max(4, min(Self.maxSpeed, (trimmed / 0.2).rounded(.down)))
    }

    /// 速度の表示(10x からは小数を出さない)
    private func speedText(_ value: Double) -> String {
        value >= 10 ? String(format: "%.0fx", value) : String(format: "%.2fx", value)
    }

    private func label(for value: Double) -> String {
        switch value {
        case 0.25: return "0.25x"
        case 0.5: return "0.5x"
        case 1.5: return "1.5x"
        default: return "\(Int(value))x"
        }
    }

    /// 速度を変えるとクリップの長さが変わるので、後ろの字幕・テキスト・オーバーレイなども同じ素材の位置に付いたまま動かす。
    /// 毎回、このパネルで最初に変える直前の状態から計算し直す(途中の速さで消えた短い部品も、速さを戻せば戻る)
    private func setSpeed(_ speed: Double) {
        let value = min(max(speed, 0.25), speedLimit)
        // 控えのクリップから作り直すので、このパネルで切ったタイムリマップは切ったままにする(戻すとまた速度が効かなくなる)
        let curveEnabled = clip.speedCurve.enabled
        trial = SpeedTrialBase.apply(trial, project: project, clipID: clip.id) {
            $0.speed = value
            $0.speedCurve.enabled = curveEnabled
        }
    }

    /// タイムリマップを切って、ここの速度を使えるようにする(どちらか一方しか使えない)
    private func turnOffSpeedCurve() {
        trial = SpeedTrialBase.apply(trial, project: project, clipID: clip.id) { $0.speedCurve.enabled = false }
    }

    /// スライダーの右端(log2(100))
    private static let logSpeedUpper: Double = log2(100.0)

    /// log2(速度) を -2 ... log2(100) で操作する(0.25x ... 100x)。対数なので、遅い側も前と同じ細かさで動かせる
    private var logSpeed: Binding<Double> {
        Binding<Double>(
            get: { log2(min(max(clip.speed, 0.25), Self.maxSpeed)) },
            set: { newValue in
                let raw = pow(2.0, newValue)
                // 刻み: 4x までは 0.05、10x までは 0.5、その上は 1
                let rounded: Double
                if raw < 4 {
                    rounded = (raw * 20).rounded() / 20
                } else if raw < 10 {
                    rounded = (raw * 2).rounded() / 2
                } else {
                    rounded = raw.rounded()
                }
                setSpeed(rounded)
            }
        )
    }

    var body: some View {
        // タイムリマップ(速度カーブ)を使っている間は、ここの一定の速度は使われない(どちらか一方だけ)
        let curveActive = clip.speedCurve.enabled
        let limit = speedLimit
        VStack(alignment: .leading, spacing: 14) {
            if curveActive {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("タイムリマップを使用中です。速度を変えるにはタイムリマップを切ってください")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    EditorChip(title: String(localized: "タイムリマップを切る"), isSelected: false) {
                        turnOffSpeedCurve()
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(presets, id: \.self) { preset in
                        // 短いクリップでは、出力が 0.2 秒より短くなる速さは選べない
                        let allowed = preset <= limit + 0.001
                        EditorChip(title: label(for: preset),
                                   isSelected: !curveActive && abs(clip.speed - preset) < 0.001) {
                            setSpeed(preset)
                        }
                        .disabled(!allowed)
                        .opacity(allowed ? 1 : 0.4)
                    }
                }
            }
            .disabled(curveActive)
            .opacity(curveActive ? 0.4 : 1)

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("速度")
                        .font(.caption)
                    Spacer()
                    Text(verbatim: speedText(clip.speed))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(value: logSpeed, in: -2...Self.logSpeedUpper)
                    .tint(VM.Palette.control)
                // 目盛りは両端だけ(対数なので 1x は真ん中ではない。細かい値は上のボタンで選べる)
                HStack {
                    Text(verbatim: "0.25x")
                    Spacer()
                    Text(verbatim: "100x")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .disabled(curveActive)
            .opacity(curveActive ? 0.4 : 1)

            if !curveActive, limit < Self.maxSpeed - 0.001 {
                Text("このクリップは短いので、最大 \(Int(limit))x までです")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !curveActive, clip.hasAudio, clip.speed > CompositionBuilder.maxAudibleSpeed + 0.001 {
                Text("10x より速いので、このクリップの音は出ません")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("長さ \(MediaTimeText.precise(clip.trimmedDuration)) → \(MediaTimeText.precise(clip.outputDuration))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            // 間のコマを作るなめらかスロー(FlowSlowControls.swift)
            EditorFlowSlowSection(project: project, clip: $clip)
        }
        .padding(.top, 6)
    }
}

// MARK: - 音量(クリップ)

struct EditorVolumePanel: View {
    @Bindable var project: EditorProject
    @Binding var clip: Clip
    /// 「全クリップに適用」の確認
    @State private var showApplyAllConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: $clip.isMuted) {
                Label("このクリップをミュート", systemImage: clip.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.subheadline)
            }
            .tint(VM.Palette.accent)
            .disabled(!clip.hasAudio)

            if !clip.hasAudio {
                Text("このクリップには音声がありません")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if clip.isMuted {
                // ミュート中(「リンク解除」で自動でミュートになったときも)は、音量・フェードを動かしても音は出ない
                Text("ミュート中は音量とフェードは効きません")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // このクリップだけの音量(0〜200%)。全クリップの音量は「BGM・音量」のシートで変える
            EditorSliderRow(title: String(localized: "音量"),
                            value: $clip.audio.volume,
                            range: 0...2,
                            display: "\(Int((clip.audio.volume * 100).rounded()))%")
                .disabled(!clip.hasAudio || clip.isMuted)
                .opacity(clip.hasAudio && clip.isMuted ? 0.4 : 1)
            HStack {
                // このクリップの音量とミュートを、ほかのクリップにも写す(前は 1 本ずつ直すしかなく、
                // 全体の音量は「BGM・音量」のシートの中にしか無かった)
                EditorPillButton(title: String(localized: "全クリップに適用"), systemImage: "square.stack.3d.down.right") {
                    showApplyAllConfirm = true
                }
                .disabled(project.clips.count < 2)
                .opacity(project.clips.count < 2 ? 0.4 : 1)
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    clip.audio.volume = 1
                }
            }
            if project.clips.count > 1 { VM4VoiceButton(project: project) }
            // 音のフェードイン・フェードアウト(0〜3 秒。AudioFadePanels.swift)
            AudioFadeSliders(fadeIn: $clip.audioFadeIn, fadeOut: $clip.audioFadeOut)
                .disabled(!clip.hasAudio || clip.isMuted)
                .opacity(clip.hasAudio && clip.isMuted ? 0.4 : 1)
        }
        .padding(.top, 6)
        .confirmationDialog("この音量とミュートをすべてのクリップに使いますか?",
                            isPresented: $showApplyAllConfirm,
                            titleVisibility: .visible) {
            Button("全クリップに適用") {
                // 音声の無いクリップ(写真など)は変えない。フェードはクリップごとの長さに合わせたものなので写さない
                let volume = clip.audio.volume
                let muted = clip.isMuted
                for i in project.clips.indices where project.clips[i].hasAudio {
                    project.clips[i].audio.volume = volume
                    project.clips[i].isMuted = muted
                }
            }
            Button("キャンセル", role: .cancel) {}
        }
    }
}

// MARK: - フィルタ

struct EditorFilterPanel: View {
    let project: EditorProject
    @Binding var clip: Clip
    let player: PlayerController

    /// スライダーを動かしている間、beginInteraction を呼んだままか
    @State private var holdsInteraction = false

    var body: some View {
        // おまかせ編集などで全体の色味(全体の仕上げのルック)がかかっていると、ここが「なし」でも色が付いて見える。
        // その強さもここで変えられるようにする(クリップの「強さ」の下に置く。上に置くと低いパネルでプリセットと強さが隠れる)
        FilterPickerView(filter: $clip.filter,
                         sourceImage: clip.thumbnail,
                         onApplyToAll: {
                             // プリセット・強さ・明るさ・コントラスト・彩度だけを写す(各クリップの HSL・LUT・露出などは残す)
                             let look = clip.filter
                             for i in project.clips.indices {
                                 project.clips[i].filter = FilterPickerView.presetLook(from: look, onto: project.clips[i].filter)
                             }
                         },
                         onEditingChanged: setEditing,
                         belowStrength: project.documentary.look != LookPreset.none
                             ? AnyView(ProjectLookStrengthRow(project: project, player: player, onEditingChanged: setEditing))
                             : nil)
        // 合成の作り直し(約 0.3 秒待ってから)を待たずに、いまの映像へそのまま入れる。動かしている間も変わって見える
        .onChange(of: clip.filter) { _, newValue in
            player.setLiveFilter(newValue, for: clip.id)
        }
        .onDisappear {
            setEditing(false)
        }
    }

    /// 動かしている間は合成を作り直さない(離したら 1 回だけ作り直す)
    private func setEditing(_ editing: Bool) {
        guard editing != holdsInteraction else { return }
        holdsInteraction = editing
        if editing {
            player.beginInteraction(cancelPendingRebuild: true)
        } else {
            player.endInteraction()
        }
    }
}

/// クリップのカラープリセットのパネルに出す、全体の色味(全体の仕上げのルック)とその強さ。
/// すべてのクリップにかかる色で、クリップごとのプリセットとは別
struct ProjectLookStrengthRow: View {
    let project: EditorProject
    let player: PlayerController
    var onEditingChanged: (Bool) -> Void = { _ in }

    private var intensity: Binding<Double> {
        Binding(get: { project.documentary.lookIntensity },
                set: { value in
                    project.documentary.lookIntensity = value
                    player.setLiveLookIntensity(value)
                })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("全体の色味: \(project.documentary.look.displayName)")
                    .font(.caption)
                Spacer()
                Text(verbatim: "\(Int((project.documentary.lookIntensity * 100).rounded()))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: intensity, in: 0...1, onEditingChanged: onEditingChanged)
            Text("すべてのクリップにかかる色です。種類は「全体の仕上げ」で変えられます")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(VM.Palette.panelCard,
                    in: RoundedRectangle(cornerRadius: BrandStyle.Radius.card, style: .continuous))
    }
}

// MARK: - J カット / L カット(クリップ)

struct EditorJLCutPanel: View {
    @Binding var clip: Clip

    private func seconds(_ value: Double) -> String {
        String(localized: "\(String(format: "%.1f", value)) 秒")
    }

    /// 元素材の先頭より前の音は取れないため、J カットで実際に使える最大秒数
    private var availableLeadIn: Double { max(0, clip.startTime) }
    /// 元素材の末尾より後の音は取れないため、L カットで実際に使える最大秒数
    private var availableTailOut: Double { max(0, clip.duration - clip.endTime) }

    /// J / L カットが効かないクリップなら、その理由(効くなら nil)。
    /// タイムリマップ・逆再生のクリップは音を区間ごとに入れるので、前後へ伸ばせない(CompositionBuilder.insertSegmentedAudio)。
    /// 前は動かせるのに、再生にも書き出しにも効いていなかった
    private var blockedReason: String? {
        if clip.speedCurve.enabled {
            return String(localized: "タイムリマップを使っているクリップでは、Jカット・Lカットは使えません")
        }
        if clip.isReversed && clip.reversedURL != nil {
            return String(localized: "逆再生のクリップでは、Jカット・Lカットは使えません")
        }
        return nil
    }

    var body: some View {
        let blocked = blockedReason != nil
        VStack(alignment: .leading, spacing: 14) {
            if let reason = blockedReason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                EditorSliderRow(title: String(localized: "Jカット"),
                                value: $clip.audio.audioLeadIn,
                                range: 0...3,
                                display: seconds(clip.audio.audioLeadIn))
                if clip.audio.audioLeadIn > availableLeadIn + 0.001 {
                    Text("※ 素材の先頭より前の音はないため、実際には最大 \(seconds(availableLeadIn)) になります")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(blocked)
            .opacity(blocked ? 0.4 : 1)

            VStack(alignment: .leading, spacing: 4) {
                EditorSliderRow(title: String(localized: "Lカット"),
                                value: $clip.audio.audioTailOut,
                                range: 0...3,
                                display: seconds(clip.audio.audioTailOut))
                if clip.audio.audioTailOut > availableTailOut + 0.001 {
                    Text("※ 素材の末尾より後の音はないため、実際には最大 \(seconds(availableTailOut)) になります")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(blocked)
            .opacity(blocked ? 0.4 : 1)

            HStack {
                if !clip.hasAudio {
                    Text("このクリップには音声がありません")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    clip.audio.audioLeadIn = 0
                    clip.audio.audioTailOut = 0
                }
                .disabled(!clip.audio.hasSplitEdit)
                .opacity(clip.audio.hasSplitEdit ? 1 : 0.4)
            }
        }
        .padding(.top, 6)
    }
}

// MARK: - 色調整(クリップ)

struct EditorColorAdjustPanel: View {
    @Binding var clip: Clip

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("カラープリセット: \(clip.filter.preset.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    clip.filter.adjustments = ColorAdjustments()
                }
                .disabled(clip.filter.adjustments.isIdentity)
                .opacity(clip.filter.adjustments.isIdentity ? 0.4 : 1)
            }

            EditorSliderRow(title: String(localized: "露出"),
                            value: $clip.filter.adjustments.exposure,
                            range: -2...2,
                            display: String(format: "%+.2f EV", clip.filter.adjustments.exposure))
            EditorSliderRow(title: String(localized: "明るさ(色の調整)", defaultValue: "明るさ"),
                            value: $clip.filter.adjustments.brightness,
                            range: -0.5...0.5,
                            display: FilterPickerView.signed(clip.filter.adjustments.brightness * 200))
            EditorSliderRow(title: String(localized: "コントラスト"),
                            value: $clip.filter.adjustments.contrast,
                            range: 0.5...1.5,
                            display: FilterPickerView.signed((clip.filter.adjustments.contrast - 1) * 200))
            EditorSliderRow(title: String(localized: "彩度"),
                            value: $clip.filter.adjustments.saturation,
                            range: 0...2,
                            display: FilterPickerView.signed((clip.filter.adjustments.saturation - 1) * 100))
            EditorSliderRow(title: String(localized: "色温度"),
                            value: $clip.filter.adjustments.temperature,
                            range: -1...1,
                            display: FilterPickerView.signed(clip.filter.adjustments.temperature * 100))
            EditorSliderRow(title: String(localized: "ハイライト(色の調整)", defaultValue: "ハイライト"),
                            value: $clip.filter.adjustments.highlights,
                            range: -1...1,
                            display: FilterPickerView.signed(clip.filter.adjustments.highlights * 100))
            EditorSliderRow(title: String(localized: "シャドウ"),
                            value: $clip.filter.adjustments.shadows,
                            range: -1...1,
                            display: FilterPickerView.signed(clip.filter.adjustments.shadows * 100))
            EditorSliderRow(title: String(localized: "シャープネス"),
                            value: $clip.filter.adjustments.sharpness,
                            range: 0...1,
                            display: "\(Int((clip.filter.adjustments.sharpness * 100).rounded()))")
        }
        .padding(.top, 6)
    }
}

// MARK: - テキスト編集(字幕 1 件)

struct EditorTextEditPanel: View {
    @Binding var cue: SubtitleCue
    /// 前・次の字幕があるか(なければボタンを薄くして押せなくする)
    var canStepBack: Bool = false
    var canStepForward: Bool = false
    /// 前(-1)・次(+1)の字幕へ移る。パネルは開いたまま、中身だけ切り替わる(1 件ずつ開き直さなくてよいように)。
    /// nil ならボタンを出さない
    var onStep: ((Int) -> Void)? = nil
    /// 字幕デザインの「表示」(原文 / 訳文 / 両方)。画面に訳が出ているときは、訳の欄を先に出して選ぶ
    var displayMode: SubtitleDisplayMode = .original

    private enum Field {
        case text
        case translation
    }

    /// 入力中の欄(見出しの右の「完了」でキーボードを閉じる)
    @FocusState private var focusedField: Field?

    /// 本文。直したら単語ごとの時刻(カラオケ・ポップ・マーカー・タイプ)も新しい本文に合わせ直す
    /// (古い単語のままだと、プレビューと書き出しに直す前の言葉が出ていた)
    private var textBinding: Binding<String> {
        Binding<String>(
            get: { cue.text },
            set: { newValue in
                cue = SubtitleWordTiming.retexted(cue, newText: newValue)
            }
        )
    }

    private var translatedBinding: Binding<String> {
        Binding<String>(
            get: { cue.translatedText ?? "" },
            set: { newValue in
                cue.translatedText = newValue.isEmpty ? nil : newValue
            }
        )
    }

    /// 訳があるか
    private var hasTranslation: Bool {
        !(cue.translatedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 画面に出ているのが訳だけ(「表示」が訳文で、訳がある)。このときは訳の欄を上に出して選ぶ
    /// (前は話した言葉の欄が選ばれ、訳を直したいのに元の言葉を書き換えていた)
    private var translationFirst: Bool {
        displayMode == .translated && hasTranslation
    }

    /// 欄の並び(訳が上か)。パネルを開いたとき・別の字幕へ移ったときにだけ決める。
    /// 打っている途中で決め直すと、訳を全部消して打ち直すときに 2 つの欄が入れ替わり、続きの文字が元の言葉の欄に入っていた
    @State private var pinnedTranslationFirst: Bool?

    /// 話した言葉の欄の見出し(訳があるときは、どちらの欄か分かるように「元の言葉」)
    private var textTitle: String {
        hasTranslation || displayMode != .original ? String(localized: "元の言葉") : String(localized: "テキスト")
    }

    /// 訳の欄の見出し
    private var translationTitle: String {
        switch displayMode {
        case .translated: return String(localized: "訳(画面に出ている文)")
        case .both: return String(localized: "訳(2 行目)")
        case .original: return String(localized: "訳文(任意)")
        }
    }

    private var textField: some View {
        VStack(alignment: .leading, spacing: 4) {
            fieldHeader(textTitle, field: .text)
            TextField("字幕を入力", text: textBinding, axis: .vertical)
                .lineLimit(1...3)
                .focused($focusedField, equals: .text)
                .textFieldStyle(.plain)
                .padding(8)
                .background(VM.Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var translationField: some View {
        VStack(alignment: .leading, spacing: 4) {
            fieldHeader(translationTitle, field: .translation)
            TextField("訳を入力", text: translatedBinding, axis: .vertical)
                .lineLimit(1...3)
                .focused($focusedField, equals: .translation)
                .textFieldStyle(.plain)
                .padding(8)
                .background(VM.Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("\(MediaTimeText.precise(cue.start)) – \(MediaTimeText.precise(cue.end))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if let onStep {
                    stepButton(String(localized: "前の字幕"), systemImage: "chevron.left", imageLeads: true,
                               enabled: canStepBack) { onStep(-1) }
                    stepButton(String(localized: "次の字幕"), systemImage: "chevron.right", imageLeads: false,
                               enabled: canStepForward) { onStep(1) }
                }
            }

            if pinnedTranslationFirst ?? translationFirst {
                translationField
                textField
            } else {
                textField
                translationField
            }
        }
        .padding(.top, 6)
        .onAppear {
            pinnedTranslationFirst = translationFirst
            // 開いたらすぐ打てるように、画面に出ている方の欄を選ぶ(1.12.115 まではキーボードが自動で出ず、欄をもう 1 回押していた)
            Task { @MainActor in
                // パネルが出きってからでないとフォーカスが入らないことがある
                try? await Task.sleep(for: .milliseconds(350))
                if focusedField == nil { focusedField = (pinnedTranslationFirst ?? translationFirst) ? .translation : .text }
            }
        }
        // 前・次の字幕へ移ったら、その字幕に合わせて並びと選ぶ欄を決め直す(訳の無い字幕に移ると、訳の欄が選ばれたままだった)
        .onChange(of: cue.id) { _, _ in
            pinnedTranslationFirst = translationFirst
            if focusedField != nil { focusedField = translationFirst ? .translation : .text }
        }
    }

    /// 前・次の字幕へ移るボタン(文字つき。見た目は小さく、押せる範囲は 44pt)
    private func stepButton(_ title: String, systemImage: String, imageLeads: Bool, enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        Button {
            EditorHaptics.tap()
            action()
        } label: {
            HStack(spacing: 3) {
                if imageLeads {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .bold))
                }
                Text(title)
                    .font(VM.Font.label(.caption))
                    .lineLimit(1)
                if !imageLeads {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .bold))
                }
            }
            .foregroundStyle(VM.Palette.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(VM.Palette.surfaceRaised, in: VM.pill)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .padding(.vertical, -9)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    /// 欄の見出し。入力中は右に「完了」(キーボードを閉じる)を出す
    private func fieldHeader(_ title: String, field: Field) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if focusedField == field {
                Button {
                    focusedField = nil
                } label: {
                    Text("完了")
                        .font(VM.Font.label(.caption))
                        .foregroundStyle(VM.Palette.accent)
                        // 見た目はそのままで、押せる範囲を 44pt に広げる
                        .padding(.vertical, 14)
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                        .padding(.vertical, -14)
                        .padding(.horizontal, -8)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

extension EditorProject {
    /// 全体の位置を変えても、個別デザインがある字幕は動かさない。
    func clearSubtitlePlacements() {
        guard subtitles.contains(where: {
                $0.placement != nil && $0.individualStyle == nil
            }) else { return }
        var cues = subtitles
        for i in cues.indices where cues[i].individualStyle == nil {
            cues[i].placement = nil
        }
        subtitles = cues
    }

    /// ID から毎回対象を探す。並べ替えや取り消しの後も別の字幕には書き込まない。
    func individualSubtitleStyleBinding(id: UUID) -> Binding<SubtitleStyle> {
        Binding(
            get: { [weak self] in
                guard let self else { return SubtitleStyle.starter }
                guard let cue = self.subtitles.first(where: { $0.id == id }) else {
                    return self.subtitleStyle
                }
                return cue.resolvedStyle(self.subtitleStyle)
            },
            set: { [weak self] style in
                guard let self,
                let i = self.subtitles.firstIndex(where: { $0.id == id }) else { return }
                var cue = self.subtitles[i]
                let previous = cue.resolvedStyle(self.subtitleStyle)
                if previous.position != style.position ||
                previous.offsetX != style.offsetX ||
                previous.offsetY != style.offsetY {
                    cue.placement = nil
                }
                cue.applyIndividualStyle(style, global: self.subtitleStyle)
                self.subtitles[i] = cue
            }
        )
    }

    func resetIndividualSubtitleStyle(id: UUID) {
        guard let i = subtitles.firstIndex(where: { $0.id == id }) else { return }
        var cue = subtitles[i]
        cue.resetIndividualAppearance()
        subtitles[i] = cue
    }

    /// 個別にデザインした字幕を、全部「字幕全体のデザイン」にそろえる(ドラッグで決めた置き場所は残す)。戻り値はそろえた件数
    @discardableResult
    func alignAllSubtitlesToGlobalStyle() -> Int {
        var changed = 0
        var cues = subtitles
        for i in cues.indices where cues[i].individualStyle != nil {
            cues[i].individualStyle = nil
            cues[i].ownsDisplayMode = false
            changed += 1
        }
        if changed > 0 { subtitles = cues }
        return changed
    }
}

// MARK: - 字幕全体を上下にずらす(上・中央・下より細かく決める)

/// 字幕全部を 上・中央・下 の場所から上下にずらすスライダー(SubtitleStyle.offsetY)。右へ動かすほど上へ。
/// プレビューで字幕をドラッグしたときと同じ値を書く(左右はドラッグで動かす)
struct CaptionShiftSlider: View {
    @Binding var style: SubtitleStyle
    /// スライダーの色(置いた画面の、ほかのスライダーとそろえる)
    var tint: Color = VM.Palette.accent

    private var upBinding: Binding<Double> {
        Binding(get: { -style.offsetY },
                set: { style.offsetY = abs($0) < 0.005 ? 0 : -$0 })
    }

    private var amountText: String {
        let amount = Int((-style.offsetY * 100).rounded())
        if amount > 0 { return String(localized: "上へ \(amount)") }
        if amount < 0 { return String(localized: "下へ \(-amount)") }
        return "0"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("上下にずらす")
                    .font(.subheadline)
                Spacer()
                Text(amountText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Image(systemName: "arrow.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: upBinding, in: -0.5...0.5)
                    .tint(tint)
                Image(systemName: "arrow.up")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("プレビューで字幕をドラッグすると、好きな場所へ動かせます")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - キャプションのデザイン

extension EditorPanel {
    var individualCaptionID: UUID? {
        if case .subtitleStyle(let id) = self { return id }
        return nil
    }
}

struct EditorSubtitleStylePanel: View {
    @Bindable var project: EditorProject
    var cueID: UUID? = nil
    /// 「全部を全体のデザインにそろえる」を押した。渡されていれば呼び出し側が行う
    /// (元に戻せるように履歴へ残してから project.alignAllSubtitlesToGlobalStyle() を呼ぶ)。無ければこのパネルがそのままそろえる
    var onResetAll: (() -> Void)? = nil

    /// そろえた件数(押したあとに、済んだことを 1 行で知らせる)
    @State private var alignedCount: Int? = nil

    /// 個別にデザインした字幕の数(全体のデザインを変えても、これらは変わらない)
    private var individualCount: Int {
        project.subtitles.filter { $0.individualStyle != nil }.count
    }

    /// 「ぷっくり」を選ぶ前の文字と色(ほかのデザインへ移るときに戻す)
    @State private var beforePuffy: PuffyCaption.Before? = nil

    /// デザインを選ぶ(「ぷっくり」では丸い文字と色も一緒に入る)
    private var templateBinding: Binding<CaptionTemplate> {
        Binding(get: { design.wrappedValue.template },
                set: { template in
                    var style = design.wrappedValue
                    style.choose(template, before: &beforePuffy)
                    design.wrappedValue = style
                })
    }

    /// 全体のデザインのパネルで、個別にデザインした字幕があるときの注意と「そろえる」ボタン
    @ViewBuilder
    private var individualNotice: some View {
        if cueID == nil {
            let count = individualCount
            if count > 0 {
                VStack(alignment: .leading, spacing: 4) {
                    Text("個別にデザインした字幕 \(count) 件は、ここで変えても変わりません")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        EditorHaptics.tap()
                        if let onResetAll {
                            onResetAll()
                        } else {
                            project.alignAllSubtitlesToGlobalStyle()
                        }
                        alignedCount = count
                    } label: {
                        Label("全部を全体のデザインにそろえる", systemImage: "arrow.uturn.backward")
                            .font(VM.Font.label(.subheadline, .medium))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(VM.Palette.accentInk)
                }
                Divider()
            } else if let alignedCount {
                Text("\(alignedCount) 件を全体のデザインにそろえました")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
            }
        }
    }

    private var selectedCue: SubtitleCue? {
        guard let cueID else { return nil }
        return project.subtitles.first(where: { $0.id == cueID })
    }

    private var design: Binding<SubtitleStyle> {
        if let cueID {
            return project.individualSubtitleStyleBinding(id: cueID)
        }
        return $project.subtitleStyle
    }

    private var ownsMode: Binding<Bool> {
        Binding(
            get: { selectedCue?.ownsDisplayMode ?? false },
            set: { enabled in
                guard let cueID,
                let i = project.subtitles.firstIndex(where: { $0.id == cueID }) else { return }
                var cue = project.subtitles[i]
                cue.setIndividualDisplayMode(enabled, global: project.subtitleStyle)
                project.subtitles[i] = cue
            }
        )
    }

    private var positionBinding: Binding<SubtitlePosition> {
        Binding(
            get: { design.wrappedValue.position },
            set: { position in
                var style = design.wrappedValue
                style.presetPosition = position
                design.wrappedValue = style
                if let cueID {
                    guard let i = project.subtitles.firstIndex(where: { $0.id == cueID }) else { return }
                    project.subtitles[i].placement = nil
                } else {
                    project.clearSubtitlePlacements()
                }
            }
        )
    }

    @ViewBuilder
    private var individualHeader: some View {
        if let cueID, let cue = selectedCue {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: cue.text)
                    .font(VM.Font.label(.subheadline))
                    .lineLimit(2)

                if cue.individualStyle != nil || cue.placement != nil {
                    Button {
                        EditorHaptics.tap()
                        project.resetIndividualSubtitleStyle(id: cueID)
                    } label: {
                        // 置き場所(ドラッグで決めた位置)も一緒に戻るときは、名前でそれを伝える
                        Label(cue.placement != nil ? String(localized: "全体の見た目と位置に戻す") : String(localized: "全体の見た目に戻す"),
                              systemImage: "arrow.uturn.backward")
                            .font(VM.Font.label(.subheadline, .medium))
                            .frame(minHeight: 44)
                    }
                        .buttonStyle(.plain)
                        .foregroundStyle(VM.Palette.accentInk)
                } else {
                    Text("現在は字幕全体と同じ見た目です")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
        }
    }

    @ViewBuilder
    private var displayModeSection: some View {
        if cueID != nil {
            Toggle("この字幕だけ原文・訳文の表示を変える", isOn: ownsMode)
                .font(.subheadline)
                .tint(VM.Palette.accent)

            if selectedCue?.ownsDisplayMode == true {
                row(String(localized: "表示")) {
                    CaptionDisplayModePicker(selection: design.displayMode)
                }
            }
        } else {
            row(String(localized: "表示")) {
                CaptionDisplayModePicker(selection: design.displayMode)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            individualHeader
            individualNotice

            row(String(localized: "テンプレート")) {
                CaptionTemplatePicker(selection: templateBinding,
                                      highlight: EditorColorHex.color(design.wrappedValue.highlightColorHex, fallback: .yellow),
                                      glow: EditorColorHex.color(PuffyCaption.toneHex(for: design.wrappedValue)))
            }

            CaptionSoundRow(sound: design.sound, wordByWord: design.wrappedValue.template.drawsWordByWord)

            row(String(localized: "文字色")) {
                HStack(spacing: 14) {
                    ForEach(SubtitleColor.allCases) { color in
                        let isSelected = design.wrappedValue.color == color
                        Button {
                            EditorHaptics.tap()
                            design.wrappedValue.color = color
                        } label: {
                            Circle()
                                .fill(color.color)
                                .frame(width: 28, height: 28)
                                .overlay(Circle().stroke(VM.Palette.ink.opacity(0.5), lineWidth: 1))
                                // 選んでいる印はアプリ共通(白い 2pt の輪)
                                .overlay(
                                    Circle()
                                        .strokeBorder(VM.Palette.ink, lineWidth: 2)
                                        .padding(-4)
                                        .opacity(isSelected ? 1 : 0)
                                )
                                // 見た目はそのままで、押せる範囲を 44pt に広げる
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                                .padding(-8)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(color.displayName)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }

            if design.wrappedValue.template == .glow {
                PuffyToneRow(colorHex: design.highlightColorHex)
            } else if design.wrappedValue.template.usesHighlightColor {
                // 強調色を使う描き方だけ(ほかでは変えても何も起きないので出さない)
                EditorColorRow(title: String(localized: "強調色"),
                    color: EditorColorHex.binding(design.highlightColorHex))
            }

            EditorSliderRow(title: String(localized: "文字サイズ"),
                value: design.sizeRatio,
                range: SubtitleStyle.sizeRange,
                display: "\(Int((design.wrappedValue.sizeRatio * 1000).rounded()))")

            Toggle("背景をつける", isOn: design.hasBackground)
                .font(.subheadline)
                .tint(VM.Palette.accent)

            row(String(localized: "位置")) {
                VStack(alignment: .leading, spacing: 6) {
                    CaptionPositionPicker(selection: positionBinding)
                    CaptionShiftSlider(style: design, tint: VM.Palette.control)
                }
            }

            displayModeSection

            EditorFontPickerRow(title: String(localized: "フォント"),
                fontName: design.fontName)
        }
        .padding(.top, 6)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
    }
}

// MARK: - 比率

struct EditorAspectPanel: View {
    @Bindable var project: EditorProject

    /// 使いみちの名前
    static func useName(_ aspect: CanvasAspect) -> String {
        switch aspect {
        case .original: return String(localized: "元のまま")
        case .portrait9x16: return String(localized: "TikTok・リール・ショート")
        case .landscape16x9: return "YouTube"
        case .square: return String(localized: "正方形")
        case .portrait4x5: return String(localized: "投稿")
        case .landscape4x3: return String(localized: "4:3 横")
        case .portrait3x4: return String(localized: "3:4 縦")
        }
    }

    static func useIcon(_ aspect: CanvasAspect) -> String? {
        switch aspect {
        case .original: return "film"
        case .portrait9x16: return "iphone"
        case .landscape16x9: return "play.rectangle.fill"
        case .square: return nil
        case .portrait4x5: return "photo"
        case .landscape4x3, .portrait3x4: return nil
        }
    }

    private func ratioText(_ aspect: CanvasAspect) -> String? {
        switch aspect {
        case .original: return nil
        case .portrait9x16: return "9:16"
        case .landscape16x9: return "16:9"
        case .square: return "1:1"
        case .portrait4x5: return "4:5"
        case .landscape4x3: return "4:3"
        case .portrait3x4: return "3:4"
        }
    }

    static func scalingName(_ mode: ScalingMode) -> String {
        switch mode {
        case .fit: return String(localized: "黒帯")
        case .fitBlur: return String(localized: "ぼかし")
        case .fill: return String(localized: "拡大")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(CanvasAspect.allCases) { aspect in
                        aspectTile(aspect)
                    }
                }
                .padding(.vertical, 2)
            }

            VStack(alignment: .leading, spacing: 6) {
                EditorSectionTitle(title: String(localized: "収め方"))
                HStack(spacing: 6) {
                    ForEach(ScalingMode.allCases) { mode in
                        EditorVisualTile(title: Self.scalingName(mode), isSelected: project.canvas.scaling == mode) {
                            let before = project.snapshot()
                            project.canvas.scaling = mode
                            // モザイクは映像に合わせて置き直す(画面に対する位置のままだと顔から外れる)
                            project.remapMosaics(from: before)
                        } preview: {
                            ScalingModePreview(mode: mode)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .disabled(project.canvas.aspect == .original)
                .opacity(project.canvas.aspect == .original ? 0.4 : 1)
            }
        }
        .padding(.top, 6)
    }

    /// 縦横比どおりの小さな枠 + 使いみちの名前
    private func aspectTile(_ aspect: CanvasAspect) -> some View {
        let selected = project.canvas.aspect == aspect
        let ratio = aspect.ratio ?? (16.0 / 9.0)
        let boxHeight: CGFloat = 40
        let boxWidth: CGFloat = min(56, boxHeight * ratio)
        let height: CGFloat = boxWidth / ratio
        return Button {
            EditorHaptics.tap()
            let before = project.snapshot()
            project.canvas.aspect = aspect
            // モザイクは映像に合わせて置き直す(画面に対する位置のままだと顔から外れる)
            project.remapMosaics(from: before)
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(style: aspect == .original
                                      ? StrokeStyle(lineWidth: 1.5, dash: [3, 2])
                                      : StrokeStyle(lineWidth: 1.5))
                        .foregroundStyle(selected ? VM.Palette.accent : VM.Palette.ink.opacity(0.55))
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(selected ? VM.Palette.accentSoft : VM.Palette.wash.opacity(0.06)))
                        .frame(width: boxWidth, height: height)
                    VStack(spacing: 1) {
                        if let icon = Self.useIcon(aspect) {
                            Image(systemName: icon)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        if let ratioText = ratioText(aspect) {
                            Text(ratioText)
                                .font(.system(size: 8, weight: .semibold))
                                .monospacedDigit()
                        }
                    }
                    .foregroundStyle(selected ? VM.Palette.ink : VM.Palette.ink.opacity(0.7))
                }
                .frame(height: 44)
                Text(Self.useName(aspect))
                    .font(VM.Font.fixed(11, weight: selected ? .bold : .regular))
                    .foregroundStyle(selected ? VM.Palette.ink : VM.Palette.ink.opacity(0.75))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minWidth: 64, minHeight: 80)
            .background(selected ? VM.Palette.panelCard : Color.clear,
                        in: RoundedRectangle(cornerRadius: BrandStyle.Radius.tile, style: .continuous))
            .brandSelected(selected, cornerRadius: BrandStyle.Radius.tile)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.useName(aspect))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 収め方の見本(縦の画面に横の映像を入れたとき)
private struct ScalingModePreview: View {
    let mode: ScalingMode

    private let content = LinearGradient(colors: [Color(red: 0.86, green: 0.47, blue: 0.13), Color(red: 0.76, green: 0.19, blue: 0.33)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)

    /// 横長(16:9)の映像。EditorVisualTile の縦長の枠(42x70)の幅に合わせる
    private var strip: some View {
        Rectangle().fill(content).aspectRatio(16.0 / 9.0, contentMode: .fit)
    }

    var body: some View {
        ZStack {
            switch mode {
            case .fit:
                Color.black
                strip
            case .fitBlur:
                Rectangle().fill(content).scaleEffect(1.6).blur(radius: 6).opacity(0.7)
                strip
            case .fill:
                Rectangle().fill(content)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

// MARK: - BGM 音量

struct EditorBGMVolumePanel: View {
    @Bindable var project: EditorProject

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(project.audio.bgmName.map { BGMTrack.displayName(forStoredName: $0) } ?? "BGM", systemImage: "music.note")
                .font(.subheadline)
                .lineLimit(1)

            EditorSliderRow(title: String(localized: "BGM の音量"),
                            value: $project.audio.bgmVolume,
                            range: 0...1,
                            display: "\(Int((project.audio.bgmVolume * 100).rounded()))%")

            // 最後のフェードアウトの秒数(「BGM・音量」と同じ。0 = しない)。
            // 前は「最後の 2 秒」と出ていたが、実際は「BGM・音量」で決めた秒数でフェードしていた
            AudioFadeSliderRow(title: String(localized: "フェードアウト"),
                               value: Binding(
                                   get: { project.audio.bgmFadeOut ? project.audio.bgmFadeOutSeconds : 0 },
                                   set: { newValue in
                                       project.audio.bgmFadeOut = newValue > 0.05
                                       if newValue > 0.05 { project.audio.bgmFadeOutSeconds = newValue }
                                   }),
                               range: 0...5)
        }
        .padding(.top, 6)
    }
}

// MARK: - 指で動かす案内と「数値で直す」(位置・大きさ・角度のパネル共通)

/// プレビューを指で動かして決める、という案内(パネルの先頭に出す)。text は String(localized:) で渡す
struct EditorFingerHint: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "hand.draw")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// プレビューを指で動かして決められる値の数値スライダーを畳んでおく「数値で直す」。
/// ふだんは閉じておき、開いたかどうかは覚えておく(数値で直したい人は開いたまま使える。全部のパネルで共通)
struct EditorNumbersDisclosure<Content: View>: View {
    @AppStorage("vm.placementNumbersOpen") private var isOpen = false
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 14) {
                content
            }
            .padding(.top, 8)
        } label: {
            Text("数値で直す")
                .font(.subheadline)
        }
        .tint(VM.Palette.ink)
    }
}
