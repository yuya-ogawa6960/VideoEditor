import Foundation

/// おまかせ編集のあとに、手で直した・足したものがあるか。
/// 元の動画から作り直すと消えるので、その前に伝える(前は、色・速さ・切り替え・題名などを変えていても、黙って消していた)。
/// 会話で頼んだ直しは、手で直した所に数えない
enum HandEdits {
    static func exist(in snapshot: ProjectSnapshot) -> Bool {
        guard let report = snapshot.autoEditReport, let recipe = report.recipe else { return false }
        if recipe.hasHandEdits == true { return true }
        if let finished = recipe.finished, finished.first == ProjectStore.markFormat { return finished != ProjectStore.mark(of: snapshot) }
        // 印の無い(または前の保存形式の)動画: 字幕・文字・切れ目と、足したものの数だけを見る
        let locks = VM4Baseline.changes(snapshot)
        if !locks.cues.isEmpty || !locks.text.isEmpty || !locks.starts.isEmpty || !locks.ends.isEmpty { return true }
        guard let first = report.firstOriginal else { return false }
        let added = Set(report.additions?.effects ?? [])
        return snapshot.overlays.count > first.overlays.count || snapshot.drawings.count > first.drawings.count
            || snapshot.videoEffects.filter { !added.contains($0.id) }.count > first.videoEffects.count
            || snapshot.narration.filter { !$0.isMusic }.count > first.narration.filter { !$0.isMusic }.count
    }

    /// いまの動画を、できあがりとして覚える。kept: 前に手で直した所を残したままか
    static func remember(_ project: EditorProject, kept: Bool = false) {
        guard var recipe = project.autoEditReport?.recipe else { return }
        recipe.finished = ProjectStore.mark(of: project.snapshot())
        recipe.hasHandEdits = kept ? true : nil
        if project.autoEditReport?.recipe != recipe { project.autoEditReport?.recipe = recipe }
    }

    /// 会話での直し(before → いま)のあと、できあがりを覚え直す
    static func settle(_ project: EditorProject, from before: ProjectSnapshot) {
        remember(project, kept: exist(in: before))
    }
}
