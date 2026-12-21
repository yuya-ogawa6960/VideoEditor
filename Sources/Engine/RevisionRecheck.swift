import SwiftUI

// MARK: - 修正依頼の再チェック
//
// 修正依頼を反映したあとで別の編集をすると、直した所が元に戻っていることがある。
// 書き出しの直前に、依頼を 1 行ずつ今の作品に当て直して 3 つに分ける。
//   確認済み      … 編集データの上では依頼どおり
//   依頼と違う    … 依頼どおりになっていない所が見つかった
//   目で確認      … 自動では確かめられない(必ず人が見る)
// 「もれなし」とは言わない。確かめられないものを確認済みにしない。

enum RevisionRecheck {
    enum Status: Equatable {
        case confirmed
        case differs
        case needsEye
    }

    /// 時刻つきの依頼で、指定の時刻からどこまでを「その所」とみなすか(秒)
    static let nearby = 3.0

    struct Row: Identifiable, Equatable {
        var id: Int
        var line: String
        var status: Status
        var detail: String
        /// 見る所(出力の秒)
        var time: Double? = nil
        /// 反映せずに残した依頼(目で見たら一覧から外せる)
        var pending = false
    }

    /// 反映した依頼(changesMade)と、反映せずに残した依頼(pendingRevisions)を今の作品で確かめる
    static func rows(_ snapshot: ProjectSnapshot) -> [Row] {
        guard let brief = snapshot.sponsorBrief else { return [] }
        var result: [Row] = []

        // BGM の音量・BGM なしの依頼は、最後のものだけを確かめる
        // (20% のあとに 30% と頼んだとき、古い 20% の依頼まで「依頼と違う」にしない)
        let made = unique(brief.changesMade ?? [])
        let lastMusic = made.lastIndex { isMusicLine($0) }
        for (index, line) in made.enumerated() {
            if let lastMusic, index != lastMusic, isMusicLine(line) { continue }
            var row = check(line, snapshot: snapshot)
            row.id = result.count
            result.append(row)
        }

        for line in unique(brief.pendingRevisions ?? []) {
            var row = Row(id: result.count, line: line, status: .needsEye,
                          detail: String(localized: "自動では反映していません。動画を見て確かめてください"),
                          pending: true)
            if case .visit(let time) = JobRules.parse(line, revision: true),
               time < CompositionBuilder.playbackDuration(for: snapshot) {
                row.time = time
            }
            result.append(row)
        }

        return result
    }

    static func counts(_ rows: [Row]) -> (confirmed: Int, differs: Int, needsEye: Int) {
        (rows.filter { $0.status == .confirmed }.count,
         rows.filter { $0.status == .differs }.count,
         rows.filter { $0.status == .needsEye }.count)
    }

    /// 反映しなかった行を「残した依頼」に足す(同じ行は 1 つ、新しいものから 40 件まで)
    static func pending(_ old: [String]?, adding lines: [String]) -> [String]? {
        let merged = unique((old ?? []) + lines.filter { !$0.isEmpty })
        return merged.isEmpty ? nil : Array(merged.suffix(40))
    }

    /// BGM の音量か BGM なしの依頼か
    private static func isMusicLine(_ line: String) -> Bool {
        switch JobRules.parse(line, revision: true) {
        case .volume, .noMusic: return true
        default: return false
        }
    }

    private static func unique(_ lines: [String]) -> [String] {
        var seen = Set<String>()
        return lines.filter { seen.insert($0).inserted }
    }

    // MARK: 1 行を確かめる

