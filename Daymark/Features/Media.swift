import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import AVFoundation

struct AttachmentDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw JournalError.missing }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct FileInput: View {
    @Binding var bytes: Data?
    @Binding var name: String?
    @Binding var busy: Bool
    @Binding var issue: String?
    @State private var importing = false
    private let limit = 100 * 1024 * 1024
    var body: some View {
        Section {
            if let bytes {
                Label(name ?? "文件", systemImage: "doc")
                Text(ByteCountFormatter.string(fromByteCount: Int64(bytes.count), countStyle: .file))
            }
            Button("选择文件") { importing = true }
        } footer: { Text("仅导入所选内容，单件上限 100 MB。原件可能包含位置等敏感信息。") }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            busy = true
            Task {
                defer { busy = false }
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    guard let size, size <= limit else { issue = "文件超过 100 MB 或大小未知。"; return }
                    let data = try await Task.detached { try Data(contentsOf: url) }.value
                    accept(data, filename: url.lastPathComponent)
                } catch { issue = error.localizedDescription }
            }
        }
    }
    private func accept(_ data: Data, filename: String) {
        guard !data.isEmpty, data.count <= limit else {
            issue = "文件为空或超过 100 MB。"; bytes = nil; name = nil; return
        }
        bytes = data
        name = filename
        issue = nil
    }
}

struct VisualInput: View {
    @Binding var media: VisualMedia?
    @Binding var busy: Bool
    @Binding var issue: String?
    @Binding var camera: CaptureKind?
    @Binding var opened: Bool
    let openImmediately: Bool
    let saveCapture: (VisualMedia) -> Void
    @State private var selection: PhotosPickerItem?
    @State private var pending: VisualMedia?
    #if os(macOS)
    @State private var browse = false
    #endif

    var body: some View {
        Section {
            HStack(spacing: DS.gap) {
                PhotosPicker(selection: $selection, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                    tile("相册", "photo.on.rectangle")
                }
                #if os(macOS)
                Button { browse = true } label: { tile("本机", "folder") }
                #endif
                Button { Task { await open(.camera) } } label: { tile("拍照", "camera") }
                Button { Task { await open(.video) } } label: { tile("录像", "video") }
            }.buttonStyle(.borderless)
            if let media {
                if let image = media.thumbnail {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 300)
                        .clipShape(RoundedRectangle(cornerRadius: DS.radius))
                }
                HStack {
                    Label(media.kind.title, systemImage: media.kind.icon)
                    Spacer()
                    if let duration = media.duration { Text(String(format: "%.1f 秒", duration)) }
                    Text(ByteCountFormatter.string(fromByteCount: Int64(media.bytes.count), countStyle: .file))
                }.font(DS.meta).foregroundStyle(.secondary)
            }
        } footer: {
            #if os(macOS)
            Text("从照片图库或访达选择照片与视频，点保存入库。拍照和停止录像后自动保存。每项最多 100 MB，可能包含位置信息。")
            #else
            Text("相册支持照片和视频，选好后点保存。拍照或确认使用录像后自动保存。单件上限 100 MB，影像可能包含位置信息。")
            #endif
        }
        #if os(macOS)
        .fileImporter(isPresented: $browse, allowedContentTypes: [.image, .movie]) { result in
            guard case .success(let url) = result else { return }
            busy = true
            Task {
                defer { busy = false }
                do {
                    media = try await VisualMedia.fromFile(url)
                    issue = nil
                } catch { issue = error.localizedDescription }
            }
        }
        #endif
        .task(id: selection) {
            guard let selection else { return }
            busy = true
            defer { busy = false; self.selection = nil }
            do {
                guard let result = try await selection.loadTransferable(type: VisualMedia.self) else {
                    throw VisualMedia.Failure.invalid
                }
                try Task.checkCancellation()
                media = result
                issue = nil
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
        .task {
            if openImmediately && !opened { opened = true; await open(.camera) }
        }
        #if os(iOS)
        .fullScreenCover(item: $camera, onDismiss: {
            guard let result = pending else { return }
            pending = nil
            saveCapture(result)
        }) { kind in
            Camera(video: kind == .video) { result in
                switch result {
                case .captured(let value): pending = value
                case .cancelled: break
                case .failed(let reason): issue = reason
                }
                camera = nil
            }.ignoresSafeArea().interactiveDismissDisabled()
        }
        #endif
    }

    private func tile(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: DS.feedGap) {
            Image(systemName: symbol).font(.title2).frame(height: 30)
            Text(title).font(.subheadline.weight(.medium))
        }.frame(maxWidth: .infinity).padding(.vertical, DS.inset)
            .background(.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: DS.radius))
            .contentShape(Rectangle())
    }

    private func open(_ kind: CaptureKind) async {
        guard !busy, camera == nil else { return }
        #if os(iOS)
        let type = kind == .video ? UTType.movie : .image
        guard UIImagePickerController.isSourceTypeAvailable(.camera),
              UIImagePickerController.availableMediaTypes(for: .camera)?.contains(type.identifier) == true
        else { issue = "当前设备无法拍摄，请使用真机或从相册导入。"; return }
        #endif
        busy = true
        defer { busy = false }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            issue = "请在系统设置中允许相机访问。"; return
        }
        if kind == .video, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            issue = "录制有声视频需要麦克风权限，请在系统设置中开启。"; return
        }
        guard !Task.isCancelled else { return }
        issue = nil
        camera = kind
    }
}

