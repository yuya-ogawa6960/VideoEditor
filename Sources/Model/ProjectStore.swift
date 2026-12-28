import Foundation
import CoreGraphics
import CryptoKit
import UIKit
import Photos

// =====================================================================
// プロジェクトの自動保存と復元(プロジェクトごとに別ファイル)。
//   Documents/Projects/<uuid>/project.json   … 編集内容
//   Documents/Projects/<uuid>/project.json.bak … 読めることを確かめた控え(project.json が読めなくなったときに戻す)
//   Documents/Projects/<uuid>/thumbnail.jpg  … 一覧用サムネイル
//   Documents/Projects/library.json          … 一覧のメタデータ(ProjectLibrary が管理)
// CapCut の口コミで多い「編集中に落ちて作業が消える」への対策として、
// 変更のたびに(0.5 秒にまとめて)保存し、プロジェクトを開いたときに読み込む。
// 素材ファイルは MediaStore.mediaDirectory にあるので、ファイル名だけを保存する
// (アプリ更新でコンテナのパスが変わっても復元できるように)。
// 旧バージョンの単一ファイル Documents/Projects/current.json は、一覧が空のときに
// ProjectLibrary が 1 回だけ取り込んで削除する(importLegacyProject)。
//
// 保存形式(project.json)は version 5(ProjectFile.supportedVersion。これより新しい番号のファイルは、古いアプリが
// 知らない項目を消してしまわないよう開かない。項目を増やして古いアプリで消えると困るときは番号を上げる)。
// version 2 まで: 第3弾で増えた項目(トランジション、アニメーション、
// 切り抜き、速度カーブ、逆再生、静止画、HSL/LUT、字幕テンプレート、単語タイミング、
// 音声エフェクト、キーフレーム、テキスト、手書き、マーカー、透かし、サムネ設定)は
// すべて省略可能で、旧ファイル(version 1)はそのまま読み込める。
// 第4弾で増えた項目(マスク、自動リフレーム、手ぶれ補正、画質補正、3D ズーム)も省略可能
// (version は 2 のまま)。解析結果のサンプル列は [[Double]] の行(数値だけの配列)で
// 小さく保存する(リフレーム: [time, x, y, confidence]、手ぶれ: [time, dx, dy, rotation])。
// 字幕スタイルと出力設定は StoredSubtitleStyle / StoredCanvas にまとめた
// (PresetStore も同じ Codable を使う)。旧ファイルの平らな項目からも復元する。
// =====================================================================

