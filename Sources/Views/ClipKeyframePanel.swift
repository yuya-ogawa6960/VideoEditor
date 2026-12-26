import SwiftUI

// =====================================================================
// メインクリップのキーフレームのパネル(クリップの「モーション」→「キーフレーム」)。
// 再生位置にキーを置き、位置・大きさ・回転はプレビューを指で動かして決める(PreviewClipKeyframeGesture.swift)。
// 数値のスライダーは「数値で直す」に畳んである。不透明度はスライダー。
// キーが無い位置で値を変えると、その位置にキーが自動で入る(CapCut と同じ)。
// キーの時刻は、チップで選ぶ → 再生位置を動かす → 「再生位置へ移す」で変える(消して作り直さなくてよい)。
// キーの時刻は元素材上の秒(ClipKeyframeModels.swift)。表示はクリップの先頭からの秒。
// =====================================================================

struct EditorClipKeyframePanel: View {
    let project: EditorProject
    let player: PlayerController
    @Binding var clip: Clip

    @State private var selectedID: UUID?

    /// 出力タイムライン上のクリップの範囲
    private var range: ClosedRange<Double> {
        ClipFXTimeline.range(of: clip.id, in: project) ?? 0...max(0, clip.outputDuration)
    }

    /// 再生位置の、クリップの先頭からの出力秒(範囲内に丸める)
    private func playheadOffset(in range: ClosedRange<Double>) -> Double {
        min(max(player.currentTime - range.lowerBound, 0), max(0, clip.outputDuration))
    }

    /// 再生位置の元素材上の秒
    private func playheadSource(in range: ClosedRange<Double>) -> Double {
        let source = clip.sourceTime(atOutputOffset: playheadOffset(in: range))
        return min(max(source, clip.startTime), clip.endTime)
    }

    /// キーのクリップ先頭からの出力秒
    private func offset(of key: Keyframe) -> Double {
        clip.outputOffset(atSourceTime: key.time)
    }

    /// 再生位置にあるキー(KeyframeEditing.sameTimeTolerance 秒以内。出力の秒で比べる)
    private func keyAtPlayhead(in range: ClosedRange<Double>) -> Keyframe? {
        let here = playheadOffset(in: range)
        return clip.visibleKeyframes.first { abs(offset(of: $0) - here) < KeyframeEditing.sameTimeTolerance }
    }

    /// チップの表示時刻。速度カーブから毎コマ計算し直さない。
    private struct DisplayKey: Identifiable {
        let key: Keyframe
        let offset: Double
        var id: UUID { key.id }
    }

    var body: some View {
        let currentClip = clip
        let r = range
        let prepared = Clip.PreparedPlayback(currentClip)
        let visible = currentClip.visibleKeyframes.map { key in
            DisplayKey(key: key, offset: prepared.outputOffset(atSourceTime: key.time))
        }
        let selectedKey = visible.first { $0.id == selectedID }

        EditorPlaybackContent(player: player) { time, _ in
            controls(time: time, range: r, prepared: prepared,
                visible: visible, selectedKey: selectedKey)
        }
    }

