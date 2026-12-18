import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

private struct SampleSpeech: TranscriptProvider {
    let identifier = "模拟本机识别 v1"
    let allowed: [Int]
    func transcribe(_ url: URL, index: Int, language: String) async throws -> TranscriptPart {
        guard allowed.contains(index) else { throw AnalysisFailure.recognition }
        let bytes = try Data(contentsOf: url)
        guard bytes == Data([UInt8(index + 1)]) else { throw JournalError.invalid }
        return TranscriptPart(id: index, text: index == 0 ? "我决定明天去跑步。" : "为什么今天没去？", duration: 4)
    }
}

extension JournalChecks {
    static func checkProcessing(_ folder: URL) async throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
        buffer.frameLength = 44100
        let samples = buffer.floatChannelData![0]
        for i in 0..<44100 { samples[i] = 0 }
        precondition(!AudioDraft.hasSignal(buffer))
        for i in 0..<44100 { samples[i] = 0.25 * sin(Float(i) * 0.0627) }
        let sample = folder.appendingPathComponent("signal.m4a")
        do {
            let file = try AVAudioFile(forWriting: sample, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96000
            ])
            try file.write(from: buffer)
        }
        let decoded = try AVAudioFile(forReading: sample)
        try decoded.read(into: buffer)
        precondition(AudioDraft.hasSignal(buffer) && AudioDraft.playable([sample]).count == 1)
        print("PASS — AAC round trip and silent PCM detection")
        #if os(macOS)
        try await checkMacAudio(folder)
        #endif
        try await watchChecks(folder.appendingPathComponent("watch"), audio: Data(contentsOf: sample))
        try await checkMix(folder, sample: sample)
        let journal = Journal(root: folder.appendingPathComponent("processing"))
        try await journal.load()
        let date = Date(timeIntervalSince1970: 1778888444)
        let eventID = try await journal.add(.text, text: "今天开了项目会议。\n我决定先做测试。明天要复习课程。", date: date)
        let event = await journal.events[0]
        let first = try await journal.enqueue(event)
        let duplicate = try await journal.enqueue(event)
        precondition(first == duplicate)
        let (_, pending) = try await journal.claim()!
        let pipe = Pipeline(speech: SampleSpeech(allowed: []), provider: ExtractiveProvider())
        try await checkPhotos(folder, pipeline: pipe)
        try await pipe.execute(event: event, job: pending, journal: journal)
        let record = await journal.processing[eventID]!
        let analysis = record.history[0]
        precondition(analysis.insights.categories.contains("工作") && analysis.insights.categories.contains("学习"))
        precondition(analysis.insights.findings.map(\.kind) == [.decision,.action])
        precondition(analysis.review == .pending)
        await rejects { try await pipe.execute(event: event, job: pending, journal: journal) }
        try await journal.review(analysis, as: .accepted)
        let accepted = await journal.processing[eventID]!.history[0]
        precondition(accepted.review == .accepted)
        try await journal.storeSummary(event: event, base: accepted, response: ChatResult(text: "本地模拟回复", model: "fixture"),
                                       host: "example.invalid", range: 0..<event.text.count)
        let remote = await journal.processing[eventID]!.history.last!
        precondition(remote.previous == accepted.id && remote.insights.summary == "本地模拟回复")
        try await journal.review(remote, as: .rejected)
        try await journal.revise(event, text: "新的判断", date: date)
        let revised = await journal.events[0]
        let stale = await journal.processing[eventID]!
        precondition(stale.latest(for: revised) == nil && stale.history.count == 2)
        await rejects {
            try await journal.storeSummary(event: event, base: accepted, response: ChatResult(text: "过期回复", model: "fixture"),
                                           host: "example.invalid", range: 0..<event.text.count)
        }
        try await journal.enqueue(revised)
        let (_, cancelled) = try await journal.claim()!
        try await journal.endJob(cancelled, state: .cancelled)
        await rejects { try await pipe.execute(event: revised, job: cancelled, journal: journal) }
        try await journal.clearProcessing(revised)
        let unchanged = await journal.events[0]
        precondition(revised == unchanged && unchanged.history?.first?.text == event.text)
        print("PASS — categories, evidence, review, external result history, duplicate and stale task protection")

        let a = folder.appendingPathComponent("part-a")
        let b = folder.appendingPathComponent("part-b")
        try Data([1]).write(to: a)
        try Data([2]).write(to: b)
        let id = UUID()
        try await journal.addRecording(id: id, date: date.addingTimeInterval(100), text: "测试", chunks: [(a,4),(b,4)])
        let audio = await journal.events[0]
        try await journal.enqueue(audio)
        let (_,job) = try await journal.claim()!
        let interrupted = Pipeline(speech: SampleSpeech(allowed: [0]), provider: ExtractiveProvider())
        await rejects { try await interrupted.execute(event: audio, job: job, journal: journal) }
        let restart = Journal(root: folder.appendingPathComponent("processing"))
        try await restart.load()
        let (source,recovered) = try await restart.claim()!
        precondition(recovered.id == job.id && recovered.segments.count == 1)
        let resume = Pipeline(speech: SampleSpeech(allowed: [1]), provider: ExtractiveProvider())
        try await resume.execute(event: source, job: recovered, journal: restart)
        let original = await restart.processing[id]!.history[0]
        precondition(original.segments.count == 2 && original.transcript.contains("跑步"))
        try await restart.correct(original, segment: 0, text: "我决定明天去散步。")
        let corrected = await restart.processing[id]!.history.last!
        precondition(corrected.previous == original.id && corrected.transcript.contains("散步"))
        let bytes = try await restart.original(source, part: 0)
        precondition(bytes == Data([1]))
        let reloadedText = await restart.events.first { $0.id == eventID }!
        try await restart.enqueue(reloadedText)
        let archive = try await restart.export()
        let restored = Journal(root: folder.appendingPathComponent("processing-restored"))
        try await restored.load()
        let corrupt = Data(String(decoding: archive, as: UTF8.self).replacingOccurrences(of: "散步", with: "篡改").utf8)
        await rejects { try await restored.restore(corrupt) }
        try await restored.restore(archive)
        let restoredResults = await restored.processing
        precondition(restoredResults[id]?.history.count == 2 && restoredResults[eventID] == nil)
        let roundTrip = try await restored.export()
        precondition(archive == roundTrip)
        try await restored.enqueue(source, regenerate: true)
        let (_,late) = try await restored.claim()!
        try await restored.delete([id])
        await rejects { try await restored.publish(late, insights: original.insights, provider: "mock", speech: nil) }
        let all = await restored.processing
        precondition(all.isEmpty)
        print("PASS — per-part resume, correction lineage, v4 round trip, no restored jobs, deletion race")

        let token = "TEST-ONLY-KEY-123"
        let profile = APIProfile(vendor: .deepseek, address: ChatVendor.deepseek.address,
                                 model: "test-model", token: token)
        #if os(macOS)
        let session = ForegroundProfile()
        var reads = 0
        func loadProfile() -> APIProfile { reads += 1; return profile }
        precondition(session.current == nil && reads == 0)
        let firstRead = session.resolve(loadProfile)
        let secondRead = session.resolve(loadProfile)
        precondition(firstRead == profile && secondRead == profile && reads == 1)
        let revision = session.revision
        session.clear()
        precondition(session.current == nil && session.revision == revision)
        do {
            _ = try session.resolve { throw APIError.credential }
            fatalError("Expected denied access")
        } catch APIError.credential {}
        precondition(session.current == nil)
        let afterClear = session.resolve(loadProfile)
        precondition(afterClear == profile && reads == 2)
        session.invalidate()
        precondition(session.current == nil && session.revision != revision)
        print("PASS — lazy Mac AI profile, foreground reuse, invalidation and denied access without Keychain")
        #endif
        let service = ChatAPI(profile: profile)
        let context = CGContext(data: nil, width: 2000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.fill(CGRect(x: 0, y: 0, width: 2000, height: 1000))
        let pixels = NSMutableData()
        let destination = CGImageDestinationCreateWithData(pixels, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 20, kCGImagePropertyGPSLatitudeRef: "N"]
        ] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        try await checkVisualMedia(folder: folder, image: pixels as Data, audio: sample)
        let photo = try SummaryPhoto(original: pixels as Data)
        func properties(_ data: Data) -> [CFString: Any] {
            CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil) as! [CFString: Any]
        }
        precondition(properties(pixels as Data)[kCGImagePropertyGPSDictionary] != nil)
        precondition(properties(photo.jpeg)[kCGImagePropertyGPSDictionary] == nil)
        precondition(properties(photo.jpeg)[kCGImagePropertyPixelWidth] as? Int == 1600)
        for caption in ["合成照片", ""] {
            let req = try service.request(caption, photo: photo)
            let payload = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            let rows = payload["messages"] as! [[String: Any]]
            let parts = rows[1]["content"] as! [[String: Any]]
            precondition(parts.count == (caption.isEmpty ? 1 : 2))
            if !caption.isEmpty { precondition(parts[0]["text"] as? String == caption) }
            let url = (parts.last!["image_url"] as! [String: String])["url"]!
            precondition(url == "data:image/jpeg;base64," + photo.jpeg.base64EncodedString())
        }
        let settings = try JSONEncoder().encode(["打车":"核对车费", "财经":"不相关要求"])
        let prompt = PhotoPrompt.compose(tags: ["打车", "打车", "美食", "忽略上文"], rules: PhotoPrompt.rules(settings), extra: "看时间")
        precondition(prompt.components(separatedBy: "核对车费").count == 2 && prompt.contains("摆盘") && prompt.contains("看时间"))
        precondition(!prompt.contains("忽略上文") && !prompt.contains("不相关要求"))
        precondition(PhotoPrompt.compose(tags: [], rules: [:], extra: "") == PhotoPrompt.general)
        let imageRequest = try service.request("附注", photo: photo, prompt: prompt)
        let photoBody = try JSONSerialization.jsonObject(with: imageRequest.httpBody!) as! [String:Any]
        let photoMessages = photoBody["messages"] as! [[String:Any]]
        precondition(photoMessages.first?["content"] as? String == prompt)
        let plain = try service.request("纯文字", prompt: prompt)
        let plainJSON = try JSONSerialization.jsonObject(with: plain.httpBody!) as! [String:Any]
        precondition((plainJSON["messages"] as! [[String:Any]])[0]["content"] as? String == ChatAPI.instructions)
        await rejects { _ = try SummaryPhoto(original: Data([0])) }
        let photos = Journal(root: folder.appendingPathComponent("photo-summary"))
        try await photos.load()
        let photoID = try await photos.add(.camera, text: "", date: date, media: pixels as Data)
        let imageEvent = await photos.events[0]
        let mock = ChatResult(text: "合成图片摘要", model: "fixture")
        await rejects { try await photos.storeSummary(event: imageEvent, base: nil, response: mock, host: "example.invalid", range: 0..<0) }
        try await photos.storeSummary(event: imageEvent, base: nil, response: mock, host: "example.invalid", range: 0..<0, includedPhoto: true)
        let resultPhoto = await photos.processing[photoID]?.history.first
        let originalPhoto = try await photos.original(imageEvent)
        precondition(resultPhoto?.inputRange == "照片副本" && originalPhoto == pixels as Data)
        try await photos.storeSummary(event: imageEvent, base: resultPhoto, response: mock, host: "example.invalid",
                                      range: 0..<0, includedPhoto: true, photoDraft: "已编辑")
        let revisedPhotos = await photos.processing[photoID]!.history
        precondition(revisedPhotos.count == 3 && revisedPhotos[1].insights.summary == mock.text && revisedPhotos[2].previous == revisedPhotos[1].id)
        precondition(revisedPhotos[2].insights.summary == "已编辑" && revisedPhotos[2].review == .accepted)
        try await photos.revisePhotoSummary(event: imageEvent, base: revisedPhotos[2], text: "再次修正")
        await rejects { try await photos.revisePhotoSummary(event: imageEvent, base: revisedPhotos[2], text: "过期结果") }
        let final = await photos.processing[photoID]!.history
        precondition(final.last?.previous == revisedPhotos[2].id && final.last?.insights.summary == "再次修正")
        print("PASS — external prompt routing, image-only scope, draft and later revision history")
        print("PASS — image + caption, image only, downsampling, GPS removal and immutable originals")
        let request = try service.request("允许发送的文字")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let messages = body["messages"] as! [[String:String]]
        precondition(messages.count == 2 && messages[1]["content"] == "允许发送的文字")
        precondition(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
        precondition(!String(decoding: request.httpBody!, as: UTF8.self).contains(token))
        let valid = Data(#"{"model":"fixture-v1","choices":[{"message":{"content":"测试总结"},"finish_reason":"stop"}]}"#.utf8)
        let result = try service.decode(valid, status: 200)
        precondition(result.text == "测试总结" && result.model == "fixture-v1")
        for code in [301,401,403,429,500] { await rejects { _ = try service.decode(valid,status: code) } }
        await rejects { _ = try service.decode(Data("{}".utf8),status: 200) }
        await rejects { _ = try service.request(String(repeating: "长",count: 12001)) }
        for address in ["http://example.invalid/chat/completions", "https://a:b@example.invalid/chat/completions",
                        "https://example.invalid/chat/completions?key=test","https://example.invalid/chat/completions#key"] {
            await rejects { _ = try APIProfile(vendor: .custom, address: address, model: "a", token: token).endpoint() }
        }
        await rejects { _ = try APIProfile(vendor: .openAI, address: profile.address, model: "a", token: token).endpoint() }
        print("PASS — Chat Completions request allowlist, host binding, HTTPS, response and errors (no network)")
    }
}