    static func check(_ line: String, snapshot s: ProjectSnapshot) -> Row {
        func row(_ status: Status, _ detail: String, _ time: Double? = nil) -> Row {
            Row(id: 0, line: line, status: status, detail: detail, time: time)
        }

        switch JobRules.parse(line, revision: true) {
        case .replace(let old, let new, let at):
            // 置換と同じ判定で、まだ古い書き方が残っている所を探す
            func stillOld(_ text: String) -> Bool {
                SafeCaptionRewrite.apply(text, rules: [(old, new)]).text != text
            }
            let texts: [(time: Double, end: Double, text: String)] =
                s.subtitles.map { ($0.start, $0.end, $0.text) } +
                s.textClips.filter { !$0.isSticker }.map { ($0.start, $0.start + $0.duration, $0.text) }
            let leftover = texts.filter { stillOld($0.text) }.map(\.time).min()
            let hasNew = !new.isEmpty && texts.contains { $0.text.contains(new) }

            if at == nil {
                if let leftover {
                    return row(.differs, String(localized: "「\(old)」が \(SponsorCheck.clock(leftover)) に残っています"), leftover)
                }
                return hasNew
                    ? row(.confirmed, String(localized: "字幕とテキストは「\(new)」になっています"))
                    : row(.needsEye, String(localized: "「\(new)」が字幕とテキストに見つかりません。動画を見て確かめてください"))
            }

            // 時刻つきの依頼は 1 か所だけを直す依頼。その時刻の近くで確かめる。
            // (別の所に元から「新しい言葉」があるだけ、直す字幕ごと消しただけ、では確認済みにしない)
            guard let at else { return row(.needsEye, String(localized: "動画を見て確かめてください")) }
            let near = texts.filter { $0.time - nearby <= at && at <= $0.end + nearby }
            let inside = at < CompositionBuilder.playbackDuration(for: s) ? at : nil

            if let still = near.first(where: { stillOld($0.text) }) {
                return row(.differs, String(localized: "「\(old)」が \(SponsorCheck.clock(still.time)) に残っています"), still.time)
            }
            guard !new.isEmpty, let fixed = near.first(where: { $0.text.contains(new) }) else {
                return row(.needsEye, String(localized: "\(SponsorCheck.clock(at)) の近くに「\(new)」が見つかりません。動画を見て確かめてください"), inside)
            }
            // ほかの所に古い書き方が残っていても、依頼違反とは限らない。
            if let leftover {
                return row(.needsEye, String(localized: "「\(old)」が \(SponsorCheck.clock(leftover)) にもあります。直す所か確かめてください"), leftover)
            }
            return row(.confirmed, String(localized: "\(SponsorCheck.clock(fixed.time)) は「\(new)」になっています"), fixed.time)

        case .volume(let value):
            var volumes: [Float] = []
            if s.audio.bgmURL != nil { volumes.append(s.audio.bgmVolume) }
            volumes += s.narration.filter { $0.isMusic }.map(\.volume)
            guard !volumes.isEmpty else {
                return row(.needsEye, String(localized: "BGM が入っていません。依頼の内容を確かめてください"))
            }
            let percent = Int((value * 100).rounded())
            return volumes.allSatisfy { abs($0 - value) < 0.006 }
                ? row(.confirmed, String(localized: "BGM は \(percent)% です"))
                : row(.differs, String(localized: "BGM の音量が \(percent)% ではありません"))

        case .noMusic:
            let has = s.audio.bgmURL != nil || s.narration.contains { $0.isMusic }
            return has
                ? row(.differs, String(localized: "BGM が入っています"))
                : row(.confirmed, String(localized: "BGM は入っていません"))

        case .label(let seconds):
            let need = Double(seconds)
            let found = s.textClips.first {
                $0.start <= 0.05 &&
                $0.text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "PR"
            }
            guard let found else {
                return row(.differs, String(localized: "冒頭に PR の表示がありません"), 0)
            }
            return found.duration >= need - 0.01
                ? row(.confirmed, String(localized: "冒頭の PR は \(seconds) 秒出ています"), 0)
                : row(.differs, String(localized: "冒頭の PR が \(seconds) 秒より短くなっています"), 0)

        case .visit(let time):
            let inside = time < CompositionBuilder.playbackDuration(for: s)
            return row(.needsEye, String(localized: "動画を見て確かめてください"), inside ? time : nil)

        case .maximum, .minimum, .required, .forbidden, .opening, .manual:
            return row(.needsEye, String(localized: "動画を見て確かめてください"))
        }
    }
}

// MARK: - 書き出し画面に出す一覧

struct RevisionRecheckSection: View {
    let project: EditorProject
    /// いま一覧から外した依頼(「元に戻す」で戻せるように 1 件だけ覚える)
    @State private var removed: String?

    private var rows: [RevisionRecheck.Row] {
        RevisionRecheck.rows(project.snapshot())
    }

    @ViewBuilder
    private var undoRow: some View {
        if removed != nil {
            HStack {
                Text("1 件外しました")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    restore()
                } label: {
                    Text("元に戻す")
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.borderless)
            }
        }
    }

    var body: some View {
        let list = rows
        if !list.isEmpty {
            let count = RevisionRecheck.counts(list)
            Section {
                undoRow
                VM4ReplyButton(rows: list)
                ForEach(list) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: icon(item.status))
                            .foregroundStyle(tint(item.status))
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.line)
                                .font(.subheadline)
                            Text(verbatim: item.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if item.pending {
                                Button {
                                    remove(item.line)
                                } label: {
                                    Text("目で確認済みにして一覧から外す")
                                        .font(.caption)
                                        .frame(minHeight: 44, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                        .accessibilityElement(children: .combine)
                }
            } header: {
                Text("修正依頼の再チェック")
            } footer: {
                Text("確認済み \(count.confirmed) 件・依頼と違う \(count.differs) 件・目で確認 \(count.needsEye) 件。編集データの上での確認です。最終の映像と音声は、書き出した動画で確かめてください。")
            }
                .onAppear {
                    Analytics.shared.track("revision_recheck", ["differs": count.differs > 0 ? "1" : "0"])
                }
        } else if removed != nil {
            // 最後の 1 件を外したあとも「元に戻す」を押せるように残す
            Section {
                undoRow
            } header: {
                Text("修正依頼の再チェック")
            }
        }
    }

    private func icon(_ status: RevisionRecheck.Status) -> String {
        switch status {
        case .confirmed: return "checkmark.circle.fill"
        case .differs: return "xmark.octagon.fill"
        case .needsEye: return "eye.circle.fill"
        }
    }

    private func tint(_ status: RevisionRecheck.Status) -> Color {
        switch status {
        case .confirmed: return .green
        case .differs: return .red
        case .needsEye: return .yellow
        }
    }

    private func remove(_ line: String) {
        guard var brief = project.sponsorBrief else { return }
        brief.pendingRevisions?.removeAll { $0 == line }
        if brief.pendingRevisions?.isEmpty == true { brief.pendingRevisions = nil }
        project.sponsorBrief = brief
        removed = line
    }

    private func restore() {
        guard let line = removed else { return }
        removed = nil
        guard var brief = project.sponsorBrief else { return }
        brief.pendingRevisions = RevisionRecheck.pending(brief.pendingRevisions, adding: [line])
        project.sponsorBrief = brief
    }
}
