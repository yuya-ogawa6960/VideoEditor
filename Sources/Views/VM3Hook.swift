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

    static func shouldOpen(opened: Bool, sameSubtitles: Bool) -> Bool {
        !(opened && sameSubtitles)
    }

    // 保存済みテロップには作成元の印がない。位置や本文だけで自動上書きしない。
    enum Slot: Equatable {
        case empty
        case current(Int)
        case confirm(Int)
        case occupied
    }

    static func slot(in clips: [TextClip], choices: [String], selected: TextClip?) -> Slot {
        let indices = clips.indices.filter { i in
            let clip = clips[i]
            return !clip.isSticker && !clip.isMosaic && abs(clip.start) < 0.001 &&
                abs(clip.center.x - 0.5) < 0.001 && abs(clip.center.y - 0.28) < 0.001
        }
        guard let i = indices.first else { return .empty }
        guard indices.count == 1 else { return .occupied }
        if let selected, selected.id == clips[i].id, selected == clips[i] { return .current(i) }
        return choices.contains(clips[i].text) ? .confirm(i) : .occupied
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
    private struct Replacement {
        let previous: TextClip
        let line: String
    }
    @State private var pending: Replacement?

    var body: some View {
        VStack(alignment: .leading, spacing: VM.Space.m) {
            Button("冒頭のテロップを3案から選ぶ") {
                let show = VM3Hook.shouldOpen(opened: opened, sameSubtitles: source == project.subtitles)
                source = project.subtitles
                choices = VM3Hook.ideas(source.sorted { $0.start < $1.start }.map(\.text))
                opened = show
            }
            .font(VM.Font.body.weight(.semibold))
            .tint(VM.Palette.accent)
            if opened && source == project.subtitles {
                let slot = VM3Hook.slot(in: project.textClips, choices: choices, selected: selected)
                if choices.isEmpty {
                    Text("3〜42文字の字幕が必要です。")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.warning)
                } else if slot == .occupied {
                    Text("冒頭の同じ位置に別のテロップがあります。編集画面で位置をずらしてから選んでください。")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.warning)
                } else {
                    Text("字幕から選んだ案を冒頭に最長3秒表示します。選び直すと差し替わります。")
                        .font(VM.Font.caption)
                        .foregroundStyle(VM.Palette.textSecondary)
                    ForEach(choices, id: \.self) { line in
                        let checked = currentText(slot) == line
                        Button {
                            apply(line)
                        } label: {
                            HStack(spacing: VM.Space.s) {
                                Text(verbatim: line)
                                if checked { Image(systemName: "checkmark") }
                            }
                            .font(VM.Font.body)
                            .foregroundStyle(checked ? VM.Palette.accent : VM.Palette.textPrimary)
                            .padding(.horizontal, VM.Space.s)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .background(checked ? VM.Palette.accentSoft : VM.Palette.surfaceRaised,
                                        in: RoundedRectangle(cornerRadius: VM.Radius.small, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(checked)
                        .accessibilityAddTraits(checked ? .isSelected : [])
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .vmCard(padding: VM.Space.m)
        .confirmationDialog("冒頭のテロップを差し替えますか？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { request in
            Button("差し替える") { apply(request.line, confirmed: request.previous) }
            Button("キャンセル", role: .cancel) {}
        } message: { request in
            Text("「\(request.previous.text)」を「\(request.line)」に変更します。")
        }
    }

    private func currentText(_ slot: VM3Hook.Slot) -> String? {
        switch slot {
        case .current(let i), .confirm(let i):
            return project.textClips.indices.contains(i) ? project.textClips[i].text : nil
        case .empty, .occupied: return nil
        }
    }

    private func apply(_ line: String, confirmed: TextClip? = nil) {
        guard source == project.subtitles, choices.contains(line) else { return }
        let slot = VM3Hook.slot(in: project.textClips, choices: choices, selected: selected)
        switch slot {
        case .empty:
            guard confirmed == nil else { return }
            let duration = min(3, CompositionBuilder.totalDuration(for: project.snapshot()))
            guard duration > 0 else { return }
            var item = TextClip(text: line, start: 0)
            item.duration = duration
            item.center = NormalizedPoint(x: 0.5, y: 0.28)
            history.record(project)
            project.textClips.append(item)
            selected = item
        case .current(let i), .confirm(let i):
            let previous = project.textClips[i]
            guard previous.text != line else { return }
            if let confirmed {
                guard confirmed.id == previous.id, confirmed == previous else { return }
            } else if case .confirm = slot {
                pending = Replacement(previous: previous, line: line)
                return
            }
            history.record(project)
            project.textClips[i].text = line
            selected = project.textClips[i]
        case .occupied:
            return
        }
        didApply()
    }
}