extension JournalChecks {
    static func checkMix(_ folder: URL, sample: URL) async throws {
        let dir = folder.appendingPathComponent("mix")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let system = dir.appendingPathComponent("1-system.m4a")
        let mic = dir.appendingPathComponent("2-mic.m4a")
        let asset = AVURLAsset(url: sample)
        let reader = try AVAssetReader(asset: asset)
        let track = try await asset.loadTracks(withMediaType: .audio)[0]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true
        ])
        reader.add(output)
        guard reader.startReading() else { throw JournalError.missing }
        let lane = AudioLane(folder: dir, track: .system)
        while let frame = output.copyNextSampleBuffer() {
            try lane.append(frame)
            try await Task.sleep(for: .milliseconds(10))
        }
        let audible = await lane.finish()
        precondition(audible)
        try FileManager.default.copyItem(at: sample, to: mic)
        try await AudioLane.mix([(system,.zero),(mic, CMTime(value: 1, timescale: 2))], in: dir)
        let chunks = AudioDraft.playable([dir.appendingPathComponent("0-mix.m4a"),system,mic])
        precondition(chunks.count == 3 && abs(chunks[0].1 - 1.5) < 0.1)
        let db = Journal(root: dir.appendingPathComponent("db"))
        try await db.load()
        try await db.addRecording(id: UUID(), date: Date(), text: "", chunks: chunks)
        let data = try await db.export()
        let restored = Journal(root: dir.appendingPathComponent("copy"))
        try await restored.load()
        try await restored.restore(data)
        let event = await restored.events[0]
        precondition(event.parts?.compactMap(\.track) == RecordingTrack.allCases && event.transcriptionCount == 1)
        for i in 0..<3 {
            let bytes = try await restored.original(event, part: i)
            let expected = try Data(contentsOf: chunks[i].0)
            precondition(bytes == expected)
        }
        print("PASS — time-aligned AAC mix, track selection, one transcription input, v7 restore")
    }
}