#if os(iOS)
private struct Camera: UIViewControllerRepresentable {
    enum Outcome { case captured(VisualMedia), cancelled, failed(String) }
    let video: Bool
    let finish: (Outcome) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        if video {
            picker.mediaTypes = [UTType.movie.identifier]
            picker.cameraCaptureMode = .video
            picker.videoQuality = .typeMedium
        } else {
            picker.cameraCaptureMode = .photo
            picker.showsCameraControls = false
            context.coordinator.installControls(on: picker)
        }
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private var finish: ((Outcome) -> Void)?
        private weak var picker: UIImagePickerController?
        private var capturing = false
        private let shutter = UIButton(type: .custom)
        private let flip = UIButton(type: .system)
        private let flash = UIButton(type: .system)

        init(finish: @escaping (Outcome) -> Void) { self.finish = finish }

        func installControls(on picker: UIImagePickerController) {
            self.picker = picker
            let overlay = CameraOverlay(frame: picker.view.bounds)
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            let cancel = UIButton(type: .system)
            cancel.setImage(UIImage(systemName: "xmark"), for: .normal)
            cancel.accessibilityLabel = "取消拍摄"
            cancel.addTarget(self, action: #selector(cancelShot), for: .touchUpInside)
            flip.setImage(UIImage(systemName: "camera.rotate"), for: .normal)
            flip.accessibilityLabel = "切换镜头"
            flip.isHidden = !UIImagePickerController.isCameraDeviceAvailable(.front) ||
                            !UIImagePickerController.isCameraDeviceAvailable(.rear)
            flip.addTarget(self, action: #selector(switchLens), for: .touchUpInside)
            flash.addTarget(self, action: #selector(toggleFlash), for: .touchUpInside)
            updateFlash()
            for button in [cancel, flip, flash] {
                button.backgroundColor = UIColor.black.withAlphaComponent(0.6)
                button.tintColor = .white
                button.layer.cornerRadius = DS.control / 2
                button.translatesAutoresizingMaskIntoConstraints = false
                overlay.addSubview(button)
                NSLayoutConstraint.activate([
                    button.widthAnchor.constraint(equalToConstant: DS.control),
                    button.heightAnchor.constraint(equalToConstant: DS.control)
                ])
            }
            shutter.translatesAutoresizingMaskIntoConstraints = false
            shutter.backgroundColor = .white
            shutter.layer.cornerRadius = 36
            shutter.layer.borderWidth = 4
            shutter.layer.borderColor = UIColor.lightGray.cgColor
            shutter.accessibilityLabel = "拍照并保存到时间线"
            shutter.addTarget(self, action: #selector(shoot), for: .touchUpInside)
            overlay.addSubview(shutter)
            let hint = UILabel()
            hint.translatesAutoresizingMaskIntoConstraints = false
            hint.text = "  拍摄后自动保存  "
            hint.textColor = .white
            hint.font = .preferredFont(forTextStyle: .footnote)
            hint.backgroundColor = UIColor.black.withAlphaComponent(0.6)
            hint.layer.cornerRadius = 6
            hint.clipsToBounds = true
            overlay.addSubview(hint)
            let safe = overlay.safeAreaLayoutGuide
            NSLayoutConstraint.activate([
                shutter.widthAnchor.constraint(equalToConstant: 72),
                shutter.heightAnchor.constraint(equalToConstant: 72),
                shutter.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
                shutter.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -DS.inset),
                cancel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: DS.inset),
                cancel.centerYAnchor.constraint(equalTo: shutter.centerYAnchor),
                flip.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -DS.inset),
                flip.centerYAnchor.constraint(equalTo: shutter.centerYAnchor),
                flash.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: DS.inset),
                flash.topAnchor.constraint(equalTo: safe.topAnchor, constant: DS.inset),
                hint.centerXAnchor.constraint(equalTo: shutter.centerXAnchor),
                hint.bottomAnchor.constraint(equalTo: shutter.topAnchor, constant: -DS.gap)
            ])
            picker.cameraOverlayView = overlay
        }

