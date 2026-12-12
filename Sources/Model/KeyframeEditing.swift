import Foundation

// =====================================================================
// キーフレームの付いた部品(テキスト・モザイク・オーバーレイ)を、プレビュー上の
// ジェスチャーで直すときの書き込み。
//
// キーフレームがあると描画は基本の値(center / scale / rotation)を見ない
// (TextRenderer / MosaicModels / OverlayRenderer)。そのため配置を変えるときは
// 基本の値ではなく、キーフレームに書く。
// キーフレームのパネルを開いていないとき(トラッキング・顔モザイクの結果を指で直すとき)は、
// 動きの形を保ったまま全体を直す(位置の差分は全キーへ。再生位置のキーだけに書くと、
// 約 1/15 秒おきに並んだキーの間で一瞬動いて、すぐ元の道すじへ戻っていた)。
// パネルを開いているとき(perKey)は再生位置のキーに書く。決まりは EditorKeyframePanel の
// addAtPlayhead と同じ: 0.05 秒以内にキーがあれば id・イージングを引き継いで置き換え、
// 無ければ追加する。
// =====================================================================

enum KeyframeEditing {

    /// この幅(秒)以内のキーは「同じ時刻」とみなして置き換える(addAtPlayhead と同じ)
    static let sameTimeTolerance = 0.05

    /// ジェスチャーで変えた配置 value を、ジェスチャー開始時のキーフレーム列 startKeyframes に書いて返す。
    /// - 位置は、start からの差分を全キーに足す(動きの道すじはそのまま、全体が同じだけずれる。キーは増やさない)。
    ///   どの時刻でも、指で置いた分だけ動いた位置に出る。重ねた素材の位置チップ(OverlayClip.keyedFrame)と同じ直し方。
    ///   画面の外へ出たキーも丸めない(丸めると道すじの形が変わり、戻しても元に戻らない)。
    /// - 大きさ・角度は、全キーで同じ値(トラッキングや顔モザイクの結果。scale 1・rotation 0 など)なら
    ///   start からの差分を全キーにかけて動きの形を保つ(キーは増やさない)。
    ///   キーごとに違う(アニメーションしている)なら時刻 time(部品の開始からの相対秒)のキーだけに書く。
    /// start は time での補間値(ジェスチャーの始まりの値)。何度呼んでも同じ結果になるので、
    /// ジェスチャー中は毎回 startKeyframes から作り直して渡す(差分を積み重ねない)。
    /// perKey: キーフレームのパネルを開いている(動きを作っている)ときは true。変わった値はすべて時刻 time のキーへ書き
    /// (位置・大きさ・角度とも全キーにかけない。2 本指で大きさを変えると、その時刻だけ大きくなる)、キーが無ければ最初のキーを作る
    static func applying(_ value: KeyframeInterpolator.Value,
                         from start: KeyframeInterpolator.Value,
                         at time: Double,
                         to startKeyframes: [Keyframe],
                         perKey: Bool = false) -> [Keyframe] {
        var keyframes = startKeyframes.sorted { $0.time < $1.time }
        guard !keyframes.isEmpty || perKey else { return keyframes }

        let centerDX = value.center.x - start.center.x
        let centerDY = value.center.y - start.center.y
        let centerChanged = abs(centerDX) > 1e-9 || abs(centerDY) > 1e-9
        let scaleRatio = value.scale / max(start.scale, 0.001)
        let scaleChanged = abs(scaleRatio - 1) > 1e-9
        let rotationDelta = value.rotation - start.rotation
        let rotationChanged = abs(rotationDelta) > 1e-9

        if perKey {
            guard centerChanged || scaleChanged || rotationChanged else { return keyframes }
            return replacingKey(at: time, with: value, in: keyframes)
        }

        // 位置は差分を全キーへ(道すじごと同じだけずらす)。再生位置のキーだけに書くと、トラッキングのように
        // キーが細かく並んだ部品では、その一瞬だけ動いてすぐ元の道すじへ戻っていた
        if centerChanged {
            for i in keyframes.indices {
                keyframes[i].center = NormalizedPoint(x: keyframes[i].center.x + centerDX,
                                                      y: keyframes[i].center.y + centerDY)
            }
        }

        // 大きさ・角度が全キーで同じなら、差分を全キーへ
        // 追跡の結果(一定の速さのキーが細かく並ぶ)は、大きさがキーごとに違っても全キーへ掛ける。
        // 「大きさも合わせる」のトラッキングや顔モザイクは大きさのキーが変わっていくので、再生位置のキーだけに書くと
        // その一瞬だけ大きくなって、すぐ元の大きさへ戻っていた
        let trackedKeys = keyframes.count >= 4 && keyframes.allSatisfy { $0.easing == .linear }
        let uniformScale = isUniform(keyframes.map { $0.scale }) || trackedKeys
        if uniformScale, scaleChanged {
            for i in keyframes.indices {
                keyframes[i].scale = keyframes[i].scale * scaleRatio
            }
        }
        let uniformRotation = isUniform(keyframes.map { $0.rotation })
        if uniformRotation, rotationChanged {
            for i in keyframes.indices {
                keyframes[i].rotation = normalizedDegrees(keyframes[i].rotation + rotationDelta)
            }
        }

        // キーごとに違う大きさ・角度だけは時刻 time のキーへ。近くにあれば置き換え、無ければ追加。
        // 全キーにかけただけなら、キーは増やさない(イージングの形を変えない)。
        // ここで書くキーの位置 value.center は、上で全キーをずらしたあとの time の補間値と同じ(二重には動かない)
        let needsKey = (scaleChanged && !uniformScale) || (rotationChanged && !uniformRotation)
        guard needsKey else { return keyframes }
        return replacingKey(at: time, with: value, in: keyframes)
    }

    /// 時刻 time のキーとして value を書く。近く(sameTimeTolerance 以内)にあれば id・イージングを引き継いで置き換え、無ければ追加
    private static func replacingKey(at time: Double, with value: KeyframeInterpolator.Value,
                                     in startKeyframes: [Keyframe]) -> [Keyframe] {
        var keyframes = startKeyframes
        var key = Keyframe(time: time,
                           center: value.center,
                           scale: value.scale,
                           rotation: value.rotation,
                           opacity: value.opacity)
        if let i = keyframes.firstIndex(where: { abs($0.time - time) < sameTimeTolerance }) {
            key.id = keyframes[i].id
            key.easing = keyframes[i].easing
            keyframes.remove(at: i)
        }
        keyframes.append(key)
        keyframes.sort { $0.time < $1.time }
        return keyframes
    }

    /// -180 ... 180 に収める
    static func normalizedDegrees(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    private static func isUniform(_ values: [Double]) -> Bool {
        guard let first = values.first else { return true }
        return values.allSatisfy { abs($0 - first) < 1e-6 }
    }
}
