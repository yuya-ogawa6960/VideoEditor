import Foundation

/// 同じ素材の同じ音声が、同じ出力時刻に置かれている範囲を記録する。
/// 文字起こし1回の中だけで使う。
struct CaptionSourceCoverage {
    private struct Key: Hashable {
        let url: URL
        let offset: Double
    }

    private var covered: [Key: [Range<Double>]] = [:]
    private let tolerance: Double
    private var special: [URL: [Range<Double>]] = [:]

    init(frameRate: Int = 30) {
        tolerance = 1 / Double(frameRate > 0 ? frameRate : 30)
    }

    mutating func noteV1(_ clip: Clip, start: Double, end: Double) {
        guard clip.hasAudio, !clip.isMuted, start < end,
        clip.speed != 1 || clip.speedCurve.enabled || clip.isReversed else { return }
        special[clip.url, default: []].append(start..<end)
    }

    func skipsNarration(url: URL, middle: Double) -> Bool {
        special[url]?.contains { $0.contains(middle) } ?? false
    }

    /// 元素材上の、まだ文字起こしの対象にしていない範囲を返す。
    mutating func take(url: URL, source: Range<Double>,
        timelineStart: Double) -> [Range<Double>] {
        guard source.lowerBound.isFinite,
        source.upperBound.isFinite,
        timelineStart.isFinite,
        !source.isEmpty else { return [] }

        let key = Key(url: url, offset: source.lowerBound - timelineStart)
        // 判定は丸めずに行う。記録は実際の差ごとに保つ。
        var previous: [Range<Double>] = []
        for (other, spans) in covered where other.url == url {
            if abs(other.offset - key.offset) <= tolerance + 1e-9 {
                previous.append(contentsOf: spans)
            }
        }
        previous.sort { $0.lowerBound < $1.lowerBound }
        var cursor = source.lowerBound
        var fresh: [Range<Double>] = []

        for old in previous {
            if old.upperBound <= cursor { continue }
            if old.lowerBound >= source.upperBound { break }
            if cursor < old.lowerBound {
                fresh.append(cursor..<old.lowerBound)
            }
            cursor = max(cursor, old.upperBound)
            if cursor >= source.upperBound { break }
        }

        if cursor < source.upperBound {
            fresh.append(cursor..<source.upperBound)
        }

        guard !fresh.isEmpty else { return [] }

        var merged: [Range<Double>] = []
        for range in ((covered[key] ?? []) + fresh).sorted(by: {
                $0.lowerBound < $1.lowerBound
            }) {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] =
                last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        covered[key] = merged
        return fresh
    }
}

/// 以前の字幕を残して結果を足すときの処理。
/// 時刻と原文が完全に一致するものだけを同じ字幕として扱う。
enum CaptionInsertion {
    private struct Key: Hashable {
        let start: Double
        let end: Double
        let text: String

        init(_ cue: SubtitleCue) {
            start = cue.start
            end = cue.end
            text = cue.text
        }
    }

    struct Result {
        let subtitles: [SubtitleCue]
        let applied: [SubtitleCue]
    }

    static func merge(keeping existing: [SubtitleCue],
        incoming: [SubtitleCue]) -> Result {
        var output = existing
        var applied: [SubtitleCue] = []
        var indices: [Key: Int] = [:]

        for (index, cue) in existing.enumerated() {
            let key = Key(cue)
            if indices[key] == nil {
                indices[key] = index
            }
        }

        for cue in incoming {
            let key = Key(cue)
            if let index = indices[key] {
                let oldTranslation = output[index].translatedText ?? ""
                let newTranslation = cue.translatedText ?? ""

                // 既存の字幕の見た目・位置・修正済みの訳文は保つ。
                // 訳が無い字幕にだけ、新しく得られた訳を補う。
                if oldTranslation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !newTranslation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    output[index].translatedText = cue.translatedText
                    if let previous = applied.firstIndex(where: {
                            $0.id == output[index].id
                        }) {
                        applied[previous] = output[index]
                    } else {
                        applied.append(output[index])
                    }
                }
                continue
            }

            indices[key] = output.count
            output.append(cue)
            applied.append(cue)
        }

        return Result(subtitles: output, applied: applied)
    }
}
