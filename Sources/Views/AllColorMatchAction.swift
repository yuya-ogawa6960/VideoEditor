import SwiftUI
import UIKit

/// 「全部の色をそろえる」の確認・進捗・キャンセル・結果表示。
/// ContentView の既存の進捗表示とキャンセルボタンを使う。
@MainActor
final class AllColorMatchAction {
    private weak var confirmation: UIAlertController?
    private var running: Task<Void, Never>?

    func confirm(
        referenceID: UUID,
        project: EditorProject,
        history: EditorHistory,
        task: Binding<Task<Void, Never>?>,
        progress: Binding<ClipFXProgress?>,
        pause: @escaping () -> Void,
        failed: @escaping (String) -> Void,
        finished: @escaping (String, Bool) -> Void
    ) {
        guard running == nil,
        confirmation == nil,
        progress.wrappedValue == nil,
        project.clips.count > 1,
        project.clips.contains(where: { $0.id == referenceID }) else {
            return
        }

        guard let presenter = AdsManager.presentingViewController(),
        presenter.viewIfLoaded?.window != nil,
        presenter.presentedViewController == nil,
        !presenter.isBeingDismissed,
        !(presenter is UIAlertController) else {
            return
        }

        let epoch = project.restoreCount

        let dialog = UIAlertController(
            title: String(localized: "全部の色をそろえますか？"),
            message: String(localized: "選んでいるクリップの色をお手本にして、ほかのすべてのクリップの色を近づけます。重ねた動画や写真は変わりません。"),
            preferredStyle: .alert
        )

        dialog.addAction(UIAlertAction(
                title: String(localized: "キャンセル"),
                style: .cancel
            ))

        dialog.addAction(UIAlertAction(
                title: String(localized: "色をそろえる"),
                style: .default
            ) { [weak self] _ in
                guard let self else { return }
                self.start(
                    referenceID: referenceID,
                    epoch: epoch,
                    project: project,
                    history: history,
                    task: task,
                    progress: progress,
                    pause: pause,
                    failed: failed,
                    finished: finished
                )
            })

        confirmation = dialog
        presenter.present(dialog, animated: true)
    }

    private func start(
        referenceID: UUID,
        epoch: Int,
        project: EditorProject,
        history: EditorHistory,
        task: Binding<Task<Void, Never>?>,
        progress: Binding<ClipFXProgress?>,
        pause: @escaping () -> Void,
        failed: @escaping (String) -> Void,
        finished: @escaping (String, Bool) -> Void
    ) {
        guard running == nil,
        progress.wrappedValue == nil,
        project.restoreCount == epoch,
        let plan = AllColorMatchPlan(
            clips: project.clips,
            referenceID: referenceID
        ) else {
            return
        }

        pause()

        let title = String(localized: "クリップの色をそろえています")
        progress.wrappedValue = ClipFXProgress(title: title, fraction: 0)

        let work = Task { @MainActor in
            defer {
                // 別の処理が始まっていたら、その進捗を消さない。
                if let mine = self.running, task.wrappedValue == mine {
                    progress.wrappedValue = nil
                    task.wrappedValue = nil
                }
                self.running = nil
            }

            let reader = AllColorMatchReader()

            let measurements = await plan.measure(
                read: { clip, settings in
                    await reader.read(clip, settings: settings)
                },
                isCurrent: {
                    guard let mine = self.running else { return false }
                    return task.wrappedValue == mine
                        && project.restoreCount == epoch
                },
                progress: { value in
                    guard let mine = self.running,
                    task.wrappedValue == mine else { return }
                    progress.wrappedValue = ClipFXProgress(
                        title: title,
                        fraction: min(max(value, 0), 1)
                    )
                }
            )

            guard !Task.isCancelled,
            let mine = self.running,
            task.wrappedValue == mine,
            project.restoreCount == epoch,
            let measurements,
            let result = plan.commit(
                measurements,
                project: project,
                history: history,
                restoreCountAtStart: epoch
            ) else {
                return
            }

            // 表示する前に、全画面の進捗を閉じる。
            progress.wrappedValue = nil

            if result.changedCount > 0 {
                finished(
                    String(localized: "\(result.changedCount)本のクリップの色をそろえました"),
                    true
                )
            } else if result.matchedCount == 0 && result.skippedCount > 0 {
                failed(String(localized: "映像の色を読み取れませんでした。もう一度お試しください。"))
            } else if result.skippedCount > 0 {
                finished(
                    String(localized: "読み取れたクリップの色はすでにそろっています。"),
                    false
                )
            } else if result.matchedCount > 0 {
                finished(
                    String(localized: "クリップの色はすでにそろっています。"),
                    false
                )
            }
        }

        running = work
        task.wrappedValue = work
    }
}
