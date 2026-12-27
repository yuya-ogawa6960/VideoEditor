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
    /// 決めている部品(クリップ・追加した音)
    @ObservationIgnored private(set) var item: UUID?
    /// 聞き分けが終わって、選んだものを作品に入れたあとにすること(書き出し・一覧へ戻る)。捨てたら、しない
    @ObservationIgnored var afterListening: (() -> Void)?

    var isOpen: Bool { save != nil }

    /// read・save: 作品の値を読む・作品に入れる
    func open(item: UUID? = nil, read: @escaping () -> AudioEffects, save: @escaping (AudioEffects) -> Void) {
        self.item = item
        self.read = read
        self.save = save
        saved = read()
        draft = saved
    }

    /// 作品のほうが変わった(元に戻した・まとめてかけた): 決めかけの値が無ければ、それに合わせる
    func follow() {
        guard isOpen, draft == saved else { return }
        saved = read()
        if draft != saved { draft = saved }
    }

    /// wait: 手が止まったとみなすまでの秒数
    func change(to value: AudioEffects, wait: Double = 0.35) {
        guard isOpen, value != draft else { return }
        follow()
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
        guard shown?.kind != kind else {
            // 同じものをもう一度選んだ: 作れなかった音なら、もう一度作ってみる
            if kind != nil, draft == saved { save?(saved) }
            return
        }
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
            let next = afterListening
            isListening = false
            listening = nil
            afterListening = nil
            if let kind {
                pick(kind)
                finish()
            }
            next?()
        }
    }

    private func stopListening() {
        listening?.cancel()
        listening = nil
        isListening = false
        afterListening = nil
    }

    /// まだ入れていない値を、いま作品に入れる(✓・ほかの画面へ移る・書き出し)
    func finish() {
        timer?.cancel()
        timer = nil
        guard draft != saved, let save else { return }
        // 「元に戻す」などで作品のほうが変わっていたら、上書きしないで、作品に合わせる
        let now = read()
        guard now == saved else {
            saved = now
            draft = now
            return
        }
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
