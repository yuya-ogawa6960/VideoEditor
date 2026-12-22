import SwiftUI

// =====================================================================
// iPhone Duo など、たて持ちでプレビューの右に空いた列(右端の広いセーフエリア)に出す小さな列。
// 上: 元に戻す / やり直す / 全画面。真ん中: 選んでいるクリップのよく使う操作(下のツールバーと同じ項目)。
// 下: 「設定」(この列を出している間だけ、下のツールバーから移す)。
// 動作はすべて外から受け取る(下のツールバー・再生の行と同じ処理を呼ぶ)
// =====================================================================

/// 全画面を開くよう再生の行(EditorTransportRow)に頼む合図。全画面の処理は行の中にあるので、それを呼んでもらう
enum EditorFullScreenRequest {
    static let notification = Notification.Name("EditorFullScreenRequest")
}

struct EditorSideColumn: View {
    let canUndo: Bool
    let canRedo: Bool
    let canOpenFullScreen: Bool
    let onUndo: () -> Void
    let onRedo: () -> Void
    /// 選んでいるクリップの操作(下のツールバーの項目そのもの。空なら出さない)
    let quickItems: [EditorToolItem]
    /// 「設定」グループ(nil なら出さない)
    let settingsItem: EditorToolItem?
    let onSettings: () -> Void
    let onDisabledTap: (String) -> Void

    /// 下のツールバーの中から、列に出す項目を ID で探す(グループの中も見る)
    static func items(withIDs ids: [String], in items: [EditorToolItem]) -> [EditorToolItem] {
        var found: [EditorToolItem] = []
        for id in ids {
            if let item = find(id, in: items) { found.append(item) }
        }
        return found
    }

    private static func find(_ id: String, in items: [EditorToolItem]) -> EditorToolItem? {
        for item in items {
            if item.id == id {
                // 有料で鍵の付いた項目・タップでメニューを開く項目は、下のツールバーだけに任せる(ここでは出さない)
                if case .action = item.kind, item.lockedPlan == nil, !item.menuOnTap { return item }
                return nil
            }
            if case .group(let children) = item.kind, let hit = find(id, in: children) {
                return hit
            }
        }
        return nil
    }

    var body: some View {
        VStack(spacing: VM.Space.xs) {
            iconButton("arrow.uturn.backward", label: String(localized: "元に戻す"),
                       enabled: canUndo, destructive: false, action: onUndo)
            iconButton("arrow.uturn.forward", label: String(localized: "やり直す"),
                       enabled: canRedo, destructive: false, action: onRedo)
            iconButton("arrow.up.left.and.arrow.down.right", label: String(localized: "全画面で見る"),
                       enabled: canOpenFullScreen, destructive: false) {
                NotificationCenter.default.post(name: EditorFullScreenRequest.notification, object: nil)
            }

            if !quickItems.isEmpty {
                Rectangle()
                    .fill(VM.Palette.hairline)
                    .frame(width: 28, height: 1)
                    .padding(.vertical, VM.Space.xs)
                ForEach(quickItems) { item in
                    toolButton(item)
                }
            }

            Spacer(minLength: 0)

            if let settingsItem {
                iconButton(settingsItem.systemImage, label: settingsItem.title,
                           enabled: true, destructive: false, action: onSettings)
            }
        }
        .padding(.vertical, VM.Space.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func toolButton(_ item: EditorToolItem) -> some View {
        iconButton(item.systemImage, label: item.title, enabled: item.isEnabled,
                   destructive: item.isDestructive) {
            if !item.isEnabled {
                if let reason = item.disabledReason { onDisabledTap(reason) }
            } else if case .action(let run) = item.kind {
                run()
            }
        }
    }

    /// 44pt のアイコンボタン(白、使えないときは薄く。使えないときも押せば理由を出せるよう disabled にはしない)
    private func iconButton(_ systemImage: String, label: String, enabled: Bool, destructive: Bool,
                            action: @escaping () -> Void) -> some View {
        Button {
            EditorHaptics.tap()
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(!enabled ? VM.Palette.textDisabled
                                 : (destructive ? VM.Palette.danger : VM.Palette.textPrimary))
                .frame(width: 44, height: 44)
                .background(VM.Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: VM.Radius.small))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
