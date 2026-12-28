import Foundation
import AVFoundation
import SoundAnalysis

// 「音をきれいに」とファイルの間。中身の計算は SoundCleanCore

/// 残したい音と、強さ
struct SoundCleanup: Hashable {
    enum Kind: String, CaseIterable, Identifiable {
        case voice, music, scene
        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .voice: return String(localized: "声")
            case .music: return String(localized: "歌・演奏")
            case .scene: return String(localized: "まわりの音")
            }
        }
    }

    var kind: Kind
    /// 雑音を消す強さ(0...1)
    var noise: Double = 0.5
    /// 音をととのえる強さ(0...1。まわりの音には使わない)
    var finish: Double = 0.5
    /// ひびき(0...1。歌・演奏だけ)
    var space: Double = 0

    init(_ kind: Kind, noise: Double = 0.5, finish: Double = 0.5, space: Double = 0) {
        self.kind = kind
        self.noise = noise
        self.finish = kind == .scene ? 0 : finish
        self.space = kind == .music ? space : 0
    }

    /// 種類だけを変える(強さはそのまま)
    func changed(to kind: Kind) -> SoundCleanup {
        SoundCleanup(kind, noise: noise, finish: self.kind == .scene ? 0.5 : finish, space: space)
    }

    var isIdentity: Bool { noise <= 0 && finish <= 0 && space <= 0 }

    /// SoundCleanCore に頼む内容。声の雑音は AI の音声分離が消すので、ここではととのえるだけ
    var plan: SoundCleanPlan {
        switch kind {
        case .voice: return SoundCleanPlan(tone: .voice, finish: finish)
        case .music: return SoundCleanPlan(noise: 18 * noise, hum: min(1, 2 * noise), tone: .music, finish: finish)
        case .scene: return SoundCleanPlan(noise: 14 * noise, hum: min(1, 2 * noise), wind: noise)
        }
    }

    /// 音声分離した音の割合。50% で、まわりの音がおよそ 12 デシベル下がる
    var voiceShare: Double { 1 - pow(1 - min(max(noise, 0), 1), 2) }
}

enum SoundCleaner {
    /// input の音を直して output(.caf なら劣化なし、.m4a なら AAC)に書く。長さと時刻は変わらない
    @discardableResult
    static func process(input: URL, output: URL, plan: SoundCleanPlan) throws -> SoundCleanCore.Findings {
        let source = try FileSoundSource(url: input)
        let core = try SoundCleanCore(source: source, plan: plan)
        try core.study()
        let sink = try FileSoundSink(url: output, format: source.format)
        defer { sink.close() }
        try core.process { data, count in try sink.write(data, count) }
        return core.findings
    }

    /// AAC の細かさ。音楽でも劣化が分からない大きさ(低いサンプリングの音では、AAC が受け付けるいちばん大きい値)
    static func bitRate(for format: AVAudioFormat) -> Int {
        let wanted = 128_000 * Int(max(format.channelCount, 1))
        var description = AudioStreamBasicDescription(mSampleRate: format.sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
                                                      mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
                                                      mChannelsPerFrame: format.channelCount, mBitsPerChannel: 0, mReserved: 0)
        guard let aac = AVAudioFormat(streamDescription: &description), let converter = AVAudioConverter(from: format, to: aac),
              let rates = converter.applicableEncodeBitRates?.map(\.intValue), let least = rates.min() else { return wanted }
        return rates.filter { $0 <= wanted }.max() ?? least
    }
}

private final class FileSoundSource: SoundSource {
    let format: AVAudioFormat
    private let url: URL
    private var file: AVAudioFile
    private let buffer: AVAudioPCMBuffer

    var rate: Double { format.sampleRate }
    var channels: Int { Int(format.channelCount) }
    var length: Int { Int(file.length) }

    init(url: URL) throws {
        self.url = url
        file = try AVAudioFile(forReading: url)
        format = file.processingFormat
        guard file.length > 0, format.channelCount > 0 else { throw AudioEffectsRendererError.noAudioTrack }
        guard format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else { throw SoundCleanError.unsupported }
        guard let made = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768) else {
            throw AudioEffectsRendererError.cannotCreateBuffer
        }
        buffer = made
    }

    /// 開き直す(AAC の途中から頭へ戻ると、1 回目と同じ音にならないことがある)
    func rewind() throws { file = try AVAudioFile(forReading: url) }

    func read(_ out: [UnsafeMutablePointer<Float>], count: Int) throws -> Int {
        let left = file.length - file.framePosition
        let want = min(AVAudioFramePosition(min(count, Int(buffer.frameCapacity))), left)
        guard want > 0 else { return 0 }
        try file.read(into: buffer, frameCount: AVAudioFrameCount(want))
        guard let data = buffer.floatChannelData else { return 0 }
        let got = Int(buffer.frameLength)
        for c in 0..<channels { out[c].update(from: data[c], count: got) }
        return got
    }
}

