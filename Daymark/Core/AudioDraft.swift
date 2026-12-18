import Foundation
import AVFoundation

struct AudioDraft: Identifiable, Codable, Equatable {
    let id: UUID
    let started: Date
    let occurredAt: Date
    var monologue: Bool? = nil
    static var base: URL { URL.applicationSupportDirectory.appendingPathComponent("RecordingDrafts") }
    var folder: URL { Self.base.appendingPathComponent(id.uuidString) }

    static func create(date: Date, monologue: Bool = false) throws -> Self {
        let item = Self(id: UUID(), started: Date(), occurredAt: date, monologue: monologue ? true : nil)
        try FileManager.default.createDirectory(at: item.folder, withIntermediateDirectories: true)
        #if os(iOS)
        var dir = item.folder
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try dir.setResourceValues(flags)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: dir.path)
        #endif
        try JSONEncoder().encode(item).write(to: item.folder.appendingPathComponent("session.json"), options: .atomic)
        return item
    }
    static func scan(in base: URL = AudioDraft.base) throws -> [Self] {
        guard FileManager.default.fileExists(atPath: base.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil).compactMap { url in
            guard let id = UUID(uuidString: url.lastPathComponent) else { return nil }
            if let data = try? Data(contentsOf: url.appendingPathComponent("session.json")),
               let item = try? JSONDecoder().decode(Self.self, from: data), item.id == id { return item }
            let date = try url.resourceValues(forKeys: [.creationDateKey]).creationDate ?? Date()
            return Self(id: id, started: date, occurredAt: date)
        }.sorted { $0.started > $1.started }
    }
    func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "m4a" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    func discard() throws { try FileManager.default.removeItem(at: folder) }
}

extension AudioDraft {
    static func hasSignal(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let channels = buffer.floatChannelData else { return true }
        for channel in 0..<Int(buffer.format.channelCount) {
            let samples = channels[channel]
            for frame in 0..<Int(buffer.frameLength) {
                if abs(samples[frame * buffer.stride]) > 0.0001 { return true }
            }
        }
        return false
    }
    func playable() throws -> [(URL,Double)] {
        try Self.playable(files())
    }
    static func playable(_ urls: [URL]) -> [(URL,Double)] {
        urls.compactMap { url in
            guard let audio = try? AVAudioPlayer(contentsOf: url), audio.duration > 0 else { return nil }
            return (url,audio.duration)
        }
    }
}


// One writer per source. Capture timestamps share a clock, but the first buffers
// can arrive at different times. Align the tracks when rendering the mix.
final class AudioLane {
    let url: URL
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private(set) var start: CMTime?

    init(folder: URL, track: RecordingTrack) {
        url = folder.appendingPathComponent(track.rawValue + ".m4a")
    }

    func append(_ buffer: CMSampleBuffer) throws {
        let pts = buffer.presentationTimeStamp
        guard pts.isNumeric, buffer.isValid, CMSampleBufferDataIsReady(buffer) else { throw JournalError.invalid }
        if writer == nil {
            let output = try AVAssetWriter(outputURL: url, fileType: .m4a)
            let channel = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000
            ], sourceFormatHint: buffer.formatDescription)
            channel.expectsMediaDataInRealTime = true
            guard output.canAdd(channel) else { throw JournalError.invalid }
            output.add(channel)
            guard output.startWriting() else { throw JournalError.missing }
            output.startSession(atSourceTime: pts)
            writer = output
            input = channel
            start = pts
        }
        guard let input, input.isReadyForMoreMediaData, input.append(buffer) else { throw JournalError.missing }
    }

    func finish() async -> Bool {
        guard let writer, writer.status == .writing else { return false }
        input?.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed && Self.hasSound(url)
    }

    static func hasSound(_ url: URL) -> Bool {
        do {
            let file = try AVAudioFile(forReading: url)
            guard let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192) else { return false }
            while file.framePosition < file.length {
                try file.read(into: pcm, frameCount: 8192)
                if pcm.frameLength == 0 { break }
                if AudioDraft.hasSignal(pcm) { return true }
            }
        } catch { return false }
        return false
    }

    static func mix(_ sources: [(URL, CMTime)], in folder: URL) async throws {
        guard let zero = sources.map({ $0.1 }).min(), sources.count == 2 else { throw JournalError.invalid }
        let composition = AVMutableComposition()
        var levels = [AVAudioMixInputParameters]()
        for (url, start) in sources {
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first,
                  let dest = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw JournalError.invalid }
            let range = try await source.load(.timeRange)
            try dest.insertTimeRange(range, of: source, at: start - zero)
            let volume = AVMutableAudioMixInputParameters(track: dest)
            volume.setVolume(0.5, at: .zero)
            levels.append(volume)
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = levels
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A)
        else { throw JournalError.missing }
        export.audioMix = mix
        let temp = folder.appendingPathComponent("render.tmp")
        defer { try? FileManager.default.removeItem(at: temp) }
        if #available(iOS 18, macOS 15, *) {
            try await export.export(to: temp, as: .m4a)
        } else {
            export.outputURL = temp
            export.outputFileType = .m4a
            await export.export()
            guard export.status == .completed else { throw JournalError.missing }
        }
        guard hasSound(temp) else { throw JournalError.missing }
        try FileManager.default.moveItem(at: temp, to: folder.appendingPathComponent(RecordingTrack.mix.rawValue + ".m4a"))
    }
}

enum Monologue {
    static let title = "自我独白 · 给未来的自己"
    static let questions = [
        "我现在是一个怎样的人？",
        "我目前最在乎什么？",
        "我最害怕失去什么？",
        "我现在相信什么？",
        "我有哪些尚未解决的困惑？",
        "我为什么希望一直活下去？",
        "我如何看待现在的世界？",
        "我希望未来的自己成为什么样的人？",
        "如果未来的我听到这段录音，我想对他说什么？",
        "我是否依然认同创建 Daymark 时的初衷？"
    ]

    static func caption(_ note: String) -> String {
        note.isEmpty ? title : title + "\n" + note
    }

    // Use the first saved caption so later edits don't remove an interview from history.
    static func matches(_ event: LifeEvent) -> Bool {
        guard event.source == .audio else { return false }
        let original = event.history?.first?.text ?? event.text
        return original == title || original.hasPrefix(title + "\n")
    }

    static func nextReminder(from anchor: Date, months: Int, calendar: Calendar = .current) -> Date? {
        // Anchor annual triggers to an evening that has already passed.
        guard [6,12].contains(months),
              let evening = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: anchor),
              let base = calendar.date(byAdding: .day, value: evening > anchor ? -1 : 0, to: evening),
              let date = calendar.date(byAdding: .month, value: months, to: base) else { return nil }
        return date
    }
}
