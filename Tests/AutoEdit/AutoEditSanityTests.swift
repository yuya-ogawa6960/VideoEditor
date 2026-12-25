import XCTest

// =====================================================================
// 「おまかせ編集が まともな動画を作るか」の検査(GitHub Actions の TestFlight ワークフローがシミュレータで実行する)。
//
// 合成した素材(SyntheticFootage.swift)で次の場面を作り、長さ・カットの長さ・使ったクリップの数などを確かめる:
//   01 ショート 30 秒 / 02 Vlog 60 秒(BGM あり・ビート合わせ)/ 03 5 分を頼んだが素材は約 3 分 /
//   04 5 分を頼み素材は約 8 分 / 05 目標 0(全部使う)/ 06 Tests/Samples/ に置いた本物の動画で 30 秒・60 秒(無ければ飛ばす)
// 確かめること:
//   - 空でない
//   - 目標があるとき: 素材が足りれば目標の ±12% 以内、足りなければ素材の 85% 以上
//   - 目標があるとき: 話していないカットは 10 秒以下(話しているカットは、話の切れ目まで延びてよい。30 秒以下)、
//     話の整理で削ったのは 25% 以下
//   - 話のクリップとして切った切れ端の端が、声かもしれない音の途中に無い(言葉の途中で切らない)
//   - 決めた数以上のクリップを使っている
// 結果の表は summary.md(と標準出力)、できあがりの動画は <場面名>.mp4。置き場所は SummaryReport.directory。
// アプリのコードを呼ぶのは AutoEditHarness.swift だけ。
// =====================================================================

final class AutoEditSanityTests: XCTestCase {

    private enum Footage {
        case short
        case long
        case samples([URL])
    }

    private struct Scenario {
        var name: String
        var footage: Footage
        var target: Double
        var style: String
        var withBGM: Bool = false
        /// 少なくともこの数のクリップを使う(素材の数が少なければ素材の数)
        var minDistinctClips: Int
        /// 1 カットの上限(秒)。nil なら確かめない
        var maxPieceSeconds: Double? = 10
    }

    func test01_short30s() async throws {
        try await runScenario(Scenario(name: "01-short-30s", footage: .short, target: 30, style: "short",
                                       minDistinctClips: 3))
    }

    func test02_vlog60s_withBGM() async throws {
        try await runScenario(Scenario(name: "02-vlog-60s-bgm", footage: .short, target: 60, style: "vlog",
                                       withBGM: true, minDistinctClips: 4))
    }

    func test03_fiveMinutes_from3minFootage() async throws {
        try await runScenario(Scenario(name: "03-5min-from-3min", footage: .short, target: 300, style: "vlog",
                                       minDistinctClips: 5))
    }

    func test04_fiveMinutes_from8minFootage() async throws {
        try await runScenario(Scenario(name: "04-5min-from-8min", footage: .long, target: 300, style: "documentary",
                                       minDistinctClips: 8))
    }

    func test05_useAll() async throws {
        try await runScenario(Scenario(name: "05-use-all", footage: .short, target: 0, style: "family",
                                       minDistinctClips: 6, maxPieceSeconds: nil))
    }

    func test06_ownerSamples() async throws {
        let urls = SummaryReport.sampleURLs()
        guard !urls.isEmpty else {
            SummaryReport.shared.note("Tests/Samples has no .mov/.mp4/.m4v files, so the real-footage scenarios were skipped.")
            throw XCTSkip("No videos in \(SummaryReport.samplesDirectory.path)")
        }
        try await runScenario(Scenario(name: "06a-samples-30s", footage: .samples(urls), target: 30, style: "short",
                                       minDistinctClips: min(3, urls.count)))
        try await runScenario(Scenario(name: "06b-samples-60s", footage: .samples(urls), target: 60, style: "vlog",
                                       minDistinctClips: min(4, urls.count)))
    }

    // MARK: - 実行と確認

