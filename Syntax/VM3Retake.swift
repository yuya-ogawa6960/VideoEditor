import SwiftUI

enum VM3Retake {
    static let key = "vm.w3.speaker"
    static var speaker: Int { UserDefaults.standard.integer(forKey: key) }
    struct Vote: Codable {
        let id: UUID
        let restored: Bool
    }
    static func path(_ speaker: Int) -> String { "vm.w3.retakes.\(speaker)" }
    static func votes(_ speaker: Int) -> [Vote] {
        guard speaker > 0, let data = UserDefaults.standard.data(forKey: path(speaker)) else { return [] }
        return (try? JSONDecoder().decode([Vote].self, from: data)) ?? []
    }
    static func level(_ votes: [Vote]) -> Int {
        let recent = votes.suffix(5)
        if recent.filter({ $0.restored }).count >= 2 { return -1 }
        return recent.count >= 3 && recent.allSatisfy({ !$0.restored }) ? 1 : 0
    }
    static func showsAcknowledgement(reportID: UUID, votedID: UUID?, vote: Vote?) -> Bool {
        votedID == reportID && vote?.id == reportID && vote?.restored == false
    }
    static func record(_ report: AutoEditReport, restored: Bool) {
        guard let speaker = report.recipe?.retakeSpeaker, speaker > 0 else { return }
        var list = votes(speaker)
        if list.contains(where: { $0.id == report.id && $0.restored }) { return }
        list.removeAll { $0.id == report.id }
        list.append(Vote(id: report.id, restored: restored))
        if let data = try? JSONEncoder().encode(Array(list.suffix(5))) {
            UserDefaults.standard.set(data, forKey: path(speaker))
        }
    }
    static func matches(_ scene: AutoEditScene, _ report: AutoEditReport) -> Bool {
        report.reasons.contains { reason in
            reason.kind == "retake" && reason.clip == scene.clipIndex &&
            min(reason.end, scene.end) - max(reason.start, scene.start) > scene.duration * 0.5
        }
    }
}

/// 「こだわり設定」の「自動でやること」の 1 行(番号を選ぶと、覚えていることが下に出る)
struct VM3SpeakerPicker: View {
    @AppStorage(VM3Retake.key) var speaker = 0
    @State private var revision = 0
    @State private var confirmingReset = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AutoEditChoiceRow(title: String(localized: "話す人ごとに好みを覚える")) {
                Menu {
                    Picker("話す人ごとに好みを覚える", selection: $speaker) {
                        Text("覚えない").tag(0)
                        ForEach(1...8, id: \.self) { i in Text("話す人 \(i)").tag(i) }
                    }
                } label: {
                    AutoEditChoiceLabel(text: speakerName)
                }
                .accessibilityLabel(Text("話す人ごとに好みを覚える"))
                .accessibilityValue(Text(speakerName))
            }
            if speaker > 0 { memory }
        }
        .onChange(of: speaker) { _, _ in revision = 0 }
    }

    private var speakerName: String {
        speaker > 0 ? String(localized: "話す人 \(speaker)") : String(localized: "覚えない")
    }

    /// 選んだ人について覚えていること
    private var memory: some View {
        VStack(alignment: .leading, spacing: VM.Space.s) {
            Text("同じ人には同じ番号を選んでください。言い直しの切り方の好みを人ごとに覚えます。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            let level = VM3Retake.level(VM3Retake.votes(speaker))
            let strength = level < 0 ? String(localized: "控えめ") : level > 0 ? String(localized: "強め") : String(localized: "標準")
            Text("言い直しを切る強さ：\(strength)")
                .font(VM.Font.caption.weight(.semibold))
                .foregroundStyle(VM.Palette.textPrimary)
                .id(revision)
            Button("この人の学習を消す", role: .destructive) {
                confirmingReset = true
            }
            .font(VM.Font.caption.weight(.semibold))
            .tint(VM.Palette.danger)
            .confirmationDialog("話す人 \(speaker) の学習を消しますか？", isPresented: $confirmingReset, titleVisibility: .visible) {
                Button("この人の学習を消す", role: .destructive) {
                    UserDefaults.standard.removeObject(forKey: VM3Retake.path(speaker))
                    revision += 1
                }
                Button("キャンセル", role: .cancel) {}
            }
            if revision > 0 && VM3Retake.votes(speaker).isEmpty {
                Text("学習を消しました。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.success)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding([.horizontal, .bottom], VM.Space.m)
    }
}

struct VM3RetakeVote: View {
    let report: AutoEditReport
    let speaker: Int
    @State private var votedID: UUID?
    var body: some View {
        let vote = VM3Retake.votes(speaker).first { $0.id == report.id }
        if VM3Retake.showsAcknowledgement(reportID: report.id, votedID: votedID, vote: vote) {
            Label("覚えました。次回から言い直しの切り方の参考にします。", systemImage: "checkmark.circle")
                .font(VM.Font.body)
                .foregroundStyle(VM.Palette.success)
        } else if vote == nil {
            Button {
                VM3Retake.record(report, restored: false)
                votedID = report.id
            } label: {
                Text("話す人 \(speaker)：この切り方を覚える")
                    .frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: VM.Radius.button))
            .tint(VM.Palette.accent)
            Text("言い直しのカットがちょうどよければ押してください。次回からの参考にします。")
                .font(VM.Font.caption)
                .foregroundStyle(VM.Palette.textSecondary)
        }
    }
}
