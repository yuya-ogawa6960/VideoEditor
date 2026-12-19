import Foundation
import Observation
import UIKit
import CryptoKit

// =====================================================================
// プロジェクト一覧(CapCut のホーム画面に相当)のメタデータ。
// 編集内容そのものは ProjectStore が Documents/Projects/<uuid>/ に保存し、
// ここでは名前・日時・長さ・クリップ数だけを Documents/Projects/library.json に持つ。
// `projects` は常に updatedAt の新しい順。
// 書き込みは touch() のような頻繁な更新は 1 秒にまとめ、作成/削除などはすぐに行う。
// =====================================================================

struct ProjectMeta: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var createdAt: Date
    var updatedAt: Date
    /// 出力タイムラインの長さ(秒)
    var duration: Double
    var clipCount: Int
    /// 動画の置き場所(後から追加したので、古いデータでは nil = アプリに取り込む)
    var mediaMode: ProjectMediaMode? = nil

    var effectiveMediaMode: ProjectMediaMode { mediaMode ?? .appCopy }
}

private struct LibraryFile: Codable {
    var version = 1
    var projects: [ProjectMeta]
}

@Observable
final class ProjectLibrary {
    static let shared = ProjectLibrary()

    /// updatedAt の新しい順
    private(set) var projects: [ProjectMeta] = []

    /// サムネイルが書き換わったことを一覧に知らせるためのカウンタ(表示の再読み込み用)
    private(set) var thumbnailRevision: Int = 0

    @ObservationIgnored private var writeQueue = DispatchQueue(label: "ProjectLibrary.write", qos: .utility)
    @ObservationIgnored private var lock = NSLock()
    @ObservationIgnored private var pendingWrite: DispatchWorkItem?

    static var libraryURL: URL {
        ProjectStore.projectsDirectory.appendingPathComponent("library.json")
    }

    /// 一覧の控え(library.json を書けたあとに同じ内容を書く)
    static var libraryBackupURL: URL {
        ProjectStore.projectsDirectory.appendingPathComponent("library.json.bak")
    }

    private init() {
        reload()
    }

    // MARK: - 読み込み

    /// library.json を読み直す。一覧にないプロジェクトフォルダの拾い上げと、
    /// 旧バージョン(current.json)からの移行もここで行う
    func reload() {
        flush()
        var list: [ProjectMeta] = []
        var changed = false
        // 一覧が読めないときは控え(library.json.bak)を使う。前は 1 回読めないだけでフォルダから作り直し、
        // すべてのプロジェクトの名前が「復元されたプロジェクト」になっていた。
        // 控えも読めないときだけフォルダから作り直し、名前はファイルの読めるところから拾う
        var recoveredNames: [UUID: String] = [:]
        if let saved = Self.readList(at: Self.libraryURL) {
            list = saved
        } else if let backup = Self.readList(at: Self.libraryBackupURL) {
            list = backup
            changed = true
        } else {
            recoveredNames = Self.recoverNames(at: Self.libraryBackupURL)
            for (id, name) in Self.recoverNames(at: Self.libraryURL) {
                recoveredNames[id] = name
            }
        }

        // フォルダはあるが一覧に載っていないプロジェクト(一覧の保存失敗など)を拾う
        let known = Set(list.map { $0.id })
        for id in ProjectStore.storedProjectIDs() where !known.contains(id) {
            let dates = ProjectStore.fileDates(projectID: id)
            let snapshot = ProjectStore.load(projectID: id)
            let now = Date()
            list.append(ProjectMeta(id: id,
                                    name: recoveredNames[id] ?? String(localized: "復元されたプロジェクト"),
                                    createdAt: dates.created ?? now,
                                    updatedAt: dates.modified ?? now,
                                    duration: snapshot?.totalDuration ?? 0,
                                    clipCount: snapshot?.clips.count ?? 0))
            changed = true
        }

        // 旧バージョン(単一プロジェクト)からの移行:一覧が空のときだけ取り込む
        if list.isEmpty, ProjectStore.hasLegacyProject {
            let id = UUID()
            if let imported = ProjectStore.importLegacyProject(into: id) {
                let now = Date()
                list.append(ProjectMeta(id: id,
                                        name: String(localized: "以前の編集"),
                                        createdAt: imported.createdAt ?? now,
                                        updatedAt: imported.modifiedAt ?? now,
                                        duration: imported.snapshot.totalDuration,
                                        clipCount: imported.snapshot.clips.count))
                changed = true
                generateThumbnailIfMissing(projectID: id, snapshot: imported.snapshot)
            }
        }

        projects = Self.sorted(list)
        if changed {
            writeNow()
        }
    }