    private func runScenario(_ scenario: Scenario) async throws {
        let started = Date()
        var row = ScenarioRow(name: scenario.name, target: scenario.target, style: scenario.style)
        do {
            let urls: [URL]
            switch scenario.footage {
            case .short:
                urls = try await FootageLibrary.shared.shortSet()
                row.footage = "synthetic 3 min"
            case .long:
                urls = try await FootageLibrary.shared.longSet()
                row.footage = "synthetic 8 min"
            case .samples(let list):
                urls = list
                row.footage = "Tests/Samples (\(list.count) files)"
            }
            var bgmURL: URL? = nil
            if scenario.withBGM {
                bgmURL = try await FootageLibrary.shared.musicFile()
            }

            let input = try await AutoEditHarness.loadInput(urls: urls, bgmURL: bgmURL)
            row.footageSeconds = input.footageSeconds
            row.totalClips = input.clipCount
            row.footageDetail = FootageLibrary.describe(urls)

            let outcome = try await AutoEditHarness.run(input, style: scenario.style,
                                                        targetSeconds: scenario.target, useBeats: scenario.withBGM)
            row.style = outcome.style
            row.highlightCount = outcome.highlightCount
            row.builtSeconds = outcome.builtSeconds
            row.finalSeconds = outcome.finalSeconds
            row.pieces = outcome.pieceSeconds.count
            row.longestPiece = outcome.longestPiece
            row.notes.append("cuts: \(outcome.jumpCuts) jump, \(outcome.shortPieces) under 1s, \(outcome.roughCuts) during camera pan/shake")
            row.notes.append("talk pieces (cut only in pauses): \(outcome.talkPieces), edges inside a sound: \(outcome.talkEdgesInSound) "
                             + "(other pieces: \(outcome.otherEdgesInSound)); "
                             + "longest quiet piece \(Self.fmt(outcome.longestQuietPiece)) s, longest talking piece \(Self.fmt(outcome.longestSpeechPiece)) s")
            row.notes.append("voice: \(outcome.voiceNote)")
            row.notes.append("pieces after build: \(outcome.pieceNote)")
            row.distinctClips = outcome.distinctClips
            row.cleanupPlanned = outcome.cleanupPlannedSeconds
            row.cleanupApplied = outcome.cleanupAppliedSeconds
            row.bgm = outcome.hasBGM
            row.timings = String(format: "analyze %.0fs, build %.0fs, cleanup %.0fs",
                                 outcome.analyzeSeconds, outcome.buildSeconds, outcome.cleanupSeconds)
            row.problems = Self.check(scenario, input: input, outcome: outcome)

            if SummaryReport.exportEnabled, outcome.pieceSeconds.count > 0 {
                let file = SummaryReport.directory.appendingPathComponent("\(scenario.name).mp4")
                let exportStarted = Date()
                do {
                    if let warning = try await AutoEditHarness.export(outcome, to: file) {
                        row.problems.append(warning)
                    }
                    row.exportFile = file.lastPathComponent
                    row.timings += String(format: ", export %.0fs", Date().timeIntervalSince(exportStarted))
                } catch {
                    row.problems.append("export failed: \(error.localizedDescription)")
                }
            }
        } catch {
            row.problems.append("threw: \(error.localizedDescription) [\(String(describing: error))]")
        }
        row.wallSeconds = Date().timeIntervalSince(started)
        SummaryReport.shared.add(row)
        for problem in row.problems {
            XCTFail("\(scenario.name): \(problem)")
        }
    }

