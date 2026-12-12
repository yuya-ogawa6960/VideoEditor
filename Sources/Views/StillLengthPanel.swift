import SwiftUI

// =====================================================================
// 写真(静止画クリップ)の「長さ」パネル。
// 写真には速度が無いので、速度のパネル(EditorPanel.speed)と同じ枠に出す(ContentView.panelContent)。
// 長さは 0.1〜60 秒。ゆっくりズーム(写真がもともと持っているアニメーションのズームイン・ズームアウト)もここで選べる。
// どちらも「全部の写真に適用」で、ほかの写真にも同じ値を入れられる。
// =====================================================================

struct EditorStillLengthPanel: View {
    let project: EditorProject
    @Binding var clip: Clip

    /// 長さを試している間の控え(速度のパネルと同じやり方。SpeedTrialBase)
    @State private var trial: SpeedTrialBase? = nil
    /// 「全部の写真に適用」のあとに出す一言
    @State private var appliedNote: String? = nil

    /// 写真の長さの下限・上限(秒)
    static let minimumLength: Double = 0.1
    static let maximumLength: Double = 60

    private let presets: [Double] = [0.1, 0.2, 0.5, 1, 2, 3, 4, 5, 10]

    private var length: Double {
        max(0, clip.endTime - clip.startTime)
    }

    /// 写真(静止画クリップ)の数。カラーの画面・フレーム保持も同じ仲間
    private var stillCount: Int {
        project.clips.filter { $0.isStill }.count
    }

    private static func clamped(_ seconds: Double) -> Double {
        let safe: Double = seconds.isFinite ? seconds : 4
        let rounded: Double = (safe * 100).rounded() / 100
        return min(max(rounded, minimumLength), maximumLength)
    }

    private static func secondsText(_ seconds: Double) -> String {
        let number: String = seconds < 10 && abs(seconds - seconds.rounded()) > 0.001
            ? String(format: "%.1f", seconds)
            : String(format: "%.0f", seconds)
        return String(localized: "\(number) 秒")
    }

    /// 長さを変えると後ろがずれるので、字幕・テキスト・オーバーレイなども一緒に動かす(速度のパネルと同じ)
    private func setLength(_ seconds: Double) {
        let value: Double = Self.clamped(seconds)
        appliedNote = nil
        trial = SpeedTrialBase.apply(trial, project: project, clipID: clip.id) {
            $0.endTime = min($0.duration, $0.startTime + value)
            Self.fitSlowZoom(&$0)
        }
    }

    /// いまの写真の長さを、ほかの写真にも入れる
    private func applyLengthToAll() {
        let value: Double = Self.clamped(length)
        let layout = project.captureClipLayout()
        var count = 0
        for i in project.clips.indices where project.clips[i].isStill {
            let start: Double = project.clips[i].startTime
            project.clips[i].endTime = min(project.clips[i].duration, start + value)
            Self.fitSlowZoom(&project.clips[i])
            count += 1
        }
        project.rippleTimelineItems(from: layout, keepingAudioLength: true)
        // 控えは作り直す(ほかの写真の長さも変わったので)
        trial = nil
        appliedNote = String(localized: "\(count) 枚の写真を \(Self.secondsText(value)) にしました")
    }

    // MARK: ゆっくりズーム

    /// いまのゆっくりズーム(.none / .zoomIn / .zoomOut)。写真では、アニメーションのズームが全体にゆっくりかかる
    private var slowZoom: ClipAnimationType {
        Self.slowZoomType(of: clip)
    }

    private static func slowZoomType(of clip: Clip) -> ClipAnimationType {
        let a = clip.animation
        if a.inType == .zoomIn || a.outType == .zoomIn { return .zoomIn }
        if a.inType == .zoomOut || a.outType == .zoomOut { return .zoomOut }
        return .none
    }

