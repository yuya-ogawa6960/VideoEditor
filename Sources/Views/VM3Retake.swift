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

struct VM3SpeakerPicker: View {
    @AppStorage(VM3Retake.key) var speaker = 0
    @State private var revision = 0
    var body: some View {
        VStack {
            Picker("話す人", selection: $speaker) {
                Text("学習しない").tag(0)
                ForEach(1...8, id: \.self) { i in Text("話す人 \(i)").tag(i) }
            }
            if speaker > 0 {
                let level = VM3Retake.level(VM3Retake.votes(speaker))
                Text(level < 0 ? String(localized: "控えめ") : level > 0 ? String(localized: "強め") : String(localized: "標準")).id(revision)
                Button("この人の学習を消す") {
                    UserDefaults.standard.removeObject(forKey: VM3Retake.path(speaker))
                    revision += 1
                }
            }
        }
    }
}

struct VM3RetakeVote: View {
    let report: AutoEditReport
    let speaker: Int
    @State private var voted = false
    var body: some View {
        if !voted && !VM3Retake.votes(speaker).contains(where: { $0.id == report.id }) {
            Button("話す人 \(speaker)：言い直しのカットはこれでよい") {
                VM3Retake.record(report, restored: false)
                voted = true
            }
        }
    }
}
