import SwiftUI

struct JobEdition: Codable, Identifiable {
    let id: UUID
    let number: Int
    let date: Date
    let copyID: UUID
    let output: String
    let summary: String
    let changes: [String]
}

enum JobSummary {
    static func next(_ rows:[JobEdition]) -> Int {
        (rows.map(\.number).max() ?? 0) + 1
    }

    static func newChanges(_ old:[String],_ new:[String]) -> [String] {
        if new.starts(with:old) { return Array(new.dropFirst(old.count)) }
        return []
    }

    static func text(_ s:ProjectSnapshot,number:Int) -> String {
        guard let b = s.sponsorBrief else { return "" }
        let length = CompositionBuilder.playbackDuration(for:s)
        var lines = [
            String(localized:"第\(number)稿 編集内容の確認"),
            String(localized:"作品の長さ \(String(format:"%.2f",length))秒")
        ]
        for item in SponsorCheck.run(b,snapshot:s) {
            let status:String
            switch item.status {
                case .pass: status = String(localized:"確認済み")
                case .fail: status = String(localized:"条件と相違")
                case .unknown: status = String(localized:"要確認")
            }
            let time = item.time.map { " " + SponsorCheck.clock($0) } ?? ""
            if item.id.hasPrefix("manual-") {
                lines.append(String(localized:"要確認 目視確認が必要な条件があります"))
            } else {
                lines.append("［\(status)］\(item.title)\(time)")
            }
        }
        lines.append(String(localized:"編集データ上の確認です。最終映像と音声は別途ご確認ください。"))
        return lines.joined(separator:"\n")
    }
}

@MainActor
enum JobArchive {
    enum Failure:Error { case missing, duplicate, write, outdated }
    static func file(_ id:UUID) -> URL {
        ProjectStore.projectDirectory(projectID:id).appendingPathComponent("job-editions-v1.json")
    }

    static func read(_ id:UUID) throws -> [JobEdition] {
        let url = file(id)
        guard FileManager.default.fileExists(atPath:url.path) else { return [] }
        let rows = try JSONDecoder().decode([JobEdition].self,from:Data(contentsOf:url))
        guard rows.allSatisfy({ $0.number > 0 && $0.number < 1_000_000 }),
        Set(rows.map(\.id)).count == rows.count else { throw Failure.write }
        return rows
    }

    static func save(_ id:UUID,_ source:ProjectSnapshot,_ url:URL,
        expected:Int,summary:String) throws {
        let library = ProjectLibrary.shared
        guard let meta = library.project(id:id), source.sponsorBrief != nil,
        !source.clips.isEmpty,FileManager.default.fileExists(atPath:url.path) else {
            throw Failure.missing
        }
        var rows = try read(id)
        guard !rows.contains(where:{$0.output == url.lastPathComponent}) else { throw Failure.duplicate }
        guard JobSummary.next(rows) == expected else { throw Failure.outdated }

        let copy = library.create(name:meta.name + String(localized:"（第\(expected)稿・控え）"),
            mediaMode:meta.effectiveMediaMode)
        do {
            guard ProjectStore.saveNow(source,projectID:copy.id) else { throw Failure.write }
            library.touch(id:copy.id,duration:CompositionBuilder.playbackDuration(for:source),
                clipCount:source.clips.count)
            let row = JobEdition(id:UUID(),number:expected,date:Date(),copyID:copy.id,
                output:url.lastPathComponent,summary:summary,
                changes:source.sponsorBrief?.changesMade ?? [])
            rows.append(row)
            let data = try JSONEncoder().encode(rows)
            try data.write(to:file(id),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // 直前にこの処理が作った空の控えだけを取り消す。
            library.delete(id:copy.id)
            throw error
        }
    }
}

struct JobDeliveryButton: View {
    let id:UUID
    let source:ProjectSnapshot
    let url:URL
    @State private var showing = false

    var body: some View {
        Button("初稿・修正版を保存して確認文を作る") { showing = true }
            .buttonStyle(.borderless)
            .sheet(isPresented:$showing) {
            JobDeliverySheet(id:id,source:source,url:url)
        }
    }
}

struct JobDeliverySheet: View {
    let id:UUID
    let source:ProjectSnapshot
    let url:URL
    @Environment(\.dismiss) private var dismiss
    @State private var report = ""
    @State private var number = 0
    @State private var saved = false
    @State private var note = ""
    @State private var changes = [String]()
    @State private var loaded = false
    /// 前の稿(ホームの控え)と比べた違い。控えが無いときは nil(JobDiff.swift)
    @State private var difference: [JobDiff.Row]?
    @State private var previousNumber = 0

