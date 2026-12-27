import Foundation
import Observation

/// 音のパネルで決めている値。手が止まったら、すぐ作品に入れる(音は、そのあと裏で計算する)。
/// 前は、音ができてから入れていたので、できる前に閉じたり書き出したりすると、決めたことごと消えていた
@MainActor
@Observable
final class SoundPanelWork {
    /// 画面に出している値
    private(set) var draft = AudioEffects()
    /// 「おまかせ」: 音を聞き分けている
    private(set) var isListening = false
    /// 作品に入っている値
    @ObservationIgnored private var saved = AudioEffects()
    @ObservationIgnored private var read: () -> AudioEffects = { AudioEffects() }
    @ObservationIgnored private var save: ((AudioEffects) -> Void)?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var listening: Task<Void, Never>?

    var isOpen: Bool { save != nil }

    /// read・save: 作品の値を読む・作品に入れる
    func open(read: @escaping () -> AudioEffects, save: @escaping (AudioEffects) -> Void) {
        self.read = read
        self.save = save
        saved = read()
        draft = saved
    }

    /// wait: 手が止まったとみなすまでの秒数
    func change(to value: AudioEffects, wait: Double = 0.35) {
        guard isOpen, value != draft else { return }
        draft = value
        timer?.cancel()
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { self?.finish() }
        }
    }

    /// 残す音を選ぶ(強さはそのまま)
    func pick(_ kind: SoundCleanup.Kind?) {
        stopListening()
        let shown = draft.shownCleanup
        guard shown?.kind != kind else { return }
        var next = draft
        next.clean(kind.map { shown?.changed(to: $0) ?? SoundCleanup($0) })
        change(to: next)
    }

    /// 「おまかせ」: choose が選んだ種類にする。聞いている間に ✓ で閉じても、選んだものを入れる
    func listen(_ choose: @escaping () async -> SoundCleanup.Kind?) {
        guard isOpen, !isListening else { return }
        isListening = true
        listening = Task { @MainActor in
            let kind = await choose()
            guard !Task.isCancelled else { return }
            isListening = false
            guard let kind else { return }
            pick(kind)
            finish()
        }
    }

    private func stopListening() {
        listening?.cancel()
        listening = nil
        isListening = false
    }

    /// まだ入れていない値を、いま作品に入れる(✓・ほかの画面へ移る・書き出し)
    func finish() {
        timer?.cancel()
        timer = nil
        // 「元に戻す」などで作品のほうが変わっていたら、上書きしない
        guard draft != saved, let save, read() == saved else { return }
        saved = draft
        save(draft)
    }

    /// ✕: まだ入れていない値は捨てる
    func drop() {
        stopListening()
        timer?.cancel()
        timer = nil
        draft = saved
        save = nil
    }
}
