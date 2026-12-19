import Foundation

enum JobRule: Equatable {
    case maximum(Int), minimum(Int), required(String,Int), forbidden(String), opening(Int)
    case replace(String,String,Double?), volume(Float), noMusic, label(Int), visit(Double)
    case manual
}

enum JobRules {
    static func groups(_ pattern:String,_ line:String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern:"^(?:" + pattern + ")$"),
        let found = regex.firstMatch(in:line,range:NSRange(line.startIndex...,in:line))
        else { return nil }
        return (1..<found.numberOfRanges).map { index in
            guard let range = Range(found.range(at:index),in:line) else { return "" }
            return String(line[range])
        }
    }

    /// 日本語で読めなかった行は、英語の書き方(JobRulesEnglish)でも読んでみる
    static func parse(_ raw:String,revision:Bool) -> JobRule {
        let japanese = parseJapanese(raw,revision:revision)
        if japanese != .manual { return japanese }
        return JobRulesEnglish.parse(raw,revision:revision) ?? .manual
    }

    static func parseJapanese(_ raw:String,revision:Bool) -> JobRule {
        let s = raw.trimmingCharacters(in:.whitespacesAndNewlines)
            .replacingOccurrences(of:"^[①②③④⑤⑥⑦⑧⑨⑩・]\\s*",with:"",options:.regularExpression)
            .replacingOccurrences(of:"[。.]$",with:"",options:.regularExpression)
        guard !s.isEmpty, s.count <= 300 else { return .manual }
        if !revision {
            if let m = groups("([0-9]{1,4})秒(以内|以上)(?:でお願いします)?",s),
            let n = Int(m[0]), n > 0 {
                return m[1] == "以内" ? .maximum(n) : .minimum(n)
            }
            if let m = groups("(?:商品名|必須)?「([^「」、,，]{1,40})」(?:は|を)?(?:必ず)?(?:([1-9][0-9]?)回以上)?(?:必須|入れる|入れてください|使用)",s) {
                return .required(m[0], Int(m[1]) ?? 1)
            }
            if let m = groups("「([^「」、,，]{1,40})」(?:は|を)?(?:禁止|使わない)",s) {
                return .forbidden(m[0])
            }
            if let m = groups("冒頭にPR(?:表記|表示)?(?:を)?(?:([1-9][0-9]?)秒)?(?:入れる|入れてください)?",s) {
                return .opening(Int(m[0]) ?? 3)
            }
            return .manual
        }
        if let m = groups("(?:([0-9]{1,4})秒の)?「([^「」]{1,80})」を「([^「」]{1,80})」に(変更|統一)",s),
        m[1] != m[2] {
            return .replace(m[1],m[2],Double(m[0]))
        }
        if let m = groups("BGM(?:の音量)?を([0-9]{1,3})[%％]に(?:変更)?",s),let v = Int(m[0]),v <= 100 {
            return .volume(Float(v)/100)
        }
        if s == "BGMなし" || s == "BGMを削除" { return .noMusic }
        if let m = groups("冒頭にPR(?:表記|表示)?(?:を)?([1-9][0-9]?)秒(?:入れる|入れてください)?",s),let n = Int(m[0]) {
            return .label(n)
        }
        if let m = groups("([0-9]{1,4})秒(?:を確認|のところ|付近|あたり).*",s),let t = Double(m[0]) {
            return .visit(t)
        }
        return .manual
    }

    static func extra(_ b:SponsorBrief,_ s:ProjectSnapshot) -> [SponsorCheckItem] {
        var result = [SponsorCheckItem]()
        for (word,n) in (b.minMentions ?? [:]).sorted(by:{$0.key < $1.key})
        where n > 1 && b.mustSay.contains(word) {
            let times = s.subtitles.filter { $0.text.contains(word) }.map(\.start)
            let shown = s.textClips.filter { $0.text.contains(word) }.map(\.start)
            var distinct = [Double]()
            for t in (times + shown).sorted() {
                if t - (distinct.last ?? -10) > 0.5 { distinct.append(t) }
            }
            result.append(SponsorCheckItem(id:"count-"+word,kind:.mustSay,status:.unknown,
                    title:String(localized:"「\(word)」を\(n)回以上"),
                    detail:String(localized:"字幕・テキストに約\(distinct.count)か所。実際の回数は動画で確認してください。"),
                    time:distinct.first))
        }
        if let d = b.openingPR, b.needsPRLabel {
            let found = s.textClips.first {
                $0.start <= 0.05 && $0.duration >= d - 0.01 &&
                $0.text.trimmingCharacters(in:.whitespacesAndNewlines).uppercased() == "PR"
            }
            let ok = found != nil && CompositionBuilder.playbackDuration(for:s) >= d - 0.01
            result.append(SponsorCheckItem(id:"opening",kind:.mustSay,status:ok ? .pass : .unknown,
                    title:String(localized:"冒頭にPRを\(Int(d))秒"),
                    detail:ok ? String(localized:"PRテキストの開始と長さを確認しました") :
                    String(localized:"冒頭の表示と長さを目視で確認してください"),time:0))
        }
        for (i,note) in (b.workNotes ?? []).enumerated() {
            result.append(SponsorCheckItem(id:"manual-\(i)",kind:.mustSay,status:.unknown,
                    title:note,detail:String(localized:"手動で確認してください")))
        }
        return result
    }

    struct Preview {
        var result: ProjectSnapshot
        var labels:[String]
        var changed:Set<Int>
        var conflict:Bool
    }

    static func preview(_ before:ProjectSnapshot, lines:[String], selected:Set<Int>, revision:Bool) -> Preview {
        var output = before
        var b = before.sponsorBrief ?? SponsorBrief()
        var labels = [String]()
        var changed = Set<Int>()
        var keys = Set<String>()
        var conflict = false

        for (index,line) in lines.enumerated() {
            var desc = String(localized:"要確認・自動変更なし")
            var targets = [String]()
            var work = output
            var brief = b
            let rule = parse(line,revision:revision)
            switch rule {
                case .maximum(let n):
                brief.maxSeconds = Double(n)
                targets = ["max"]
                desc = String(localized:"上限を\(n)秒に設定")
                case .minimum(let n):
                brief.minSeconds = Double(n)
                targets = ["min"]
                desc = String(localized:"下限を\(n)秒に設定")
                case .required(let word,let count):
                guard SponsorBrief.words(from:word) == [word],
                brief.mustSay.contains(word) || brief.mustSay.count < 20 else { break }
                if !brief.mustSay.contains(word) { brief.mustSay.append(word) }
                if count > 1 {
                    var counts = brief.minMentions ?? [:]
                    counts[word] = count
                    brief.minMentions = counts
                } else if line.range(of: "」(?:は|を)?(?:必ず)?1回以上", options: .regularExpression) != nil
                            || JobRulesEnglish.saysOnce(line) {
                    brief.minMentions?.removeValue(forKey: word)
                    if brief.minMentions?.isEmpty == true { brief.minMentions = nil }
                }
                targets = ["must-"+word]
                desc = String(localized:"必須の言葉に追加（\(count)回以上）")
                case .forbidden(let word):
                guard SponsorBrief.words(from:word) == [word],
                brief.avoid.contains(word) || brief.avoid.count < 20 else { break }
                if !brief.avoid.contains(word) { brief.avoid.append(word) }
                targets = ["avoid-"+word]
                desc = String(localized:"禁止する言葉に追加")
                case .opening(let n):
                brief.openingPR = Double(n)
                brief.needsPRLabel = true
                targets = ["opening"]
                desc = String(localized:"冒頭のPR条件を\(n)秒に設定")
                case .replace(let old,let new,let t):
                func rewrite(_ input: String) -> String {
                    SafeCaptionRewrite.apply(input, rules: [(old, new)]).text
                }
                let cues = before.subtitles.indices.filter { i in
                    let c = before.subtitles[i]
                    return rewrite(c.text) != c.text && (t.map { c.start <= $0 && $0 < c.end } ?? true)
                }
                let texts = before.textClips.indices.filter { i in
                    let c = before.textClips[i]
                    return !c.isSticker && rewrite(c.text) != c.text &&
                    (t.map { c.start <= $0 && $0 < c.start+c.duration } ?? true)
                }
                let total = cues.count + texts.count
                guard total > 0, t == nil || total == 1 else { break }
                guard cues.allSatisfy({ rewrite(before.subtitles[$0].text).count <= 1000 }),
                texts.allSatisfy({ rewrite(before.textClips[$0].text).count <= 2000 }) else { break }
                for i in cues {
                    let c = before.subtitles[i]
                    var edited = SubtitleWordTiming.retexted(c,newText:rewrite(c.text))
                    edited.issueDismissed = false
                    work.subtitles[i] = edited
                    targets.append("cue-\(i)")
                }
                for i in texts {
                    work.textClips[i].text = rewrite(before.textClips[i].text)
                    targets.append("text-\(i)")
                }
                desc = String(localized:"\(total)件の原文を置換。音声と翻訳は変わりません")
                case .volume(let v):
                if work.audio.bgmURL != nil { work.audio.bgmVolume = v; targets = ["music"] }
                for i in work.narration.indices where work.narration[i].isMusic {
                    work.narration[i].volume = v
                    targets = ["music"]
                }
                if !targets.isEmpty { desc = String(localized:"すべてのBGMを\(Int((v*100).rounded()))%に変更") }
                case .noMusic:
                guard work.audio.bgmURL != nil || work.narration.contains(where:{$0.isMusic}) else { break }
                work.audio.bgmURL = nil
                work.audio.bgmName = nil
                work.audio.bgmSourceStart = 0
                work.narration.removeAll { $0.isMusic }
                work.markers.removeAll { $0.fromBGM }
                targets = ["music"]
                desc = String(localized:"BGMと曲の拍マーカーを外す")
                case .label(let n):
                let seconds = Double(n)
                guard CompositionBuilder.playbackDuration(for:before) >= seconds else { break }
                let ids = before.textClips.indices.filter { before.textClips[$0].text.uppercased() == "PR" }
                if let i = ids.first {
                    guard ids.count == 1, before.textClips[i].start <= 0.05 else { break }
                    work.textClips[i].duration = seconds
                    targets = ["text-\(i)"]
                } else {
                    work.textClips.append(SponsorCheck.prLabel(duration:seconds))
                    targets = ["newPR"]
                }
                desc = String(localized:"冒頭にPRを\(n)秒表示")
                case .visit, .manual:
                break
            }
            if targets.isEmpty && !revision {
                var notes = brief.workNotes ?? []
                if !notes.contains(line) && notes.count < 40 {
                    notes.append(line)
                    brief.workNotes = notes
                    targets = ["note-\(index)"]
                    desc = String(localized:"手動確認の条件として残す")
                }
            }
            labels.append(desc)
            if selected.contains(index), !targets.isEmpty {
                if !keys.isDisjoint(with:targets) { conflict = true }
                keys.formUnion(targets)
                if revision {
                    guard work != output else { continue }
                    var log = brief.changesMade ?? []
                    log.append(line)
                    brief.changesMade = Array(log.suffix(40))
                }
                b = brief
                output = work
                output.sponsorBrief = b
                changed.insert(index)
            }
        }
        if let min = b.minSeconds,let max = b.maxSeconds,min > max { conflict = true }
        if !Set(b.mustSay).isDisjoint(with:b.avoid) { conflict = true }
        return Preview(result:output,labels:labels,changed:changed,conflict:conflict)
    }
}
