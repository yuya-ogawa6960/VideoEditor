import XCTest
@testable import VideoEditor

final class TryPhrases: XCTestCase {
    private func lines(_ name: String) -> [String] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(name)
        return ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func say(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    /// 読むのに時間がかかった文
    private func spent(_ began: Date, _ wish: String) {
        let ms = Int(Date().timeIntervalSince(began) * 1000)
        if ms > 250 { say("TRY T | \(ms) | \(wish)") }
    }

    private func words(_ r: AutoEditOrder.Reading) -> [String] {
        var out: [String] = []
        if !r.scenes.isEmpty { out.append("SCENES \(r.scenes)") }
        if !r.others.isEmpty { out.append("OTHERS \(r.others)") }
        if !r.unsupported.isEmpty { out.append("UNSUP \(r.unsupported)") }
        if !r.unclear.isEmpty { out.append("UNCLEAR \(r.unclear)") }
        if r.wantsAI { out.append("AI") }
        if r.wantsSong { out.append("SONG") }
        if let t = r.title { out.append("title \(t)") }
        if let c = r.captions { out.append("captions \(c)") }
        if !r.touches.isEmpty { out.append("touch \(r.touches)") }
        if !r.cuts.isEmpty { out.append("cut \(r.cuts)") }
        if !r.keepTimes.isEmpty { out.append("keep \(r.keepTimes)") }
        if !r.leaves.isEmpty { out.append("leaves \(r.leaves)") }
        if r.changesSettings { out.append("settings") }
        return out
    }

    func testAFirst() async {
        say("TRY N count \(lines("new.txt").count) \(lines("en_new.txt").count)")
        for file in ["new.txt", "en_new.txt", "first.txt"] {
            let tag = file == "first.txt" ? "Q" : "N"
            for wish in lines(file) {
                let began = Date()
                var base = AutoEditSettings()
                base.automaticLength = true
                base.styleIsExplicit = false
                let i = await AutoEditOrder.interpret(wish, current: base)
                let sport = AutoEditOrder.board(in: wish, isChange: false)
                let r = AutoEditOrder.reading(wish, onBoard: sport != nil)
                var out = i.summary.isEmpty ? [] : ["= " + i.summary.joined(separator: " / ")]
                if let sport { out.insert("BOARD \(sport)", at: 0) }
                if !i.settings.automaticLength { out.append("LEN \(i.settings.targetDuration)") }
                else if let l = AutoEditTalk.firstLength(wish, automatic: 60, footage: 300) { out.append("firstLen \(l)") }
                out += words(r)
                let nothing = r.scenes.isEmpty && r.others.count + r.unsupported.count + r.unclear.count == AutoEditOrder.parts(wish).count
                if let reply = AutoEditChat.reply(to: wish, isRead: !nothing) { out.append("REPLY \(reply)") }
                say("TRY \(tag) | \(wish) | " + out.joined(separator: " | "))
                spent(began, wish)
            }
        }
    }

    /// 話していない所を詰める設定がまだ入っていないできあがりへの、間の頼み
    func testCLoose() async {
        for wish in lines("loose.txt") {
            let s = AutoEditChat.split(wish, tightens: false)
            var base = AutoEditSettings()
            base.cutNonSpeech = false
            let i = await AutoEditOrder.interpret(s.rest, current: base, keepsLength: true, notesLength: false)
            let r = AutoEditOrder.reading(s.rest, isChange: true)
            say("TRY L | \(wish) | DO \(s.actions) | REST \(s.rest) | cut \(i.settings.cutNonSpeech) | " + words(r).joined(separator: " | "))
        }
    }

    func testBChange() async {
        for file in ["change.txt", "en_change.txt", "pairs.txt"] {
            let tag = file == "pairs.txt" ? "P" : "C"
            for wish in lines(file) {
                let began = Date()
                let s = AutoEditChat.split(wish)
                var out: [String] = []
                if let sport = AutoEditOrder.board(in: wish, isChange: true) {
                    say("TRY \(tag) | \(wish) | BOARD \(sport) | " + words(AutoEditOrder.reading(wish, onBoard: true)).joined(separator: " | "))
                    continue
                }
                if !s.actions.isEmpty { out.append("DO \(s.actions.map { "\($0)".replacingOccurrences(of: "VideoEditor.AutoEditTalk.QuickChange.", with: "").replacingOccurrences(of: "VideoEditor.AutoEditChat.", with: "") })") }
                if s.leaves { out.append("leaves") }
                if !s.keepTimes.isEmpty { out.append("keep \(s.keepTimes)") }
                if !s.rest.isEmpty {
                    let i = await AutoEditOrder.interpret(s.rest, current: AutoEditSettings(), keepsLength: true, notesLength: false)
                    let r = AutoEditOrder.reading(s.rest, isChange: true)
                    out.append("REST")
                    if !i.summary.isEmpty { out.append("= " + i.summary.joined(separator: " / ")) }
                    if let l = AutoEditTalk.followUpLength(s.rest, current: 60, footage: 300) { out.append("LEN \(l)") }
                    out += words(r)
                    let nothing = r.scenes.isEmpty && r.others.count + r.unsupported.count + r.unclear.count == AutoEditOrder.parts(s.rest).count
                    if let reply = AutoEditChat.reply(to: s.rest, isRead: !nothing) { out.append("REPLY \(reply)") }
                }
                say("TRY \(tag) | \(wish) | " + out.joined(separator: " | "))
                spent(began, wish)
            }
        }
    }
}
