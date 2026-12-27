import SwiftUI

/// 一時的なもの(比べるための撮影だけに使う)。見た目はスタンダードだけ
enum AppSkin: String, CaseIterable {
    case standard
    var colorScheme: ColorScheme { .dark }
}

final class AppSkinStore {
    static let shared = AppSkinStore()
    func choose(_ skin: AppSkin) {}
}

enum SkinChrome {
    static func apply(_ skin: AppSkin) {}
}

extension View {
    func vmSkinRoot() -> some View { preferredColorScheme(.dark) }
}