    private static func check(_ scenario: Scenario, input: AutoEditInput, outcome: AutoEditOutcome) -> [String] {
        var problems: [String] = []
        let target = scenario.target
        let available = input.footageSeconds
        let length = outcome.finalSeconds

        if length < 1 || outcome.pieceSeconds.isEmpty {
            problems.append("result is empty (\(fmt(length))s, \(outcome.pieceSeconds.count) pieces)")
        }
        if target > 0 {
            if available >= target {
                let deviation = abs(length - target) / target
                if deviation > 0.12 {
                    problems.append("length \(fmt(length))s is \(Int((deviation * 100).rounded()))% off the \(fmt(target))s target (limit 12%)")
                }
            } else if length < available * 0.85 {
                problems.append("length \(fmt(length))s is under 85% of the \(fmt(available))s of footage (target \(fmt(target))s is longer than the footage)")
            }
            if outcome.builtSeconds > 0, outcome.cleanupAppliedSeconds > outcome.builtSeconds * 0.25 + 0.05 {
                problems.append("talk cleanup removed \(fmt(outcome.cleanupAppliedSeconds))s of \(fmt(outcome.builtSeconds))s (over 25%)")
            }
        } else if length > available + 0.5 {
            problems.append("use-all result \(fmt(length))s is longer than the footage \(fmt(available))s")
        }
        // 素材が頼んだ長さ以下のときは、アプリはクリップを丸ごと全部使う(切らない)ので、1 カットの上限は見ない
        let usesWholeClips = target > 0 && available <= target * 1.05
        // 話していないカットだけを見る。話しているカットは、話の切れ目まで延ばす(言葉の途中で切らない方を優先する)
        if let cap = scenario.maxPieceSeconds, !usesWholeClips, outcome.longestQuietPiece > cap + 0.05 {
            problems.append("a piece without speech is longer than \(fmt(cap))s (longest \(fmt(outcome.longestQuietPiece))s)")
        }
        if scenario.maxPieceSeconds != nil, !usesWholeClips, outcome.longestSpeechPiece > 30.05 {
            problems.append("a talking piece is longer than 30.0s (longest \(fmt(outcome.longestSpeechPiece))s)")
        }
        // 話のクリップとして切った切れ端は、声かもしれない音の途中で始まらない・終わらない
        if outcome.talkEdgesInSound > 0 {
            problems.append("\(outcome.talkEdgesInSound) cut(s) inside a sound in talk clips (words would be cut)")
        }
        // 切れ目: 同じ場面が少しだけ飛ぶカットと、1 秒未満のせわしないカットは作らない(素材を丸ごと使うときは見ない)
        if !usesWholeClips, outcome.jumpCuts > 0 {
            problems.append("\(outcome.jumpCuts) jump cut(s): same clip continues after a gap under 1.5s")
        }
        if !usesWholeClips, outcome.shortPieces > 0 {
            problems.append("\(outcome.shortPieces) piece(s) shorter than 1s")
        }
        let needed = min(scenario.minDistinctClips, input.clipCount)
        if outcome.distinctClips < needed {
            problems.append("used \(outcome.distinctClips) of \(input.clipCount) clips (want at least \(needed))")
        }
        return problems
    }

    private static func fmt(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}

// MARK: - 結果の表

struct ScenarioRow {
    var name: String
    var target: Double
    var style: String
    var footage = ""
    var footageDetail = ""
    var footageSeconds = 0.0
    var totalClips = 0
    var highlightCount = 0
    var builtSeconds = 0.0
    var finalSeconds = 0.0
    var pieces = 0
    var longestPiece = 0.0
    var distinctClips = 0
    var cleanupPlanned = 0.0
    var cleanupApplied = 0.0
    var bgm = false
    var exportFile = ""
    var timings = ""
    var wallSeconds = 0.0
    var notes: [String] = []
    var problems: [String] = []

    init(name: String, target: Double, style: String) {
        self.name = name
        self.target = target
        self.style = style
    }
}

/// 結果の表(summary.md)を書く。各場面が終わるたびに書き直すので、途中で止まってもそこまでの結果が残る
final class SummaryReport: @unchecked Sendable {
    static let shared = SummaryReport()

    private let lock = NSLock()
    private var rows: [ScenarioRow] = []
    private var notes: [String] = []

    /// 動画と summary.md を置く場所。環境変数 AUTO_EDIT_OUTPUT_DIR(xcodebuild には TEST_RUNNER_AUTO_EDIT_OUTPUT_DIR で渡す)、
    /// 無ければリポジトリの build/auto-edit-samples(シミュレータからは Mac のファイルにそのまま書ける)、
    /// それも書けなければアプリの一時フォルダ
    static let directory: URL = {
        let fileManager = FileManager.default
        var candidates: [URL] = []
        if let path = ProcessInfo.processInfo.environment["AUTO_EDIT_OUTPUT_DIR"], !path.isEmpty {
            candidates.append(URL(fileURLWithPath: path, isDirectory: true))
        }
        candidates.append(SummaryReport.repositoryRoot.appendingPathComponent("build/auto-edit-samples", isDirectory: true))
        candidates.append(fileManager.temporaryDirectory.appendingPathComponent("auto-edit-samples", isDirectory: true))
        for candidate in candidates {
            do {
                try fileManager.createDirectory(at: candidate, withIntermediateDirectories: true)
                let probe = candidate.appendingPathComponent(".write-test")
                try Data("ok".utf8).write(to: probe)
                try? fileManager.removeItem(at: probe)
                print("AUTO-EDIT output directory: \(candidate.path)")
                return candidate
            } catch {
                print("AUTO-EDIT cannot write to \(candidate.path): \(error.localizedDescription)")
            }
        }
        return candidates[candidates.count - 1]
    }()

