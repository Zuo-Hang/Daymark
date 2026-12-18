import AVFoundation

extension JournalChecks {
    static func checkVisualMedia(folder: URL, image: Data, audio: URL) async throws {
        let imported = try VisualMedia.image(image, camera: false)
        let shot = try VisualMedia.image(image, camera: true)
        precondition(imported.kind == .photo && shot.kind == .camera && imported.bytes == image)
        await rejects { _ = try VisualMedia.image(Data([0]), camera: false) }
        await rejects { _ = try await VisualMedia.movie(audio) }

        let url = folder.appendingPathComponent("clip.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 120
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 160, kCVPixelBufferHeightKey as String: 120
        ])
        writer.add(input)
        guard writer.startWriting() else { throw JournalError.missing }
        writer.startSession(atSourceTime: .zero)
        var frame: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &frame) == kCVReturnSuccess, let frame else {
            throw JournalError.missing
        }
        CVPixelBufferLockBaseAddress(frame, [])
        memset(CVPixelBufferGetBaseAddress(frame)!, 128, CVPixelBufferGetDataSize(frame))
        CVPixelBufferUnlockBaseAddress(frame, [])
        guard adaptor.append(frame, withPresentationTime: .zero) else { throw JournalError.invalid }
        writer.endSession(atSourceTime: CMTime(seconds: 1, preferredTimescale: 600))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw JournalError.missing }
        let clip = try await VisualMedia.movie(url)
        let original = try Data(contentsOf: url)
        precondition(clip.kind == .video && clip.thumbnail != nil && clip.bytes == original)
        let journal = Journal(root: folder.appendingPathComponent("visual"))
        try await journal.load()
        for media in [imported, shot, clip] {
            let id = try await journal.add(media.kind, text: "", date: Date(), media: media.bytes,
                                           name: media.name, queuePhoto: true)
            let event = await journal.events.first { $0.id == id }!
            let job = await journal.processing[id]?.job
            let bytes = try await journal.original(event)
            precondition(event.source == media.kind && bytes == media.bytes && (job != nil) == event.isPhoto)
        }
        print("PASS — album photo, camera photo, playable movie, invalid and audio-only input, photo jobs")
    }
}
