import SwiftUI

enum VM3Hook {
    static func ideas(_ texts: [String]) -> [String] {
        var seen = Set<String>()
        let lines = texts.compactMap { raw -> String? in
            let line = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            guard line.count >= 3, line.count <= 42, seen.insert(line).inserted else { return nil }
            return line
        }
        var result = [String]()
        let questions = lines.filter { $0.contains("？") || $0.contains("?") }
        let numbers = lines.filter { $0.contains(where: { $0.isNumber }) }
        for line in Array(questions.prefix(1)) + Array(numbers.prefix(1)) + Array(lines.reversed()) {
            if !result.contains(line) { result.append(line) }
            if result.count == 3 { return result }
        }
        guard let topic = lines.first else { return [] }
        for extra in [String(localized: "注目：\(topic)"), String(localized: "今回のテーマ：\(topic)")] {
            if !result.contains(extra) { result.append(extra) }
            if result.count == 3 { break }
        }
        return result
    }
}

struct VM3HookPanel: View {
    @Bindable var project: EditorProject
    let history: EditorHistory
    let didApply: () -> Void
    @State private var choices = [String]()
    @State private var selected: TextClip?
    @State private var opened = false
    @State private var source = [SubtitleCue]()
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("冒頭のテロップを3案から選ぶ") {
                source = project.subtitles
                choices = VM3Hook.ideas(source.sorted { $0.start < $1.start }.map(\.text))
                opened.toggle()
            }
            if opened && source == project.subtitles {
                if choices.isEmpty {
                    Text("3〜42文字の字幕が必要です。")
                } else {
                    Text("字幕から選んだ案を冒頭に最長3秒表示します。選び直すと差し替わります。")
                    ForEach(choices, id: \.self) { line in
                        Button {
                            let duration = min(3, CompositionBuilder.totalDuration(for: project.snapshot()))
                            guard duration > 0 else { return }
                            var item = TextClip(text: line, start: 0)
                            item.duration = duration
                            item.center = NormalizedPoint(x: 0.5, y: 0.28)
                            if let previous = selected, let index = project.textClips.firstIndex(of: previous) {
                                guard previous.text != line else { return }
                                history.record(project)
                                project.textClips[index] = item
                            } else {
                                history.record(project)
                                project.textClips.append(item)
                            }
                            selected = item
                            didApply()
                        } label: {
                            HStack {
                                Text(verbatim: line)
                                if let selected, selected.text == line, project.textClips.contains(selected) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