    /// 本物の動画を置く場所(AUTO_EDIT_SAMPLES_DIR、無ければリポジトリの Tests/Samples)
    static let samplesDirectory: URL = {
        if let path = ProcessInfo.processInfo.environment["AUTO_EDIT_SAMPLES_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return SummaryReport.repositoryRoot.appendingPathComponent("Tests/Samples", isDirectory: true)
    }()

    /// AUTO_EDIT_EXPORT=0 なら動画を書き出さない(表だけ作る)
    static var exportEnabled: Bool {
        ProcessInfo.processInfo.environment["AUTO_EDIT_EXPORT"] != "0"
    }

    /// このファイルは <repo>/Tests/AutoEdit/ にある(ビルドした Mac のパス。シミュレータからも読める)
    private static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func sampleURLs() -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: SummaryReport.samplesDirectory, includingPropertiesForKeys: nil)) ?? []
        return items
            .filter { ["mov", "mp4", "m4v"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func add(_ row: ScenarioRow) {
        lock.lock()
        rows.append(row)
        let text = markdown()
        lock.unlock()
        write(text)
        print("AUTO-EDIT \(row.name): target \(row.target)s → \(String(format: "%.1f", row.finalSeconds))s, \(row.pieces) pieces, longest \(String(format: "%.1f", row.longestPiece))s, problems: \(row.problems.isEmpty ? "none" : row.problems.joined(separator: " | "))")
    }

    func note(_ text: String) {
        lock.lock()
        notes.append(text)
        let output = markdown()
        lock.unlock()
        write(output)
        print("AUTO-EDIT note: \(text)")
    }

    private func write(_ text: String) {
        let url = Self.directory.appendingPathComponent("summary.md")
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
        } catch {
            print("AUTO-EDIT could not write \(url.path): \(error.localizedDescription)")
        }
        print("AUTO-EDIT SUMMARY BEGIN\n\(text)\nAUTO-EDIT SUMMARY END")
    }

    /// lock を持った状態で呼ぶ
    private func markdown() -> String {
        func f(_ value: Double) -> String { String(format: "%.1f", value) }
        var lines: [String] = []
        lines.append("## Auto-edit sanity check")
        lines.append("")
        lines.append("Checks: length within ±12% of the target (or ≥ 85% of the footage when the footage is shorter), "
                     + "no piece without speech over 10 s, no talking piece over 30 s, no cut inside a sound in talk clips, "
                     + "enough different clips used, talk cleanup removed ≤ 25%. "
                     + "Videos are 720p / 15 fps previews in the `auto-edit-samples` artifact.")
        lines.append("")
        lines.append("| Scenario | Footage | Target | Result | Pieces | Longest piece | Clips used | Talk cleanup (planned → cut) | BGM | Result |")
        lines.append("|---|---|---|---|---|---|---|---|---|---|")
        for row in rows {
            let target = row.target > 0 ? "\(f(row.target)) s" : "0 (use all)"
            let status = row.problems.isEmpty ? "PASS" : "FAIL"
            lines.append("| \(row.name) (\(row.style)) | \(row.footage), \(f(row.footageSeconds)) s | \(target) | "
                         + "\(f(row.finalSeconds)) s | \(row.pieces) | \(f(row.longestPiece)) s | \(row.distinctClips)/\(row.totalClips) | "
                         + "\(f(row.cleanupPlanned)) s → \(f(row.cleanupApplied)) s | \(row.bgm ? "yes" : "no") | \(status) |")
        }
        lines.append("")
        for row in rows {
            lines.append("### \(row.name)")
            lines.append("- footage: \(row.footageDetail.isEmpty ? row.footage : row.footageDetail)")
            lines.append("- highlights found: \(row.highlightCount); length right after AutoEditor.build: \(f(row.builtSeconds)) s")
            lines.append("- time: \(f(row.wallSeconds)) s (\(row.timings))")
            if !row.exportFile.isEmpty { lines.append("- video: `\(row.exportFile)`") }
            for note in row.notes { lines.append("- note: \(note)") }
            if row.problems.isEmpty {
                lines.append("- checks: all passed")
            } else {
                for problem in row.problems { lines.append("- **problem:** \(problem)") }
            }
            lines.append("")
        }
        for note in notes {
            lines.append("_\(note)_")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
