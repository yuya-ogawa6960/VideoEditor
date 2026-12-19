import Foundation

// MARK: - 型に保存する「いつもの曲」
//
// 型を保存するとき、作品の BGM のファイルを型専用の置き場所
// (Application Support/VideoPatterns/Music)にコピーしておく。
// 素材の片づけ(cleanUpUnusedMedia)は Media フォルダだけを見るので、
// 元の作品を消しても型の曲は残る。
// 新しい作品で使うときに Media フォルダへコピーして BGM にする。

struct VideoPatternSong: Codable, Equatable {
    /// 型専用の置き場所でのファイル名
    var file: String
    /// 保存した曲名(訳す前の名前。project.audio.bgmName と同じ)
    var name: String?
    /// 曲のどこから使うか(秒)
    var start: Double
}

enum VideoPatternMusic {
    static var directory: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("VideoPatterns", isDirectory: true)
            .appendingPathComponent("Music", isDirectory: true)
    }

    /// 型専用の置き場所でのファイル名(型 1 つにつき 1 曲)
    static func storedName(patternID: UUID, ext: String) -> String {
        let clean = ext.lowercased().filter { $0.isLetter || $0.isNumber }
        return patternID.uuidString + "." + (clean.isEmpty ? "m4a" : clean)
    }

    /// Media フォルダに置くときのファイル名(同じ型の曲は同じ名前。何度使っても増えない)
    static func mediaName(_ song: VideoPatternSong) -> String {
        "style-" + song.file
    }

    /// 作品のメインの BGM を型専用の置き場所にコピーする。曲が無い・コピーできないときは nil
    static func capture(
        from snapshot: ProjectSnapshot,
        patternID: UUID,
        directory: URL = VideoPatternMusic.directory
    ) -> VideoPatternSong? {
        let fm = FileManager.default
        guard let url = snapshot.audio.bgmURL,
              fm.fileExists(atPath: url.path) else { return nil }

        let name = storedName(patternID: patternID, ext: url.pathExtension)
        let destination = directory.appendingPathComponent(name)

        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.copyItem(at: url, to: destination)
        } catch {
            return nil
        }

        let start = snapshot.audio.bgmSourceStart
        return VideoPatternSong(
            file: name,
            name: snapshot.audio.bgmName,
            start: start.isFinite ? max(0, start) : 0
        )
    }

    /// 新しい作品に型の曲を入れる。すでに曲がある作品は変えない。入れたら true
    @discardableResult
    static func apply(
        _ song: VideoPatternSong,
        to snapshot: inout ProjectSnapshot,
        directory: URL = VideoPatternMusic.directory,
        media: URL = MediaStore.mediaDirectory
    ) -> Bool {
        let fm = FileManager.default
        guard snapshot.audio.bgmURL == nil,
              !snapshot.narration.contains(where: { $0.isMusic }),
              // ファイル名だけを受け付ける(別の場所を指す名前は使わない)
              !song.file.isEmpty,
              song.file == URL(fileURLWithPath: song.file).lastPathComponent else {
            return false
        }

        let source = directory.appendingPathComponent(song.file)
        guard fm.fileExists(atPath: source.path) else { return false }

        let destination = media.appendingPathComponent(mediaName(song))
        if !fm.fileExists(atPath: destination.path) {
            do {
                try fm.copyItem(at: source, to: destination)
            } catch {
                return false
            }
        }

        snapshot.audio.bgmURL = destination
        snapshot.audio.bgmName = song.name
        snapshot.audio.bgmSourceStart = song.start.isFinite ? max(0, song.start) : 0
        // 前の曲の拍のマーカーは新しい曲に合わない
        snapshot.markers.removeAll { $0.fromBGM }
        return true
    }

    /// 作品の BGM が、この型の曲か
    static func uses(_ song: VideoPatternSong, in snapshot: ProjectSnapshot) -> Bool {
        snapshot.audio.bgmURL?.lastPathComponent == mediaName(song)
    }

    /// 今回は BGM なしと頼まれたとき、型が入れた曲だけを外す(利用者が選んだ別の曲は触らない)
    static func strip(_ song: VideoPatternSong, from snapshot: inout ProjectSnapshot) {
        guard uses(song, in: snapshot) else { return }
        snapshot.audio.bgmURL = nil
        snapshot.audio.bgmName = nil
        snapshot.audio.bgmSourceStart = 0
        snapshot.markers.removeAll { $0.fromBGM }
    }

    /// 型を消したとき、型専用の置き場所の曲も消す(作品にコピー済みの曲は残る)
    static func remove(
        _ song: VideoPatternSong,
        directory: URL = VideoPatternMusic.directory
    ) {
        guard !song.file.isEmpty,
              song.file == URL(fileURLWithPath: song.file).lastPathComponent else { return }
        try? FileManager.default.removeItem(
            at: directory.appendingPathComponent(song.file)
        )
    }
}
