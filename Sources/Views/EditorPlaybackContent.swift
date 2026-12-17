import SwiftUI

/// 再生時刻の監視を、この View の内側に限定する。
/// 配置や速度カーブなどの準備は呼び出し元で済ませる。
/// 再生時刻を View の識別子にしない。
struct EditorPlaybackContent<Content: View>: View {
    let player: PlayerController
    @Binding private var scrubTime: Double?
    private let render: (Double, Bool) -> Content

    init(player: PlayerController,
        scrubTime: Binding<Double?> = .constant(nil),
        @ViewBuilder render: @escaping (Double, Bool) -> Content) {
        self.player = player
        self._scrubTime = scrubTime
        self.render = render
    }

    var body: some View {
        let scrub = scrubTime
        render(scrub ?? player.currentTime, scrub != nil)
    }
}
