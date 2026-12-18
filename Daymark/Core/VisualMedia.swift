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

    private static func read(_ url: URL) throws -> Data {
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
