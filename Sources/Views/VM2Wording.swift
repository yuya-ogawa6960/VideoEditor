import SwiftUI

enum VM2Wording {
    // Whole tokens only. Never infer that two different readings are the same name.
    private static let tokens = try? NSRegularExpression(pattern:
        #"[A-Za-zＡ-Ｚａ-ｚ0-9０-９]+(?:[-_－＿][A-Za-zＡ-Ｚａ-ｚ0-9０-９]+)*|[ァ-ヺーｦ-ﾟ]+"#)
    struct Group: Identifiable {
        let id: String
        let variants: [String]
        let counts: [String:Int]
    }
    static func key(_ text: String) -> String {
        text.folding(options: [.widthInsensitive,.caseInsensitive],locale: Locale(identifier:"en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }
    private static func ranges(_ text: String) -> [NSRange] {
        tokens?.matches(in:text,range:NSRange(text.startIndex...,in:text)).map(\.range) ?? []
    }
    static func groups(_ cues: [SubtitleCue]) -> [Group] {
        var found = [String:[String:Int]]()
        for cue in cues {
            let text = cue.text as NSString
            for r in ranges(cue.text) {
                let word = text.substring(with:r)
                let k = key(word)
                guard k.count >= 2, k.contains(where: { $0.isLetter }) else { continue }
                found[k,default:[:]][word,default:0] += 1
            }
        }
        return found.keys.sorted().compactMap { k in
            guard let counts = found[k], counts.count > 1 else { return nil }
            let variants = counts.keys.sorted { a,b in
                let x = counts[a] ?? 0, y = counts[b] ?? 0
                return x == y ? a < b : x > y
            }
            return Group(id:k,variants:variants,counts:counts)
        }
    }
    static func unify(_ cues: [SubtitleCue], into chosen: String) -> [SubtitleCue] {
        let target = key(chosen)
        guard !target.isEmpty else { return cues }
        return cues.map { cue in
            let text = NSMutableString(string:cue.text)
            for r in ranges(cue.text).reversed() {
                let old = text.substring(with:r)
                if old != chosen && key(old) == target {
                    text.replaceCharacters(in:r,with:chosen)
                }
            }
            guard (text as String) != cue.text else { return cue }
            var next = cue
            next.text = text as String
            if !cue.words.isEmpty { next.words = SubtitleWordTiming.distribute(cue:next) }
            next.removedFillers = nil
            next.issueDismissed = false
            return next
        }
    }
}

struct VM2WordingButton: View {
    let cues: [SubtitleCue]
    let commit: ([SubtitleCue],[SubtitleCue]) -> Bool
    @State private var open = false
    @State private var original = [SubtitleCue]()
    @State private var groups = [VM2Wording.Group]()
    @State private var choice: String?
    @State private var stale = false
    var body: some View {
        Button("字幕の表記ゆれを確認") {
            original = cues
            groups = VM2Wording.groups(cues)
            choice = nil
            stale = false
            open = true
        }
        .tint(VM.Palette.accent)
        .sheet(isPresented: $open) {
            NavigationStack {
                List {
                    Text("英字の大小と英数字・カタカナの全角半角を調べます。訳文は変更しません。")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                        .listRowBackground(VM.Palette.surface)
                    if stale {
                        Text("字幕が変わりました。閉じてもう一度確認してください。")
                            .foregroundStyle(VM.Palette.warning)
                            .listRowBackground(VM.Palette.surface)
                    } else if groups.isEmpty {
                        Text("表記ゆれの候補はありません。")
                            .foregroundStyle(VM.Palette.success)
                            .listRowBackground(VM.Palette.surface)
                    } else {
                        ForEach(groups) { group in
                            Section("残す表記を選択") {
                                ForEach(group.variants,id: \.self) { word in
                                    Button { choice = word } label: {
                                        HStack {
                                            Text(verbatim: word)
                                                .font(VM.Font.body.weight(.semibold))
                                                .foregroundStyle(VM.Palette.accent)
                                            Spacer()
                                            Text("\(group.counts[word] ?? 0)件")
                                                .font(VM.Font.time)
                                                .foregroundStyle(VM.Palette.textSecondary)
                                        }
                                    }
                                }
                            }
                            .listRowBackground(VM.Palette.surface)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .vmScreenBackground()
                .tint(VM.Palette.accent)
                .navigationTitle("字幕の表記ゆれを確認")
                .toolbarBackground(VM.Palette.background, for: .navigationBar)
                .toolbar { Button("閉じる") { open = false } }
                .alert("字幕の原文を「\(choice ?? "")」にそろえますか？",
                       isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
                       presenting: choice) { word in
                    Button("そろえる") {
                        let next = VM2Wording.unify(original,into:word)
                        if commit(original,next) {
                            original = next
                            groups = VM2Wording.groups(next)
                        } else { stale = true }
                    }
                    Button("キャンセル",role:.cancel) {}
                }
            }
        }
    }
}