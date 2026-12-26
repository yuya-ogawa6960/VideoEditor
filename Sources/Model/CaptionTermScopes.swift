import SwiftUI

enum CaptionTermScope: Hashable {
    case project(UUID), job(UUID), pattern(UUID), global

    var key: String? {
        switch self {
        case .project(let id): return "vm.terms.project." + id.uuidString
        case .job(let id): return "vm.terms.job." + id.uuidString
        case .pattern(let id): return "vm.terms.pattern." + id.uuidString
        case .global: return nil
        }
    }

    func load() -> [CaptionTerm] {
        guard let key else { return CaptionTermDictionary.load() }
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([CaptionTerm].self, from: data)) ?? []
    }

    func save(_ items: [CaptionTerm]) {
        guard let key else { CaptionTermDictionary.save(items); return }
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: key) }
    }

    func add(from: String, to: String) {
        guard self != .global else { CaptionTermDictionary.add(from: from, to: to); return }
        let name = from.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = to.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != value else { return }
        var terms = load()
        if let i = terms.firstIndex(where: { $0.from == name }) { terms[i].to = value }
        else { terms.append(CaptionTerm(from: name, to: value)) }
        save(terms)
    }

    /// 名前の正しい書き方だけを登録する
    func add(name: String) {
        save(CaptionTermDictionary.adding(name: name, to: load()))
    }
}

struct CaptionScopes {
    var project: UUID? = nil
    var pattern: UUID? = nil
    var hasBrief = false

    var bindingKey: String { "vm.terms.binding." + (project?.uuidString ?? "") }
    var linked: UUID? {
        guard hasBrief, let project else { return nil }
        return UserDefaults.standard.string(forKey: bindingKey).flatMap { UUID(uuidString: $0) } ?? project
    }
    func resolved() -> [CaptionTerm] {
        let scopes: [CaptionTermScope?] = [project.map(CaptionTermScope.project), linked.map(CaptionTermScope.job),
                                       pattern.map(CaptionTermScope.pattern), .global]
        return Self.merge(scopes.compactMap { $0?.load() })
    }

    static func merge(_ groups: [[CaptionTerm]]) -> [CaptionTerm] {
        var seen = Set<String>()
        var names = Set<String>()
        return groups.flatMap { $0 }.filter {
            // 置き換える前が無いものは、名前の正しい書き方
            if $0.from.isEmpty { return !$0.to.isEmpty && names.insert($0.to).inserted }
            return $0.from != $0.to && seen.insert($0.from).inserted
        }
    }
}

private struct CaptionScopesKey: EnvironmentKey {
    static let defaultValue = CaptionScopes()
}

extension EnvironmentValues {
    var captionScopes: CaptionScopes {
        get { self[CaptionScopesKey.self] }
        set { self[CaptionScopesKey.self] = newValue }
    }
}

struct CaptionScopePicker: View {
    let context: CaptionScopes
    @Binding var selected: CaptionTermScope
    @State private var job: UUID?
    var body: some View {
        if let project = context.project {
            Section {
                Picker("用語を使う範囲", selection: $selected) {
                    Text("このプロジェクト").tag(CaptionTermScope.project(project))
                    if let id = job ?? context.linked { Text("この案件").tag(CaptionTermScope.job(id)) }
                    if let id = context.pattern { Text("いつもの型").tag(CaptionTermScope.pattern(id)) }
                    Text("すべてのプロジェクト").tag(CaptionTermScope.global)
                }
                if context.hasBrief {
                    Menu {
                        Button("このプロジェクト専用の案件辞書に戻す") { link(project) }
                        ForEach(ProjectLibrary.shared.projects.filter {
                            $0.id != project && !CaptionTermScope.job($0.id).load().isEmpty
                        }) { other in
                            Button { link(other.id) } label: { Text(verbatim: other.name) }
                        }
                    } label: { Label("別のプロジェクトと案件辞書を共有", systemImage: "books.vertical") }
                    if let id = job ?? context.linked, id != project {
                        Text("共有中の辞書を変更すると、共有先にも反映されます。")
                            .font(VM.Font.caption)
                            .foregroundStyle(VM.Palette.warning)
                        if let meta = ProjectLibrary.shared.project(id: id) { Text(verbatim: meta.name) }
                    }
                }
            } footer: {
                Text("同じ用語は、このプロジェクト、この案件、いつもの型、すべてのプロジェクトの順で優先します。")
                    .font(VM.Font.caption)
                    .foregroundStyle(VM.Palette.textSecondary)
            }
            .listRowBackground(VM.Palette.surface)
            .listRowSeparatorTint(VM.Palette.hairline)
        }
    }

    private func link(_ id: UUID) {
        UserDefaults.standard.set(id.uuidString, forKey: context.bindingKey)
        job = id
        selected = .job(id)
    }
}

enum CaptionTermCleanup {
    static func project(_ id: UUID, remaining: [UUID], defaults: UserDefaults = .standard) {
        let binding = CaptionScopes(project: id).bindingKey
        let shared = defaults.string(forKey: binding).flatMap { UUID(uuidString: $0) }
        defaults.removeObject(forKey: binding)
        if let key = CaptionTermScope.project(id).key { defaults.removeObject(forKey: key) }
        for owner in Set([id, shared ?? id]) {
            guard !remaining.contains(owner), !remaining.contains(where: {
                defaults.string(forKey: CaptionScopes(project: $0).bindingKey) == owner.uuidString
            }) else { continue }
            if let key = CaptionTermScope.job(owner).key { defaults.removeObject(forKey: key) }
        }
    }

    static func pattern(_ id: UUID, defaults: UserDefaults = .standard) {
        if let key = CaptionTermScope.pattern(id).key { defaults.removeObject(forKey: key) }
        defaults.removeObject(forKey: "vm.pace." + id.uuidString)
    }
}