        @objc private func shoot() {
            guard let picker, !capturing, finish != nil else { return }
            capturing = true
            shutter.isEnabled = false
            shutter.alpha = 0.55
            flip.isEnabled = false
            flash.isEnabled = false
            picker.takePicture()
        }

        @objc private func switchLens() {
            guard let picker, !capturing else { return }
            picker.cameraDevice = picker.cameraDevice == .rear ? .front : .rear
            updateFlash()
        }

        @objc private func toggleFlash() {
            guard let picker, !capturing else { return }
            switch picker.cameraFlashMode {
            case .auto: picker.cameraFlashMode = .off
            case .off: picker.cameraFlashMode = .on
            default: picker.cameraFlashMode = .auto
            }
            updateFlash()
        }

        private func updateFlash() {
            guard let picker else { return }
            flash.isHidden = !UIImagePickerController.isFlashAvailable(for: picker.cameraDevice)
            guard !flash.isHidden else { return }
            let mode = picker.cameraFlashMode
            flash.setImage(UIImage(systemName: mode == .auto ? "bolt.badge.a" : mode == .on ? "bolt.fill" : "bolt.slash"), for: .normal)
            flash.accessibilityLabel = mode == .auto ? "闪光灯自动" : mode == .on ? "闪光灯开启" : "闪光灯关闭"
        }

        private func complete(_ result: Outcome) {
            let callback = finish
            finish = nil
            callback?(result)
        }

        @objc private func cancelShot() { complete(.cancelled) }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { cancelShot() }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard finish != nil else { return }
            if let url = info[.mediaURL] as? URL {
                guard !capturing else { return }
                capturing = true
                picker.view.isUserInteractionEnabled = false
                Task {
                    do { complete(.captured(try await VisualMedia.movie(url))) }
                    catch { complete(.failed(error.localizedDescription)) }
                }
            } else if capturing, let data = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95) {
                do { complete(.captured(try VisualMedia.image(data, camera: true))) }
                catch { complete(.failed(error.localizedDescription)) }
            } else { complete(.failed("未能读取拍摄结果，请重拍。")) }
        }
    }
}

// Keep taps and pinch gestures on the preview available to the system camera.
private final class CameraOverlay: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let target = super.hitTest(point, with: event)
        return target === self ? nil : target
    }
}
#endif