enum ProjectStore {
    static var projectsDirectory: URL {
        let docs = StorageLocations.applicationSupport
        let dir = docs.appendingPathComponent("Projects", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// 旧バージョン(単一プロジェクト)の保存ファイル。移行後は削除される
    static var legacyCurrentURL: URL { projectsDirectory.appendingPathComponent("current.json") }

    static let projectFileName = "project.json"
    static let thumbnailFileName = "thumbnail.jpg"

    /// プロジェクトのフォルダ(ここでは作成しない)
    static func projectDirectory(projectID: UUID) -> URL {
        projectsDirectory.appendingPathComponent(projectID.uuidString, isDirectory: true)
    }

    static func projectFileURL(projectID: UUID) -> URL {
        projectDirectory(projectID: projectID).appendingPathComponent(projectFileName)
    }

    static func thumbnailURL(projectID: UUID) -> URL {
        projectDirectory(projectID: projectID).appendingPathComponent(thumbnailFileName)
    }

    /// プロジェクトのフォルダを(なければ)作る
    @discardableResult
    static func ensureProjectDirectory(projectID: UUID) -> URL {
        let dir = projectDirectory(projectID: projectID)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func hasProjectFile(projectID: UUID) -> Bool {
        FileManager.default.fileExists(atPath: projectFileURL(projectID: projectID).path)
    }

    static func hasThumbnail(projectID: UUID) -> Bool {
        FileManager.default.fileExists(atPath: thumbnailURL(projectID: projectID).path)
    }

    // MARK: - 遅延書き込み(プロジェクト ID ごとにまとめる)

    private enum WorkKind: Hashable {
        case snapshot
        case thumbnail
    }

    private struct WorkKey: Hashable {
        let projectID: UUID
        let kind: WorkKind
    }

    private struct PendingWork {
        let generation: UInt64
        let item: DispatchWorkItem
        let action: () -> Void
    }

    /// 書き込みはすべてこの直列キューで行う(同じファイルへの同時書き込みを避ける)
    private static let queue = DispatchQueue(label: "ProjectStore.save", qos: .utility)
    private static let lock = NSLock()
    private static var pending: [WorkKey: PendingWork] = [:]
    private static var generation: UInt64 = 0

    private static func schedule(_ key: WorkKey, delay: TimeInterval, action: @escaping () -> Void) {
        lock.lock()
        generation &+= 1
        let myGeneration = generation
        let item = DispatchWorkItem {
            lock.lock()
            if let current = pending[key], current.generation == myGeneration {
                pending[key] = nil
            }
            lock.unlock()
            action()
        }
        if let previous = pending[key] {
            previous.item.cancel()
        }
        pending[key] = PendingWork(generation: myGeneration, item: item, action: action)
        lock.unlock()
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// 予約済みの書き込みを取り消して返す(実行はしない)
    private static func takePending(_ key: WorkKey) -> PendingWork? {
        lock.lock()
        let work = pending[key]
        pending[key] = nil
        lock.unlock()
        work?.item.cancel()
        return work
    }

    /// 予約済みの書き込みをいま実行する
    private static func flush(_ key: WorkKey) {
        guard let work = takePending(key) else { return }
        queue.sync { work.action() }
    }

    /// このプロジェクトの予約済みの書き込みをすべていま実行する
    static func flush(projectID: UUID) {
        flush(WorkKey(projectID: projectID, kind: .snapshot))
        flush(WorkKey(projectID: projectID, kind: .thumbnail))
    }

    /// すべてのプロジェクトの予約済みの書き込みをいま実行する(バックグラウンド移行時など)
    static func flushAll() {
        lock.lock()
        let works = Array(pending.values)
        pending.removeAll()
        lock.unlock()
        for work in works {
            work.item.cancel()
            queue.sync { work.action() }
        }
    }

    // MARK: - 編集内容の保存 / 読み込み

    /// 0.5 秒間隔にまとめて保存する(スライダー操作中に書き込みすぎないように)
    static func scheduleSave(_ snapshot: ProjectSnapshot, projectID: UUID) {
        schedule(WorkKey(projectID: projectID, kind: .snapshot), delay: 0.5) {
            _ = writeSnapshot(snapshot, projectID: projectID)
        }
    }

    /// 予約を取り消してすぐに保存する(プロジェクトを閉じるときなど)。書き込めたら true
    /// (空き容量が無いときなどは false。閉じる前に知らせる)
    @discardableResult
    static func saveNow(_ snapshot: ProjectSnapshot, projectID: UUID) -> Bool {
        _ = takePending(WorkKey(projectID: projectID, kind: .snapshot))
        var saved = false
        queue.sync { saved = writeSnapshot(snapshot, projectID: projectID) }
        // 閉じるときの保存は、書いた内容が読めることを確かめてから控え(project.json.bak)にする(読み直しは裏で行う)。
        // 書けなかったときは前の控えをそのまま残す
        if saved {
            queue.async { refreshBackupIfReadable(projectID: projectID) }
        }
        return saved
    }

    /// 書き込めたら true(読めなかった project.json に書き込まないときも true)。
    /// 失敗・回復は saveStatusDidChange で編集画面に知らせる(前は print するだけで、閉じると編集が黙って消えていた)
    private static func writeSnapshot(_ snapshot: ProjectSnapshot, projectID: UUID) -> Bool {
        // 読めなかった project.json には書き込まない(空のまま開いた内容で上書きすると、元の編集内容がすべて消える)
        if isUnreadable(projectID: projectID) {
            print("ProjectStore: skipped saving over an unreadable project file (\(projectID))")
            return true
        }
        var file = ProjectFile(snapshot: snapshot)
        // 写真ライブラリから読み出せない・素材ファイルが見つからないために編集画面に出していない項目も、元の位置に戻して保存する
        heldUnresolvedItems(projectID: projectID)?.restore(into: &file)
        file.refreshVersion()
        do {
            let data = try encodeProjectFile(file)
            ensureProjectDirectory(projectID: projectID)
            try data.write(to: projectFileURL(projectID: projectID), options: .atomic)
            noteSaveResult(true, projectID: projectID)
            return true
        } catch {
            print("ProjectStore: save failed (\(projectID)): \(error)")
            noteSaveResult(false, projectID: projectID)
            return false
        }
    }

    /// JSON に書けない数値(NaN・無限大)の代わりにいったん書く目印(encodeProjectFile があとで 0 に置き換える)
    private static let nonFiniteNumberToken = "VideoManiaNonFiniteNumber"

    /// project.json 形式のデータにする。
    /// 数値に NaN・無限大が 1 つでも混ざると JSONEncoder は失敗し、そのプロジェクトは二度と保存できなくなっていた。
    /// そのときは書けない数値だけを 0 にして保存する(ファイルにはふつうの数値しか残らないので、前の版のアプリでも読める)
    private static func encodeProjectFile(_ file: ProjectFile) throws -> Data {
        do {
            return try JSONEncoder().encode(file)
        } catch {
            let encoder = JSONEncoder()
            encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: nonFiniteNumberToken,
                                                                          negativeInfinity: nonFiniteNumberToken,
                                                                          nan: nonFiniteNumberToken)
            let data = try encoder.encode(file)
            print("ProjectStore: replaced non-finite numbers with 0 while saving")
            let text = String(decoding: data, as: UTF8.self)
            let replaced = text.replacingOccurrences(of: "\"" + nonFiniteNumberToken + "\"", with: "0")
            return Data(replaced.utf8)
        }
    }

    // MARK: - 保存の失敗(空き容量が無いときなど。編集画面に知らせる)

    /// 保存できなくなった・また保存できるようになったときに送る(メインスレッド)。
    /// userInfo: "projectID"(UUID)・"failed"(Bool)
    static let saveStatusDidChange = Notification.Name("ProjectStore.saveStatusDidChange")
    private static let saveStatusLock = NSLock()
    /// 最後の保存に失敗したプロジェクト
    private static var failedSaves: Set<UUID> = []

    /// 最後の保存に失敗したままか
    static func hasSaveFailure(projectID: UUID) -> Bool {
        saveStatusLock.lock()
        defer { saveStatusLock.unlock() }
        return failedSaves.contains(projectID)
    }

    /// 保存の結果を覚え、失敗した・回復したときだけ知らせる
    private static func noteSaveResult(_ saved: Bool, projectID: UUID) {
        saveStatusLock.lock()
        let changed: Bool
        if saved {
            changed = failedSaves.remove(projectID) != nil
        } else {
            changed = failedSaves.insert(projectID).inserted
        }
        saveStatusLock.unlock()
        guard changed else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: saveStatusDidChange, object: nil,
                                            userInfo: ["projectID": projectID, "failed": !saved])
        }
    }

    /// 保存済みのプロジェクトを開いた結果
    enum LoadResult {
        /// 保存ファイルが無い(まだ何も保存していない新しいプロジェクト)
        case notFound
        /// 読み込めた。missingMediaItems は素材ファイルが見つからず、編集画面に出さずに残した項目
        /// (クリップ・オーバーレイ・ナレーションの ID と、BGM は "bgm"。写真ライブラリから読み出せないものは含めない)
        case loaded(ProjectSnapshot, missingMediaItems: [String])
        /// 保存ファイルはあるが読めない(壊れている・新しいバージョンのアプリの形式など)。
        /// 空のプロジェクトとして開くと閉じるときの保存で中身が消えるので、開かずにこのファイルへの保存も止める。
        /// backupAvailable: 前回きちんと保存できた控え(project.json.bak)が読める
        case unreadable(backupAvailable: Bool)
    }

    /// 保存済みのプロジェクトを開く。
    /// 素材ファイルが見つからないクリップ・オーバーレイ・ナレーション・BGM と、写真ライブラリの動画をいま読み出せない
    /// (許可がない・iCloud から取れない)クリップ・オーバーレイは編集画面に出さないが、保存ファイルからは消さない
    /// (覚えておいて保存のたびに元の位置に戻す。読めるようになれば次に開いたときに戻る)。
    /// 前は素材ファイルが見つからない項目を外したまま保存していたので、プロジェクトから消えてしまっていた。
    /// メインのクリップだけは外さず、同じ長さの「映像なし」のクリップとして編集画面に出す(後ろの部品の位置がずれないように。
    /// isMissingMedia で見分ける。missingMediaItems にはその ID も入る)。
    /// 読めた project.json は控え(project.json.bak)にしておき、あとで読めなくなったときに戻せるようにする
    static func open(projectID: UUID) -> LoadResult {
        flush(projectID: projectID)
        let url = projectFileURL(projectID: projectID)
        guard FileManager.default.fileExists(atPath: url.path) else {
            setHeldUnresolvedItems(nil, projectID: projectID)
            setUnreadable(false, projectID: projectID)
            setFromNewerApp(false, projectID: projectID)
            return .notFound
        }
        // 新しいバージョンのアプリが保存したファイル(version がこのアプリの知っている番号より大きい)も「読めない」扱いにする。
        // 読めてしまうと、このアプリの知らない項目(あとから増えた設定)を落としたまま保存し直して、黙って消してしまう
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(ProjectFile.self, from: data),
              file.version <= ProjectFile.supportedVersion else {
            // 前は「保存ファイルが無い」と同じ扱いで空のまま開き、閉じるときの保存で中身を消していた
            print("ProjectStore: project file is unreadable (\(projectID))")
            setHeldUnresolvedItems(nil, projectID: projectID)
            setUnreadable(true, projectID: projectID)
            // 新しいバージョンのアプリで保存したファイルは壊れていない。控え(古い内容)で上書きすると新しい編集が消えるので、
            // 「前回の状態に戻す」は出さず、アプリの更新を案内する(isFromNewerApp)
            let fromNewerApp = (try? Data(contentsOf: url)).map { projectFileIsFromNewerApp($0) } ?? false
            setFromNewerApp(fromNewerApp, projectID: projectID)
            if fromNewerApp {
                return .unreadable(backupAvailable: false)
            }
            return .unreadable(backupAvailable: readableBackupData(projectID: projectID) != nil)
        }
        setUnreadable(false, projectID: projectID)
        setFromNewerApp(false, projectID: projectID)
        queue.async { writeBackup(data, projectID: projectID) }
        let restored = file.makeSnapshotHoldingUnresolved()
        setHeldUnresolvedItems(restored.unresolved, projectID: projectID)
        FilterLUT.warm(FilterLUT.names(restored.snapshot))
        return .loaded(restored.snapshot, missingMediaItems: restored.unresolved?.missingMedia ?? [])
    }

    /// 保存済みのプロジェクトを読み込む(一覧の拾い上げなど。開き方は open と同じ)。
    /// 保存ファイルが無い・読めないときは nil
    static func load(projectID: UUID) -> ProjectSnapshot? {
        if case .loaded(let snapshot, _) = Self.open(projectID: projectID) {
            return snapshot
        }
        return nil
    }

    /// project.json の生データ(予約済みの書き込みを済ませてから読む)。なければ nil
    static func projectFileData(projectID: UUID) -> Data? {
        flush(projectID: projectID)
        return try? Data(contentsOf: projectFileURL(projectID: projectID))
    }

    /// project.json の生データからスナップショットを作る(素材は現在の mediaDirectory で解決)。
    /// 形式が読めなければ nil
    static func snapshot(fromProjectFileData data: Data) -> ProjectSnapshot? {
        guard let file = try? JSONDecoder().decode(ProjectFile.self, from: data) else { return nil }
        return file.makeSnapshot()
    }

    /// スナップショットを project.json 形式のデータにする(パッケージ書き出しなど)
    static func projectFileData(from snapshot: ProjectSnapshot) throws -> Data {
        var file = ProjectFile(snapshot: snapshot)
        file.refreshVersion()
        return try encodeProjectFile(file)
    }

    /// プロジェクトのフォルダごと削除する(素材ファイルは共有なので消さない)
    static func delete(projectID: UUID) {
        _ = takePending(WorkKey(projectID: projectID, kind: .snapshot))
        _ = takePending(WorkKey(projectID: projectID, kind: .thumbnail))
        lock.lock()
        lastThumbnails[projectID] = nil
        lock.unlock()
        setHeldUnresolvedItems(nil, projectID: projectID)
        setUnreadable(false, projectID: projectID)
        setFromNewerApp(false, projectID: projectID)
        let dir = projectDirectory(projectID: projectID)
        queue.sync {
            if FileManager.default.fileExists(atPath: dir.path) {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    /// project.json とサムネイルを別のプロジェクト ID にコピーする(複製用)。
    /// 控え(project.json.bak)もコピーする(読めないプロジェクトを複製しても、同じように前の状態に戻せるように)。
    /// 素材ファイルは共有のままコピーしない。コピーすべきファイルがなければ何もせず true
    static func copyProjectFiles(from sourceID: UUID, to destinationID: UUID) -> Bool {
        flush(projectID: sourceID)
        ensureProjectDirectory(projectID: destinationID)
        let fm = FileManager.default
        let pairs: [(URL, URL)] = [
            (projectFileURL(projectID: sourceID), projectFileURL(projectID: destinationID)),
            (thumbnailURL(projectID: sourceID), thumbnailURL(projectID: destinationID)),
            (backupURL(projectID: sourceID), backupURL(projectID: destinationID))
        ]
        var ok = true
        queue.sync {
            for (src, dst) in pairs where fm.fileExists(atPath: src.path) {
                do {
                    if fm.fileExists(atPath: dst.path) {
                        try fm.removeItem(at: dst)
                    }
                    try fm.copyItem(at: src, to: dst)
                } catch {
                    print("ProjectStore: copy failed: \(error)")
                    ok = false
                }
            }
        }
        return ok
    }

    /// 外部から持ち込んだ project.json(とサムネイル)を指定したプロジェクト ID に書き込む
    /// (ProjectPackage の読み込み用)。予約済みの書き込みは取り消す
    static func writeImportedProject(fileData: Data, thumbnailData: Data?, projectID: UUID) throws {
        _ = takePending(WorkKey(projectID: projectID, kind: .snapshot))
        _ = takePending(WorkKey(projectID: projectID, kind: .thumbnail))
        lock.lock()
        lastThumbnails[projectID] = nil
        lock.unlock()
        setHeldUnresolvedItems(nil, projectID: projectID)
        ensureProjectDirectory(projectID: projectID)
        var failure: Error?
        queue.sync {
            do {
                try fileData.write(to: projectFileURL(projectID: projectID), options: .atomic)
                if let thumbnailData {
                    try thumbnailData.write(to: thumbnailURL(projectID: projectID), options: .atomic)
                }
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
    }

    /// Projects フォルダの中のプロジェクトのフォルダ全部(project.json が無く、控えだけが残っているものも含む)。
    /// フォルダの一覧を読めなければ nil(「1 つも無い」と区別する。素材の片づけが、全部使っていないと思い込まないように)
    private static func projectFolderIDs() -> [UUID]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: projectsDirectory.path) else { return nil }
        return names.compactMap { UUID(uuidString: $0) }
    }

    /// Projects フォルダ内で project.json を持つプロジェクト ID(一覧との突き合わせ用)
    static func storedProjectIDs() -> [UUID] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: projectsDirectory,
                                                      includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { return [] }
        var result: [UUID] = []
        for url in items {
            guard let id = UUID(uuidString: url.lastPathComponent) else { continue }
            if fm.fileExists(atPath: url.appendingPathComponent(projectFileName).path) {
                result.append(id)
            }
        }
        return result
    }

    /// project.json の作成日時・更新日時(なければ nil)
    static func fileDates(projectID: UUID) -> (created: Date?, modified: Date?) {
        let url = projectFileURL(projectID: projectID)
        guard let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) else {
            return (nil, nil)
        }
        return (values.creationDate, values.contentModificationDate)
    }

    // MARK: - 写真ライブラリから読み出せない項目(保存ファイルから消さない)
    // 写真へのアクセスが「選択した写真のみ」「なし」のときや、オフラインで iCloud から取れないときに、
    // 開いたプロジェクトのクリップが保存のたびに project.json から消えてしまわないようにする。
    //   クリップ・オーバーレイ … 編集画面には出さず(プレビュー・書き出しは残りの素材だけで行う)、
    //                           ここで覚えておいて保存のたびに元の位置へ戻す
    //   マルチカムのアングル … 存在しない仮の URL のまま残す(切替点も残る。映像はメインのまま)
    // 写真へのフルアクセスがあるのに写真ライブラリに無い動画も、黙って外さずに残す(開くたびに「見つからない動画」と出し、
    // そのお知らせで「見つからない動画を外す」を選んだときだけ外す: discardHeldPhotoReferences)。
    // 前は写真アプリで削除されたとみなして外していたので、「最近削除した項目」から戻したときや機種変更・写真の同期中でも、
    // クリップとその編集(トリミング・フィルタ・キーフレームなど)が保存ファイルから消えて二度と戻らなかった
    // 素材ファイルが Media フォルダに見つからないクリップ・オーバーレイ・ナレーション・BGM も同じしくみで残す
    // (外したまま保存すると project.json から消え、その項目が使っていた逆再生・アングルなどのファイルも素材の片づけで消えていた)

    /// 写真ライブラリの動画("photos:<id>")をいま読み出せないとき、保存ファイルに残しておくか(いつも残す)
    static func keepsUnresolvedPhotoReference(_ name: String) -> Bool {
        PhotoMediaResolver.isReference(name)
    }

    /// 保留している項目のうち、写真ライブラリの動画 references("photos:<id>")のクリップ・オーバーレイを捨てる
    /// (開いたときのお知らせで「見つからない動画を外す」を自分で選んだとき。iCloud から取れなかっただけのものは含めない)。
    /// 捨てたものがあれば true。次の保存で project.json から消える(素材ファイルが見つからない項目はそのまま残す)
    @discardableResult
    static func discardHeldPhotoReferences(projectID: UUID, references: Set<String>) -> Bool {
        unresolvedLock.lock()
        defer { unresolvedLock.unlock() }
        guard var items = unresolvedByProject[projectID] else { return false }
        let clipCount = items.clips.count
        let overlayCount = items.overlays.count
        items.clips.removeAll { $0.refersToPhotoLibrary && references.contains($0.file) }
        items.overlays.removeAll { references.contains($0.file) }
        guard items.clips.count != clipCount || items.overlays.count != overlayCount else { return false }
        unresolvedByProject[projectID] = items
        return true
    }

    private static let unresolvedLock = NSLock()
    /// プロジェクト ID → 読み込み時に外したクリップ・オーバーレイ(load のたびに置き換える)
    private static var unresolvedByProject: [UUID: UnresolvedPhotoItems] = [:]
    /// 読み出せないアングルの仮の URL("photos:<id>" ごとに 1 つ)と、その逆引き
    private static var unavailableURLByReference: [String: URL] = [:]
    private static var unavailableReferenceByPath: [String: String] = [:]

    private static func setHeldUnresolvedItems(_ items: UnresolvedPhotoItems?, projectID: UUID) {
        unresolvedLock.lock()
        unresolvedByProject[projectID] = items
        unresolvedLock.unlock()
    }

    /// 保留していた読み出せない動画・見つからない素材の項目を捨てる(「プロジェクトを空にする」など、タイムラインを丸ごと置き換えるとき)。
    /// 捨てないと、次の保存で project.json に書き戻されてしまう
    static func discardHeldUnresolvedItems(projectID: UUID) {
        setHeldUnresolvedItems(nil, projectID: projectID)
    }

    private static func heldUnresolvedItems(projectID: UUID) -> UnresolvedPhotoItems? {
        unresolvedLock.lock()
        defer { unresolvedLock.unlock() }
        return unresolvedByProject[projectID]
    }

    /// 写真ライブラリの動画("photos:<id>")をいま読み出せないアングルに使う、存在しないファイルの URL。
    /// 映像が読めないので CompositionBuilder はそのアングルの区間もメインの映像を使う。
    /// 保存するときは storedMediaName が元の "photos:<id>" に戻す
    static func unavailablePhotoURL(forReference name: String) -> URL {
        unresolvedLock.lock()
        defer { unresolvedLock.unlock() }
        if let url = unavailableURLByReference[name] { return url }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoManiaUnavailable", isDirectory: true)
            .appendingPathComponent(UUID().uuidString + ".mov")
        unavailableURLByReference[name] = url
        unavailableReferenceByPath[url.standardizedFileURL.path] = name
        return url
    }

    /// 見つからない素材 name("photos:<id>" かファイル名)の代わりに使う URL(storedMediaName で元の名前に戻る)
    static func missingMediaURL(for name: String) -> URL {
        PhotoMediaResolver.isReference(name) ? unavailablePhotoURL(forReference: name)
            : MediaStore.mediaDirectory.appendingPathComponent(name)
    }

    /// unavailablePhotoURL で作った(写真ライブラリから読み出せないアングルの)URL か
    static func isUnavailablePhotoURL(_ url: URL) -> Bool {
        unavailablePhotoReference(for: url) != nil
    }

    /// 素材が見つからない・写真ライブラリから読み出せないメインのクリップか
    /// (開いたときに同じ長さの「映像なし」のクリップとして残したもの。静止画クリップは画像のファイルを見る)
    static func isMissingMedia(_ clip: Clip) -> Bool {
        let url = clip.stillImageURL ?? clip.url
        if isUnavailablePhotoURL(url) { return true }
        return !FileManager.default.fileExists(atPath: url.path)
    }

    static func unavailablePhotoReference(for url: URL) -> String? {
        unresolvedLock.lock()
        defer { unresolvedLock.unlock() }
        return unavailableReferenceByPath[url.standardizedFileURL.path]
    }

    // MARK: - 読めない保存ファイルと控え(project.json.bak)
    // project.json が読めない(壊れた・新しいバージョンのアプリの形式など)ときは、そのプロジェクトを開かず、
    // このファイルにも書き込まない(前は空のプロジェクトとして開き、閉じるときの保存で中身がすべて消えていた)。
    // 読めることを確かめた内容は project.json.bak に残しておき(開いたとき・閉じるときの保存のあと)、
    // 「前回の状態に戻す」ではそれを project.json に戻す。読めなかったファイルも project.json.unreadable-<日時> として残す。
    // どちらも素材の片づけ(cleanUpUnusedMedia)が参照を見るので、使っている素材は消えない

    static let backupFileName = "project.json.bak"
    /// 控えに戻したときに残す、読めなかった project.json の名前の頭
    private static let unreadableCopyPrefix = "project.json.unreadable-"

    static func backupURL(projectID: UUID) -> URL {
        projectDirectory(projectID: projectID).appendingPathComponent(backupFileName)
    }

    /// open で読めなかった project.json を持つプロジェクト(このファイルには保存しない)
    private static var unreadableProjects: Set<UUID> = []

    private static func setUnreadable(_ unreadable: Bool, projectID: UUID) {
        unresolvedLock.lock()
        if unreadable {
            unreadableProjects.insert(projectID)
        } else {
            unreadableProjects.remove(projectID)
        }
        unresolvedLock.unlock()
    }

    /// 保存ファイルが読めなかったプロジェクトか(保存しない。閉じたときに広告も出さない)
    static func isUnreadable(projectID: UUID) -> Bool {
        unresolvedLock.lock()
        defer { unresolvedLock.unlock() }
        return unreadableProjects.contains(projectID)
    }

    /// open で読めなかったプロジェクトのうち、新しいバージョンのアプリで保存されていたもの
    private static var newerAppProjects: Set<UUID> = []

    private static func setFromNewerApp(_ fromNewerApp: Bool, projectID: UUID) {
        unresolvedLock.lock()
        if fromNewerApp {
            newerAppProjects.insert(projectID)
        } else {
            newerAppProjects.remove(projectID)
        }
        unresolvedLock.unlock()
    }

    /// 最後に開いたとき、保存ファイルが新しいバージョンのアプリのものだったために読めなかったか
    /// (壊れてはいない。「前回の状態に戻す」は出さず、アプリの更新を案内する)
    static func isFromNewerApp(projectID: UUID) -> Bool {
        unresolvedLock.lock()
        defer { unresolvedLock.unlock() }
        return newerAppProjects.contains(projectID)
    }

    /// 保存形式の番号だけを読む(新しい形式で項目の形が変わっていても、番号は読めるように)
    private struct ProjectFileVersionProbe: Decodable {
        var version: Int
    }

    /// 読めることを確かめた project.json の中身を控えに書く(save キューで呼ぶ)。
    /// 置き換えは一度に行うので、書けなかったときは前の控えがそのまま残る
    private static func writeBackup(_ data: Data, projectID: UUID) {
        do {
            try data.write(to: backupURL(projectID: projectID), options: .atomic)
        } catch {
            print("ProjectStore: backup failed (\(projectID)): \(error)")
        }
    }

    /// いまの project.json が読めれば控えにする(閉じるときの保存のあと。save キューで呼ぶ)
    private static func refreshBackupIfReadable(projectID: UUID) {
        guard let data = try? Data(contentsOf: projectFileURL(projectID: projectID)),
              (try? JSONDecoder().decode(ProjectFile.self, from: data)) != nil else { return }
        writeBackup(data, projectID: projectID)
    }

    /// 控え(project.json.bak)が読めれば、その中身
    private static func readableBackupData(projectID: UUID) -> Data? {
        // 控えも、新しいバージョンのアプリが書いたものは「読めない」扱い(戻しても開けないので、戻せると案内しない)
        guard let data = try? Data(contentsOf: backupURL(projectID: projectID)),
              let file = try? JSONDecoder().decode(ProjectFile.self, from: data),
              file.version <= ProjectFile.supportedVersion else { return nil }
        return data
    }

    /// project.json のデータが、このアプリより新しいバージョンのアプリで保存されたものか(パッケージの取り込みで確かめる)
    static func projectFileIsFromNewerApp(_ data: Data) -> Bool {
        guard let probe = try? JSONDecoder().decode(ProjectFileVersionProbe.self, from: data) else { return false }
        return probe.version > ProjectFile.supportedVersion
    }

    /// 読めなかった project.json を project.json.unreadable-<日時> として残してから、控えの中身を project.json に戻す。
    /// 戻せたら true(このあと open で開き直す)。控えが読めない・書けないときは何も変えずに false
    static func restoreBackup(projectID: UUID) -> Bool {
        // 新しいバージョンのアプリで保存したファイルは、古い控えで上書きしない(新しい編集が消える)
        guard !isFromNewerApp(projectID: projectID) else { return false }
        guard let backup = readableBackupData(projectID: projectID) else { return false }
        let fm = FileManager.default
        let url = projectFileURL(projectID: projectID)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let keptCopy = projectDirectory(projectID: projectID)
            .appendingPathComponent(unreadableCopyPrefix + formatter.string(from: Date()))
        var restored = false
        queue.sync {
            do {
                // 先に別名でコピーしてから置き換える(途中で失敗しても、読めなかったファイルは project.json のまま残る)
                if fm.fileExists(atPath: url.path) {
                    try fm.copyItem(at: url, to: keptCopy)
                }
                try backup.write(to: url, options: .atomic)
                restored = true
            } catch {
                print("ProjectStore: restore from backup failed (\(projectID)): \(error)")
            }
        }
        if restored {
            setUnreadable(false, projectID: projectID)
        }
        return restored
    }

    /// プロジェクトのフォルダに残している控え(project.json.bak と project.json.unreadable-<日時>)
    private static func keptProjectFileCopies(projectID: UUID) -> [URL] {
        let dir = projectDirectory(projectID: projectID)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return names.filter { $0 == backupFileName || $0.hasPrefix(unreadableCopyPrefix) }
            .map { dir.appendingPathComponent($0) }
    }

    // MARK: - サムネイル

    private final class WeakImage {
        weak var image: UIImage?
        init(_ image: UIImage) { self.image = image }
    }

    /// 最後に書き込んだ(または予約した)サムネイル。同じ画像なら書き直さない
    private static var lastThumbnails: [UUID: WeakImage] = [:]

    private static func isSameAsLastThumbnail(_ image: UIImage, projectID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let last = lastThumbnails[projectID]?.image, last === image {
            return true
        }
        lastThumbnails[projectID] = WeakImage(image)
        return false
    }

    /// 数秒にまとめてサムネイルを保存する(同じ画像なら何もしない)
    static func scheduleThumbnail(_ image: UIImage, projectID: UUID) {
        if isSameAsLastThumbnail(image, projectID: projectID) { return }
        schedule(WorkKey(projectID: projectID, kind: .thumbnail), delay: 2.0) {
            writeThumbnail(image, projectID: projectID)
        }
    }

    /// すぐにサムネイルを保存する(JPEG 0.7、長辺 400px 以下)
    static func saveThumbnail(_ image: UIImage, projectID: UUID) {
        _ = takePending(WorkKey(projectID: projectID, kind: .thumbnail))
        _ = isSameAsLastThumbnail(image, projectID: projectID)
        queue.sync { writeThumbnail(image, projectID: projectID) }
    }

    static func loadThumbnail(projectID: UUID) -> UIImage? {
        UIImage(contentsOfFile: thumbnailURL(projectID: projectID).path)
    }

    static func deleteThumbnail(projectID: UUID) {
        _ = takePending(WorkKey(projectID: projectID, kind: .thumbnail))
        lock.lock()
        lastThumbnails[projectID] = nil
        lock.unlock()
        let url = thumbnailURL(projectID: projectID)
        queue.sync {
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private static func writeThumbnail(_ image: UIImage, projectID: UUID) {
        guard let data = thumbnailData(from: image, maxPixel: 400, quality: 0.7) else { return }
        do {
            ensureProjectDirectory(projectID: projectID)
            try data.write(to: thumbnailURL(projectID: projectID), options: .atomic)
        } catch {
            print("ProjectStore: thumbnail save failed (\(projectID)): \(error)")
        }
    }

    /// 長辺 maxPixel 以下に縮小して JPEG にする
    static func thumbnailData(from image: UIImage, maxPixel: CGFloat, quality: CGFloat) -> Data? {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longest = max(pixelWidth, pixelHeight)
        guard longest > 0 else { return nil }
        if longest <= maxPixel {
            return image.jpegData(compressionQuality: quality)
        }
        let ratio = maxPixel / longest
        let target = CGSize(width: max(1, floor(pixelWidth * ratio)),
                            height: max(1, floor(pixelHeight * ratio)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: quality)
    }

    // MARK: - 旧バージョンからの移行

    struct LegacyImportResult {
        let snapshot: ProjectSnapshot
        let createdAt: Date?
        let modifiedAt: Date?
    }

    /// 旧バージョンの単一ファイル(current.json)が残っているか
    static var hasLegacyProject: Bool {
        FileManager.default.fileExists(atPath: legacyCurrentURL.path)
    }

    /// current.json を指定したプロジェクト ID の project.json として取り込み、元のファイルを削除する。
    /// 読み込めない場合は何もせず nil
    static func importLegacyProject(into projectID: UUID) -> LegacyImportResult? {
        let legacy = legacyCurrentURL
        guard FileManager.default.fileExists(atPath: legacy.path),
              let data = try? Data(contentsOf: legacy),
              let file = try? JSONDecoder().decode(ProjectFile.self, from: data) else { return nil }
        let values = try? legacy.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        ensureProjectDirectory(projectID: projectID)
        do {
            try data.write(to: projectFileURL(projectID: projectID), options: .atomic)
        } catch {
            print("ProjectStore: legacy import failed: \(error)")
            return nil
        }
        try? FileManager.default.removeItem(at: legacy)
        return LegacyImportResult(snapshot: file.makeSnapshot(),
                                  createdAt: values?.creationDate,
                                  modifiedAt: values?.contentModificationDate)
    }

    // MARK: - 素材の解決

    /// 素材のファイル名 → 現在の mediaDirectory 内の URL。
    /// "photos:<id>"(写真ライブラリを参照)は、PhotoMediaResolver で取り直し済みの URL
    static func resolveMedia(_ fileName: String) -> URL? {
        if PhotoMediaResolver.isReference(fileName) {
            return PhotoMediaResolver.cachedURL(forReference: fileName)
        }
        let url = MediaStore.mediaDirectory.appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 素材の URL → 保存する名前(写真ライブラリを参照している動画は "photos:<id>"。
    /// いま読み出せないアングルの仮の URL も元の "photos:<id>" に戻す)
    static func storedMediaName(for url: URL) -> String {
        unavailablePhotoReference(for: url) ?? PhotoMediaResolver.reference(for: url) ?? url.lastPathComponent
    }

    /// このプロジェクトが参照している写真ライブラリの動画("photos:<id>")
    static func photoReferences(projectID: UUID) -> [String] {
        guard let data = projectFileData(projectID: projectID) else { return [] }
        return PhotoMediaResolver.references(inProjectFileData: data)
    }

    /// いまの作品で使っている写真ライブラリの動画(おまかせ編集でカットした場面だけで使うものは除く)。
    /// 開いたときのお知らせ(見つからない動画)に使う
    static func shownPhotoReferences(projectID: UUID) -> Set<String> {
        guard let data = projectFileData(projectID: projectID),
              let file = try? JSONDecoder().decode(ProjectFile.self, from: data) else { return [] }
        return Set(file.referencedFileNames(includingReport: false).media)
    }

    /// おまかせ編集の記録を、読み出せるようになった写真ライブラリの動画で作り直す(印は同じ)
    static func reloaded(_ report: AutoEditReport) async -> AutoEditReport? {
        await Task.detached(priority: .userInitiated) { () -> AutoEditReport? in
            StoredAutoEditReport(report).value
        }.value
    }

    /// project.json が素材として参照している写真ライブラリの動画("photos:<id>"。クリップ・アングル・オーバーレイ。重複なし)。
    /// 保存ファイルを読んで素材の項目だけを見る(テキストやキャプションの文が "photos:" で始まっても数えない)。読めなければ空
    static func photoReferences(inProjectFileData data: Data) -> [String] {
        guard let file = try? JSONDecoder().decode(ProjectFile.self, from: data) else { return [] }
        return file.referencedFileNames().media.filter { PhotoMediaResolver.isReference($0) }
    }

    /// 写真ライブラリの動画("photos:<id>")→ 保存してある素材の長さ(秒)。
    /// 写真アプリで編集されて長さが変わった動画を、取り込んだときの版で開くのに使う(PhotoMediaResolver.prepareDetailed)
    static func photoReferenceDurations(projectID: UUID) -> [String: Double] {
        guard let data = projectFileData(projectID: projectID),
              let file = try? JSONDecoder().decode(ProjectFile.self, from: data) else { return [:] }
        var result: [String: Double] = [:]
        for clip in (file.autoEditReport?.original ?? []).flatMap({ $0.clips }) + file.clips {
            if clip.refersToPhotoLibrary, clip.duration > 0 {
                result[clip.file] = clip.duration
            }
            for angle in clip.angles where PhotoMediaResolver.isReference(angle.file) && angle.duration > 0 {
                result[angle.file] = angle.duration
            }
        }
        for overlay in file.overlays ?? [] where !overlay.isImage && PhotoMediaResolver.isReference(overlay.file) {
            if overlay.sourceDuration > 0 {
                result[overlay.file] = overlay.sourceDuration
            }
        }
        return result
    }

    /// このプロジェクトが使っている素材ファイル名(写真ライブラリの参照は除く)。読めなければ空
    static func mediaFileNames(projectID: UUID) -> Set<String> {
        guard let data = projectFileData(projectID: projectID),
              let file = try? JSONDecoder().decode(ProjectFile.self, from: data) else { return [] }
        return Set(file.referencedFileNames().media.filter { !PhotoMediaResolver.isReference($0) })
    }

    /// プロジェクトを消すと一緒に消える、アプリのカメラで撮った動画(写真アプリには保存されていない)。
    /// ほかのプロジェクトでも使っているものは除く。削除の確認で伝え、写真に保存してから消せるようにする
    static func inAppCameraTakeURLs(projectID: UUID) -> [URL] {
        guard let data = projectFileData(projectID: projectID),
              let file = try? JSONDecoder().decode(ProjectFile.self, from: data) else { return [] }
        var names: [String] = []
        // おまかせ編集でカットした場面の撮影も、プロジェクトと一緒に消える
        for clip in file.clips + (file.autoEditReport?.original ?? []).flatMap({ $0.clips }) {
            names.append(clip.file)
            names.append(contentsOf: clip.angles.map { $0.file })
        }
        for source in [file] + (file.autoEditReport?.original ?? []) {
            names.append(contentsOf: (source.overlays ?? []).map { $0.file })
        }
        var takes: [String] = names.filter { isInAppCameraTakeName($0) }
        guard !takes.isEmpty else { return [] }
        // ほかのプロジェクトで使っているものは消えない
        for id in storedProjectIDs() where id != projectID {
            guard let otherData = projectFileData(projectID: id),
                  let other = try? JSONDecoder().decode(ProjectFile.self, from: otherData) else { continue }
            let used = Set(other.referencedFileNames().media)
            takes.removeAll { used.contains($0) }
        }
        var seen = Set<String>()
        let directory = MediaStore.mediaDirectory
        return takes.filter { seen.insert($0).inserted }
            .map { directory.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// アプリのカメラの撮影(「カメラ yyyy-MM-dd HH.mm.ss.mov」)か Osmo の録画(「Osmo ….mp4」)のファイル名か
    /// (取り込むときに付く先頭の "UUID_" は、いくつ付いていても外して見る)。
    /// 撮影の名前の先頭は端末の言語で付く(CameraRecorder.startRecording の String(localized: "カメラ"))ので、
    /// 出している言語ぜんぶ(日本語・英語・スペイン語・ポルトガル語)と、いまの言語の名前を見る。
    /// 言語を変える前に撮ったものも見つかるように、いまの言語だけにはしない
    static func isInAppCameraTakeName(_ name: String) -> Bool {
        guard !PhotoMediaResolver.isReference(name) else { return false }
        var base = name
        while base.count > 37, UUID(uuidString: String(base.prefix(36))) != nil,
              base[base.index(base.startIndex, offsetBy: 36)] == "_" {
            base = String(base.dropFirst(37))
        }
        let prefixes: [String] = ["カメラ ", "Camera ", "Cámara ", "Câmera ",
                                  String(localized: "カメラ") + " ", "Osmo "]
        // 文字の合成のしかた(é を 1 文字で持つか 2 文字で持つか)が違っても同じ名前として見る
        let normalized = base.precomposedStringWithCanonicalMapping
        return prefixes.contains { normalized.hasPrefix($0.precomposedStringWithCanonicalMapping) }
    }

    /// プロジェクトを消すと一緒に消える、アプリで録音・作成した音声(ナレーション・効果音など)があるか(削除の確認で伝える)。
    /// ほかのプロジェクトでも使っている音声は消えないので数えない(inAppCameraTakeURLs と同じ)。
    /// 前は複製したプロジェクトの元を消すときにも「音声も消えます」と出していたが、コピーが使っている音声は片づけで残る
    static func hasRecordedAudio(projectID: UUID) -> Bool {
        guard let data = projectFileData(projectID: projectID),
              let file = try? JSONDecoder().decode(ProjectFile.self, from: data) else { return false }
        var names = Set(([file] + (file.autoEditReport?.original ?? [])).flatMap { ($0.narration ?? []).map { $0.file } })
        guard !names.isEmpty else { return false }
        for id in storedProjectIDs() where id != projectID {
            guard let otherData = projectFileData(projectID: id),
                  let other = try? JSONDecoder().decode(ProjectFile.self, from: otherData) else { continue }
            names.subtract(other.referencedFileNames().media)
            if names.isEmpty { return false }
        }
        return true
    }

    /// project.json で使っているフォント名(テキスト・ステッカー・キャプション・サムネ。重複なし)。
    /// 「別の端末に送る」でフォントのファイルもパッケージに入れるのに使う
    static func fontNames(inProjectFileData data: Data) -> [String] {
        guard let file = try? JSONDecoder().decode(ProjectFile.self, from: data) else { return [] }
        var names: [String] = []
        func add(_ name: String?) {
            guard let name, !name.isEmpty, !names.contains(name) else { return }
            names.append(name)
        }
        for source in [file] + (file.autoEditReport?.original ?? []) {
            for text in source.textClips ?? [] { add(text.style.fontName) }
            add(source.subtitleStyle?.fontName)
            for cue in source.subtitles {
                add(cue.individualStyle?.fontName)
            }
        }
        add(file.cover?.fontName)
        return names
    }

    /// どのプロジェクト・フォーマットからも参照されていない素材ファイルを消す(iPhone の容量を空ける)。
    /// 取り込み直後のファイルを消さないよう、アプリに入ってから 1 日以上たったものだけを対象にする
    /// (recentlyFreed: いま消したプロジェクトだけが使っていた素材の名前。これは 1 日待たずに消す)。
    /// 読めないプロジェクトは、控えと同じく中の文字に名前が出てくる素材を残す(前は 1 つでもあると片づけ全体が止まっていた)。
    /// 保存ファイルそのもの・プロジェクトの一覧・パーツの一覧を開けないときは、安全のため何も消さない。
    /// 戻せるように残している控え(project.json.bak・読めなかったファイル)が使っている素材と、
    /// 取り込めずに残したカメラの撮影(KeptCameraTakesStore)も消さない。消した合計バイト数を返す
    @discardableResult
    static func cleanUpUnusedMedia(ignoringAgeFor recentlyFreed: Set<String> = []) -> Int64 {
        let fm = FileManager.default
        var referenced = Set<String>()
        var keptCopyTexts: [String] = []
        // 一覧を読めないときは何も消さない(前は「プロジェクトが 1 つも無い」と取り違え、使っている素材まで消していた)
        guard let folderIDs = projectFolderIDs() else { return 0 }
        // まだ取り込んでいない旧形式の保存ファイルが使っている素材も残す
        if hasLegacyProject {
            guard let legacy = try? Data(contentsOf: legacyCurrentURL) else { return 0 }
            keptCopyTexts.append(String(decoding: legacy, as: UTF8.self))
        }
        for id in folderIDs {
            if let data = projectFileData(projectID: id) {
                if let file = try? JSONDecoder().decode(ProjectFile.self, from: data) {
                    referenced.formUnion(file.referencedFileNames().media)
                } else {
                    keptCopyTexts.append(String(decoding: data, as: UTF8.self))
                }
            } else if fm.fileExists(atPath: projectFileURL(projectID: id).path) {
                return 0
            }
            for copy in keptProjectFileCopies(projectID: id) {
                guard let copyData = try? Data(contentsOf: copy) else { return 0 }
                if let copyFile = try? JSONDecoder().decode(ProjectFile.self, from: copyData) {
                    referenced.formUnion(copyFile.referencedFileNames().media)
                } else {
                    keptCopyTexts.append(String(decoding: copyData, as: UTF8.self))
                }
            }
        }
        referenced.formUnion(KeptCameraTakesStore.storedNames())
        var formatsText = ""
        if fm.fileExists(atPath: FormatKitStore.fileURL.path) {
            guard let text = try? String(contentsOf: FormatKitStore.fileURL, encoding: .utf8) else { return 0 }
            formatsText = text
        }
        let keys: [URLResourceKey] = [.isDirectoryKey, .addedToDirectoryDateKey, .creationDateKey,
                                      .contentModificationDateKey, .fileSizeKey]
        guard let items = try? fm.contentsOfDirectory(at: MediaStore.mediaDirectory,
                                                      includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles]) else { return 0 }
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        var freed: Int64 = 0
        for url in items {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isDirectory == true { continue }
            let name = url.lastPathComponent
            if referenced.contains(name) || formatsText.contains(name) { continue }
            if keptCopyTexts.contains(where: { $0.contains(name) }) { continue }
            let dates: [Date] = [values.addedToDirectoryDate, values.creationDate, values.contentModificationDate]
                .compactMap { $0 }
            guard let newest = dates.max(), newest < cutoff || recentlyFreed.contains(name) else { continue }
            do {
                try fm.removeItem(at: url)
                freed += Int64(values.fileSize ?? 0)
            } catch {
                print("ProjectStore: could not remove unused media \(name): \(error)")
            }
        }
        return freed
    }

    /// 静止画クリップの画像の解決。mediaDirectory になければ、生成した単色 PNG(black.png など)を
    /// FormatKitStore が作り直す
    static func resolveStillImage(_ fileName: String) -> URL? {
        if let url = resolveMedia(fileName) { return url }
        return FormatKitStore.generatedStillURL(fileName: fileName)
    }

    /// LUT(.cube)のフォルダ(MediaStore.mediaDirectory/LUTs。ここでは作成しない)
    static var lutDirectory: URL {
        MediaStore.mediaDirectory.appendingPathComponent("LUTs", isDirectory: true)
    }

    /// LUT のファイル名 → 存在すれば URL
    static func resolveLUT(_ fileName: String) -> URL? {
        let url = lutDirectory.appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - パッケージ(.videomania)用: 参照している素材の列挙と名前の書き換え

    /// project.json が参照している素材ファイル名(重複なし、出現順)
    struct MediaReferences {
        /// mediaDirectory 直下のファイル(動画・画像・音声・逆再生ファイル・静止画・透かし・サムネ背景)
        var mediaFileNames: [String]
        /// mediaDirectory/LUTs 内の .cube
        var lutFileNames: [String]
    }

    static func mediaReferences(inProjectFileData data: Data) throws -> MediaReferences {
        let file = try JSONDecoder().decode(ProjectFile.self, from: data)
        let refs = file.referencedFileNames()
        return MediaReferences(mediaFileNames: refs.media, lutFileNames: refs.luts)
    }

    /// 素材ファイル名を書き換えた project.json データを返す(mapping に無い名前はそのまま)
    static func rewritingMediaFileNames(inProjectFileData data: Data,
                                        mediaMapping: [String: String],
                                        lutMapping: [String: String]) throws -> Data {
        var file = try JSONDecoder().decode(ProjectFile.self, from: data)
        file.rewriteFileNames(media: mediaMapping, luts: lutMapping)
        return try encodeProjectFile(file)
    }
}

// MARK: - 取り込めなかったカメラの撮影

/// 取り込めずに残したカメラの撮影(撮影はここにしか無い)の置き場所を覚えておく。
/// 前は編集画面の @State にしか無く、お知らせに答える前にアプリが終了すると次の起動ではお知らせが出ず、
/// どのプロジェクトからも使われていない撮影として 1 日後に素材の片づけで消えていた。
/// Media フォルダのファイル名を UserDefaults に覚え、素材の片づけ(cleanUpUnusedMedia)から外し、次に編集画面を開いたときにまた聞く
enum KeptCameraTakesStore {
    private static let key = "camera.keptTakes.v1"

    /// 覚えている撮影(Media フォルダのファイル名)
    static func storedNames() -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    /// 覚えている撮影のうち、Media フォルダにまだあるもの
    static func load() -> [URL] {
        let directory = MediaStore.mediaDirectory
        return storedNames()
            .map { directory.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 残している撮影の一覧を覚える。撮影の一時フォルダにあるもの(次にカメラを開いたときの片づけや iOS に消される)は
    /// Media フォルダへ移す。覚えた後の URL(移したものは移した先)を返す
    static func save(_ urls: [URL]) -> [URL] {
        let fm = FileManager.default
        let directoryPath = MediaStore.mediaDirectory.resolvingSymlinksInPath().path
        var result: [URL] = []
        var names: [String] = []
        for url in urls {
            if url.deletingLastPathComponent().resolvingSymlinksInPath().path == directoryPath {
                result.append(url)
                if !names.contains(url.lastPathComponent) {
                    names.append(url.lastPathComponent)
                }
                continue
            }
            let destination = MediaStore.uniqueDestination(forFileName: url.lastPathComponent)
            do {
                try fm.moveItem(at: url, to: destination)
                result.append(destination)
                names.append(destination.lastPathComponent)
            } catch {
                // 移せなかったものは元の場所に残し、いまの起動の間だけ覚えておく
                result.append(url)
            }
        }
        if names.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(names, forKey: key)
        }
        return result
    }
}

// =====================================================================
// MARK: - 保存形式(共通の Codable ミラー)
// internal のものは PresetStore / FormatKitStore / ProjectPackage も使う。
// 列挙型は rawValue の文字列で保存し、読めない値は既定値に戻す。
// =====================================================================

/// 出力設定(CanvasSettings)の保存形式
struct StoredCanvas: Codable {
    var aspect: String
    var scaling: String
    var resolution: String
    var quality: String
    var frameRate: Int
    var codec: String?
    var bitrateMbps: Double?
    var audioBitrateKbps: Int?
    var fileFormat: String?
    var preserveHDR: Bool?
    var burnInSubtitles: Bool?

    init(_ c: CanvasSettings) {
        aspect = c.aspect.rawValue
        scaling = c.scaling.rawValue
        resolution = c.resolution.rawValue
        quality = c.quality.rawValue
        frameRate = c.frameRate
        codec = c.codec.rawValue
        bitrateMbps = c.bitrateMbps
        audioBitrateKbps = c.audioBitrateKbps
        fileFormat = c.fileFormat.rawValue
        preserveHDR = c.preserveHDR
        burnInSubtitles = c.burnInSubtitles
    }

    var value: CanvasSettings {
        let defaults = CanvasSettings()
        var c = CanvasSettings()
        c.aspect = CanvasAspect(rawValue: aspect) ?? defaults.aspect
        c.scaling = ScalingMode(rawValue: scaling) ?? defaults.scaling
        c.resolution = ResolutionCap(rawValue: resolution) ?? defaults.resolution
        c.quality = ExportQuality(rawValue: quality) ?? defaults.quality
        c.frameRate = frameRate > 0 ? frameRate : defaults.frameRate
        c.codec = codec.flatMap { ExportCodec(rawValue: $0) } ?? defaults.codec
        c.bitrateMbps = bitrateMbps
        c.audioBitrateKbps = audioBitrateKbps ?? defaults.audioBitrateKbps
        c.fileFormat = fileFormat.flatMap { ExportFileFormat(rawValue: $0) } ?? defaults.fileFormat
        c.preserveHDR = preserveHDR ?? defaults.preserveHDR
        c.burnInSubtitles = burnInSubtitles ?? defaults.burnInSubtitles
        return c
    }
}

/// 字幕スタイル(SubtitleStyle)の保存形式
struct StoredSubtitleStyle: Codable {
    var position: String
    var color: String
    var sizeRatio: Double
    var hasBackground: Bool
    var displayMode: String
    var template: String?
    var highlightColorHex: String?
    var fontName: String?
    /// ドラッグでずらした字幕全体の位置(後から追加したので省略可能。nil = ずらさない)
    var offsetX: Double?
    var offsetY: Double?
    /// 字幕が出るときの音(後から追加したので省略可能。nil = なし)
    var sound: String?
    var soundVolume: Float?

    init(_ s: SubtitleStyle) {
        position = s.position.rawValue
        color = s.color.rawValue
        sizeRatio = Double(s.sizeRatio)
        hasBackground = s.hasBackground
        displayMode = s.displayMode.rawValue
        template = s.template.rawValue
        highlightColorHex = s.highlightColorHex
        fontName = s.fontName
        offsetX = s.hasOffset ? s.offsetX : nil
        offsetY = s.hasOffset ? s.offsetY : nil
        sound = s.sound?.kind.rawValue
        soundVolume = s.sound?.volume
    }

    var value: SubtitleStyle {
        let defaults = SubtitleStyle()
        var s = SubtitleStyle()
        s.position = SubtitlePosition(rawValue: position) ?? defaults.position
        s.color = SubtitleColor(rawValue: color) ?? defaults.color
        s.sizeRatio = sizeRatio > 0 ? CGFloat(sizeRatio) : defaults.sizeRatio
        s.hasBackground = hasBackground
        s.displayMode = SubtitleDisplayMode(rawValue: displayMode) ?? defaults.displayMode
        s.template = template.flatMap { CaptionTemplate(rawValue: $0) } ?? defaults.template
        s.highlightColorHex = highlightColorHex ?? defaults.highlightColorHex
        s.fontName = fontName
        s.offsetX = (offsetX ?? 0).isFinite ? min(max(offsetX ?? 0, -1), 1) : 0
        s.offsetY = (offsetY ?? 0).isFinite ? min(max(offsetY ?? 0, -1), 1) : 0
        s.sound = CaptionSound(storedKind: sound, volume: soundVolume)
        return s
    }
}

/// ドキュメンタリー演出(DocumentaryStyle)の保存形式
struct StoredDocumentary: Codable {
    var look: String
    var lookIntensity: Double
    var letterbox: Bool
    var filmGrain: Double
    var vignette: Double
    var fadeFromToBlack: Bool
    var dipToBlackBetweenClips: Bool
    var autoDucking: Bool
    var duckingLevel: Float

    init(_ d: DocumentaryStyle) {
        look = d.look.rawValue
        lookIntensity = d.lookIntensity
        letterbox = d.letterbox
        filmGrain = d.filmGrain
        vignette = d.vignette
        fadeFromToBlack = d.fadeFromToBlack
        dipToBlackBetweenClips = d.dipToBlackBetweenClips
        autoDucking = d.autoDucking
        duckingLevel = d.duckingLevel
    }

    var value: DocumentaryStyle {
        var d = DocumentaryStyle()
        d.look = LookPreset(rawValue: look) ?? .none
        d.lookIntensity = lookIntensity
        d.letterbox = letterbox
        d.filmGrain = filmGrain
        d.vignette = vignette
        d.fadeFromToBlack = fadeFromToBlack
        d.dipToBlackBetweenClips = dipToBlackBetweenClips
        d.autoDucking = autoDucking
        d.duckingLevel = duckingLevel
        return d
    }
}

/// 正規化座標
struct StoredPoint: Codable {
    var x: Double
    var y: Double

    init(_ p: NormalizedPoint) {
        x = p.x
        y = p.y
    }

    var value: NormalizedPoint { NormalizedPoint(x: x, y: y) }
}

/// トランジション
struct StoredTransition: Codable {
    var type: String
    var duration: Double
    /// 話を消さないつなぎ方(1.12.109 から。無ければ前の方式 = 重ねる)
    var keepsContent: Bool?

    init(_ t: ClipTransition) {
        type = t.type.rawValue
        duration = t.duration
        keepsContent = t.keepsContent
    }

    var value: ClipTransition {
        ClipTransition(type: TransitionType(rawValue: type) ?? .none, duration: duration,
                       keepsContent: keepsContent ?? false)
    }
}

/// キーフレーム(オーバーレイ・テキスト)
struct StoredKeyframe: Codable {
    var id: UUID
    var time: Double
    var center: StoredPoint
    var scale: Double
    var rotation: Double
    var opacity: Double
    var easing: String

    init(_ k: Keyframe) {
        id = k.id
        time = k.time
        center = StoredPoint(k.center)
        scale = k.scale
        rotation = k.rotation
        opacity = k.opacity
        easing = k.easing.rawValue
    }

    var value: Keyframe {
        var k = Keyframe(time: time)
        k.id = id
        k.center = center.value
        // 大きさ 0 以下は使えない値(書けない数値を 0 にして保存したものなど)なので、既定のままにする
        if scale.isFinite, scale > 0 { k.scale = scale }
        k.rotation = rotation
        k.opacity = opacity
        k.easing = KeyframeEasing(rawValue: easing) ?? .easeInOut
        return k
    }
}

struct StoredTextShadow: Codable {
    var enabled: Bool
    var colorHex: String
    var opacity: Double
    var radius: Double
    var offsetX: Double
    var offsetY: Double

    init(_ s: TextShadow) {
        enabled = s.enabled
        colorHex = s.colorHex
        opacity = s.opacity
        radius = s.radius
        offsetX = s.offsetX
        offsetY = s.offsetY
    }

    var value: TextShadow {
        var s = TextShadow()
        s.enabled = enabled
        s.colorHex = colorHex
        s.opacity = opacity
        s.radius = radius
        s.offsetX = offsetX
        s.offsetY = offsetY
        return s
    }
}

struct StoredTextStyle: Codable {
    var fontName: String?
    var bold: Bool
    var italic: Bool
    var sizeRatio: Double
    var colorHex: String
    var strokeColorHex: String?
    var strokeWidth: Double
    var shadow: StoredTextShadow
    var backgroundColorHex: String?
    var backgroundOpacity: Double
    var backgroundPadding: Double
    var backgroundCornerRadius: Double
    var alignment: String
    var letterSpacing: Double
    var lineSpacing: Double
    var vertical: Bool
    var curveRadius: Double
    /// 【】の部分の色(後から追加したので省略可能)
    var accentColorHex: String?

    init(_ t: TextStyle) {
        fontName = t.fontName
        bold = t.bold
        italic = t.italic
        sizeRatio = t.sizeRatio
        colorHex = t.colorHex
        strokeColorHex = t.strokeColorHex
        strokeWidth = t.strokeWidth
        shadow = StoredTextShadow(t.shadow)
        backgroundColorHex = t.backgroundColorHex
        backgroundOpacity = t.backgroundOpacity
        backgroundPadding = t.backgroundPadding
        backgroundCornerRadius = t.backgroundCornerRadius
        alignment = t.alignment.rawValue
        letterSpacing = t.letterSpacing
        lineSpacing = t.lineSpacing
        vertical = t.vertical
        curveRadius = t.curveRadius
        accentColorHex = t.accentColorHex
    }

    var value: TextStyle {
        var t = TextStyle()
        t.fontName = fontName
        t.bold = bold
        t.italic = italic
        t.sizeRatio = sizeRatio
        t.colorHex = colorHex
        t.strokeColorHex = strokeColorHex
        t.strokeWidth = strokeWidth
        t.shadow = shadow.value
        t.backgroundColorHex = backgroundColorHex
        t.backgroundOpacity = backgroundOpacity
        t.backgroundPadding = backgroundPadding
        t.backgroundCornerRadius = backgroundCornerRadius
        t.alignment = TextAlignment2(rawValue: alignment) ?? .center
        t.letterSpacing = letterSpacing
        t.lineSpacing = lineSpacing
        t.vertical = vertical
        t.curveRadius = curveRadius
        t.accentColorHex = accentColorHex
        return t
    }
}

/// 自由配置テキスト・ステッカー
struct StoredTextClip: Codable {
    var id: UUID
    var text: String
    var start: Double
    var duration: Double
    var center: StoredPoint
    var widthRatio: Double
    var rotation: Double
    var scale: Double
    var opacity: Double
    var style: StoredTextStyle
    var template: String
    var animIn: String
    var animInDuration: Double
    var animOut: String
    var animOutDuration: Double
    var keyframes: [StoredKeyframe]
    var isSticker: Bool
    /// モザイク(後から追加したので省略可能)
    var mosaic: StoredMosaic?
    /// 動くステッカーの種類(後から追加したので省略可能)
    var vectorSticker: String?
    /// 端に固定している位置(後から追加したので省略可能)
    var edgeAnchor: String?
    /// 出るときの音(後から追加したので省略可能。nil = なし)
    var sound: String?
    var soundVolume: Float?

    init(_ t: TextClip) {
        id = t.id
        text = t.text
        start = t.start
        duration = t.duration
        center = StoredPoint(t.center)
        widthRatio = t.widthRatio
        rotation = t.rotation
        scale = t.scale
        opacity = t.opacity
        style = StoredTextStyle(t.style)
        template = t.template.rawValue
        animIn = t.animIn.rawValue
        animInDuration = t.animInDuration
        animOut = t.animOut.rawValue
        animOutDuration = t.animOutDuration
        keyframes = t.keyframes.map { StoredKeyframe($0) }
        isSticker = t.isSticker
        mosaic = t.mosaic.map { StoredMosaic($0) }
        vectorSticker = t.vectorSticker?.rawValue
        edgeAnchor = t.edgeAnchor?.rawValue
        sound = t.sound?.kind.rawValue
        soundVolume = t.sound?.volume
    }

    var value: TextClip {
        var t = TextClip(text: text, start: start)
        t.id = id
        t.duration = duration
        t.center = center.value
        t.widthRatio = widthRatio
        t.rotation = rotation
        t.scale = scale
        t.opacity = opacity
        t.style = style.value
        t.template = TextTemplate(rawValue: template) ?? .plain
        t.animIn = TextAnimationType(rawValue: animIn) ?? .none
        t.animInDuration = animInDuration
        t.animOut = TextAnimationType(rawValue: animOut) ?? .none
        t.animOutDuration = animOutDuration
        t.keyframes = keyframes.map { $0.value }
        t.isSticker = isSticker
        t.mosaic = mosaic?.value
        t.vectorSticker = vectorSticker.flatMap { VectorStickerKind(rawValue: $0) }
        if t.vectorSticker != nil { t.isSticker = true }
        t.edgeAnchor = edgeAnchor.flatMap { TextEdgeAnchor(rawValue: $0) }
        t.sound = CaptionSound(storedKind: sound, volume: soundVolume)
        return t
    }
}

/// モザイク / ぼかし
struct StoredMosaic: Codable {
    var kind: String
    var shape: String
    var strength: Double
    var heightRatio: Double
    /// 重ねた素材の上にもかけるか(前の版の保存には無い → false = V1 だけ。見た目を変えない)
    var coversOverlays: Bool?

    init(_ m: MosaicStyle) {
        kind = m.kind.rawValue
        shape = m.shape.rawValue
        strength = m.strength
        heightRatio = m.heightRatio
        coversOverlays = m.coversOverlays
    }

    var value: MosaicStyle {
        var m = MosaicStyle()
        m.kind = MosaicKind(rawValue: kind) ?? .pixelate
        m.shape = MosaicShape(rawValue: shape) ?? .ellipse
        m.strength = strength
        m.heightRatio = heightRatio
        m.coversOverlays = coversOverlays ?? false
        return m
    }
}

/// 章タイトル
struct StoredTitleCard: Codable {
    var id: UUID
    var start: Double
    var duration: Double
    var heading: String
    var title: String
    var opaqueBackground: Bool

    init(_ t: TitleCard) {
        id = t.id
        start = t.start
        duration = t.duration
        heading = t.heading
        title = t.title
        opaqueBackground = t.opaqueBackground
    }

    var value: TitleCard {
        TitleCard(id: id, start: start, duration: duration, heading: heading, title: title, opaqueBackground: opaqueBackground)
    }
}

// MARK: - project.json 専用の保存形式(private)

private struct StoredTransform: Codable {
    var a, b, c, d, tx, ty: Double
    init(_ t: CGAffineTransform) {
        a = Double(t.a); b = Double(t.b); c = Double(t.c); d = Double(t.d); tx = Double(t.tx); ty = Double(t.ty)
    }
    var value: CGAffineTransform {
        CGAffineTransform(a: CGFloat(a), b: CGFloat(b), c: CGFloat(c), d: CGFloat(d), tx: CGFloat(tx), ty: CGFloat(ty))
    }
}

private struct StoredHSLBand: Codable {
    var hue: Double
    var saturation: Double
    var luminance: Double

    init(_ b: HSLBand) {
        hue = b.hue
        saturation = b.saturation
        luminance = b.luminance
    }

    var value: HSLBand {
        var b = HSLBand()
        b.hue = hue
        b.saturation = saturation
        b.luminance = luminance
        return b
    }
}

private struct StoredFilter: Codable {
    var preset: String
    var intensity: Double
    var brightness: Double
    var contrast: Double
    var saturation: Double
    // 以下は後から追加した項目(旧ファイルにはないので省略可能、既定値 0)
    var exposure: Double?
    var temperature: Double?
    var highlights: Double?
    var shadows: Double?
    var sharpness: Double?
    // 第3弾: HSL(8 帯)と LUT
    var hsl: [StoredHSLBand]?
    var lutFileName: String?
    var lutIntensity: Double?

    init(_ f: FilterSettings) {
        preset = f.preset.rawValue
        intensity = f.intensity
        brightness = f.adjustments.brightness
        contrast = f.adjustments.contrast
        saturation = f.adjustments.saturation
        exposure = f.adjustments.exposure
        temperature = f.adjustments.temperature
        highlights = f.adjustments.highlights
        shadows = f.adjustments.shadows
        sharpness = f.adjustments.sharpness
        hsl = f.hsl.bands.map { StoredHSLBand($0) }
        lutFileName = f.lutFileName
        lutIntensity = f.lutIntensity
    }

    var value: FilterSettings {
        var f = FilterSettings()
        f.preset = FilterPreset(rawValue: preset) ?? .none
        f.intensity = intensity
        var a = ColorAdjustments()
        a.brightness = brightness
        a.contrast = contrast
        a.saturation = saturation
        a.exposure = exposure ?? 0
        a.temperature = temperature ?? 0
        a.highlights = highlights ?? 0
        a.shadows = shadows ?? 0
        a.sharpness = sharpness ?? 0
        f.adjustments = a
        var adjustment = HSLAdjustment()
        if let hsl {
            let count = adjustment.bands.count
            for (i, band) in hsl.prefix(count).enumerated() {
                adjustment.bands[i] = band.value
            }
        }
        f.hsl = adjustment
        // LUT ファイルが消えていれば LUT なしに戻す
        if let name = lutFileName, ProjectStore.resolveLUT(name) != nil {
            f.lutFileName = name
        } else {
            f.lutFileName = nil
        }
        f.lutIntensity = lutIntensity ?? 1
        return f
    }
}

private struct StoredRect: Codable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(_ r: NormalizedRect) {
        x = r.x; y = r.y; width = r.width; height = r.height
    }

    var value: NormalizedRect {
        NormalizedRect(x: x, y: y, width: width, height: height)
    }
}

private struct StoredAngle: Codable {
    var id: UUID
    var file: String
    var duration: Double
    var width: Double
    var height: Double
    var transform: StoredTransform
    var name: String
    var offset: Double
    // 以下は 1.12.89 から(古いプロジェクトでは nil)
    /// 時計のずれの補正(1 のときは保存しない)
    var rate: Double?
    var hasAudio: Bool?
    /// AngleSyncState の rawValue(知らない値は読み飛ばす)
    var syncState: String?
    var syncReference: UUID?
}

private struct StoredSwitch: Codable {
    var id: UUID
    var time: Double
    var angle: Int
}

private struct StoredClipAnimation: Codable {
    var inType: String
    var inDuration: Double
    var outType: String
    var outDuration: Double

    init(_ a: ClipAnimation) {
        inType = a.inType.rawValue
        inDuration = a.inDuration
        outType = a.outType.rawValue
        outDuration = a.outDuration
    }

    var value: ClipAnimation {
        var a = ClipAnimation()
        a.inType = ClipAnimationType(rawValue: inType) ?? .none
        a.inDuration = inDuration
        a.outType = ClipAnimationType(rawValue: outType) ?? .none
        a.outDuration = outDuration
        return a
    }
}

private struct StoredGeometry: Codable {
    var rotationQuarterTurns: Int
    var flipHorizontal: Bool
    var flipVertical: Bool
    var crop: StoredRect
    var zoom: Double
    var offsetX: Double
    var offsetY: Double
    /// 画面の中の置き場所(古いファイルには無い)
    var canvasFrame: StoredRect?

    init(_ g: ClipGeometry) {
        canvasFrame = g.canvasFrame.isFull ? nil : StoredRect(g.canvasFrame)
        rotationQuarterTurns = g.rotationQuarterTurns
        flipHorizontal = g.flipHorizontal
        flipVertical = g.flipVertical
        crop = StoredRect(g.crop)
        zoom = g.zoom
        offsetX = g.offsetX
        offsetY = g.offsetY
    }

    var value: ClipGeometry {
        var g = ClipGeometry()
        g.rotationQuarterTurns = ((rotationQuarterTurns % 4) + 4) % 4
        g.flipHorizontal = flipHorizontal
        g.flipVertical = flipVertical
        g.crop = crop.value
        g.zoom = zoom > 0 ? zoom : 1
        g.offsetX = offsetX
        g.offsetY = offsetY
        if let frame = canvasFrame?.value, frame.width > 0.01, frame.height > 0.01 {
            g.canvasFrame = frame
        }
        return g
    }
}

private struct StoredSpeedPoint: Codable {
    var position: Double
    var speed: Double
}

private struct StoredSpeedCurve: Codable {
    var enabled: Bool
    var points: [StoredSpeedPoint]
    var smoothSlow: Bool

    init(_ c: SpeedCurve) {
        enabled = c.enabled
        points = c.points.map { StoredSpeedPoint(position: $0.position, speed: $0.speed) }
        smoothSlow = c.smoothSlow
    }

    var value: SpeedCurve {
        var c = SpeedCurve()
        c.enabled = enabled
        if points.count >= 2 {
            c.points = points.map { SpeedPoint(position: $0.position, speed: $0.speed) }
        }
        c.smoothSlow = smoothSlow
        return c
    }
}

private struct StoredAudioEffects: Codable {
    var eqLow: Double
    var eqMid: Double
    var eqHigh: Double
    var pitchSemitones: Double
    var voicePreset: String
    var noiseReduction: Double
    /// 前の版の保存には無い
    var cleanup: StoredSoundCleanup?

    init(_ e: AudioEffects) {
        eqLow = e.eqLow
        eqMid = e.eqMid
        eqHigh = e.eqHigh
        pitchSemitones = e.pitchSemitones
        voicePreset = e.voicePreset.rawValue
        noiseReduction = e.noiseReduction
        cleanup = e.cleanup.map(StoredSoundCleanup.init)
    }

    var value: AudioEffects {
        var e = AudioEffects()
        e.eqLow = eqLow
        e.eqMid = eqMid
        e.eqHigh = eqHigh
        e.pitchSemitones = pitchSemitones
        e.voicePreset = VoicePreset(rawValue: voicePreset) ?? .none
        e.noiseReduction = noiseReduction
        e.cleanup = cleanup?.value
        return e
    }
}

private struct StoredSoundCleanup: Codable {
    var kind: String
    var noise: Double
    var finish: Double
    var space: Double

    init(_ c: SoundCleanup) {
        kind = c.kind.rawValue
        noise = c.noise
        finish = c.finish
        space = c.space
    }

    /// 知らない種類(もっと新しい版で作った作品)なら、元の音のまま
    var value: SoundCleanup? {
        SoundCleanup.Kind(rawValue: kind).map { SoundCleanup($0, noise: noise, finish: finish, space: space) }
    }
}

// MARK: 第4弾(マスク・リフレーム・手ぶれ補正・画質・3D ズーム)

/// JSON に書けない値(NaN / 無限大)を 0 にし、小数 5 桁に丸めてファイルを小さくする
private func compactNumber(_ v: Double) -> Double {
    guard v.isFinite else { return 0 }
    let scaled: Double = v * 100000
    return scaled.rounded() / 100000
}

/// マスク(クリップ・オーバーレイ共通)
private struct StoredMask: Codable {
    var shape: String
    var center: StoredPoint
    var width: Double
    var height: Double
    var rotation: Double
    var feather: Double
    var inverted: Bool
    var cornerRadius: Double

    init(_ m: MaskSettings) {
        shape = m.shape.rawValue
        center = StoredPoint(m.center)
        width = m.width
        height = m.height
        rotation = m.rotation
        feather = m.feather
        inverted = m.inverted
        cornerRadius = m.cornerRadius
    }

    var value: MaskSettings {
        let defaults = MaskSettings()
        var m = MaskSettings()
        m.shape = MaskShape(rawValue: shape) ?? MaskShape.none
        m.center = center.value
        m.width = width > 0 ? width : defaults.width
        m.height = height > 0 ? height : defaults.height
        m.rotation = rotation
        m.feather = feather >= 0 ? feather : defaults.feather
        m.inverted = inverted
        m.cornerRadius = cornerRadius >= 0 ? cornerRadius : defaults.cornerRadius
        return m
    }
}

/// 自動リフレーム。samples の各行は [time, x, y, confidence]
private struct StoredReframe: Codable {
    var enabled: Bool
    var smoothing: Double
    var zoom: Double
    var samples: [[Double]]

    init(_ t: ReframeTrack) {
        enabled = t.enabled
        smoothing = t.smoothing
        zoom = t.zoom
        samples = t.samples.map { (s: ReframeSample) -> [Double] in
            [compactNumber(s.time), compactNumber(s.center.x), compactNumber(s.center.y), compactNumber(s.confidence)]
        }
    }

    var value: ReframeTrack {
        let defaults = ReframeTrack()
        var t = ReframeTrack()
        t.enabled = enabled
        t.smoothing = smoothing.isFinite ? min(max(smoothing, 0), 1) : defaults.smoothing
        t.zoom = (zoom.isFinite && zoom > 0) ? zoom : defaults.zoom
        var restored: [ReframeSample] = []
        restored.reserveCapacity(samples.count)
        for row in samples where row.count >= 4 {
            let point = NormalizedPoint(x: row[1], y: row[2])
            restored.append(ReframeSample(time: row[0], center: point, confidence: row[3]))
        }
        restored.sort { $0.time < $1.time }
        t.samples = restored
        return t
    }
}

/// 手ぶれ補正。samples の各行は [time, dx, dy, rotation]
private struct StoredStabilization: Codable {
    var enabled: Bool
    var strength: Double
    var cropZoom: Double
    var samples: [[Double]]

    init(_ t: StabilizationTrack) {
        enabled = t.enabled
        strength = t.strength
        cropZoom = t.cropZoom
        samples = t.samples.map { (s: StabilizationSample) -> [Double] in
            [compactNumber(s.time), compactNumber(s.dx), compactNumber(s.dy), compactNumber(s.rotation)]
        }
    }

    var value: StabilizationTrack {
        let defaults = StabilizationTrack()
        var t = StabilizationTrack()
        t.enabled = enabled
        t.strength = strength.isFinite ? min(max(strength, 0), 1) : defaults.strength
        t.cropZoom = (cropZoom.isFinite && cropZoom >= 1) ? cropZoom : defaults.cropZoom
        var restored: [StabilizationSample] = []
        restored.reserveCapacity(samples.count)
        for row in samples where row.count >= 4 {
            restored.append(StabilizationSample(time: row[0], dx: row[1], dy: row[2], rotation: row[3]))
        }
        restored.sort { $0.time < $1.time }
        t.samples = restored
        return t
    }
}

/// ノイズ除去・美肌・簡易高画質化
private struct StoredEnhance: Codable {
    var denoise: Double
    var retouch: Double
    var sharpenUpscale: Double

    init(_ e: ClipEnhancements) {
        denoise = e.denoise
        retouch = e.retouch
        sharpenUpscale = e.sharpenUpscale
    }

    var value: ClipEnhancements {
        var e = ClipEnhancements()
        e.denoise = denoise.isFinite ? min(max(denoise, 0), 1) : 0
        e.retouch = retouch.isFinite ? min(max(retouch, 0), 1) : 0
        e.sharpenUpscale = sharpenUpscale.isFinite ? min(max(sharpenUpscale, 0), 1) : 0
        return e
    }
}

/// 写真の 3D ズーム(クリップ・オーバーレイ共通)
private struct StoredParallax: Codable {
    var enabled: Bool
    var strength: Double
    var direction: String

    init(_ p: DepthParallax) {
        enabled = p.enabled
        strength = p.strength
        direction = p.direction.rawValue
    }

    var value: DepthParallax {
        let defaults = DepthParallax()
        var p = DepthParallax()
        p.enabled = enabled
        p.strength = strength.isFinite ? min(max(strength, 0), 1) : defaults.strength
        p.direction = ParallaxDirection(rawValue: direction) ?? defaults.direction
        return p
    }
}

private struct StoredClip: Codable {
    var id: UUID
    var file: String
    var duration: Double
    var width: Double
    var height: Double
    var transform: StoredTransform
    var hasAudio: Bool
    var name: String
    var startTime: Double
    var endTime: Double
    var speed: Double
    var filter: StoredFilter
    var isMuted: Bool
    var angles: [StoredAngle]
    var switches: [StoredSwitch]
    // クリップ音声設定(ClipAudioSettings)。後から追加したので省略可能
    var audioGain: Float?
    /// クリップ音量(ClipAudioSettings.volume)。さらに後から追加したので省略可能(nil = 1)
    var audioVolume: Float?
    /// 曲の下で小さくする前の音量(ClipAudioSettings.ownVolume)。後から追加したので省略可能
    var audioOwnVolume: Float?
    /// 場面の音を曲より前に出すか(ClipAudioSettings.leadsMusic)。後から追加したので省略可能(nil = false)
    var audioLeadsMusic: Bool?
    var audioLeadIn: Double?
    var audioTailOut: Double?
    // 第3弾(すべて省略可能)
    var audioEffects: StoredAudioEffects?
    var transition: StoredTransition?
    var animation: StoredClipAnimation?
    var geometry: StoredGeometry?
    var speedCurve: StoredSpeedCurve?
    var isReversed: Bool?
    var reversedFile: String?
    /// 逆再生ファイルが逆にした元素材の範囲(秒。無ければ元素材全体)
    var reversedStart: Double?
    var reversedEnd: Double?
    var stillImageFile: String?
    // 第4弾(すべて省略可能)
    var mask: StoredMask?
    var reframe: StoredReframe?
    var stabilization: StoredStabilization?
    var enhance: StoredEnhance?
    var parallax: StoredParallax?
    /// 自動字幕の言語(後から追加したので省略可能)
    var captionLanguage: String?
    /// 被写体フラッシュ(後から追加したので省略可能)
    var subjectFlash: StoredSubjectFlash?
    /// メインクリップのキーフレーム(後から追加したので省略可能。時刻は元素材上の秒)
    var keyframes: [StoredKeyframe]?
    /// なめらかスロー(後から追加したので省略可能。ClipKeyframeModels.swift)
    var flowSlow: StoredFlowSlow?
    /// 背景を消す / クロマキー(後から追加したので省略可能)
    var backgroundRemoval: StoredBackgroundRemoval?
    /// レタッチ(後から追加したので省略可能)
    var retouch: StoredRetouch?
    /// 音声のフェードイン・フェードアウト(秒。後から追加したので省略可能。nil = 0)
    var audioFadeIn: Double?
    var audioFadeOut: Double?

    init(_ c: Clip) {
        id = c.id
        file = ProjectStore.storedMediaName(for: c.url)
        duration = c.duration
        width = Double(c.naturalSize.width)
        height = Double(c.naturalSize.height)
        transform = StoredTransform(c.preferredTransform)
        hasAudio = c.hasAudio
        name = c.name
        startTime = c.startTime
        endTime = c.endTime
        speed = c.speed
        filter = StoredFilter(c.filter)
        isMuted = c.isMuted
        angles = c.multicam.angles.map { a in
            StoredAngle(id: a.id, file: ProjectStore.storedMediaName(for: a.url), duration: a.duration,
                        width: Double(a.naturalSize.width), height: Double(a.naturalSize.height),
                        transform: StoredTransform(a.preferredTransform), name: a.name, offset: a.offset,
                        rate: a.rate == 1 ? nil : a.rate, hasAudio: a.hasAudio,
                        syncState: a.syncState?.rawValue, syncReference: a.syncReferenceID)
        }
        switches = c.multicam.switches.map { StoredSwitch(id: $0.id, time: $0.time, angle: $0.angle) }
        audioGain = c.audio.gain
        audioVolume = c.audio.volume
        audioOwnVolume = c.audio.ownVolume
        audioLeadsMusic = c.audio.leadsMusic ? true : nil
        audioLeadIn = c.audio.audioLeadIn
        audioTailOut = c.audio.audioTailOut
        audioEffects = StoredAudioEffects(c.audio.effects)
        transition = StoredTransition(c.transition)
        animation = StoredClipAnimation(c.animation)
        geometry = StoredGeometry(c.geometry)
        speedCurve = StoredSpeedCurve(c.speedCurve)
        isReversed = c.isReversed
        reversedFile = c.reversedURL?.lastPathComponent
        reversedStart = c.reversedRange?.lowerBound
        reversedEnd = c.reversedRange?.upperBound
        stillImageFile = c.stillImageURL?.lastPathComponent
        mask = StoredMask(c.mask)
        reframe = StoredReframe(c.reframe)
        stabilization = StoredStabilization(c.stabilization)
        enhance = StoredEnhance(c.enhance)
        parallax = StoredParallax(c.parallax)
        captionLanguage = c.captionLanguage?.rawValue
        subjectFlash = c.subjectFlash == SubjectFlash() ? nil : StoredSubjectFlash(c.subjectFlash)
        keyframes = c.keyframes.isEmpty ? nil : c.keyframes.map { StoredKeyframe($0) }
        flowSlow = StoredFlowSlow.make(c.flowSlow)
        backgroundRemoval = StoredBackgroundRemoval.make(c.backgroundRemoval)
        retouch = c.retouch == ClipRetouch() ? nil : StoredRetouch(c.retouch)
        audioFadeIn = c.audioFadeIn > 0 ? c.audioFadeIn : nil
        audioFadeOut = c.audioFadeOut > 0 ? c.audioFadeOut : nil
    }

    /// 写真ライブラリの動画("photos:<id>")を参照している動画クリップか
    var refersToPhotoLibrary: Bool {
        stillImageFile == nil && PhotoMediaResolver.isReference(file)
    }

    /// 素材ファイル(静止画クリップなら画像)が消えていれば nil。
    /// allowingMissingMedia: 素材が無くても、ファイルの無い URL を持つ同じ長さのクリップを作る(映像は出ない。
    /// 保存すると元のファイル名・"photos:<id>" に戻るので、素材が戻れば次に開いたときに元どおりに映る)
    func makeClip(allowingMissingMedia: Bool = false) -> Clip? {
        var stillURL: URL? = nil
        if let stillFile = stillImageFile {
            if let resolved = ProjectStore.resolveStillImage(stillFile) {
                stillURL = resolved
            } else if allowingMissingMedia {
                stillURL = MediaStore.mediaDirectory.appendingPathComponent(stillFile)
            } else {
                return nil
            }
        }
        var resolvedURL: URL? = ProjectStore.resolveMedia(file) ?? stillURL
        if resolvedURL == nil, allowingMissingMedia {
            if PhotoMediaResolver.isReference(file) {
                resolvedURL = ProjectStore.unavailablePhotoURL(forReference: file)
            } else {
                resolvedURL = MediaStore.mediaDirectory.appendingPathComponent(file)
            }
        }
        guard let url = resolvedURL else { return nil }
        var thumbnail: UIImage? = nil
        if let stillURL {
            thumbnail = MediaStore.makeImageClipThumbnail(url: stillURL, maxPixel: 320)
        }
        var clip = Clip(id: id, url: url, duration: duration,
                        naturalSize: CGSize(width: width, height: height),
                        preferredTransform: transform.value, hasAudio: hasAudio,
                        thumbnail: thumbnail, name: name)
        clip.startTime = startTime
        // 終わりと速度が 0 以下は使えない値(書けない数値を 0 にして保存したものなど)なので、既定(素材の終わり・等速)のままにする
        if endTime.isFinite, endTime > 0 { clip.endTime = endTime }
        if speed.isFinite, speed > 0 { clip.speed = speed }
        clip.filter = filter.value
        clip.isMuted = isMuted
        var clipAudio = ClipAudioSettings()
        clipAudio.gain = audioGain ?? 1
        clipAudio.volume = audioVolume ?? 1
        clipAudio.ownVolume = audioOwnVolume
        clipAudio.leadsMusic = audioLeadsMusic ?? false
        clipAudio.audioLeadIn = audioLeadIn ?? 0
        clipAudio.audioTailOut = audioTailOut ?? 0
        clipAudio.effects = audioEffects?.value ?? AudioEffects()
        clip.audio = clipAudio
        var info = MulticamInfo()
        // 保存ファイルのアングル番号(0 = メイン、1 から = angles[番号 - 1])→ 読み込んだあとの番号。
        // 外したアングルへの切替は 0(メインの映像。読めないアングルと同じ見え方)にし、後ろのアングルの番号は詰める
        var angleNumbers: [Int] = [0]
        for sa in angles {
            let aurl: URL
            if let resolved = ProjectStore.resolveMedia(sa.file) {
                aurl = resolved
            } else if ProjectStore.keepsUnresolvedPhotoReference(sa.file) {
                // 写真ライブラリからいま読み出せないアングルは、仮の URL のまま残す(保存ファイルからも切替点からも消さない)
                aurl = ProjectStore.unavailablePhotoURL(forReference: sa.file)
            } else if !PhotoMediaResolver.isReference(sa.file) {
                // 素材フォルダに無いアングルも、元の場所の URL のまま残す(読めないアングルとして合成・スイッチャーではメインの映像になり、
                // 保存すると元のファイル名に戻る)。前は外したうえで、このクリップの切替点を全部消していた
                aurl = MediaStore.mediaDirectory.appendingPathComponent(sa.file)
            } else {
                // 写真アプリで削除された動画のアングルは、これまでどおり外す
                angleNumbers.append(0)
                continue
            }
            info.angles.append(CameraAngle(id: sa.id, url: aurl, duration: sa.duration,
                                           naturalSize: CGSize(width: sa.width, height: sa.height),
                                           preferredTransform: sa.transform.value, thumbnail: nil,
                                           name: sa.name, offset: sa.offset,
                                           rate: CameraAngle.sanitizedRate(sa.rate), hasAudio: sa.hasAudio,
                                           syncState: sa.syncState.flatMap { AngleSyncState(rawValue: $0) },
                                           syncReferenceID: sa.syncReference))
            angleNumbers.append(info.angles.count)
        }
        info.switches = switches.map { s -> AngleSwitch in
            // 範囲の外の番号は、合成と同じく端のアングルとして読み替える
            let stored = min(max(s.angle, 0), angles.count)
            return AngleSwitch(id: s.id, time: s.time, angle: angleNumbers[stored])
        }
        clip.multicam = info
        clip.transition = transition?.value ?? ClipTransition()
        clip.animation = animation?.value ?? ClipAnimation()
        clip.geometry = geometry?.value ?? ClipGeometry()
        clip.speedCurve = speedCurve?.value ?? SpeedCurve()
        if let start = reversedStart, let end = reversedEnd, start.isFinite, end.isFinite, end > start {
            clip.reversedRange = start...end
        }
        if let reversedFile, let reversedURL = ProjectStore.resolveMedia(reversedFile) {
            clip.reversedURL = reversedURL
            clip.isReversed = isReversed ?? false
        } else {
            // 逆再生ファイルが無い(iCloud バックアップに入れていないので、別の iPhone に移したときなど)。
            // 逆再生の指定は残し、編集画面を開いたときに作り直す(作り終わるまでは通常再生で映る)。
            // ファイル名が保存されていなくても指定は残す: 作り直しの途中で一覧へ戻ると、ファイルが無いまま保存されて
            // reversedFile が nil になる。前はここで指定まで外していたので、次に開くと黙って通常再生に戻っていた
            clip.reversedURL = nil
            clip.isReversed = isReversed ?? false
        }
        clip.stillImageURL = stillURL
        clip.mask = mask?.value ?? MaskSettings()
        clip.reframe = reframe?.value ?? ReframeTrack()
        clip.stabilization = stabilization?.value ?? StabilizationTrack()
        clip.enhance = enhance?.value ?? ClipEnhancements()
        clip.parallax = parallax?.value ?? DepthParallax()
        clip.captionLanguage = captionLanguage.flatMap { CaptionLanguage(rawValue: $0) }
        clip.subjectFlash = subjectFlash?.value ?? SubjectFlash()
        clip.keyframes = (keyframes ?? []).map { $0.value }
        clip.flowSlow = flowSlow?.value ?? FlowSlowMotion()
        clip.backgroundRemoval = backgroundRemoval?.value ?? BackgroundRemoval()
        clip.retouch = retouch?.value ?? ClipRetouch()
        clip.audioFadeIn = audioFadeIn ?? 0
        clip.audioFadeOut = audioFadeOut ?? 0
        return clip
    }
}

/// レタッチ(項目はすべて省略可能。読めない値は 0 にする)
private struct StoredRetouch: Codable {
    var slimFace: Double?
    var bigEyes: Double?
    var slimNose: Double?
    var smile: Double?
    var lip: Double?
    var lipColor: String?
    var blush: Double?
    var whitenTeeth: Double?
    var slimBody: Double?
    var longLegs: Double?

    init(_ r: ClipRetouch) {
        slimFace = r.slimFace
        bigEyes = r.bigEyes
        slimNose = r.slimNose
        smile = r.smile
        lip = r.lip
        lipColor = r.lipColorHex
        blush = r.blush
        whitenTeeth = r.whitenTeeth
        slimBody = r.slimBody
        longLegs = r.longLegs
    }

    var value: ClipRetouch {
        func amount(_ v: Double?) -> Double {
            guard let v, v.isFinite else { return 0 }
            return min(max(v, 0), 1)
        }
        var r = ClipRetouch()
        r.slimFace = amount(slimFace)
        r.bigEyes = amount(bigEyes)
        r.slimNose = amount(slimNose)
        r.smile = amount(smile)
        r.lip = amount(lip)
        if let lipColor, UIColor(hex: lipColor) != nil {
            r.lipColorHex = lipColor
        }
        r.blush = amount(blush)
        r.whitenTeeth = amount(whitenTeeth)
        r.slimBody = amount(slimBody)
        r.longLegs = amount(longLegs)
        return r
    }
}

/// 被写体フラッシュ
private struct StoredSubjectFlash: Codable {
    var enabled: Bool
    var target: String
    var pointX: Double
    var pointY: Double
    var time: Double
    var duration: Double
    var strength: Double
    var glow: Bool

    init(_ f: SubjectFlash) {
        enabled = f.enabled
        target = f.target.rawValue
        pointX = f.point.x
        pointY = f.point.y
        time = f.time
        duration = f.duration
        strength = f.strength
        glow = f.glow
    }

    var value: SubjectFlash {
        let defaults = SubjectFlash()
        func clamp(_ v: Double, _ lo: Double, _ hi: Double, _ fallback: Double) -> Double {
            v.isFinite ? min(max(v, lo), hi) : fallback
        }
        var f = SubjectFlash()
        f.enabled = enabled
        f.target = SubjectFlashTarget(rawValue: target) ?? defaults.target
        f.point = NormalizedPoint(x: clamp(pointX, 0, 1, 0.5), y: clamp(pointY, 0, 1, 0.5))
        f.time = clamp(time, 0, 86_400, 0)
        f.duration = clamp(duration, 0.15, 1, defaults.duration)
        f.strength = clamp(strength, 0.2, 1, defaults.strength)
        f.glow = glow
        return f
    }
}

private struct StoredWord: Codable {
    var text: String
    var start: Double
    var end: Double
}

private struct StoredCue: Codable {
    var id: UUID
    var start: Double
    var end: Double
    var text: String
    var translatedText: String?
    /// 単語ごとの時刻(第3弾。省略可能)
    var words: [StoredWord]?
    /// 原文と訳を 2 行で出す(後から追加したので省略可能)
    var bilingual: Bool?
    /// 要確認の言葉・「問題なし」(後から追加したので省略可能)
    var doubtfulWords: [String]?
    var issueDismissed: Bool?
    var cutTimed: Bool?
    var cutReview: Bool?
    /// この字幕だけの置き場所(1.12.116 で追加したので省略可能。両方あるときだけ使う)
    var placementX: Double?
    var placementY: Double?
    /// version 5。この字幕だけの見た目を使ったときだけ保存する。
    var individualStyle: StoredSubtitleStyle?
    var ownsDisplayMode: Bool?

    init(_ c: SubtitleCue) {
        id = c.id
        start = c.start
        end = c.end
        text = c.text
        translatedText = c.translatedText
        placementX = c.placement?.x
        placementY = c.placement?.y
        individualStyle = c.individualStyle.map { StoredSubtitleStyle($0) }
        ownsDisplayMode = c.individualStyle != nil && c.ownsDisplayMode ? true : nil
        bilingual = c.bilingual ? true : nil
        words = c.words.isEmpty ? nil : c.words.map { StoredWord(text: $0.text, start: $0.start, end: $0.end) }
        doubtfulWords = c.doubtfulWords.isEmpty ? nil : c.doubtfulWords
        issueDismissed = c.issueDismissed ? true : nil
        cutTimed = c.cutTimed ? true : nil
        cutReview = c.cutReview ? true : nil
    }

    var value: SubtitleCue {
        var cue = SubtitleCue(id: id, start: start, end: end, text: text, translatedText: translatedText)
        cue.words = (words ?? []).map { SubtitleWord(text: $0.text, start: $0.start, end: $0.end) }
        cue.individualStyle = individualStyle?.value
        cue.ownsDisplayMode = individualStyle != nil && ownsDisplayMode == true
        cue.bilingual = bilingual ?? false
        cue.doubtfulWords = doubtfulWords ?? []
        cue.issueDismissed = issueDismissed ?? false
        cue.cutTimed = cutTimed ?? false
        cue.cutReview = cutReview ?? false
        if let x = placementX, let y = placementY, x.isFinite, y.isFinite {
            cue.placement = NormalizedPoint(x: x, y: y)
        }
        return cue
    }
}

/// オーバーレイ(Bロール / ワイプ / 写真)。素材はファイル名だけを保存する
private struct StoredOverlay: Codable {
    var id: UUID
    var file: String
    var isImage: Bool
    var name: String
    var width: Double
    var height: Double
    var transform: StoredTransform
    var sourceDuration: Double
    var start: Double
    var duration: Double
    var sourceStart: Double
    var speed: Double
    var frame: StoredRect
    var fit: String
    var opacity: Double
    var cornerRadius: Double
    var volume: Float
    var kenBurnsEnabled: Bool
    var kenBurnsStart: StoredRect
    var kenBurnsEnd: StoredRect
    var filter: StoredFilter
    var fadeIn: Double
    var fadeOut: Double
    // 第3弾(省略可能)
    var keyframes: [StoredKeyframe]?
    var blendMode: String?
    /// タイムラインの段(省略可能)
    var lane: Int?
    // 第4弾(省略可能)
    var mask: StoredMask?
    var parallax: StoredParallax?
    /// 回転(後から追加したので省略可能)
    var rotation: Double?
    /// 出てくるとき・消えるときのトランジション(後から追加したので省略可能)
    var transitionInType: String?
    var transitionInDuration: Double?
    var transitionOutType: String?
    var transitionOutDuration: Double?
    /// 背景を消す / クロマキー(後から追加したので省略可能)
    var backgroundRemoval: StoredBackgroundRemoval?
    /// 動く画像(GIF)か(後から追加したので省略可能。無ければファイルから判定する)
    var isAnimatedImage: Bool?
    /// 枠の中で映す範囲・顔の追いかけ(後から追加したので省略可能)
    var contentCenter: StoredPoint?
    var contentZoom: Double?
    var contentReframe: StoredReframe?
    /// 左右反転(後から追加したので省略可能。反転しているときだけ書く。version 4)
    var flipHorizontal: Bool?

    init(_ o: OverlayClip) {
        id = o.id
        file = ProjectStore.storedMediaName(for: o.url)
        isImage = o.isImage
        name = o.name
        width = Double(o.naturalSize.width)
        height = Double(o.naturalSize.height)
        transform = StoredTransform(o.preferredTransform)
        sourceDuration = o.sourceDuration
        start = o.start
        duration = o.duration
        sourceStart = o.sourceStart
        speed = o.speed
        frame = StoredRect(o.frame)
        fit = o.fit.rawValue
        opacity = o.opacity
        cornerRadius = o.cornerRadius
        volume = o.volume
        kenBurnsEnabled = o.kenBurns.enabled
        kenBurnsStart = StoredRect(o.kenBurns.startCrop)
        kenBurnsEnd = StoredRect(o.kenBurns.endCrop)
        filter = StoredFilter(o.filter)
        fadeIn = o.fadeIn
        fadeOut = o.fadeOut
        keyframes = o.keyframes.map { StoredKeyframe($0) }
        blendMode = o.blendMode
        lane = o.lane
        mask = StoredMask(o.mask)
        parallax = StoredParallax(o.parallax)
        rotation = o.rotation
        transitionInType = o.transitionIn.type.rawValue
        transitionInDuration = o.transitionIn.duration
        transitionOutType = o.transitionOut.type.rawValue
        transitionOutDuration = o.transitionOut.duration
        backgroundRemoval = StoredBackgroundRemoval.make(o.backgroundRemoval)
        isAnimatedImage = o.isAnimatedImage
        contentCenter = o.contentCenter == .center ? nil : StoredPoint(o.contentCenter)
        contentZoom = o.contentZoom > 1.001 ? o.contentZoom : nil
        contentReframe = o.reframe.samples.isEmpty ? nil : StoredReframe(o.reframe)
        flipHorizontal = o.flipHorizontal ? true : nil
    }

    /// 素材ファイルが消えていれば nil。allowingMissingMedia: 素材が無くても、ファイルの無い URL を持つ部品を作る
    /// (何も映らない。保存すると元のファイル名・"photos:<id>" に戻る。StoredClip.makeClip と同じ)
    func makeOverlay(allowingMissingMedia: Bool = false) -> OverlayClip? {
        guard let url = ProjectStore.resolveMedia(file)
                ?? (allowingMissingMedia ? ProjectStore.missingMediaURL(for: file) : nil) else { return nil }
        var o = OverlayClip(id: id, url: url, isImage: isImage, name: name,
                            naturalSize: CGSize(width: width, height: height),
                            preferredTransform: transform.value,
                            sourceDuration: sourceDuration, start: start, duration: duration)
        o.sourceStart = sourceStart
        o.speed = speed
        o.frame = frame.value
        o.fit = OverlayFit(rawValue: fit) ?? .fill
        o.opacity = opacity
        o.cornerRadius = cornerRadius
        o.volume = volume
        o.kenBurns = KenBurns(enabled: kenBurnsEnabled, startCrop: kenBurnsStart.value, endCrop: kenBurnsEnd.value)
        o.filter = filter.value
        o.fadeIn = fadeIn
        o.fadeOut = fadeOut
        o.keyframes = (keyframes ?? []).map { $0.value }
        o.blendMode = blendMode
        o.lane = lane.map { max(0, $0) }
        o.mask = mask?.value ?? MaskSettings()
        o.parallax = parallax?.value ?? DepthParallax()
        o.rotation = rotation ?? 0
        o.transitionIn = ClipTransition(type: TransitionType(rawValue: transitionInType ?? "") ?? .none,
                                        duration: transitionInDuration ?? 0.5)
        o.transitionOut = ClipTransition(type: TransitionType(rawValue: transitionOutType ?? "") ?? .none,
                                         duration: transitionOutDuration ?? 0.5)
        o.backgroundRemoval = backgroundRemoval?.value ?? BackgroundRemoval()
        o.isAnimatedImage = isImage && (isAnimatedImage ?? AnimatedImageCache.isAnimated(url: url))
        if let c = contentCenter?.value, c.x.isFinite, c.y.isFinite {
            o.contentCenter = NormalizedPoint(x: min(max(c.x, 0), 1), y: min(max(c.y, 0), 1))
        }
        if let z = contentZoom, z.isFinite { o.contentZoom = min(max(z, 1), 4) }
        o.reframe = contentReframe?.value ?? ReframeTrack()
        o.flipHorizontal = flipHorizontal ?? false
        return o
    }
}

/// ナレーション(録音した音声)。素材はファイル名だけを保存する
private struct StoredNarration: Codable {
    var id: UUID
    var file: String
    var name: String
    var start: Double
    var sourceStart: Double
    var duration: Double
    var volume: Float
    var gain: Float
    /// 第3弾(省略可能)
    var effects: StoredAudioEffects?
    /// フェードイン・フェードアウト(秒。後から追加したので省略可能。nil = 0)
    var fadeIn: Double?
    var fadeOut: Double?
    /// レシピで作った効果音の id(省略可能。後から追加)
    var soundRecipeID: String?
    /// リンクを解除した音声の段(1 = A1 …。省略可能。nil = ナレーション)
    var track: Int?
    /// 追加の曲(2 曲目以降の BGM。省略可能。後から追加)
    var music: Bool?

    init(_ n: NarrationClip) {
        id = n.id
        // 動画から分けた音声は、写真ライブラリの動画(photos:)を指していることもある
        file = ProjectStore.storedMediaName(for: n.url)
        name = n.name
        start = n.start
        sourceStart = n.sourceStart
        duration = n.duration
        volume = n.volume
        gain = n.gain
        effects = StoredAudioEffects(n.effects)
        fadeIn = n.fadeIn > 0 ? n.fadeIn : nil
        fadeOut = n.fadeOut > 0 ? n.fadeOut : nil
        soundRecipeID = n.soundRecipeID
        track = n.track
        music = n.isMusic ? true : nil
    }

    /// 音声ファイルが消えていれば nil(内蔵の効果音は Caches から消えていても作り直す)。
    /// allowingMissingMedia: 音声が無くても、ファイルの無い URL を持つ部品を作る(鳴らない。保存すると元の名前に戻る)
    func makeNarration(allowingMissingMedia: Bool = false) -> NarrationClip? {
        let restored = ProjectStore.resolveMedia(file)
            ?? SoundEffectLibrary.generatedURL(fileName: file)
            ?? soundRecipeID.flatMap { SoundEffectLibrary.url(forRecipeID: $0) }
            ?? (allowingMissingMedia ? ProjectStore.missingMediaURL(for: file) : nil)
        guard let url = restored else { return nil }
        var n = NarrationClip(id: id, url: url, name: name, start: start, duration: duration)
        n.sourceStart = sourceStart
        n.duration = SFXLibrary.restoredDuration(duration, from: sourceStart, url: url) ?? duration
        n.volume = volume
        n.gain = gain
        n.effects = effects?.value ?? AudioEffects()
        n.fadeIn = fadeIn ?? 0
        n.fadeOut = fadeOut ?? 0
        n.soundRecipeID = soundRecipeID
        // 壊れた値(0 以下)はナレーションに戻す(どの段にも出ず選べなくなるのを防ぐ)
        n.track = track.flatMap { $0 >= 1 ? $0 : nil }
        n.isMusic = music ?? false
        return n
    }
}

private struct StoredStroke: Codable {
    var points: [StoredPoint]
    var colorHex: String
    var width: Double

    init(_ s: DrawingStroke) {
        points = s.points.map { StoredPoint($0) }
        colorHex = s.colorHex
        width = s.width
    }

    var value: DrawingStroke {
        var s = DrawingStroke(points: points.map { $0.value })
        s.colorHex = colorHex
        s.width = width
        return s
    }
}

private struct StoredDrawing: Codable {
    var id: UUID
    var start: Double
    var duration: Double
    var strokes: [StoredStroke]
    var revealDuration: Double

    init(_ d: DrawingClip) {
        id = d.id
        start = d.start
        duration = d.duration
        strokes = d.strokes.map { StoredStroke($0) }
        revealDuration = d.revealDuration
    }

    var value: DrawingClip {
        var d = DrawingClip(start: start)
        d.id = id
        d.duration = duration
        d.strokes = strokes.map { $0.value }
        d.revealDuration = revealDuration
        return d
    }
}

private struct StoredMarker: Codable {
    var id: UUID
    var time: Double
    var name: String
    var kind: String
    /// BGM の拍から付けたビートのマーカー(後から追加したので省略可能。true のときだけ書く)
    var fromBGM: Bool?

    init(_ m: TimelineMarker) {
        id = m.id
        time = m.time
        name = m.name
        kind = m.kind.rawValue
        fromBGM = m.fromBGM ? true : nil
    }

    var value: TimelineMarker {
        var m = TimelineMarker(time: time)
        m.id = id
        m.name = name
        m.kind = MarkerKind(rawValue: kind) ?? .note
        m.fromBGM = fromBGM ?? false
        return m
    }
}

private struct StoredWatermark: Codable {
    var enabled: Bool
    var imageFile: String?
    var text: String
    var corner: String
    var opacity: Double
    var sizeRatio: Double
    /// 隅から指で動かした分(後から追加したので省略可能。動かしたときだけ書く。version 4)
    var offsetX: Double?
    var offsetY: Double?

    init(_ w: WatermarkSettings) {
        enabled = w.enabled
        imageFile = w.imageURL?.lastPathComponent
        text = w.text
        corner = w.corner.rawValue
        opacity = w.opacity
        sizeRatio = w.sizeRatio
        if w.offsetX != 0 || w.offsetY != 0 {
            offsetX = w.offsetX
            offsetY = w.offsetY
        }
    }

    var value: WatermarkSettings {
        var w = WatermarkSettings()
        w.enabled = enabled
        w.imageURL = imageFile.flatMap { ProjectStore.resolveMedia($0) }
        w.text = text
        w.corner = WatermarkCorner(rawValue: corner) ?? .bottomRight
        w.opacity = opacity
        w.sizeRatio = sizeRatio
        if let x = offsetX, let y = offsetY, x.isFinite, y.isFinite {
            w.offsetX = min(max(x, -1), 1)
            w.offsetY = min(max(y, -1), 1)
        }
        return w
    }
}

private struct StoredCover: Codable {
    var frameTime: Double
    var imageFile: String?
    var title: String
    var memoText: String
    var paper: String
    var memoCenter: StoredPoint
    var memoWidthRatio: Double
    var memoRotation: Double
    var fontName: String?
    var applyLook: Bool
    /// 背景のコマを選んだクリップと元素材の秒(以前のファイルには無い)
    var frameClipID: UUID?
    var frameSourceTime: Double?

    init(_ c: CoverSettings) {
        frameTime = c.frameTime
        frameClipID = c.frameClipID
        frameSourceTime = c.frameSourceTime
        imageFile = c.imageURL?.lastPathComponent
        title = c.title
        memoText = c.memoText
        paper = c.paper.rawValue
        memoCenter = StoredPoint(c.memoCenter)
        memoWidthRatio = c.memoWidthRatio
        memoRotation = c.memoRotation
        fontName = c.fontName
        applyLook = c.applyLook
    }

    var value: CoverSettings {
        var c = CoverSettings()
        c.frameTime = frameTime
        c.frameClipID = frameClipID
        c.frameSourceTime = frameSourceTime
        c.imageURL = imageFile.flatMap { ProjectStore.resolveMedia($0) }
        c.title = title
        c.memoText = memoText
        c.paper = MemoPaper(rawValue: paper) ?? .yellow
        c.memoCenter = memoCenter.value
        c.memoWidthRatio = memoWidthRatio
        c.memoRotation = memoRotation
        c.fontName = fontName
        c.applyLook = applyLook
        return c
    }
}

private struct StoredLowerThird: Codable {
    var id: UUID
    var kind: String
    var start: Double
    var duration: Double
    var primary: String
    var secondary: String
    /// 基本の場所から指で動かした分(後から追加したので省略可能。動かしたときだけ書く。version 4)
    var offsetX: Double?
    var offsetY: Double?
    /// 見た目・帯の色・大きさ(後から追加したので省略可能。既定から変えたときだけ書く。TelopLook / TelopBarColor / TelopSize の名前)
    var look: String? = nil
    var barColor: String? = nil
    var size: String? = nil
}

/// 写真ライブラリの動画("photos:<id>")をいま読み出せない・素材ファイルが Media フォルダに見つからないため、
/// 読み込み時に外したクリップ・オーバーレイ・ナレーション(効果音を含む)・BGM。
/// 編集画面には出さず(見つからないファイルは再生も書き出しもしない)、保存のたびに元の位置へ戻して project.json から消えないようにする
private struct UnresolvedPhotoItems {
    /// project.json に書かれていた順のクリップ ID(読み出せたものも含む)
    var clipOrder: [UUID]
    var clips: [StoredClip]
    /// project.json に書かれていた順のオーバーレイ ID(読み出せたものも含む)
    var overlayOrder: [UUID]
    var overlays: [StoredOverlay]
    /// project.json に書かれていた順のナレーション ID(読み込めたものも含む)
    var narrationOrder: [UUID] = []
    var narration: [StoredNarration] = []
    /// ファイルが見つからない BGM(ファイル名と曲名)
    var bgmFile: String? = nil
    var bgmName: String? = nil
    /// 素材ファイルが見つからずに外した項目(クリップ・オーバーレイ・ナレーションの ID と、BGM は "bgm")。
    /// 写真ライブラリから読み出せないものは含めない(そちらは開くときに別のお知らせを出す)
    var missingMedia: [String] = []

    /// 外していた項目を、保存する内容の元の位置に戻す
    func restore(into file: inout ProjectFile) {
        if !clips.isEmpty {
            file.clips = reinsertingHeldItems(clips, originalOrder: clipOrder, into: file.clips, id: { $0.id })
        }
        if !overlays.isEmpty {
            file.overlays = reinsertingHeldItems(overlays, originalOrder: overlayOrder,
                                                 into: file.overlays ?? [], id: { $0.id })
        }
        if !narration.isEmpty {
            file.narration = reinsertingHeldItems(narration, originalOrder: narrationOrder,
                                                  into: file.narration ?? [], id: { $0.id })
        }
        // BGM は、編集画面で別の曲を選んでいなければ元の曲(ファイルが見つからないもの)を書き戻す
        if let bgmFile, file.bgmFile == nil {
            file.bgmFile = bgmFile
            file.bgmName = bgmName
        }
    }
}

/// 外していた項目 held を current に戻す。元の並びで後ろにあった項目のうち、いまも残っている最初のものの前に入れ、
/// 後ろの項目がひとつも残っていなければ末尾に足す(前の項目を分割しても、分けた 2 つの間には入らない)。
/// 同じ ID の項目がすでにあれば足さない
private func reinsertingHeldItems<T>(_ held: [T], originalOrder: [UUID], into current: [T], id: (T) -> UUID) -> [T] {
    var result = current
    var present = Set(result.map { id($0) })
    var heldByID: [UUID: T] = [:]
    for item in held {
        heldByID[id(item)] = item
    }
    for (position, itemID) in originalOrder.enumerated() {
        guard let item = heldByID[itemID], !present.contains(itemID) else { continue }
        var insertAt = result.count
        for nextID in originalOrder[(position + 1)...] {
            if let index = result.firstIndex(where: { id($0) == nextID }) {
                insertAt = index
                break
            }
        }
        result.insert(item, at: insertAt)
        present.insert(itemID)
    }
    return result
}

/// project.json 全体。version 1(旧形式)も読める
private struct ProjectFile: Codable {
    /// このアプリが読み書きできる保存形式の番号。保存する項目を増やしたら、ここと下の version を 1 つ上げる
    /// (古いアプリが新しいファイルを開いて、知らない項目を落としたまま保存し直さないようにするため。open で比べる)。
    /// 3: 一部だけの BGM(bgmStart / bgmEnd)・字幕の位置ずらし(offsetX / offsetY)・追加した曲(music)
    /// 4: オーバーレイの左右反転(flipHorizontal)・名前テロップとロゴを指で動かした分(offsetX / offsetY)。
    /// 5: 字幕ごとのデザイン。使っていなければ従来の 3 または 4 で保存する。
    static let supportedVersion = 5
    var version = 5

    /// おまかせ編集の元の作品に残る字幕のデザインも保護する。
    private var needsIndividualSubtitleVersion: Bool {
        if subtitles.contains(where: { $0.individualStyle != nil }) {
            return true
        }
        return autoEditReport?.original.contains(where: {
                $0.needsIndividualSubtitleVersion
            }) ?? false
    }

    /// 保存する項目に応じて必要な版だけを付ける。
    mutating func refreshVersion() {
        if needsIndividualSubtitleVersion {
            version = 5
            return
        }
        let flipped = (overlays ?? []).contains { $0.flipHorizontal == true }
        let movedTelop = (lowerThirds ?? []).contains {
            $0.offsetX != nil || $0.offsetY != nil || $0.look != nil || $0.barColor != nil || $0.size != nil
        }
        let movedLogo = watermark?.offsetX != nil || watermark?.offsetY != nil
        let bgmBeats = (markers ?? []).contains { $0.fromBGM == true }
        // 4:3・3:4 は前のバージョンでは読めない(別の形になってしまう)
        let newAspect = canvas?.aspect == CanvasAspect.landscape4x3.rawValue
            || canvas?.aspect == CanvasAspect.portrait3x4.rawValue
        version = (flipped || movedTelop || movedLogo || bgmBeats || newAspect) ? 4 : 3
    }
    var documentary: StoredDocumentary?
    var titleCards: [StoredTitleCard]?
    var lowerThirds: [StoredLowerThird]?
    var overlays: [StoredOverlay]?
    var narration: [StoredNarration]?
    // 第3弾(省略可能)
    var textClips: [StoredTextClip]?
    var drawings: [StoredDrawing]?
    var markers: [StoredMarker]?
    var watermark: StoredWatermark?
    var cover: StoredCover?
    /// 映像エフェクト(省略可能。VideoEffectModels.swift)
    var videoEffects: [StoredVideoEffect]?
    /// 案件の約束と、最後のおまかせ編集の記録(省略可能。前の版で開くと落ちるだけで、動画には影響しないので version は上げない)
    var sponsorBrief: SponsorBrief?
    var autoEditReport: StoredAutoEditReport?
    var clips: [StoredClip]
    var subtitles: [StoredCue]
    /// version 2 以降の字幕スタイルと出力設定(nil なら下の旧形式の項目から復元する)
    var subtitleStyle: StoredSubtitleStyle?
    var canvas: StoredCanvas?
    // 旧形式(version 1)の字幕スタイル。新しいファイルには書かない
    var subtitlePosition: String?
    var subtitleColor: String?
    var subtitleSize: Double?
    var subtitleBackground: Bool?
    var subtitleMode: String?
    var bgmFile: String?
    var bgmName: String?
    var bgmVolume: Float
    var originalVolume: Float
    var bgmFadeOut: Bool
    /// BGM のフェードアウトの長さとフェードイン(後から追加したので省略可能。nil = 2 秒 / 0 秒)
    var bgmFadeOutSeconds: Double?
    var bgmFadeIn: Double?
    /// BGM の曲の開始位置(秒。後から追加したので省略可能。nil = 頭から)
    var bgmSourceStart: Double?
    /// BGM を流す範囲(タイムライン上の秒。後から追加したので省略可能。nil = 頭から / 最後まで)
    var bgmStart: Double?
    var bgmEnd: Double?
    /// BGM のうしろでずっと流す音(後から追加したので省略可能。nil = なし)
    var soundBed: String?
    var soundBedVolume: Float?
    // 旧形式(version 1)の出力設定。新しいファイルには書かない
    var aspect: String?
    var scaling: String?
    var resolution: String?
    var quality: String?
    var frameRate: Int?
    var codec: String?
    var bitrateMbps: Double?
    var audioBitrateKbps: Int?
    var fileFormat: String?
    var preserveHDR: Bool?
    var burnInSubtitles: Bool?

    init(snapshot s: ProjectSnapshot) {
        clips = s.clips.map { StoredClip($0) }
        subtitles = s.subtitles.map { StoredCue($0) }
        subtitleStyle = StoredSubtitleStyle(s.subtitleStyle)
        canvas = StoredCanvas(s.canvas)
        bgmFile = s.audio.bgmURL?.lastPathComponent
        bgmName = s.audio.bgmName
        bgmVolume = s.audio.bgmVolume
        originalVolume = s.audio.originalVolume
        bgmFadeOut = s.audio.bgmFadeOut
        bgmFadeOutSeconds = s.audio.bgmFadeOutSeconds
        bgmFadeIn = s.audio.bgmFadeIn > 0 ? s.audio.bgmFadeIn : nil
        bgmSourceStart = s.audio.bgmSourceStart > 0 ? s.audio.bgmSourceStart : nil
        bgmStart = s.audio.bgmStart > 0 ? s.audio.bgmStart : nil
        bgmEnd = s.audio.bgmEnd
        soundBed = s.audio.bed?.kind.rawValue
        soundBedVolume = s.audio.bed?.volume
        documentary = StoredDocumentary(s.documentary)
        titleCards = s.titleCards.map { StoredTitleCard($0) }
        lowerThirds = s.lowerThirds.map { item -> StoredLowerThird in
            let moved = item.offsetX != 0 || item.offsetY != 0
            return StoredLowerThird(id: item.id, kind: item.kind.rawValue, start: item.start, duration: item.duration,
                                    primary: item.primary, secondary: item.secondary,
                                    offsetX: moved ? item.offsetX : nil, offsetY: moved ? item.offsetY : nil,
                                    look: item.look == .line ? nil : item.look.rawValue,
                                    // 帯の色は、帯のある見た目のときだけ書く
                                    barColor: (item.look == .line || item.barColor == .blue) ? nil : item.barColor.rawValue,
                                    size: item.size == .standard ? nil : item.size.rawValue)
        }
        overlays = s.overlays.map { StoredOverlay($0) }
        narration = s.narration.map { StoredNarration($0) }
        textClips = s.textClips.map { StoredTextClip($0) }
        drawings = s.drawings.map { StoredDrawing($0) }
        markers = s.markers.map { StoredMarker($0) }
        watermark = StoredWatermark(s.watermark)
        cover = StoredCover(s.cover)
        videoEffects = s.videoEffects.isEmpty ? nil : s.videoEffects.map { StoredVideoEffect($0) }
        sponsorBrief = s.sponsorBrief
        autoEditReport = s.autoEditReport.map { StoredAutoEditReport($0) }
    }

    /// 旧形式(平らな項目)から字幕スタイルを復元
    private func legacySubtitleStyle() -> SubtitleStyle {
        var style = SubtitleStyle()
        style.position = subtitlePosition.flatMap { SubtitlePosition(rawValue: $0) } ?? .bottom
        style.color = subtitleColor.flatMap { SubtitleColor(rawValue: $0) } ?? .white
        if let size = subtitleSize, size > 0 { style.sizeRatio = CGFloat(size) }
        style.hasBackground = subtitleBackground ?? style.hasBackground
        style.displayMode = subtitleMode.flatMap { SubtitleDisplayMode(rawValue: $0) } ?? .original
        return style
    }

    /// 旧形式(平らな項目)から出力設定を復元
    private func legacyCanvas() -> CanvasSettings {
        let defaults = CanvasSettings()
        var c = CanvasSettings()
        c.aspect = aspect.flatMap { CanvasAspect(rawValue: $0) } ?? .original
        c.scaling = scaling.flatMap { ScalingMode(rawValue: $0) } ?? .fit
        c.resolution = resolution.flatMap { ResolutionCap(rawValue: $0) } ?? .fhd1080
        c.quality = quality.flatMap { ExportQuality(rawValue: $0) } ?? .standard
        c.frameRate = frameRate ?? defaults.frameRate
        c.codec = codec.flatMap { ExportCodec(rawValue: $0) } ?? defaults.codec
        c.bitrateMbps = bitrateMbps
        c.audioBitrateKbps = audioBitrateKbps ?? defaults.audioBitrateKbps
        c.fileFormat = fileFormat.flatMap { ExportFileFormat(rawValue: $0) } ?? defaults.fileFormat
        c.preserveHDR = preserveHDR ?? defaults.preserveHDR
        c.burnInSubtitles = burnInSubtitles ?? defaults.burnInSubtitles
        return c
    }

    func makeSnapshot() -> ProjectSnapshot {
        makeSnapshotHoldingUnresolved().snapshot
    }

    /// スナップショットと、写真ライブラリの動画をいま読み出せない・素材ファイルが見つからないために外した項目(なければ nil)
    func makeSnapshotHoldingUnresolved() -> (snapshot: ProjectSnapshot, unresolved: UnresolvedPhotoItems?) {
        // 素材ファイルが見つからずに外した項目(開いたときのお知らせに使う)
        var missingMedia: [String] = []
        var restoredClips: [Clip] = []
        var unresolvedClips: [StoredClip] = []
        for stored in clips {
            if let clip = stored.makeClip() {
                restoredClips.append(clip)
            } else if let placeholder = stored.makeClip(allowingMissingMedia: true) {
                // 素材が見つからない・写真ライブラリから読み出せないメインのクリップは、同じ長さの「映像なし」のクリップとして
                // 編集画面に残す(プレビューでは黒。保存すると元のファイル名のまま書かれる)。
                // 前は編集画面から外して保存のたびに戻していたので、途中のクリップが無いと、後ろのキャプション・テキスト・
                // オーバーレイ・音声・マーカー・BGM の範囲がその長さだけ遅れて見え、そのまま書き出されていた
                restoredClips.append(placeholder)
                if !stored.refersToPhotoLibrary {
                    missingMedia.append(stored.id.uuidString)
                }
            } else {
                unresolvedClips.append(stored)
            }
        }
        var restoredOverlays: [OverlayClip] = []
        var unresolvedOverlays: [StoredOverlay] = []
        for stored in overlays ?? [] {
            if let overlay = stored.makeOverlay() {
                restoredOverlays.append(overlay)
            } else if let placeholder = stored.makeOverlay(allowingMissingMedia: true) {
                // 素材が無くてもタイムラインに残す(映らない)。前は外して保存のたびに元の時刻のまま戻していたので、
                // 前のほうを切ったあとに素材が戻ると、違う場所に出ていた。消しても「元に戻す」で戻せなかった
                restoredOverlays.append(placeholder)
                if !PhotoMediaResolver.isReference(stored.file) { missingMedia.append(stored.id.uuidString) }
            } else if PhotoMediaResolver.isReference(stored.file) {
                if ProjectStore.keepsUnresolvedPhotoReference(stored.file) {
                    unresolvedOverlays.append(stored)
                }
            } else {
                unresolvedOverlays.append(stored)
                missingMedia.append(stored.id.uuidString)
            }
        }
        // ナレーション・効果音: 音声ファイルが見つからなければ残す(内蔵の効果音は makeNarration が作り直す)
        var restoredNarration: [NarrationClip] = []
        var unresolvedNarration: [StoredNarration] = []
        for stored in narration ?? [] {
            if let item = stored.makeNarration() {
                restoredNarration.append(item)
            } else if let placeholder = stored.makeNarration(allowingMissingMedia: true) {
                // 音声もオーバーレイと同じく、鳴らないままタイムラインに残す
                restoredNarration.append(placeholder)
                missingMedia.append(stored.id.uuidString)
            } else {
                unresolvedNarration.append(stored)
                missingMedia.append(stored.id.uuidString)
            }
        }

        var style = subtitleStyle?.value ?? legacySubtitleStyle()
        // 「＋訳」の字幕は前は字幕ごとの印(bilingual)で、表示の選択より優先して 2 行で出ていた。
        // 今は表示の選択が優先なので、印のある字幕があれば「原文」を「両方」にして同じ見た目を保ち、印は外す
        var restoredSubtitles = subtitles.map { $0.value }
        if restoredSubtitles.contains(where: { $0.bilingual }) {
            if style.displayMode == .original { style.displayMode = .both }
            for i in restoredSubtitles.indices { restoredSubtitles[i].bilingual = false }
        }

        var audio = AudioSettings()
        // BGM のファイルが見つからなければ残す(保存のたびに書き戻す。編集画面で別の曲を選べばそちらになる)
        var missingBGMFile: String? = nil
        if let f = bgmFile {
            if let url = ProjectStore.resolveMedia(f) {
                audio.bgmURL = url
                audio.bgmName = bgmName
            } else {
                missingBGMFile = f
                missingMedia.append("bgm")
            }
        }
        audio.bgmVolume = bgmVolume
        audio.originalVolume = originalVolume
        audio.bgmFadeOut = bgmFadeOut
        audio.bgmFadeOutSeconds = bgmFadeOutSeconds ?? 2
        audio.bgmFadeIn = bgmFadeIn ?? 0
        audio.bgmSourceStart = max(0, bgmSourceStart ?? 0)
        audio.bgmStart = max(0, bgmStart ?? 0)
        audio.bgmEnd = bgmEnd.map { max(audio.bgmStart + AudioSettings.bgmMinimumLength, $0) }
        audio.bed = SoundBed(storedKind: soundBed, volume: soundBedVolume)

        var unresolved: UnresolvedPhotoItems? = nil
        // 「映像なし」で残したクリップだけのときも、missingMedia を伝えるために作る(戻す項目は空)
        if !unresolvedClips.isEmpty || !unresolvedOverlays.isEmpty || !unresolvedNarration.isEmpty || missingBGMFile != nil
            || !missingMedia.isEmpty {
            unresolved = UnresolvedPhotoItems(clipOrder: clips.map { $0.id },
                                              clips: unresolvedClips,
                                              overlayOrder: (overlays ?? []).map { $0.id },
                                              overlays: unresolvedOverlays,
                                              narrationOrder: (narration ?? []).map { $0.id },
                                              narration: unresolvedNarration,
                                              bgmFile: missingBGMFile,
                                              bgmName: missingBGMFile == nil ? nil : bgmName,
                                              missingMedia: missingMedia)
        }

        let canvasSettings = canvas?.value ?? legacyCanvas()

        let snapshot = ProjectSnapshot(
            clips: restoredClips,
            subtitles: restoredSubtitles,
            subtitleStyle: style, audio: audio, canvas: canvasSettings,
            documentary: documentary?.value ?? DocumentaryStyle(),
            titleCards: (titleCards ?? []).map { $0.value },
            lowerThirds: (lowerThirds ?? []).map { stored -> LowerThird in
                var item = LowerThird(id: stored.id, kind: CaptionKind(rawValue: stored.kind) ?? .nameplate, start: stored.start,
                                      duration: stored.duration, primary: stored.primary, secondary: stored.secondary)
                if let x = stored.offsetX, let y = stored.offsetY, x.isFinite, y.isFinite {
                    item.offsetX = min(max(x, -1), 1)
                    item.offsetY = min(max(y, -1), 1)
                }
                if let raw = stored.look, let look = TelopLook(rawValue: raw) { item.look = look }
                if let raw = stored.barColor, let color = TelopBarColor(rawValue: raw) { item.barColor = color }
                if let raw = stored.size, let size = TelopSize(rawValue: raw) { item.size = size }
                return item
            },
            overlays: restoredOverlays,
            narration: restoredNarration,
            textClips: (textClips ?? []).map { $0.value },
            drawings: (drawings ?? []).map { $0.value },
            markers: (markers ?? []).map { $0.value },
            watermark: watermark?.value ?? WatermarkSettings(),
            cover: cover?.value ?? CoverSettings(),
            videoEffects: (videoEffects ?? []).compactMap { $0.value },
            sponsorBrief: sponsorBrief,
            autoEditReport: autoEditReport?.value)
        return (snapshot, unresolved)
    }

    // MARK: 素材ファイル名の列挙・書き換え(パッケージ用)

    /// 参照している素材ファイル名(重複なし、出現順)。media は mediaDirectory 直下、luts は LUTs 内。
    /// includingReport: おまかせ編集の記録(カットした場面)の素材も含める
    func referencedFileNames(includingReport: Bool = true) -> (media: [String], luts: [String]) {
        var media: [String] = []
        var luts: [String] = []
        func addMedia(_ name: String?) {
            guard let name, !name.isEmpty, !media.contains(name) else { return }
            media.append(name)
        }
        func addLUT(_ name: String?) {
            guard let name, !name.isEmpty, !luts.contains(name) else { return }
            luts.append(name)
        }
        for c in clips {
            addMedia(c.file)
            addMedia(c.reversedFile)
            addMedia(c.flowSlow?.file)
            addMedia(c.stillImageFile)
            for a in c.angles { addMedia(a.file) }
            addLUT(c.filter.lutFileName)
        }
        addMedia(bgmFile)
        for o in overlays ?? [] {
            addMedia(o.file)
            addLUT(o.filter.lutFileName)
        }
        for n in narration ?? [] { addMedia(n.file) }
        addMedia(watermark?.imageFile)
        addMedia(cover?.imageFile)
        // おまかせ編集でカットした場面の素材も残す(「カットした場面」から戻せるように)
        for before in includingReport ? (autoEditReport?.original ?? []) : [] {
            let names = before.referencedFileNames()
            names.media.forEach { addMedia($0) }
            names.luts.forEach { addLUT($0) }
        }
        return (media, luts)
    }

    /// 素材ファイル名を書き換える(mapping に無い名前はそのまま)
    mutating func rewriteFileNames(media: [String: String], luts: [String: String]) {
        func m(_ name: String) -> String { media[name] ?? name }
        func mo(_ name: String?) -> String? { name.map { media[$0] ?? $0 } }
        func lo(_ name: String?) -> String? { name.map { luts[$0] ?? $0 } }
        for i in clips.indices {
            clips[i].file = m(clips[i].file)
            clips[i].reversedFile = mo(clips[i].reversedFile)
            if let flowFile = clips[i].flowSlow?.file {
                clips[i].flowSlow?.file = mo(flowFile)
            }
            clips[i].stillImageFile = mo(clips[i].stillImageFile)
            for j in clips[i].angles.indices {
                clips[i].angles[j].file = m(clips[i].angles[j].file)
            }
            clips[i].filter.lutFileName = lo(clips[i].filter.lutFileName)
        }
        bgmFile = mo(bgmFile)
        if var list = overlays {
            for i in list.indices {
                list[i].file = m(list[i].file)
                list[i].filter.lutFileName = lo(list[i].filter.lutFileName)
            }
            overlays = list
        }
        if var list = narration {
            for i in list.indices {
                list[i].file = m(list[i].file)
            }
            narration = list
        }
        if var w = watermark {
            w.imageFile = mo(w.imageFile)
            watermark = w
        }
        if var c = cover {
            c.imageFile = mo(c.imageFile)
            cover = c
        }
        if var report = autoEditReport {
            for i in report.original.indices { report.original[i].rewriteFileNames(media: media, luts: luts) }
            // おまかせ編集が選んだ曲は、名前で見分けている(名前が変わると、自分で選んだ曲とみなして外せなくなる)
            if let data = report.additions, var added = try? JSONDecoder().decode(AutoEditReport.Additions.self, from: data),
               let song = added.song, let renamed = media[song] {
                added.song = renamed
                report.additions = (try? JSONEncoder().encode(added)) ?? data
            }
            autoEditReport = report
        }
    }
}

/// おまかせ編集の記録(AutoEditReport)の保存形式。元の作品は ProjectFile のまま入れる
private struct StoredAutoEditReport: Codable {
    var id: UUID
    var original: [ProjectFile]
    var reasons: [AutoEditReport.Reason]
    var requests: [AutoEditReport.Request]
    var notes: [String]
    var usedAI: Bool
    /// Recipe の JSON(読めない版のものは使わないだけで、記録と作品はそのまま開ける)
    var recipe: Data?
    /// 切るか迷って残した所の JSON(recipe と同じ扱い)
    var doubts: Data?
    /// 足したものの JSON(recipe と同じ扱い)
    var additions: Data?
    /// AI が残した見どころの JSON(recipe と同じ扱い)
    var moments: Data?

    init(_ report: AutoEditReport) {
        id = report.id
        original = report.original.map { snapshot in
            var stored = ProjectFile(snapshot: snapshot)
            stored.refreshVersion()
            return stored
        }
        reasons = report.reasons
        requests = report.requests
        notes = report.notes
        usedAI = report.usedAI
        recipe = report.recipe.flatMap { try? JSONEncoder().encode($0) }
        doubts = report.doubts.flatMap { $0.isEmpty ? nil : try? JSONEncoder().encode($0) }
        additions = report.additions.flatMap { try? JSONEncoder().encode($0) }
        moments = report.moments.flatMap { $0.isEmpty ? nil : try? JSONEncoder().encode($0) }
    }

    /// 元の作品のクリップがそろわないとき(画像が作れないなど)は、番号がずれるので使わない
    var value: AutoEditReport? {
        guard let file = original.first else { return nil }
        let before = file.makeSnapshot()
        guard before.clips.count == file.clips.count else { return nil }
        var decoded = recipe.flatMap {
            try? JSONDecoder().decode(AutoEditReport.Recipe.self, from: $0)
        }

        if decoded == nil && (usedAI || !requests.isEmpty) {
            // 旧版の全体編集と判断できる記録だけ、基本設定を補う。
            // 元の依頼を推測して作らない。
            var settings = AutoEditSettings()
            settings.styleIsExplicit = false
            settings.automaticLength = true

            let knownCuts: [AutoEditShotHint] = reasons.compactMap { reason in
                guard before.clips.indices.contains(reason.clip),
                reason.end > reason.start else {
                    return nil
                }

                return AutoEditShotHint(
                    clipID: before.clips[reason.clip].id,
                    start: reason.start,
                    end: reason.end
                )
            }

            decoded = AutoEditReport.Recipe(
                settings: settings,
                order: "",
                keeps: [],
                automaticCuts: AutoEditScenes.merged(knownCuts),
                initialOrder: ""
            )
        }

        var report = AutoEditReport(
            id: id,
            original: before,
            reasons: reasons,
            requests: requests,
            notes: notes,
            usedAI: usedAI,
            recipe: decoded
        )
        report.doubts = doubts.flatMap { try? JSONDecoder().decode([AutoEditReport.Doubt].self, from: $0) }
        report.additions = additions.flatMap { try? JSONDecoder().decode(AutoEditReport.Additions.self, from: $0) }
        report.moments = moments.flatMap { try? JSONDecoder().decode([AutoEditReport.Moment].self, from: $0) }
        // いちばん最初の作品。そろって読めないときは、この回の前の作品だけで続ける
        if original.count > 1, let file = original.last {
            let first = file.makeSnapshot()
            if !first.clips.isEmpty, first.clips.count == file.clips.count { report.original.append(first) }
        }
        return report
    }
}

// MARK: - 作品の印

extension ProjectStore {
    /// 作品の中身の印(中身が同じなら、保存して開き直しても同じ)。おまかせ編集のあとに、手で直したかを見分ける(HandEdits)。
    /// 数えないもの:
    ///   - 元の動画から作り直しても残すもの(曲と音量・画面の形・字幕の見た目・案件の約束・モザイクとスタンプ)
    ///   - 人が変えていなくても、アプリがあとから入れるもの(追いかけた点・手ぶれの値・逆再生となめらかスローのファイル)
    static func mark(of snapshot: ProjectSnapshot) -> Data? {
        var plain = snapshot
        plain.audio = AudioSettings()
        plain.canvas = CanvasSettings()
        plain.subtitleStyle = SubtitleStyle()
        plain.sponsorBrief = nil
        plain.autoEditReport = nil
        plain.narration.removeAll { $0.isMusic }
        plain.markers.removeAll { $0.fromBGM }
        plain.textClips.removeAll { $0.isMosaic || $0.isSticker }
        for i in plain.clips.indices {
            plain.clips[i].reframe.samples = []
            plain.clips[i].stabilization.samples = []
            plain.clips[i].reversedURL = nil
            plain.clips[i].reversedRange = nil
            let isSmooth = plain.clips[i].flowSlow.enabled
            plain.clips[i].flowSlow = FlowSlowMotion()
            plain.clips[i].flowSlow.enabled = isSmooth
        }
        for i in plain.overlays.indices { plain.overlays[i].reframe.samples = [] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(ProjectFile(snapshot: plain)) else { return nil }
        return Data([markFormat]) + Data(SHA256.hash(data: data))
    }

    /// 印の先頭に付ける、保存形式の番号。形式が変わると、手で直していなくても印が変わるので、前の形式の印とは比べない
    static var markFormat: UInt8 { UInt8(clamping: ProjectFile.supportedVersion) }
}
