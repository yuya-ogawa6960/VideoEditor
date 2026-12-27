import Foundation

/// 無料編集と端末内の手直しについて、完成した作品から確認できることだけを報告する。
enum AutoEditFreeVerification {
    typealias Request = AutoEditReport.Request
    typealias Result = AutoEditReport.Request.Result

    static func evaluate(
        original: ProjectSnapshot,
        output: ProjectSnapshot,
        settings: AutoEditSettings,
        keeps: [AutoEditShotHint],
        wish: String,
        reading: AutoEditOrder.Reading,
        // 直しのときの、頼まれる前の設定。前から決まっていたことを、いま頼まれてできたことのように並べない
        before: AutoEditSettings? = nil,
        // 長さを頼まれたか(「BGMなしで」のような直しに、「目標 1 分」とは出さない)
        asksLength: Bool = true,
        limit: Double? = nil
    ) -> [Request] {
        var result: [Request] = []
        func isAsked<Value: Equatable>(_ value: KeyPath<AutoEditSettings, Value>) -> Bool {
            before.map { $0[keyPath: value] != settings[keyPath: value] } ?? true
        }

        let actual = CompositionBuilder.playbackDuration(for: output)
        let originalSeconds = CompositionBuilder.playbackDuration(for: original)

        if !asksLength {
            // 頼まれていないので、何も出さない
        } else if actual.isFinite, actual > 0 {
            result.append(
                lengthResult(
                    original: original,
                    output: output,
                    settings: settings,
                    actual: actual,
                    originalSeconds: originalSeconds,
                    limit: limit
                )
            )
        } else {
            result.append(Request(
                    request: String(localized: "長さ"),
                    result: .notDone,
                    note: String(localized: "完成した動画の長さを確認できませんでした。")
                ))
        }

        if settings.pace != .normal, isAsked(\.pace) {
            result.append(
                paceResult(
                    output: output,
                    pace: settings.pace
                )
            )
        }

        let merged = AutoEditScenes.merged(keeps)

        for hint in merged {
            let kept = keepResult(
                hint: hint,
                original: original,
                output: output
            )
            // 直しでは、残せなかったものだけを伝える
            if before == nil || kept.result != .done { result.append(kept) }
        }

        if !isAsked(\.wantsMusic) {
            // 前のまま
        } else if settings.wantsMusic == false {
            let absent = !EditMusic.hasMusic(output)

            result.append(Request(
                    request: String(localized: "BGMなし"),
                    result: absent ? .done : .notDone,
                    note: absent
                        ? String(localized: "BGMは入っていません。")
                        : String(localized: "BGMが残っています。")
                ))
        } else if settings.wantsMusic == true {
            let present = EditMusic.hasMusic(output)

            result.append(Request(
                    request: String(localized: "BGMをつける"),
                    result: present ? .done : .notDone,
                    note: present
                        ? String(localized: "BGMが設定されています。")
                        : String(localized: "BGMを設定できませんでした。")
                ))
        }

        if settings.addTitleCard, before == nil || reading.title != nil {
            let title = settings.titleText
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let found: Bool

            if title.isEmpty {
                found = !output.titleCards.isEmpty
            } else {
                found = output.titleCards.contains {
                    $0.title == title || $0.heading == title
                } || output.textClips.contains { TrendStyle.openingWords($0.text) == TrendStyle.openingWords(title) }
            }

            result.append(Request(
                    request: String(localized: "タイトル"),
                    result: found ? .done : .notDone,
                    note: found
                        ? String(localized: "完成した動画にタイトルがあります。")
                        : String(localized: "指定したタイトルを確認できませんでした。")
                ))
        }

        let input = wish.trimmingCharacters(in: .whitespacesAndNewlines)

        if !input.isEmpty {
            // できなかった頼みを 1 つずつ(できたものまで「対応していません」と言わない)
            let missed = reading.unread + reading.unsupported
            if !missed.isEmpty {
                result += missed.map { name in
                    Request(
                        request: name,
                        result: .notMine,
                        note: reading.unsupported.contains(name)
                            ? String(localized: "編集画面でできます。")
                            : String(localized: "映像や話の意味を見分ける希望には、無料編集では対応していません。")
                    )
                }
            } else {
                result.append(Request(
                        request: input,
                        result: .read,
                        note: String(localized: "上に表示した項目以外は、希望どおりになったか確認できていません。")
                    ))
            }
        }

        return result
    }