    /// 長さを変えたら、ゆっくりズームのかかる時間も合わせる(6 秒まで)。ズームが無ければ何もしない
    private static func fitSlowZoom(_ clip: inout Clip) {
        guard clip.animation.inType == .zoomIn || clip.animation.inType == .zoomOut else { return }
        let shown: Double = max(0.1, clip.endTime - clip.startTime)
        clip.animation.inDuration = min(shown, 6)
    }

    private static func setSlowZoom(_ type: ClipAnimationType, on clip: inout Clip) {
        // アウト側に入っているズームも同じ扱いなので、先に外す
        if clip.animation.outType == .zoomIn || clip.animation.outType == .zoomOut {
            clip.animation.outType = .none
        }
        if type == .zoomIn || type == .zoomOut {
            clip.animation.inType = type
            // 「ゆっくり」なので、写真の長さいっぱい(6 秒まで)かける。スライドショーと同じ
            let shown: Double = max(0.1, clip.endTime - clip.startTime)
            clip.animation.inDuration = min(shown, 6)
        } else if clip.animation.inType == .zoomIn || clip.animation.inType == .zoomOut {
            clip.animation.inType = .none
        }
    }

    private func chooseSlowZoom(_ type: ClipAnimationType) {
        appliedNote = nil
        var updated: Clip = clip
        Self.setSlowZoom(type, on: &updated)
        clip = updated
    }

    /// いまの写真のゆっくりズームを、ほかの写真にも入れる
    private func applyZoomToAll() {
        let type: ClipAnimationType = slowZoom
        var count = 0
        for i in project.clips.indices where project.clips[i].isStill {
            var updated: Clip = project.clips[i]
            Self.setSlowZoom(type, on: &updated)
            project.clips[i] = updated
            count += 1
        }
        trial = nil
        appliedNote = String(localized: "\(count) 枚の写真のゆっくりズームをそろえました")
    }

    private func zoomTitle(_ type: ClipAnimationType) -> String {
        switch type {
        case .zoomIn: return String(localized: "ズームイン")
        case .zoomOut: return String(localized: "ズームアウト")
        default: return String(localized: "なし")
        }
    }

    var body: some View {
        let current: Double = length
        let zoom: ClipAnimationType = slowZoom
        let many: Bool = stillCount > 1
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("長さ")
                    .font(.caption)
                Spacer()
                Text(Self.secondsText(current))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(presets, id: \.self) { preset in
                        EditorChip(title: Self.secondsText(preset),
                                   isSelected: abs(current - preset) < 0.005) {
                            setLength(preset)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                EditorPillButton(title: "0.1", systemImage: "minus") {
                    setLength(current - 0.1)
                }
                EditorPillButton(title: "0.1", systemImage: "plus") {
                    setLength(current + 0.1)
                }
                EditorPillButton(title: "1", systemImage: "minus") {
                    setLength(current - 1)
                }
                EditorPillButton(title: "1", systemImage: "plus") {
                    setLength(current + 1)
                }
                Spacer(minLength: 0)
            }

            if many {
                EditorPillButton(title: String(localized: "長さを全部の写真に適用"), systemImage: "photo.stack") {
                    applyLengthToAll()
                }
            }

            EditorSectionTitle(title: String(localized: "ゆっくりズーム"))
            HStack(spacing: 8) {
                EditorChip(title: zoomTitle(.none), isSelected: zoom == .none) {
                    chooseSlowZoom(.none)
                }
                EditorChip(title: zoomTitle(.zoomIn), isSelected: zoom == .zoomIn) {
                    chooseSlowZoom(.zoomIn)
                }
                EditorChip(title: zoomTitle(.zoomOut), isSelected: zoom == .zoomOut) {
                    chooseSlowZoom(.zoomOut)
                }
                Spacer(minLength: 0)
            }

            if many {
                EditorPillButton(title: String(localized: "ズームを全部の写真に適用"), systemImage: "photo.stack") {
                    applyZoomToAll()
                }
            }

            if let note = appliedNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if many {
                Text("「全部の写真に適用」は、カラーの画面・フレーム保持にもかかります")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 6)
    }
}
