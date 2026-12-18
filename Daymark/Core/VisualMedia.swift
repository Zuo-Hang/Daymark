import AVFoundation
import CoreTransferable
import ImageIO
import UniformTypeIdentifiers

struct VisualMedia: Transferable {
    let kind: CaptureKind
    let bytes: Data
    let name: String?
    let thumbnail: CGImage?
    let duration: Double?
    static let limit = 100 * 1024 * 1024

    enum Failure: LocalizedError {
        case size, invalid
        var errorDescription: String? {
            switch self {
            case .size: "影像为空或超过 100 MB，请选择较小的文件。"
            case .invalid: "无法读取照片或视频，请重新选择。"
            }
        }
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            try image(read(file.file), camera: false)
        }
        FileRepresentation(importedContentType: .movie) { file in
            try await movie(file.file)
        }
    }

    #if os(macOS)
    static func fromFile(_ url: URL) async throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        if try url.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .movie) == true {
            return try await movie(url)
        }
        return try image(read(url), camera: false)
    }
    #endif

    fileprivate static func read(_ url: URL) throws -> Data {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...limit).contains(size) else { throw Failure.size }
        let data = try Data(contentsOf: url)
        guard data.count == size else { throw Failure.invalid }
        return data
    }

    static func image(_ bytes: Data, camera: Bool) throws -> Self {
        guard (1...limit).contains(bytes.count) else { throw Failure.size }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1200
              ] as CFDictionary) else { throw Failure.invalid }
        return Self(kind: camera ? .camera : .photo, bytes: bytes, name: camera ? "Daymark.jpg" : nil,
                    thumbnail: preview, duration: nil)
    }

    static func movie(_ url: URL) async throws -> Self {
        let bytes = try read(url)
        let asset = AVURLAsset(url: url)
        guard try await asset.load(.isPlayable), try await !asset.loadTracks(withMediaType: .video).isEmpty
        else { throw Failure.invalid }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw Failure.invalid }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        let preview = try? await generator.image(at: .zero).image
        let ext = UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true ? url.pathExtension : "mov"
        return Self(kind: .video, bytes: bytes, name: "Daymark." + ext, thumbnail: preview, duration: duration)
    }
}

#if os(macOS)
// A drag may offer both a file URL and a rendered image. Prefer the file so
// metadata and original encoding survive, and consume only one representation.
enum DroppedPhoto {
    typealias Completion = (Result<VisualMedia, Error>) -> Void

    // Start requesting the representation during onDrop, while the drag is valid.
    static func load(_ provider: NSItemProvider, completion: @escaping Completion) {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else {
            loadImage(provider, completion: completion)
            return
        }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
            guard let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL,
                  url.host == nil || url.host == "" || url.host == "localhost" else {
                loadImage(provider, completion: completion)
                return
            }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                else { throw VisualMedia.Failure.invalid }
                completion(.success(try decode(VisualMedia.read(url))))
            } catch let failure as VisualMedia.Failure {
                completion(.failure(failure))
            } catch {
                // Photo libraries can advertise a URL outside our sandbox.
                loadImage(provider, completion: completion)
            }
        }
    }

    private static func loadImage(_ provider: NSItemProvider, completion: @escaping Completion) {
        guard let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) }) else {
            completion(.failure(VisualMedia.Failure.invalid))
            return
        }
        // The provider can delete this URL as soon as the callback returns.
        provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
            completion(Result {
                guard let url else { throw error ?? VisualMedia.Failure.invalid }
                return try decode(VisualMedia.read(url))
            })
        }
    }

    private static func decode(_ data: Data) throws -> VisualMedia {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source),
              UTType(identifier as String)?.conforms(to: .image) == true else {
            throw VisualMedia.Failure.invalid
        }
        return try VisualMedia.image(data, camera: false)
    }
}
#endif

#if os(macOS)
enum PhotoLayout {
    static func fit(_ image: CGSize, in bounds: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / image.width, bounds.height / image.height, 1)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }
}
#endif