    /// AI の答えの「頼みはどうなったか」。曲や字幕は AI ではなくアプリがするので、「できない」と並べない
    static func fromAI(_ requests: [Request]) -> [Request] {
        requests.compactMap { item in
            var shown = item
            shown.request = AutoEditTalk.withoutClipMarks(item.request)
            guard item.result == .notMine else { return shown }
            let own = AutoEditOrder.reading(shown.request)
            // 字幕は、付いたかを確かめて別に出す(captionResult)
            if own.captions != nil { return nil }
            if own.unread.isEmpty, own.unsupported.isEmpty { shown.result = .read }
            return shown
        }
    }

    /// 「字幕を付けて」の結果
    static func captionResult(output: ProjectSnapshot) -> Request {
        let made = !output.subtitles.isEmpty
        return Request(
            request: String(localized: "字幕を付ける"),
            result: made ? .done : .notDone,
            note: made
                ? String(localized: "\(output.subtitles.count) 個の字幕が付いています。")
                : String(localized: "字幕は付いていません。")
        )
    }

    /// limit: いまのプランで書き出せる長さ(秒)。頼まれた長さに近くても、これを超えていたらできたことにしない
    static func lengthResult(
        original: ProjectSnapshot,
        output: ProjectSnapshot,
        settings: AutoEditSettings,
        actual: Double,
        originalSeconds: Double,
        limit: Double? = nil
    ) -> Request {
        let measured = AutoEditOrder.durationText(actual.rounded())
        let requested = settings.targetDuration

        if settings.automaticLength {
            let before = AutoEditOrder.durationText(originalSeconds.rounded())

            return Request(
                request: String(localized: "長さはおまかせ"),
                result: .read,
                note: String(localized: "\(before) から \(measured) にまとめました。")
            )
        }

        if requested <= 0 {
            let assigned = ClipOrigin.assign(
                output.clips,
                to: original.clips
            )

            let present = Set(assigned.compactMap { $0 })
            let count = original.clips.count
            let covered = present.count

            guard count > 0 else {
                return Request(
                    request: String(localized: "全部使う"),
                    result: .notDone,
                    note: String(localized: "元の動画を確認できませんでした。")
                )
            }

            var complete = true

            for (index, clip) in original.clips.enumerated() {
                if clip.isStill {
                    if !present.contains(index) {
                        complete = false
                    }
                    continue
                }

                var ranges: [(start: Double, end: Double)] = []

                for (i, part) in output.clips.enumerated() {
                    guard assigned.indices.contains(i),
                    assigned[i] == index else {
                        continue
                    }

                    ranges.append((
                            start: part.startTime,
                            end: part.endTime
                        ))
                }

                let missing = EditorProject.subtracting(
                    ranges,
                    from: [(
                            start: clip.startTime,
                            end: clip.endTime
                        )],
                    minimumLength: 0.05
                )

                if !missing.isEmpty {
                    complete = false
                }
            }

            let status: Result

            if complete && covered == count {
                status = .done
            } else if covered > 0 {
                status = .partly
            } else {
                status = .notDone
            }

            return Request(
                request: String(localized: "全部使う"),
                result: status,
                note: String(localized: "\(count) 本のうち \(covered) 本を使用しました。完成した長さは \(measured) です。")
            )
        }

        let target = AutoEditOrder.durationText(requested.rounded())

        // 「1分以内に」「1分より長くしないで」
        if let most = settings.most, requested >= most {
            let achieved = actual <= most + 0.04
            // 1 分 0.3 秒を「1 分」と書くと、なぜだめなのか分からない
            let shown = achieved ? measured : AutoEditOrder.durationText(actual.rounded(.up))

            return Request(
                request: String(localized: "\(target) 以内"),
                result: achieved ? .done : .notDone,
                note: String(localized: "完成した長さは \(shown) です。")
            )
        }

        let difference = abs(actual - requested)
        let tolerance = max(0.5, requested * 0.05)
        let isTooLong = limit.map { actual > $0 + 0.5 } ?? false

        let status: Result

        if isTooLong {
            status = .notDone
        } else if difference <= tolerance {
            status = .done
        } else if difference <= max(2, requested * 0.15) {
            status = .partly
        } else {
            status = .notDone
        }

        return Request(
            request: String(localized: "目標 \(target)"),
            result: status,
            note: String(localized: "完成した長さは \(isTooLong ? AutoEditOrder.durationText(actual.rounded(.up)) : measured) です。")
        )
    }