    @ViewBuilder
    private func controls(time: Double,
        range r: ClosedRange<Double>,
        prepared: Clip.PreparedPlayback,
        visible: [DisplayKey],
        selectedKey: DisplayKey?) -> some View {
        let here = prepared.clampedOffset(timelineTime: time, start: r.lowerBound)
        let tolerance = KeyframeEditing.sameTimeTolerance
        let atPlayhead = visible.first { abs($0.offset - here) < tolerance }?.key
        let previous = visible.last { $0.offset < here - tolerance }?.key
        let next = visible.first { $0.offset > here + tolerance }?.key
        let source = atPlayhead?.time ?? prepared.clampedSource(
            timelineTime: time, start: r.lowerBound
        )
        let value = prepared.keyframeValue(atSourceTime: source)
        let raw = time - r.lowerBound
        let inside = raw >= -tolerance && raw <= prepared.duration + tolerance

        VStack(alignment: .leading, spacing: 14) {
            // 前へ / 追加・削除 / 次へ(テキスト・オーバーレイのキーフレームと同じ並び)
            HStack(spacing: 6) {
                navigationButton(systemImage: "chevron.left", target: previous, range: r,
                                 label: String(localized: "前のキーフレーム"))
                Button {
                    EditorHaptics.tap()
                    if let atPlayhead {
                        clip.keyframes.removeAll { $0.id == atPlayhead.id }
                        if selectedID == atPlayhead.id { selectedID = nil }
                    } else {
                        addAtPlayhead(range: r)
                    }
                } label: {
                    Image(systemName: atPlayhead == nil ? "plus.diamond" : "diamond.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(atPlayhead == nil ? VM.Palette.ink : VM.Palette.accentInk)
                        .frame(width: 52, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(atPlayhead == nil ? String(localized: "キーフレームを追加") : String(localized: "キーフレームを削除"))
                navigationButton(systemImage: "chevron.right", target: next, range: r,
                                 label: String(localized: "次のキーフレーム"))
                Text(verbatim: String(format: "%.2fs", here))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(VM.Palette.textSecondary)
                Spacer()
                if prepared.hasKeys {
                    Button(role: .destructive) {
                        EditorHaptics.tap()
                        clip.keyframes.removeAll()
                        selectedID = nil
                    } label: {
                        Text("すべて削除")
                            .font(.caption)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(VM.Palette.danger.opacity(0.85))
                }
            }

            // いちばん分かりやすい決め方(プレビューを指で動かす)を先に出す
            EditorFingerHint(text: String(localized: "プレビューをドラッグで移動、2 本指で拡大・回転。再生位置にキーフレームが入ります"))

            if !visible.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(visible) { item in
                            chip(item, range: r, isCurrent: item.id == atPlayhead?.id)
                        }
                    }
                }
            }

            if let selectedKey {
                moveRow(from: selectedKey.offset, range: r, here: here, inside: inside)
            }

            // 値(キーがある位置ならそのキー、無い位置なら変えたときにキーを入れる)
            EditorSliderRow(title: String(localized: "不透明度"),
                value: valueBinding(value, range: r,
                                                get: { $0.opacity },
                                                set: { $0.opacity = min(max($1, 0), 1) }),
                            range: 0...1,
                            display: "\(Int((value.opacity * 100).rounded()))%")

            EditorNumbersDisclosure {
                EditorSliderRow(title: String(localized: "横位置"),
                    value: valueBinding(value, range: r,
                                                    get: { $0.center.x - 0.5 },
                                                    set: { $0.center.x = min(max($1, -1), 1) + 0.5 }),
                                range: -1...1,
                                display: String(format: "%+.2f", value.center.x - 0.5))
                EditorSliderRow(title: String(localized: "縦位置"),
                    value: valueBinding(value, range: r,
                                                    get: { $0.center.y - 0.5 },
                                                    set: { $0.center.y = min(max($1, -1), 1) + 0.5 }),
                                range: -1...1,
                                display: String(format: "%+.2f", value.center.y - 0.5))
                EditorSliderRow(title: String(localized: "大きさ"),
                    value: valueBinding(value, range: r,
                                                    get: { $0.scale },
                                                    set: { $0.scale = min(max($1, 0.2), 4) }),
                                range: 0.2...4,
                                display: String(format: "%.2fx", value.scale))
                EditorSliderRow(title: String(localized: "回転"),
                    value: valueBinding(value, range: r,
                                                    get: { $0.rotation },
                                                    set: { $0.rotation = min(max($1, -180), 180) }),
                                range: -180...180,
                                display: String(format: "%.0f°", value.rotation))
            }

            if let atPlayhead {
                VStack(alignment: .leading, spacing: 6) {
                    EditorSectionTitle(title: String(localized: "イージング"))
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(KeyframeEasing.allCases) { easing in
                                EditorChip(title: easing.displayName, isSelected: atPlayhead.easing == easing) {
                                    setEasing(easing, for: atPlayhead.id)
                                }
                            }
                        }
                    }
                }
            }

            HStack {
                Spacer()
                EditorChip(title: String(localized: "この位置を元に戻す"), isSelected: false) {
                    edit(range: r) { $0 = ClipKeyframeTrack.identity }
                }
                    .disabled(!prepared.hasKeys)
                    .opacity(prepared.hasKeys ? 1 : 0.4)
            }
        }
        .padding(.top, 6)
    }

    // MARK: 操作

    private func navigationButton(systemImage: String, target: Keyframe?, range: ClosedRange<Double>, label: String) -> some View {
        Button {
            guard let target else { return }
            EditorHaptics.tap()
            selectedID = target.id
            player.seek(to: range.lowerBound + offset(of: target))
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(target == nil ? VM.Palette.ink.opacity(0.25) : VM.Palette.ink)
        .disabled(target == nil)
        .accessibilityLabel(label)
    }

    /// キーの時刻のチップ(押すとその時刻へ移動する)
    private func chip(_ item: DisplayKey, range: ClosedRange<Double>, isCurrent: Bool) -> some View {
        let keyframe = item.key
        let isSelected = isCurrent || keyframe.id == selectedID
        return Button {
            EditorHaptics.tap()
            selectedID = keyframe.id
            player.seek(to: range.lowerBound + item.offset)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "diamond.fill")
                    .font(.system(size: 9))
                Text(verbatim: String(format: "%.2fs", item.offset))
                    .font(.caption)
                    .monospacedDigit()
            }
            .foregroundStyle(isSelected ? VM.Palette.onInk : VM.Palette.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isSelected ? VM.Palette.ink : VM.Palette.ink.opacity(0.1), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 再生位置がクリップの範囲の中にあるか。外にあると playheadOffset は端(先頭か終わり)に丸められるので、
    /// そのまま移すと、選んだキーが思っていない端へ行ってしまう
    private func playheadIsInside(_ range: ClosedRange<Double>) -> Bool {
        let raw = player.currentTime - range.lowerBound
        return raw >= -KeyframeEditing.sameTimeTolerance
            && raw <= max(0, clip.outputDuration) + KeyframeEditing.sameTimeTolerance
    }

    /// 選んだキーの時刻を変える行。チップで選ぶ → 再生位置を動かす → 「再生位置へ移す」。
    /// 動きを速く・遅くしたいときに、キーを消して作り直さなくてよいようにする。
    /// 押せないとき(再生位置がそのキーの上・クリップの外)は、理由を下に出す
    private func moveRow(from: Double, range: ClosedRange<Double>,
        here: Double, inside: Bool) -> some View {
        let onKey = abs(from - here) < KeyframeEditing.sameTimeTolerance
        let canMove = inside && !onKey
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                EditorPillButton(title: String(localized: "再生位置へ移す"), systemImage: "arrow.right.to.line") {
                    moveSelectedToPlayhead(range: range)
                }
                .disabled(!canMove)
                .opacity(canMove ? 1 : 0.4)
                if canMove {
                    // どのキーがどこへ移るか(選んだキーの時刻 → 再生位置。白いチップが 2 つあるときも分かるように)
                    Text(verbatim: String(format: "%.2fs → %.2fs", from, here))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(VM.Palette.textSecondary)
                }
                Spacer()
            }
            if !canMove {
                Text(inside
                     ? String(localized: "再生位置を動かしてから押すと、選んだキーフレームがその位置へ移ります")
                     : String(localized: "再生位置がこのクリップの外にあります。クリップの中へ動かしてください"))
                    .font(.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 選んだキーを再生位置へ移す(値・イージング・id はそのまま、時刻だけ変える)。
    /// 時刻は元素材上の秒で、トリミング範囲の中(playheadSource)。
    /// 移す先に別のキーがあれば(出力の秒で sameTimeTolerance 以内)、そのキーは消して置き換える(同じ時刻にキーを 2 つ置かない)。
    /// 取り消しは、このパネルのほかの操作(追加・削除・スライダー)と同じく、パネルを開いたときの記録で戻る
    private func moveSelectedToPlayhead(range: ClosedRange<Double>) {
        guard playheadIsInside(range), let id = selectedID,
              var moved = clip.keyframes.first(where: { $0.id == id }) else { return }
        let here = playheadOffset(in: range)
        guard abs(offset(of: moved) - here) >= KeyframeEditing.sameTimeTolerance else { return }
        // 書く時刻と再生位置がずれないように、再生中なら止める
        if player.isPlaying { player.pause() }
        // 移す先にあるキー。トリミング範囲の中のキーだけを比べる
        // (範囲の外のキーまで比べると、出力の秒が端に丸まるので、端の近くへ移したときにまとめて消してしまう)
        var replaced: [UUID] = []
        for key in clip.visibleKeyframes where key.id != id {
            if abs(offset(of: key) - here) < KeyframeEditing.sameTimeTolerance {
                replaced.append(key.id)
            }
        }
        moved.time = playheadSource(in: range)
        var keys = clip.keyframes
        keys.removeAll { $0.id == id || replaced.contains($0.id) }
        keys.append(moved)
        keys.sort { $0.time < $1.time }
        clip.keyframes = keys
    }

    /// スライダー用: 再生位置の値を読み、変えたら再生位置のキーに書く
    private func valueBinding(_ displayed: KeyframeInterpolator.Value,
        range: ClosedRange<Double>,
        get: @escaping (KeyframeInterpolator.Value) -> Double,
        set: @escaping (inout KeyframeInterpolator.Value, Double) -> Void) -> Binding<Double> {
        Binding<Double>(
            get: { get(displayed) },
            set: { newValue in
                edit(range: range) { set(&$0, newValue) }
            }
        )
    }

    /// 再生位置のキーの値を変える(無ければ、いまの補間値からキーを作る)
    private func edit(range: ClosedRange<Double>, _ change: (inout KeyframeInterpolator.Value) -> Void) {
        // 書く時刻と再生位置がずれないように、再生中なら止める
        if player.isPlaying { player.pause() }
        let existing = keyAtPlayhead(in: range)
        let time = existing?.time ?? playheadSource(in: range)
        var value = clip.keyframeValue(atSourceTime: time)
        change(&value)
        var key = Keyframe(time: time,
                           center: value.center,
                           scale: value.scale,
                           rotation: value.rotation,
                           opacity: value.opacity)
        var keys = clip.keyframes
        if let existing {
            key.id = existing.id
            key.easing = existing.easing
            keys.removeAll { $0.id == existing.id }
        }
        keys.append(key)
        keys.sort { $0.time < $1.time }
        clip.keyframes = keys
        selectedID = key.id
    }

    /// 再生位置に、いまの値のキーを置く
    private func addAtPlayhead(range: ClosedRange<Double>) {
        edit(range: range) { _ in }
    }

    private func setEasing(_ easing: KeyframeEasing, for id: UUID) {
        guard let i = clip.keyframes.firstIndex(where: { $0.id == id }) else { return }
        clip.keyframes[i].easing = easing
    }
}