private final class FileSoundSink {
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer

    init(url: URL, format: AVAudioFormat) throws {
        try? FileManager.default.removeItem(at: url)
        let channels = Int(format.channelCount)
        var settings: [String: Any] = [AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: channels]
        if url.pathExtension.lowercased() == "m4a" {
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = SoundCleaner.bitRate(for: format)
        } else {
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 32
            settings[AVLinearPCMIsFloatKey] = true
            settings[AVLinearPCMIsBigEndianKey] = false
            settings[AVLinearPCMIsNonInterleaved] = false
        }
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let made = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768) else {
            throw AudioEffectsRendererError.cannotCreateBuffer
        }
        buffer = made
    }

    /// 書き終えたら、すぐ閉じる(閉じるまで、終わりの部分はファイルに入っていない)
    func close() { file.close() }

    func write(_ data: [UnsafeMutablePointer<Float>], _ count: Int) throws {
        guard let out = buffer.floatChannelData else { throw AudioEffectsRendererError.cannotCreateBuffer }
        var done = 0
        while done < count {
            let n = min(Int(buffer.frameCapacity), count - done)
            for c in 0..<data.count { out[c].update(from: data[c] + done, count: n) }
            buffer.frameLength = AVAudioFrameCount(n)
            try file.write(from: buffer)
            done += n
        }
    }
}

// MARK: - おまかせ(どの音を残すか)

/// 音を聞き分けて、残す音を選ぶ。端末の中だけで調べる
enum SoundKindFinder {
    /// 1 か所の聞き分け(それぞれ 0...1)
    struct Hearing: Equatable {
        var speech = 0.0
        var music = 0.0
        var scene = 0.0
    }

    private static let musicWords = [
        "music", "singing", "choir", "yodel", "rapping", "humming", "guitar", "banjo", "sitar", "mandolin", "zither", "ukulele",
        "piano", "keyboard", "organ", "synthesizer", "harpsichord", "percussion", "drum", "timpani", "tabla", "cymbal", "hi_hat",
        "tambourine", "gong", "marimba", "xylophone", "glockenspiel", "vibraphone", "steelpan", "orchestra", "brass", "french_horn",
        "trumpet", "trombone", "bowed_string", "violin", "cello", "double_bass", "wind_instrument", "flute", "saxophone",
        "clarinet", "oboe", "bassoon", "harp", "harmonica", "accordion", "bagpipes", "didgeridoo", "theremin", "plucked_string"
    ]

    /// 分類の名前を、声・音楽・そのほかに分ける。無音は数えない
    static func add(_ identifier: String, _ confidence: Double, to hearing: inout Hearing) {
        let id = identifier.lowercased()
        if id == "silence" { return }
        if musicWords.contains(where: { id.contains($0) }) {
            hearing.music = max(hearing.music, confidence)
        } else if id.contains("speech") || id.contains("conversation") || id.contains("narration") || id.contains("whispering") {
            hearing.speech = max(hearing.speech, confidence)
        } else {
            hearing.scene = max(hearing.scene, confidence)
        }
    }

    /// 何か所かで聞いた結果から選ぶ。音楽の中の声(歌)は音楽。はっきりしなければ、いちばん控えめな「まわりの音」。
    /// 拍手・雷・鳴き声などがはっきり聞こえて、音楽かどうかがあやしいときも「まわりの音」(演奏の音づくりをかけない)
    static func choose(_ places: [Hearing]) -> SoundCleanup.Kind {
        let heard = places.filter { $0 != Hearing() }
        let music = heard.filter {
            $0.music >= 0.5 && $0.music >= $0.speech - 0.1 && ($0.music >= 0.7 || $0.music >= $0.scene - 0.2)
        }.count
        let speech = heard.filter { $0.speech >= 0.5 && $0.speech - 0.1 > $0.music }.count
        if music > 0, music * 2 >= heard.count { return .music }
        return speech > 0 && speech * 2 >= heard.count ? .voice : .scene
    }