    /// テンポは、完成したカットの平均の長さで確認する。
    /// 1カットだけの動画や、判断材料が足りない場合は達成扱いにしない。
    static func paceResult(
        output: ProjectSnapshot,
        pace: AutoEditPace
    ) -> Request {
        let layout = CompositionBuilder.timelineLayout(for: output)

        let durations = layout.map {
            max(0, $0.end - $0.start)
        }.filter {
            $0.isFinite && $0 > 0.05
        }

        let title = pace == .fast
            ? String(localized: "テンポよく")
            : String(localized: "ゆったり")

        guard durations.count >= 2, pace != .normal else {
            return Request(
                request: title,
                result: .read,
                note: String(localized: "カットの数が少ないため、テンポを判定できません。")
            )
        }

        let mean = durations.reduce(0, +) / Double(durations.count)
        let displayed = String(format: "%.1f", mean)

        let status: Result

        switch pace {
            case .fast:
            status = mean <= 3.5 ? .done : .partly

            case .slow:
            status = mean >= 4.5 ? .done : .partly

            case .normal:
            status = .read
        }

        return Request(
            request: title,
            result: status,
            note: String(localized: "完成した動画の1カットは平均 \(displayed) 秒です。")
        )
    }

    static func keepResult(
        hint: AutoEditShotHint,
        original: ProjectSnapshot,
        output: ProjectSnapshot
    ) -> Request {
        guard let index = original.clips.firstIndex(where: {
                $0.id == hint.clipID
            }) else {
            return Request(
                request: String(localized: "必ず残す場面"),
                result: .notDone,
                note: String(localized: "元の場面を確認できませんでした。")
            )
        }

        let source = original.clips[index]

        let start = max(source.startTime, hint.start)
        let end = min(source.endTime, hint.end)

        let name = String(
            localized: "素材 \(index + 1) の \(SponsorCheck.clock(start)) から \(SponsorCheck.clock(end))"
        )

        guard end > start else {
            return Request(
                request: name,
                result: .notDone,
                note: String(localized: "指定された範囲を確認できませんでした。")
            )
        }

        let assignments = ClipOrigin.assign(
            output.clips,
            to: original.clips
        )

        var used: [(start: Double, end: Double)] = []

        for (i, clip) in output.clips.enumerated() {
            guard assignments.indices.contains(i),
            assignments[i] == index else {
                continue
            }

            if source.isStill {
                return Request(
                    request: name,
                    result: .done,
                    note: String(localized: "指定した写真を使用しました。")
                )
            }

            let from = max(start, clip.startTime)
            let to = min(end, clip.endTime)

            if to > from {
                used.append((start: from, end: to))
            }
        }

        let missing = EditorProject.subtracting(
            used,
            from: [(start: start, end: end)],
            minimumLength: 0.03
        )

        let missingSeconds = missing.reduce(0.0) {
            $0 + max(0, $1.end - $1.start)
        }

        let total = end - start
        let covered = max(0, total - missingSeconds)

        let status: Result
        let note: String

        if used.isEmpty {
            status = .notDone
            note = String(localized: "指定した場面が残っていません。")
        } else if missingSeconds <= 0.03 {
            status = .done
            note = String(localized: "指定した場面がすべて残っています。")
        } else {
            status = .partly
            let percent = Int((covered / total * 100).rounded())
            note = String(localized: "指定した場面の約 \(percent)％が残っています。")
        }

        return Request(
            request: name,
            result: status,
            note: note
        )
    }

    static func quickResult(
        original: ProjectSnapshot,
        before: ProjectSnapshot,
        after: ProjectSnapshot,
        recipe: AutoEditReport.Recipe,
        change: AutoEditTalk.QuickChange
    ) -> [Request] {
        let oldLength = CompositionBuilder.playbackDuration(for: before)
        let newLength = CompositionBuilder.playbackDuration(for: after)

        let oldText = AutoEditOrder.durationText(oldLength.rounded())
        let newText = AutoEditOrder.durationText(newLength.rounded())

        let correctDirection: Bool

        switch change {
            case .shorter, .faster:
            correctDirection = newLength < oldLength - 0.05

            case .longer, .slower:
            correctDirection = newLength > oldLength + 0.05
        }

        var result: [Request] = [
            Request(
                request: change.label,
                result: correctDirection ? .done : .notDone,
                note: String(localized: "\(oldText) から \(newText) に調整しました。")
            )
        ]

        if change == .faster || change == .slower {
            result.append(
                paceResult(
                    output: after,
                    pace: change == .faster ? .fast : .slow
                )
            )

            // 時間の増減だけではテンポの達成を保証しない。
            result[0].request = String(localized: "長さの変化")
        }

        let keeps = AutoEditScenes.merged(
            recipe.keeps + (recipe.restoredKeeps ?? [])
        )

        for hint in keeps {
            result.append(
                keepResult(
                    hint: hint,
                    original: original,
                    output: after
                )
            )
        }

        return result
    }
}
