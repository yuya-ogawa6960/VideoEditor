import SwiftUI

/// 編集パネルとタイムラインを同時に表示するときの寸法。
/// 画面を開いたときの高さだけを使い、前に開いたパネルの計測値は使わない。
enum PanelTimelineLayout {
    static let minimumPreview: CGFloat = 300
    static let transportHeight: CGFloat = 44
    static let safetyMargin: CGFloat = 8
    static let maximumHeight: CGFloat = 180

    static var minimumHeight: CGFloat {
        TimelineMetrics.topPadding
        + TimelineMetrics.rulerHeight
        + TimelineMetrics.trackSpacing
        + TimelineMetrics.videoRowHeight
        + TimelineMetrics.bottomPadding
    }

    /// nil のときは従来の細いシークバーだけにする。
    static func availableHeight(fullHeight: CGFloat,
        panelHeight: CGFloat,
        timelineMax: CGFloat) -> CGFloat? {
        guard fullHeight.isFinite, panelHeight.isFinite, timelineMax.isFinite,
        fullHeight > 0, panelHeight > 0 else { return nil }
        let available = fullHeight - panelHeight - transportHeight
        - minimumPreview - safetyMargin
        let limit = min(available, min(timelineMax, maximumHeight))
        guard limit >= minimumHeight else { return nil }
        return limit
    }

    /// 選択した部品が積み重なっている場合は、その部品の段だけを求める。
    private static func laneBounds(row: TimelineRowPlacement,
        lane: Int,
        count: Int,
        height: CGFloat,
        reversed: Bool) -> ClosedRange<CGFloat> {
        let last = max(0, count - 1)
        let index = min(max(0, lane), last)
        let actual = reversed ? last - index : index
        let top = row.y + CGFloat(actual) * (height + TimelineMetrics.textLaneGap)
        return top...(top + height)
    }

    static func selectedBounds(selection: EditorSelection?,
        snapshot: ProjectSnapshot,
        placements: [TimelineRowPlacement]) -> ClosedRange<CGFloat>? {
        guard let selection else { return nil }

        for row in placements {
            switch (selection, row.kind) {
                case (.clip(_), .video),
                (.subtitle(_), .subtitle),
                (.bgm, .audio),
                (.drawing(_), .drawing):
                return row.y...(row.y + row.kind.height)

                case (.overlay(let id), .overlay(let count)):
                let lanes = TimelineMetrics.overlayLanes(snapshot.overlays)
                guard let lane = lanes[id] else { continue }
                return laneBounds(row: row, lane: lane, count: count,
                    height: TimelineMetrics.overlayHeight,
                    reversed: true)

                case (.text(let id), .text(let count)):
                let clips = TimelineMetrics.textOnlyClips(snapshot.textClips)
                guard let lane = TimelineMetrics.textLanes(clips)[id] else { continue }
                return laneBounds(row: row, lane: lane, count: count,
                    height: TimelineMetrics.textHeight,
                    reversed: true)

                case (.text(let id), .mosaic(let count)):
                guard let lane = TimelineMetrics.mosaicLanes(snapshot.textClips)[id] else {
                    continue
                }
                return laneBounds(row: row, lane: lane, count: count,
                    height: TimelineMetrics.textHeight,
                    reversed: true)

                case (.videoEffect(let id), .effect(let count)):
                guard let lane = TimelineMetrics.effectLanes(snapshot.videoEffects)[id] else {
                    continue
                }
                return laneBounds(row: row, lane: lane, count: count,
                    height: TimelineMetrics.effectHeight,
                    reversed: true)

                case (.narration(let id), .narration(let count)):
                guard let lane = TimelineMetrics.narrationLanes(snapshot.narration)[id] else {
                    continue
                }
                return laneBounds(row: row, lane: lane, count: count,
                    height: TimelineMetrics.narrationHeight,
                    reversed: false)

                case (.narration(let id), .linkedAudio(let count)):
                guard let clip = snapshot.narration.first(where: { $0.id == id }),
                let track = clip.track,
                track >= 1, track <= count else { continue }
                return laneBounds(row: row, lane: track - 1, count: count,
                    height: TimelineMetrics.narrationHeight,
                    reversed: false)

                default:
                continue
            }
        }
        return nil
    }

    /// 選択行がすでに見えていればスクロール位置は変えない。
    static func offsetToReveal(_ bounds: ClosedRange<CGFloat>,
        current: CGFloat,
        viewport: CGFloat,
        maximum: CGFloat) -> CGFloat {
        let upper = max(0, maximum)
        let old = min(max(0, current), upper)
        guard viewport > 0 else { return old }

        if bounds.lowerBound < old {
            return min(max(0, bounds.lowerBound), upper)
        }
        if bounds.upperBound > old + viewport {
            return min(max(0, bounds.upperBound - viewport), upper)
        }
        return old
    }
}