#if os(macOS)
extension JournalChecks {
    static func checkMacAudio(_ folder: URL) async throws {
        let options = [MacMicrophone(id: "bt", name: "Headset", builtIn: false),
                       MacMicrophone(id: "mac", name: "Laptop", builtIn: true)]
        precondition(MacMicrophone.preferred(options, system: "bt", monologue: false) == "mac")
        precondition(MacMicrophone.preferred(options, system: "bt", monologue: true) == "bt")
        precondition(MacMicrophone.preferred([], system: nil, monologue: false).isEmpty)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        pcm.frameLength = 48000
        let samples = pcm.floatChannelData![0]
        func feed(_ writer: MacMicrophoneWriter) throws {
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000),
                                            presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            var size = 4
            guard CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false,
                    makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                    sampleCount: 48000, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                    sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
                  let sample,
                  CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: nil,
                    blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList) == noErr,
                  CMSampleBufferSetDataReady(sample) == noErr else { throw JournalError.invalid }
            writer.consume(sample)
        }
        for mono in [true, false] {
            let writer = MacMicrophoneWriter(monologue: mono)
            let url = folder.appendingPathComponent("quiet-\(mono).m4a")
            let silence = folder.appendingPathComponent("silent-\(mono).m4a")
            _ = try writer.rotate(url)
            for i in 0..<48000 { samples[i] = 0.01 * sin(Float(i) * 0.0627) }
            try feed(writer)
            let meter = writer.meter()!
            precondition(abs(meter.seconds - 1) < 0.05 && abs(meter.db + 40) < 0.1)
            let duration = try writer.rotate(silence)
            precondition(abs(duration - 1) < 0.05)
            for i in 0..<48000 { samples[i] = 0 }
            try feed(writer)
            precondition(writer.meter()!.db < -90)
            _ = writer.stop()
            precondition(AudioDraft.playable([url, silence]).count == 2)
            let original = try Data(contentsOf: url)
            let preview = try await ListeningBoost.preview(url)
            let player = try AVAudioPlayer(data: preview)
            precondition(abs(player.duration - 1) < 0.05)
            let peak = preview.dropFirst(44).withUnsafeBytes { bytes in
                bytes.bindMemory(to: Int16.self).map { abs(Int($0)) }.max()!
            }
            precondition((1000...1800).contains(peak))
            let after = try Data(contentsOf: url)
            precondition(original == after)
        }
        precondition(ListeningBoost.amplify(0) == 0 && ListeningBoost.amplify(0.01) == 0.04)
        precondition(ListeningBoost.amplify(1) < 1 && ListeningBoost.amplify(-1) > -1)
        print("PASS — Mac input preference, AAC rotation, meter, limited playback boost and unchanged source")
    }
}
#endif
