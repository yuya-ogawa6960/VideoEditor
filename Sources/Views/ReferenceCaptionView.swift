import SwiftUI
import PhotosUI
import AVFoundation
import CoreImage

// MARK: - 写真アプリから読み取る入口

struct ReferenceCaptionButton: View {
    let onChoose: (VideoPattern) -> Void

    @State private var showing = false
    @State private var saved: VideoPattern?

    var body: some View {
        Button {
            saved = nil
            showing = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "photo.on.rectangle.angled")
                    .foregroundStyle(VM.Palette.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("写真アプリの完成動画から読み取る")
                        .font(VM.Font.body.weight(.semibold))
                    Text("字幕の見た目をお手本にします（ポイント不要）")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
            .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
            .sheet(
            isPresented: $showing,
            onDismiss: {
                if let item = saved {
                    saved = nil
                    onChoose(item)
                }
            }
        ) {
            ReferenceCaptionView { item in
                saved = item
                showing = false
            }
        }
    }
}

// MARK: - 分析画面

struct ReferenceCaptionView: View {
    let onSaved: (VideoPattern) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var pickerItem: PhotosPickerItem?
    @State private var analysis: ReferenceCaptionAnalysis?

    @State private var style = SubtitleStyle.starter
    @State private var aspect = CanvasAspect.original
    @State private var useTone = false
    @State private var usePace = true
    @State private var musicLevel: Float = -1
    @State private var name = ""

    @State private var busy = false
    @State private var loadingMovie = false
    @State private var progress = 0.0
    @State private var generation = UUID()
    @State private var work: Task<Void, Never>?

    @State private var message: String?
    @State private var showPlans = false
    @State private var saving = false