    var body: some View {
        NavigationStack {
            Form {
                if number > 0 {
                    Section {
                        TextEditor(text:$report).frame(minHeight:200).disabled(saved)
                    } header: {
                        Text("第\(number)稿の確認文")
                    } footer: {
                        Text("企業に見せてよい内容か確認してください。元の依頼文は自動で追記しません。")
                    }
                    if !changes.isEmpty && !saved {
                        Section("反映した依頼の候補（必要なものだけ追記）") {
                            ForEach(changes.indices,id:\.self) { i in
                                Button {
                                    report += "\n・" + changes[i]
                                } label: { Label(changes[i],systemImage:"plus") }
                            }
                        }
                    }
                    if let difference, !saved {
                        JobDiffSection(number: previousNumber, rows: difference) { line in
                            report += "\n・" + line
                        }
                    }
                    if saved {
                        ShareLink(item:report) { Label("確認文を共有",systemImage:"square.and.arrow.up") }
                    } else {
                        Section {
                            Button("第\(number)稿を保存") { save() }
                                .disabled(report.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        } footer: {
                            Text("編集設定をホームに別作品として残します。素材は共有されるので、元の素材は消さないでください。縦横別の書き出しも元の編集設定を保存します。")
                        }
                    }
                }
                if !note.isEmpty { Text(note) }
                NavigationLink("保存した初稿・修正版") { JobArchiveView(id:id) }
            }
            .vmListBackground()
                .navigationTitle("納品前の確認")
                .toolbar {
                ToolbarItem(placement:.confirmationAction) { Button("閉じる") { dismiss() } }
            }
                .onAppear {
                guard !loaded else { return }
                loaded = true
                do {
                    let rows = try JobArchive.read(id)
                    if let existing = rows.first(where:{$0.output == url.lastPathComponent}) {
                        number = existing.number
                        report = existing.summary
                        saved = true
                        return
                    }
                    number = JobSummary.next(rows)
                    report = JobSummary.text(source,number:number)
                    let old = rows.last?.changes ?? []
                    let current = source.sponsorBrief?.changesMade ?? []
                    changes = JobSummary.newChanges(old,current)
                    // 前の稿の控えが残っていれば、今の作品との違いを一覧にする
                    if let last = rows.last, ProjectLibrary.shared.project(id:last.copyID) != nil,
                    let before = ProjectStore.load(projectID:last.copyID) {
                        previousNumber = last.number
                        let found = JobDiff.rows(old:before,new:source)
                        difference = found
                        Analytics.shared.track("job_diff",["found":found.isEmpty ? "0" : "1"])
                    }
                    if !current.starts(with:old) {
                        note = String(localized:"前回と修正履歴が異なります。変更内容を手動で記入してください。")
                    }
                } catch {
                    note = String(localized:"履歴を読み込めません。上書きせずに停止しました。")
                }
            }
        }
    }

    private func save() {
        guard !saved,number > 0 else { return }
        do {
            try JobArchive.save(id,source,url,expected:number,summary:report)
            saved = true
            note = String(localized:"ホームに控えを保存しました")
            Analytics.shared.track("brief_export",["version":number == 1 ? "first" : "revision"])
        } catch {
            note = String(localized:"保存できませんでした。空き容量と書き出した動画を確認して、画面を開き直してください。")
        }
    }
}

struct JobArchiveView: View {
    let id:UUID
    @State private var rows = [JobEdition]()
    @State private var failed = false
    var body: some View {
        List {
            if failed {
                Text("履歴を読み込めませんでした")
            } else if rows.isEmpty {
                Text("動画の書き出し後に初稿を保存できます")
            }
            ForEach(rows) { row in
                Section("第\(row.number)稿") {
                    Text(row.date,style:.date)
                    if let copy = ProjectLibrary.shared.project(id:row.copyID) {
                        Text("ホームの控え \(copy.name)")
                    } else {
                        Text("ホームの控えは削除されています")
                    }
                    Text(row.summary).textSelection(.enabled)
                    ShareLink(item:row.summary) { Text("確認文を共有") }
                }
            }
        }
        .vmListBackground()
            .navigationTitle("保存した初稿・修正版")
            .onAppear {
            do { rows = Array(try JobArchive.read(id).reversed()) }
            catch { failed = true }
        }
    }
}
