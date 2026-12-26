import SwiftUI

struct JobPasteSection: View {
    let project: EditorProject
    let history: EditorHistory?
    let onJump: ((Double)->Void)?
    let synced: (SponsorBrief)->Void
    @State private var open = false
    @State private var revision = false
    @State private var input = ""
    @State private var selected = Set<Int>()
    @State private var base: ProjectSnapshot?
    @State private var lines = [String]()
    @State private var note = ""
    @State private var confirm = false

    var body: some View {
        Section("お仕事モード") {
            Button("企業の依頼文を貼り付けて約束にする") { begin(false) }
            Button("修正依頼を貼り付ける") { begin(true) }
            if !note.isEmpty { Text(note).font(.footnote) }
            ClientPresetRows(project: project, history: history, synced: synced)
            if let brief = project.sponsorBrief {
                if brief.openingPR != nil {
                    Button("冒頭の秒数指定を外す") {
                        var b = brief
                        b.openingPR = nil
                        project.sponsorBrief = b
                    }
                }
                if brief.minMentions?.isEmpty == false {
                    Button("回数指定を外す") {
                        var b = brief
                        b.minMentions = nil
                        project.sponsorBrief = b
                    }
                }
                ForEach(brief.workNotes ?? [],id:\.self) { text in
                    Button {
                        var b = brief
                        b.workNotes?.removeAll { $0 == text }
                        project.sponsorBrief = b
                    } label: {
                        Label("目で確認済みにして一覧から外す「\(text)」",systemImage:"checkmark")
                    }
                }
            }
        }
            .sheet(isPresented:$open) {
            NavigationStack {
                Form {
                    Section {
                        if !["ja", "en"].contains(Locale.current.language.languageCode?.identifier ?? "") {
                            Text("日本語か英語で書かれた依頼文を自動で読み取れます。")
                                .font(.footnote)
                        }
                        TextEditor(text:$input).frame(minHeight:110)
                            .onChange(of:input) { _,_ in
                            lines = []
                            selected = []
                            base = nil
                        }
                        Button("内容を確認") {
                            lines = input.components(separatedBy:.newlines)
                                .map { $0.trimmingCharacters(in:.whitespaces) }
                                .filter { !$0.isEmpty }
                            let current = project.snapshot()
                            base = current
                            // 直せる行は最初から選んでおく(矛盾があるときだけ空にして選び直してもらう)
                            let all = JobRules.preview(current,lines:lines,selected:Set(lines.indices),revision:revision)
                            selected = all.conflict ? [] : all.changed
                            if revision { Analytics.shared.track("revision_parse") }
                        }.disabled(input.count > 6000 || input.components(separatedBy:.newlines).count > 60 || input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    } header: {
                        Text("1行に1件、60行・合計6000文字まで")
                    } footer: {
                        if revision {
                            Text("例 12秒の「安い」を「お手頃」に変更／「旧名」を「新名」に統一／BGMを20%に変更／冒頭にPRを5秒／20秒を確認。英語の書き方でも読み取れます。時刻は現在の作品が基準です。依頼文は作品に保存され、作品ファイルを共有すると含まれます。")
                        } else {
                            Text("例 60秒以内／「商品名」は必ず2回以上入れてください／「絶対」は禁止／冒頭にPRを3秒。英語の書き方でも読み取れます。約束はプロジェクトに保存されます。")
                        }
                    }
                    if let base {
                        review(base)
                    }
                }
                .vmListBackground()
                    .navigationTitle(revision ? "修正依頼" : "約束の貼り付け")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("閉じる") { open = false }
                    }
                }
                    .alert("作品が変更されました",isPresented:$confirm) {
                    Button("OK") {}
                } message: { Text("もう一度「内容を確認」を押してください。") }
            }
        }
    }

    private func begin(_ isRevision:Bool) {
        revision = isRevision
        input = ""
        base = nil
        lines = []
        selected = []
        note = ""
        open = true
    }

    @ViewBuilder
    private func review(_ snapshot:ProjectSnapshot) -> some View {
        let plan = JobRules.preview(snapshot,lines:lines,selected:selected,revision:revision)
        Section("反映する項目を選択") {
            ForEach(lines.indices,id:\.self) { i in
                VStack(alignment:.leading) {
                    if case .visit(let time) = JobRules.parse(lines[i],revision:revision),
                    let onJump, time < CompositionBuilder.playbackDuration(for:snapshot) {
                        Button("現在の作品で確認 \(lines[i])") {
                            if revision, snapshot == project.snapshot() {
                                // 編集画面へ移っても、貼った依頼を失わないように書き出し前の確認へ残す
                                var brief = project.sponsorBrief ?? SponsorBrief()
                                history?.record(project)
                                brief.pendingRevisions = RevisionRecheck.pending(brief.pendingRevisions, adding: lines)
                                project.sponsorBrief = brief
                            }
                            open = false
                            DispatchQueue.main.async { onJump(time) }
                        }
                        if revision {
                            Text("押すと編集画面に移ります。貼った依頼は書き出し前の確認に残ります。")
                                .font(.caption)
                                .foregroundStyle(VM.Palette.textSecondary)
                        }
                    } else {
                        Toggle(lines[i],isOn:Binding(
                                get:{ selected.contains(i) },
                                set:{ if $0 { selected.insert(i) } else { selected.remove(i) } }
                            ))
                        Text(plan.labels[i]).font(.caption)
                        if selected.contains(i) && !plan.changed.contains(i) {
                            if revision {
                                Text("この行は自動では直せません(反映されず、書き出し前の確認に残ります)").foregroundStyle(VM.Palette.warning)
                            } else {
                                Text("変更できません。手動で確認してください。").foregroundStyle(VM.Palette.warning)
                            }
                        }
                    }
                }
            }
            if plan.conflict {
                Text("同じ箇所への複数の変更、または矛盾する条件があります。選び直してください。")
                    .foregroundStyle(VM.Palette.warning)
            }
            if revision && history == nil {
                Text("元に戻せる編集画面から開いてください。")
            }
            Button("選んだ\(plan.changed.count)件を反映") {
                guard snapshot == project.snapshot(),let brief = plan.result.sponsorBrief else {
                    confirm = true
                    return
                }
                history?.record(project)
                if revision {
                    // 反映しなかった行は、書き出し前の再チェックで「目で確認」に出すために残す
                    var result = plan.result
                    let applied = Set(plan.changed.map { lines[$0] })
                    let left = lines.indices.filter { !plan.changed.contains($0) }.map { lines[$0] }
                    let kept = (brief.pendingRevisions ?? []).filter { !applied.contains($0) }
                    result.sponsorBrief?.pendingRevisions = RevisionRecheck.pending(kept, adding: left)
                    project.restore(result)
                    project.sortTextClips()
                } else {
                    project.sponsorBrief = brief
                }
                synced(brief)
                note = String(localized:"\(plan.changed.count)件を反映しました。反映していない項目は\(lines.count-plan.changed.count)件です。")
                Analytics.shared.track(revision ? "revision_apply" : "brief_create")
                open = false
            }
                .disabled(plan.conflict || selected.isEmpty || plan.changed.isEmpty ||
                plan.result == snapshot || (revision && history == nil))
            if revision, selected.isEmpty {
                // 自動で直せる行が 1 つも無い依頼でも、書き出し前の再チェックに出せるようにする
                let left = lines.indices.filter { !plan.changed.contains($0) }.map { lines[$0] }
                if !left.isEmpty {
                    Button("自動で直さない\(left.count)件を書き出し前の確認に残す") {
                        guard snapshot == project.snapshot() else {
                            confirm = true
                            return
                        }
                        var brief = project.sponsorBrief ?? SponsorBrief()
                        history?.record(project)
                        brief.pendingRevisions = RevisionRecheck.pending(brief.pendingRevisions, adding: left)
                        project.sponsorBrief = brief
                        note = String(localized:"\(left.count)件を書き出し前の確認に残しました。")
                        open = false
                    }
                }
            }
        }
    }
}