    /// 使っている所(元の素材の秒)に、均等に置いた、聞く所の真ん中
    static func places(_ ranges: [(start: Double, end: Double)]) -> [Double] {
        let used = ranges.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        let total = used.reduce(0) { $0 + $1.end - $1.start }
        guard total > 0 else { return [] }
        let count = total < 4 ? 1 : total < 10 ? 2 : 5
        return (0..<count).map { i in
            var left = total * (Double(i) + 0.5) / Double(count)
            for range in used {
                if left <= range.end - range.start { return range.start + left }
                left -= range.end - range.start
            }
            return used[used.count - 1].end
        }
    }

    private final class Listener: NSObject, SNResultsObserving {
        var hearing = Hearing()

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            for c in result.classifications where c.confidence > 0.1 { SoundKindFinder.add(c.identifier, c.confidence, to: &hearing) }
        }
    }

    /// 使っている所を、3 秒ずつ、多くて 5 か所聞く
    static func find(url: URL, ranges: [(start: Double, end: Double)]) async -> SoundCleanup.Kind {
        let rate = 16_000.0
        var heard: [Hearing] = []
        for middle in places(ranges) {
            if Task.isCancelled { break }
            guard let samples = try? await AudioAnalysisPCMReader.readMono(url: url, sampleRate: rate, start: max(0, middle - 1.5), end: middle + 1.5),
                  samples.count > Int(rate / 2),
                  let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
                  let request = try? SNClassifySoundRequest(classifierIdentifier: .version1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
                  let data = buffer.floatChannelData?[0] else { continue }
            // 初めの設定(3 秒ずつ)だと、それより短い音は何も返ってこない
            request.windowDuration = CMTime(seconds: 1, preferredTimescale: 600)
            for i in samples.indices { data[i] = samples[i] }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            let listener = Listener(), analyzer = SNAudioStreamAnalyzer(format: format)
            guard (try? analyzer.add(request, withObserver: listener)) != nil else { continue }
            analyzer.analyze(buffer, atAudioFramePosition: 0)
            analyzer.completeAnalysis()
            heard.append(listener.hearing)
        }
        return choose(heard)
    }

    private static let lock = NSLock()
    private static var known: [URL: SoundCleanup.Kind] = [:]

    static func kind(of url: URL) -> SoundCleanup.Kind? { lock.withLock { known[url] } }
    static func remember(_ kind: SoundCleanup.Kind, _ url: URL) { lock.withLock { known[url] = kind } }

    /// 作品で使っている音を聞いて、素材ごとに覚える(同じ素材は同じ種類にする。分けると、処理も音も別々になる)
    static func learn(_ clips: [Clip]) async {
        var used: [URL: [(start: Double, end: Double)]] = [:]
        for clip in clips where clip.hasAudio && !clip.isStill && kind(of: clip.url) == nil {
            used[clip.url, default: []].append((clip.startTime, clip.endTime))
        }
        for (url, ranges) in used {
            let kind = await find(url: url, ranges: ranges)
            if Task.isCancelled { return }
            remember(kind, url)
        }
    }
}

extension Array where Element == Clip {
    /// 音のある動画を、全部きれいにする。kind が nil なら聞き分けた種類(先に SoundKindFinder.learn)。
    /// stronger: もうかけてあれば、もう少し強く
    mutating func cleanSounds(_ kind: SoundCleanup.Kind?, noise: Double = 0.5, stronger: Bool = false) {
        for i in indices where self[i].hasAudio && !self[i].isStill {
            let now = self[i].audio.effects.shownCleanup
            if let kind, let now, now.kind != kind {
                self[i].audio.effects.clean(now.changed(to: kind))
            } else if var now {
                if stronger { now.noise = Swift.min(1, now.noise + 0.25) }
                self[i].audio.effects.clean(now)
            } else {
                self[i].audio.effects.clean(SoundCleanup(kind ?? SoundKindFinder.kind(of: self[i].url) ?? .scene, noise: noise))
            }
        }
    }
}

// MARK: - 計算の列

/// 音の計算だけを動かす列。長い計算が、ほかの処理(プレビューの準備・保存など)の席をふさいで、アプリが固まらないように
final class SoundQueue: TaskExecutor {
    /// パネルで待っている人のもの / 裏で作っておくもの
    static let panel = SoundQueue(width: 1), others = SoundQueue(width: 2)
    private let queue = OperationQueue()

    private init(width: Int) {
        queue.maxConcurrentOperationCount = width
        queue.qualityOfService = .userInitiated
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let next = UnownedJob(job)
        queue.addOperation { next.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}
