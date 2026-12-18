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

#if os(macOS)
import CoreAudio

struct MacMicrophone: Identifiable, Equatable {
    let id: String
    let name: String
    let builtIn: Bool

    static func available() -> [Self] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
            .devices.filter(\.isConnected).map {
                Self(id: $0.uniqueID, name: $0.localizedName,
                     builtIn: UInt32(bitPattern: $0.transportType) == kAudioDeviceTransportTypeBuiltIn)
            }
    }

    static func preferred(_ devices: [Self], system: String?, monologue: Bool) -> String {
        if !monologue, let local = devices.first(where: \.builtIn) { return local.id }
        return devices.first(where: { $0.id == system })?.id ?? devices.first?.id ?? ""
    }
}

// All file operations run on the sample queue. Rotation leaves the microphone connected.
final class MacMicrophoneWriter: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private static let control = DispatchQueue(label: "Daymark.microphone.session")
    private let samples = DispatchQueue(label: "Daymark.microphone.samples")
    private var file: AVAudioFile?
    private var failed = false
    private var peak: Float = 0
    private var lastFrame = ProcessInfo.processInfo.systemUptime
    private let monologue: Bool

    init(monologue: Bool) { self.monologue = monologue }

    func start(id: String, url: URL) throws {
        guard let mic = AVCaptureDevice(uniqueID: id), mic.isConnected, mic.hasMediaType(.audio)
        else { throw JournalError.missing }
        let input = try AVCaptureDeviceInput(device: mic)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        guard session.canAddInput(input) else { throw JournalError.invalid }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw JournalError.invalid }
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: samples)
        _ = try rotate(url)
        Self.control.async { [weak self] in
            guard let self, self.samples.sync(execute: { self.file != nil }) else { return }
            self.session.startRunning()
        }
    }

    func rotate(_ url: URL) throws -> Double {
        try samples.sync {
            let next = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: monologue ? 128000 : 192000
            ])
            let duration = Double(file?.framePosition ?? 0) / 48000
            file?.close()
            file = next
            return duration
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        consume(sampleBuffer)
    }

    func consume(_ sampleBuffer: CMSampleBuffer) {
        guard let file, !failed else { return }
        guard let description = sampleBuffer.formatDescription,
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              stream.mSampleRate == 48000, stream.mChannelsPerFrame == 1,
              stream.mFormatID == kAudioFormatLinearPCM, stream.mBitsPerChannel == 32,
              stream.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { failed = true; return }
        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)
        else { failed = true; return }
        pcm.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                into: pcm.mutableAudioBufferList) == noErr else { failed = true; return }
        guard let data = pcm.floatChannelData else { failed = true; return }
        do {
            try file.write(from: pcm)
            for i in 0..<Int(pcm.frameLength) { peak = max(peak, abs(data[0][i])) }
            lastFrame = ProcessInfo.processInfo.systemUptime
        } catch { failed = true }
    }

    func meter() -> (seconds: Double, db: Double)? {
        samples.sync {
            guard let file, !failed, ProcessInfo.processInfo.systemUptime - lastFrame < 5 else { return nil }
            defer { peak = 0 }
            return (Double(file.framePosition) / 48000, 20 * log10(max(Double(peak), 0.000001)))
        }
    }

    func stop() -> Double {
        let duration = samples.sync {
            let frames = file?.framePosition ?? 0
            file?.close()
            file = nil
            return Double(frames) / 48000
        }
        Self.control.async { [session] in if session.isRunning { session.stopRunning() } }
        return duration
    }
}
#endif

#if os(macOS)
// Produce a bounded, transient PCM preview. No derivative is written to the library.
enum ListeningBoost {
    static func amplify(_ sample: Float) -> Float {
        let x = sample * 4
        guard abs(x) > 0.75 else { return x }
        let magnitude = 1 - 0.25 / (1 + 4 * (abs(x) - 0.75))
        return x < 0 ? -magnitude : magnitude
    }

    static func preview(_ url: URL) async throws -> Data {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        let limit = 64 * 1024 * 1024
        guard (1...2).contains(channels), (8000...96000).contains(format.sampleRate),
              file.length > 0, file.length <= limit / (2 * channels),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192),
              let samples = pcm.floatChannelData else { throw JournalError.invalid }
        var wave = Data(count: 44)
        wave.reserveCapacity(44 + Int(file.length) * channels * 2)
        var block = [Int16](repeating: 0, count: 8192 * channels)
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: pcm, frameCount: 8192)
            guard pcm.frameLength > 0 else { throw JournalError.invalid }
            for i in 0..<Int(pcm.frameLength) {
                for ch in 0..<channels {
                    let value = samples[ch][i]
                    guard value.isFinite else { throw JournalError.invalid }
                    block[i * channels + ch] = Int16(amplify(value) * 32767).littleEndian
                }
            }
            block.withUnsafeBytes { wave.append(contentsOf: $0.prefix(Int(pcm.frameLength) * channels * 2)) }
        }
        // RIFF/WAVE PCM16, interleaved.
        var header = Data("RIFF".utf8)
        func put<T: FixedWidthInteger>(_ n: T) {
            withUnsafeBytes(of: n.littleEndian) { header.append(contentsOf: $0) }
        }
        put(UInt32(wave.count - 8))
        header.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(channels))
        put(UInt32(format.sampleRate)); put(UInt32(format.sampleRate) * UInt32(channels * 2))
        put(UInt16(channels * 2)); put(UInt16(16))
        header.append(contentsOf: "data".utf8)
        put(UInt32(wave.count - 44))
        wave.replaceSubrange(0..<44, with: header)
        return wave
    }
}
#endif
