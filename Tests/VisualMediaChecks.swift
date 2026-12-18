import AVFoundation
import UniformTypeIdentifiers

extension JournalChecks {
    static func checkVisualMedia(folder: URL, image: Data, audio: URL) async throws {
        let imported = try VisualMedia.image(image, camera: false)
        #if os(macOS)
        for bounds in [CGSize(width: 364, height: 456), CGSize(width: 900, height: 600)] {
            for imageSize in [CGSize(width: 1600, height: 900), CGSize(width: 220, height: 1600),
                              CGSize(width: 1600, height: 1600), CGSize(width: 80, height: 60)] {
                let fitted = PhotoLayout.fit(imageSize, in: bounds)
                precondition(fitted.width <= bounds.width + 0.01 && fitted.height <= bounds.height + 0.01)
                precondition(fitted.width <= imageSize.width && fitted.height <= imageSize.height)
                precondition(abs(fitted.width / fitted.height - imageSize.width / imageSize.height) < 0.001)
            }
        }
        precondition(PhotoLayout.fit(CGSize(width: 100, height: 200), in: .zero) == .zero)
        print("PASS — Mac detail photo fits wide and narrow panes without cropping or enlarging small images")
        func loadDrop(_ provider: NSItemProvider) async throws -> VisualMedia {
            try await withCheckedThrowingContinuation { continuation in
                DroppedPhoto.load(provider) { continuation.resume(with: $0) }
            }
        }
        let file = folder.appendingPathComponent("dragged photo.jpg")
        try image.write(to: file)
        let finder = NSItemProvider(object: file as NSURL)
        finder.registerDataRepresentation(forTypeIdentifier: UTType.jpeg.identifier, visibility: .all) { complete in
            complete(Data([0]), nil)
            return nil
        }
        let fromFinder = try await loadDrop(finder)
        let clipboard = NSItemProvider()
        clipboard.registerDataRepresentation(forTypeIdentifier: UTType.jpeg.identifier, visibility: .all) { complete in
            complete(image, nil)
            return nil
        }
        let fromData = try await loadDrop(clipboard)
        precondition(fromFinder.kind == .photo && fromFinder.bytes == image && fromData.bytes == image)
        await rejects { _ = try await loadDrop(NSItemProvider(object: audio as NSURL)) }
        await rejects { _ = try await loadDrop(NSItemProvider(object: URL(string: "https://example.invalid/photo.jpg")! as NSURL)) }
        let dropJournal = Journal(root: folder.appendingPathComponent("photo-drop"))
        try await dropJournal.load()
        let date = Date(timeIntervalSince1970: 1700000000)
        try await dropJournal.add(.photo, text: "", date: date, media: fromFinder.bytes, queuePhoto: false)
        let dropped = await dropJournal.events
        let jobs = await dropJournal.processing
        let stored = try await dropJournal.original(dropped[0])
        precondition(dropped.count == 1 && dropped[0].occurredAt == date && stored == image && jobs.isEmpty)
        print("PASS — Mac photo drop, file priority, inline JPEG, original bytes, manual analysis and invalid inputs")
        #endif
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
