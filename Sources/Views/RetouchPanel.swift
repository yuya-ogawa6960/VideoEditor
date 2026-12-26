import SwiftUI

// =====================================================================
// レタッチのパネル(クリップの「AI」、画質補正のとなり)。
// 顔 / メイク / 体型 を切り替えて、それぞれのスライダーで強さを決める(0 = 何もしない)。
// 顔はプレビューのたびに自動で探す。かんたんな美肌は「画質補正」にある。
// パネルを開いている間は合成を作り直さず(player.beginInteraction)、値をいまの映像に直接入れる
// (player.setLiveRetouch)。再生したまま動かして確かめられ、止めているときはそのコマを描き直す。
// 閉じたときに 1 回だけ作り直す(endInteraction)。
// =====================================================================

struct EditorRetouchPanel: View {
    @Binding var clip: Clip
    let player: PlayerController

    @State private var group: RetouchGroup = .face
    /// beginInteraction を呼んだままか(onAppear が続けて来ても 1 回だけにする)
    @State private var holdsInteraction = false

    private func binding(_ keyPath: WritableKeyPath<ClipRetouch, Double>) -> Binding<Double> {
        Binding<Double>(get: { clip.retouch[keyPath: keyPath] },
                        set: { value in
                            clip.retouch[keyPath: keyPath] = value
                            pushLive()
                        })
    }

    private var lipColorBinding: Binding<String> {
        Binding<String>(get: { clip.retouch.lipColorHex },
                        set: { value in
                            clip.retouch.lipColorHex = value
                            pushLive()
                        })
    }

    /// いまの値を再生中の映像にそのまま入れる(合成の作り直しを待たない)
    private func pushLive() {
        player.setLiveRetouch(clip.retouch, for: clip.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ForEach(RetouchGroup.allCases) { item in
                    EditorChip(title: item.displayName, isSelected: group == item) {
                        group = item
                    }
                }
                Spacer(minLength: 0)
            }

            switch group {
            case .face:
                slider(String(localized: "小顔"), \.slimFace)
                slider(String(localized: "目を大きく"), \.bigEyes)
                slider(String(localized: "鼻を細く"), \.slimNose)
                slider(String(localized: "口角アップ"), \.smile)
            case .makeup:
                slider(String(localized: "リップ"), \.lip)
                lipColors
                slider(String(localized: "チーク"), \.blush)
                slider(String(localized: "歯を白く"), \.whitenTeeth)
            case .body:
                slider(String(localized: "スリム"), \.slimBody)
                slider(String(localized: "脚長"), \.longLegs)
                ClipFXHint(text: String(localized: "全身が写っている動画で使います。まわりの背景も少し動きます。"))
            }

            HStack {
                // 顔・メイクは、顔が見つからないコマでは何も変わらない(壊れていると思われていた)。体型は上に専用の説明がある
                Text(group == .body
                     ? String(localized: "顔は自動で探します。再生しながら動かして確かめられます")
                     : String(localized: "顔が正面から写っている場面で効きます。変わらないときは、顔が見える所まで再生位置を動かしてください"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                EditorChip(title: String(localized: "リセット"), isSelected: false) {
                    clip.retouch.reset(group)
                    pushLive()
                }
                .disabled(clip.retouch.isZero(group))
                .opacity(clip.retouch.isZero(group) ? 0.4 : 1)
            }
        }
        .padding(.top, 6)
        .onAppear {
            if !holdsInteraction {
                holdsInteraction = true
                player.beginInteraction()
            }
            pushLive()
        }
        .onDisappear {
            // 閉じたら 1 回だけ合成を作り直す(新しい合成は snapshot の値で描くので、直接入れた値は要らなくなる)
            if holdsInteraction {
                holdsInteraction = false
                player.endInteraction()
            }
        }
    }

    private func slider(_ title: String, _ keyPath: WritableKeyPath<ClipRetouch, Double>) -> some View {
        EditorSliderRow(title: title,
                        value: binding(keyPath),
                        range: 0...1,
                        display: "\(Int((clip.retouch[keyPath: keyPath] * 100).rounded()))")
    }

    /// リップの色(候補 + 自由に選ぶ)
    private var lipColors: some View {
        HStack(spacing: 0) {
            ForEach(Array(ClipRetouch.lipPresets.enumerated()), id: \.element) { index, hex in
                let selected = clip.retouch.lipColorHex.uppercased() == hex.uppercased()
                Button {
                    EditorHaptics.tap()
                    clip.retouch.lipColorHex = hex
                    // 色を選んだら、リップが 0 のときは見えるようにする
                    if clip.retouch.lip < 0.001 { clip.retouch.lip = 0.5 }
                    pushLive()
                } label: {
                    Circle()
                        .fill(EditorColorHex.color(hex))
                        .frame(width: 24, height: 24)
                        .overlay(Circle().stroke(VM.Palette.ink, lineWidth: selected ? 2 : 0))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("リップの色 \(index + 1)"))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            ColorPicker("", selection: EditorColorHex.binding(lipColorBinding), supportsOpacity: false)
                .labelsHidden()
                .frame(width: 32)
                .padding(.leading, 6)
            Spacer(minLength: 0)
        }
    }
}