    /// 一覧のファイル(library.json かその控え)を読む。無い・読めないときは nil
    private static func readList(at url: URL) -> [ProjectMeta]? {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(LibraryFile.self, from: data) else { return nil }
        return file.projects
    }

    /// 形式どおりに読めない一覧のファイルから、読めるところの ID → 名前だけを拾う
    /// (1 件でも知らない値があると全体が読めなくなるので、項目ごとに見る)。拾えなければ空
    private static func recoverNames(at url: URL) -> [UUID: String] {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let entries = root["projects"] as? [Any] else { return [:] }
        var names: [UUID: String] = [:]
        for entry in entries {
            guard let fields = entry as? [String: Any],
                  let idText = fields["id"] as? String,
                  let id = UUID(uuidString: idText),
                  let name = fields["name"] as? String,
                  !name.isEmpty else { continue }
            names[id] = name
        }
        return names
    }

    func project(id: UUID) -> ProjectMeta? {
        projects.first(where: { $0.id == id })
    }

    // MARK: - 作成 / 変更 / 削除

    /// 新しい空のプロジェクトを作る。名前を省略すると「プロジェクト N」
    @discardableResult
    func create(name: String? = nil, mediaMode: ProjectMediaMode? = nil) -> ProjectMeta {
        let now = Date()
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let meta = ProjectMeta(id: UUID(),
                               name: trimmed.isEmpty ? defaultName() : trimmed,
                               createdAt: now,
                               updatedAt: now,
                               duration: 0,
                               clipCount: 0,
                               mediaMode: mediaMode)
        ProjectStore.ensureProjectDirectory(projectID: meta.id)
        projects.insert(meta, at: 0)
        writeNow()
        return meta
    }

    struct RebuildReceipt: Codable {
        let owner: UUID
        let meta: ProjectMeta
        let digest: Data

        init(owner: UUID, meta: ProjectMeta, data: Data) {
            self.owner = owner
            self.meta = meta
            self.digest = Data(SHA256.hash(data: data))
        }

        func matches(source: UUID, current: ProjectMeta, data: Data) -> Bool {
            owner == source && current.id != source && current == meta &&
                digest == Data(SHA256.hash(data: data))
        }
    }

    // No automatic removal on missing or legacy receipts, rename, edit or broken data.
    func saveBeforeRebuild(id: UUID, snapshot: ProjectSnapshot) -> Bool {
        guard let source = project(id: id), !snapshot.clips.isEmpty,
              !ProjectStore.isUnreadable(projectID: id),
              ProjectStore.saveNow(snapshot, projectID: id),
              let data = ProjectStore.projectFileData(projectID: id) else { return false }
        let key = "vm.rebuild.copy." + id.uuidString
        let previous = UserDefaults.standard.data(forKey: key).flatMap {
            try? JSONDecoder().decode(RebuildReceipt.self, from: $0)
        }
        func unchanged(_ receipt: RebuildReceipt) -> Data? {
            let oldID = receipt.meta.id
            guard oldID != id, receipt.owner == id, let current = project(id: oldID),
                  current == receipt.meta, !ProjectStore.isUnreadable(projectID: oldID) else { return nil }
            ProjectStore.flush(projectID: oldID)
            guard let old = ProjectStore.projectFileData(projectID: oldID),
                  receipt.matches(source: id, current: current, data: old),
                  Self.readList(at: Self.libraryURL)?.contains(current) == true else { return nil }
            return old
        }
        if let previous, let old = unchanged(previous), Self.sameRebuildData(data, old) {
            return true
        }
        guard let copy = duplicate(id: id) else { return false }
        rename(id: copy.id, to: source.name + String(localized: "（作り直し前の控え）"))
        flush()
        guard let saved = project(id: copy.id),
              Self.readList(at: Self.libraryURL)?.contains(saved) == true,
              ProjectStore.projectFileData(projectID: copy.id) == data,
              let receipt = try? JSONEncoder().encode(RebuildReceipt(owner: id, meta: saved, data: data)) else {
            delete(id: copy.id)
            return false
        }
        UserDefaults.standard.set(receipt, forKey: key)
        if let previous, previous.meta.id != copy.id, unchanged(previous) != nil {
            delete(id: previous.meta.id)
        }
        return true
    }

    static func sameRebuildData(_ a: Data, _ b: Data) -> Bool {
        guard let lhs = try? JSONSerialization.jsonObject(with: a) as? NSDictionary,
              let rhs = try? JSONSerialization.jsonObject(with: b) as? NSDictionary else { return false }
        return lhs.isEqual(rhs)
    }

    func rename(id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let i = projects.firstIndex(where: { $0.id == id }),
              projects[i].name != trimmed else { return }
        projects[i].name = trimmed
        writeNow()
    }