    private var store: VideoPatternStore {
        VideoPatternStore.shared
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if busy {
                        progressSection
                    } else if let analysis {
                        resultSection(analysis)
                    } else {
                        introduction
                    }
                }
                    .padding()
            }
                .vmScreenBackground()
                .tint(VM.Palette.accent)
                .navigationTitle("完成動画から読み取る")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(VM.Palette.background, for: .navigationBar)
                .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") {
                        stop()
                        dismiss()
                    }
                }
            }
                .onAppear {
                if name.isEmpty {
                    name = VideoPattern.suggestedName(
                        existing: store.items
                    )
                }
            }
                .onChange(of: pickerItem) { _, item in
                if let item {
                    start(item)
                }
            }
                .onDisappear {
                if !showPlans {
                    stop()
                }
            }
                .sheet(isPresented: $showPlans) {
                PlanPaywallView()
            }
                .alert(
                "完成動画から読み取る",
                isPresented: Binding(
                    get: { message != nil },
                    set: { if !$0 { message = nil } }
                )
            ) {
                Button("OK") {
                    message = nil
                }
            } message: {
                Text(message ?? "")
            }
        }
    }

    private var introduction: some View {
        VStack(spacing: 22) {
            Image(systemName: "captions.bubble.fill")
                .font(VM.Font.largeTitle)
                .imageScale(.large)
                .foregroundStyle(VM.Palette.accent)

            Text("いつもの字幕を見つけます")
                .font(VM.Font.title)
                .foregroundStyle(VM.Palette.textPrimary)

            Text("以前に作った動画を1本選んでください。字幕の位置・大きさ・色を調べて、新しい動画に使えるようにします。")
                .font(VM.Font.body)
                .multilineTextAlignment(.center)

            Label(
                "動画の分析はこのiPhoneの中で行います",
                systemImage: "lock.shield"
            )
                .font(VM.Font.caption)

            Text("ポイントは使いません")
                .font(VM.Font.body.weight(.semibold))
                .foregroundStyle(VM.Palette.success)

            picker
                .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))

            Text("字幕が何度か変わる動画がおすすめです。フォントやアニメーションは完全には再現できません。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
                .multilineTextAlignment(.center)
        }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
    }

    private var picker: some View {
        PhotosPicker(
            selection: $pickerItem,
            matching: .videos,
            preferredItemEncoding: .current
        ) {
            Label(
                analysis == nil
                    ? String(localized: "お手本の動画を選ぶ")
                    : String(localized: "別の動画を選ぶ"),
                systemImage: "film"
            )
                .frame(maxWidth: .infinity, minHeight: 44)
        }
            .disabled(busy || saving)
    }

    private var progressSection: some View {
        VStack(spacing: 18) {
            if loadingMovie {
                ProgressView()
                    .tint(VM.Palette.robot)

                Text("動画を読み込んでいます")

                Text("iCloudにある動画は時間がかかることがあります")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            } else {
                ProgressView(value: progress)
                    .tint(VM.Palette.robot)

                Text(progress < 0.5 ? String(localized:"字幕の位置と色を調べています") :
                    String(localized:"場面の切り替わり・色合い・音量を調べています"))

                Text("\(Int((progress * 100).rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(VM.Palette.textSecondary)
            }

            Button("やめる") {
                stop()
            }
                .buttonStyle(VMSecondaryButtonStyle())
        }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
    }

    @ViewBuilder
    private func resultSection(
        _ result: ReferenceCaptionAnalysis
    ) -> some View {
        if let found = result.candidate {
            if found.reliable {
                Label(
                    "字幕の候補が見つかりました",
                    systemImage: "checkmark.circle.fill"
                )
                    .font(VM.Font.heading)
                    .foregroundStyle(VM.Palette.success)
            } else {
                Label(
                    "字幕の候補を確認してください",
                    systemImage: "exclamationmark.circle"
                )
                    .font(VM.Font.heading)
                    .foregroundStyle(VM.Palette.warning)
            }

            Text("\(found.frameCount) コマで似た位置に文字がありました")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)

            if found.color == nil {
                Text("文字の色は判断できなかったため、白を仮に選んでいます。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.warning)
            }
        } else {
            Label(
                "繰り返し出る字幕を見つけられませんでした",
                systemImage: "exclamationmark.triangle"
            )
                .foregroundStyle(VM.Palette.warning)

            Text("お手本を見ながら、下の設定で自分で合わせられます。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
        }

        HStack(alignment: .top, spacing: VM.Space.m) {
            VStack(spacing: 6) {
                Text("お手本")
                    .font(VM.Font.caption.bold())

                Image(uiImage: result.image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            VStack(spacing: 6) {
                Text("新しい字幕の見本")
                    .font(VM.Font.caption.bold())

                ReferenceCaptionPreview(
                    style: style,
                    width: result.width,
                    height: result.height
                )
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: 280)
            }
        }

        Divider()

        Text("字幕の見た目")
            .font(VM.Font.heading)

        Picker("文字の色", selection: $style.color) {
            ForEach(SubtitleColor.allCases) { color in
                Text(color.displayName).tag(color)
            }
        }
            .pickerStyle(.segmented)

        VStack(alignment: .leading, spacing: 6) {
            Text("文字の大きさ")

            Slider(
                value: $style.sizeRatio,
                in: SubtitleStyle.sizeRange
            )
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("上下の位置")

            Slider(
                value: $style.offsetY,
                in: -0.45...0.45
            )
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("左右の位置")

            Slider(
                value: $style.offsetX,
                in: -0.4...0.4
            )
        }

        Toggle(
            "太い縁取り",
            isOn: Binding(
                get: { style.template == .outlineBig },
                set: { enabled in
                    let wasThick = style.template == .outlineBig

                    guard enabled != wasThick else { return }

                    let size = enabled
                        ? style.sizeRatio / 1.25
                        : style.sizeRatio * 1.25

                    style.sizeRatio = min(
                        max(size, SubtitleStyle.sizeRange.lowerBound),
                        SubtitleStyle.sizeRange.upperBound
                    )

                    style.template = enabled ? .outlineBig : .plain
                }
            )
        )

        Toggle("背景", isOn: $style.hasBackground)

        Button("読み取った見た目に戻す") {
            style = result.suggestedStyle

            if result.candidate == nil {
                style.position = .center
                style.offsetY = 0.22
                style.offsetX = 0
            }
        }
            .disabled(result.candidate == nil)

        Divider()

        Picker("画面の比率", selection: $aspect) {
            ForEach(CanvasAspect.allCases) { item in
                Text(item.displayName).tag(item)
            }
        }
            .pickerStyle(.menu)

        TextField("型の名前", text: $name)
            .textFieldStyle(.roundedBorder)
            .onChange(of: name) { _, value in
            if value.count > 48 {
                name = String(value.prefix(48))
            }
        }

        if let r = result.rhythm {
            Text("冒頭から約 \(Int(ceil(r.seconds))) 秒を分析").font(VM.Font.heading)
            if let first = r.cuts.first {
                Text("最初の大きな画面変化は約 \(String(format:"%.1f",first)) 秒後")
            }
            if let interval = r.interval, let pace = r.pace {
                let title = pace == .fast ? String(localized:"速め") :
                (pace == .slow ? String(localized:"ゆったり") : String(localized:"標準"))
                Toggle("テンポを使う（\(title)・約 \(String(format:"%.1f",interval)) 秒間隔）",isOn:$usePace)
            } else {
                Text("カットの間隔は判断できませんでした")
            }
            Toggle("お手本の明るさ・色合いを弱めに反映",isOn:$useTone)
            if let db = r.rmsDB {
                Text("音声全体の平均レベル \(Int(db.rounded())) dBFS（RMS）")
            }
            Text("画面の動きもカットに含まれることがあります。曲と声の元の音量は分からないため、音楽は選んでください。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
        }
        Picker("新しい動画のBGM",selection:$musicLevel) {
            Text("おまかせ").tag(Float(-1))
            Text("なし").tag(Float(0))
            Text("小さめ（15%）").tag(Float(0.15))
            Text("標準（30%）").tag(Float(0.30))
            Text("大きめ（50%）").tag(Float(0.50))
        }

        Button {
            save()
        } label: {
            Text("この見た目を保存して使う")
                .font(VM.Font.heading)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
            .buttonStyle(VMPrimaryButtonStyle(fullWidth: true))
            .disabled(
            saving ||
            VideoPattern.validName(name) == nil ||
            store.unavailable
        )

        if store.unavailable {
            Text("保存した型を読み込めませんでした。元のファイルは変更していません。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.danger)

            Button("もう一度読み込む") {
                store.reload()
            }
        }

        picker
            .buttonStyle(VMSecondaryButtonStyle(fullWidth: true))
    }

    private func start(_ item: PhotosPickerItem) {
        stop()

        let token = UUID()
        generation = token
        progress = 0
        busy = true
        loadingMovie = true
        analysis = nil
        useTone = false
        usePace = true
        musicLevel = -1

        Analytics.shared.track("style_import_start")

        work = Task { @MainActor in
            do {
                guard let movie = try await item.loadTransferable(
                    type: ReferenceMovieTransfer.self
                ) else {
                    throw ReferenceCaptionError.invalidVideo
                }

                try Task.checkCancellation()
                guard generation == token else { return }

                loadingMovie = false

                let reader = ReferenceCaptionReader()

                let result = try await reader.read(
                    file: movie.file
                ) { value in
                    guard generation == token else { return }
                    progress = value
                }

                try Task.checkCancellation()
                guard generation == token else { return }

                analysis = result
                style = result.suggestedStyle
                aspect = result.aspect

                if result.candidate == nil {
                    style.position = .center
                    style.offsetY = 0.22
                    style.offsetX = 0
                }

                busy = false
                loadingMovie = false
                work = nil
                pickerItem = nil

                let quality: String

                if let candidate = result.candidate {
                    quality = candidate.reliable ? "strong" : "weak"
                } else {
                    quality = "none"
                }

                Analytics.shared.track(
                    "style_import_done",
                    ["quality": quality]
                )
            } catch is CancellationError {
                guard generation == token else { return }

                busy = false
                loadingMovie = false
                work = nil
                pickerItem = nil
            } catch {
                guard generation == token else { return }

                busy = false
                loadingMovie = false
                work = nil
                pickerItem = nil

                let reason: String

                if let failure = error as? ReferenceCaptionError {
                    message = failure.localizedDescription

                    switch failure {
                        case .invalidVideo:
                        reason = "invalid"
                        case .noFrames:
                        reason = "frames"
                        case .recognitionFailed:
                        reason = "recognition"
                    }
                } else {
                    message = String(localized: "参考動画を読み込めませんでした。写真アプリで再生できるか、空き容量があるか確認してください。")
                    reason = "load"
                }

                Analytics.shared.track(
                    "style_import_failed",
                    ["reason": reason]
                )
            }
        }
    }

    private func stop() {
        let wasBusy = busy

        generation = UUID()
        work?.cancel()
        work = nil
        busy = false
        loadingMovie = false
        progress = 0
        pickerItem = nil

        if wasBusy {
            Analytics.shared.track("style_import_cancelled")
        }
    }

    private func save() {
        guard !saving, !busy, analysis != nil,
        let valid = VideoPattern.validName(name) else {
            return
        }

        let tier = PlanStore.shared.tier

        guard VideoPattern.canAdd(
            count: store.items.count,
            tier: tier
        ) else {
            showPlans = true
            return
        }

        saving = true

        var item = ReferenceCaptionRules.makePattern(name:valid,style:style,aspect:aspect)
        if let r = analysis?.rhythm {
            if useTone { item.referenceTone = [r.brightness,r.warmth,r.saturation] }
            if usePace { item.referencePace = r.pace?.rawValue }
        }
        item.referenceMusic = musicLevel >= 0 ? musicLevel : nil

        do {
            try store.add(item, tier: tier)

            Analytics.shared.track(
                "style_save",
                ["source": "reference"]
            )

            onSaved(item)
        } catch VideoPatternStore.Failure.full {
            saving = false
            showPlans = true
        } catch {
            saving = false
            message = String(localized: "いつもの型を保存できませんでした。端末の空き容量を確認してください。")
        }
    }
}

// MARK: - 既存の字幕描画処理による見本

struct ReferenceCaptionPreview: View {
    let style: SubtitleStyle
    let width: Double
    let height: Double

    private static let context = CIContext(
        options: [.cacheIntermediates: false]
    )

    var body: some View {
        let ratio = CGFloat(max(width, 1) / max(height, 1))

        ZStack {
            LinearGradient(
                colors: [
                    Color(white: 0.22),
                    Color(white: 0.55),
                    Color(white: 0.30)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let rendered = image() {
                Image(uiImage: rendered)
                    .resizable()
                    .scaledToFit()
            }
        }
            .aspectRatio(ratio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel("字幕の見本")
    }

    private func image() -> UIImage? {
        let scale = 720 / max(width, height, 1)

        let size = CGSize(
            width: max(1, (width * scale).rounded()),
            height: max(1, (height * scale).rounded())
        )

        let example = String(localized: "今日のおすすめ")

        guard let image = SubtitleRenderer.positioned(
            lines: [example],
            words: [],
            originalText: example,
            time: 0.5,
            cueStart: 0,
            cueEnd: 2,
            style: style,
            renderSize: size,
            letterboxBar: 0,
            placement: nil
        ) else {
            return nil
        }

        let bounds = CGRect(origin: .zero, size: size)

        let transparent = CIImage(
            color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)
        )
            .cropped(to: bounds)

        let result = image.composited(over: transparent)

        guard let cg = Self.context.createCGImage(
            result,
            from: bounds
        ) else {
            return nil
        }

        return UIImage(cgImage: cg)
    }
}