    /// 編集内容とサムネイルをコピーした新しいプロジェクトを作る(素材ファイルは共有)
    @discardableResult
    func duplicate(id: UUID) -> ProjectMeta? {
        guard let source = projects.first(where: { $0.id == id }) else { return nil }
        let now = Date()
        let copy = ProjectMeta(id: UUID(),
                               name: duplicateName(for: source.name),
                               createdAt: now,
                               updatedAt: now,
                               duration: source.duration,
                               clipCount: source.clipCount,
                               mediaMode: source.mediaMode)
        guard ProjectStore.copyProjectFiles(from: source.id, to: copy.id) else {
            ProjectStore.delete(projectID: copy.id)
            return nil
        }
        projects.insert(copy, at: 0)
        writeNow()
        return copy
    }

    /// 動画の置き場所を変える(これから取り込む動画に使う。取り込み済みの動画はそのまま)
    func setMediaMode(id: UUID, to mode: ProjectMediaMode) {
        guard let i = projects.firstIndex(where: { $0.id == id }),
              projects[i].mediaMode != mode else { return }
        projects[i].mediaMode = mode
        writeNow()
    }

    /// 一覧から外し、保存フォルダも削除する(素材ファイルは消さない)
    func delete(id: UUID) {
        projects.removeAll { $0.id == id }
        CaptionTermCleanup.project(id, remaining: projects.map(\.id))
        ProjectStore.delete(projectID: id)
        writeNow()
    }

    /// 編集のたびに呼ぶ。更新日時・長さ・クリップ数を更新し、先頭に移動する(書き込みはまとめて行う)
    func touch(id: UUID, duration: Double, clipCount: Int) {
        guard let i = projects.firstIndex(where: { $0.id == id }) else { return }
        var meta = projects[i]
        meta.updatedAt = Date()
        meta.duration = duration.isFinite ? max(0, duration) : 0
        meta.clipCount = clipCount
        if i == 0 {
            projects[0] = meta
        } else {
            projects.remove(at: i)
            projects.insert(meta, at: 0)
        }
        scheduleWrite()
    }

    /// サムネイルを書き換えたあとに呼ぶと、表示中の一覧が読み直す
    func noteThumbnailChanged() {
        thumbnailRevision &+= 1
    }

    // MARK: - 名前

    private func defaultName() -> String {
        let existing = Set(projects.map { $0.name })
        var n = projects.count + 1
        var candidate = String(localized: "プロジェクト \(n)")
        while existing.contains(candidate) {
            n += 1
            candidate = String(localized: "プロジェクト \(n)")
        }
        return candidate
    }

    private func duplicateName(for name: String) -> String {
        let existing = Set(projects.map { $0.name })
        let base = String(localized: "\(name) のコピー")
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    private static func sorted(_ list: [ProjectMeta]) -> [ProjectMeta] {
        list.sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - サムネイル(移行したプロジェクト用)

    private func generateThumbnailIfMissing(projectID: UUID, snapshot: ProjectSnapshot) {
        guard let clip = snapshot.clips.first,
              !ProjectStore.hasThumbnail(projectID: projectID) else { return }
        let url = clip.url
        let time = clip.startTime
        Task {
            guard let image = await MediaStore.thumbnail(for: url, at: time, maxPixel: 400) else { return }
            ProjectStore.saveThumbnail(image, projectID: projectID)
            await MainActor.run {
                self.noteThumbnailChanged()
            }
        }
    }

    // MARK: - 書き込み

    private func scheduleWrite() {
        let copy = projects
        let item = DispatchWorkItem { Self.write(copy) }
        lock.lock()
        pendingWrite?.cancel()
        pendingWrite = item
        lock.unlock()
        writeQueue.asyncAfter(deadline: .now() + 1.0, execute: item)
    }

    private func writeNow() {
        lock.lock()
        pendingWrite?.cancel()
        pendingWrite = nil
        lock.unlock()
        let copy = projects
        writeQueue.sync { Self.write(copy) }
    }

    /// まとめ書き待ちの変更があればいま書き込む(バックグラウンド移行時など)
    func flush() {
        lock.lock()
        let pending = pendingWrite
        pendingWrite = nil
        lock.unlock()
        guard let pending else { return }
        pending.cancel()
        let copy = projects
        writeQueue.sync { Self.write(copy) }
    }

    private static func write(_ list: [ProjectMeta]) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(LibraryFile(projects: list))
            try data.write(to: libraryURL, options: .atomic)
            // 書けた内容を控えにも残す(library.json が読めなくなったときに reload が使う)
            do {
                try data.write(to: libraryBackupURL, options: .atomic)
            } catch {
                print("ProjectLibrary: backup write failed: \(error)")
            }
        } catch {
            print("ProjectLibrary: write failed: \(error)")
        }
    }
}
