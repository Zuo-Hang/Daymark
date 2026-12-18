import SwiftUI
@preconcurrency import AVFoundation

struct Camera: View {
    enum Outcome { case captured(VisualMedia), cancelled, failed(String) }
    let video: Bool
    let finish: (Outcome) -> Void
    @StateObject private var device = MacCamera()
    @Environment(Privacy.self) private var privacy

    var body: some View {
        VStack(spacing: DS.gap) {
            ZStack {
                Color.black
                CameraPreview(session: device.session)
                if !device.ready { ProgressView().colorScheme(.dark) }
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.radius))
            HStack {
                Button("取消") { finish(.cancelled) }.disabled(device.recording || device.busy)
                Spacer()
                if let start = device.start {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red)
                    Text(start, style: .timer).monospacedDigit()
                }
                Button(device.recording ? "停止并保存" : video ? "开始录像" : "拍照并保存") {
                    device.capture(video: video)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!device.ready || device.busy)
            }
        }
        .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { device.configure(video: video, finish: finish) }
        .onDisappear { device.shutdown() }
        .modifier(PrivacyCover(privacy: privacy))
        .onChange(of: privacy.locked) { _, locked in
            if locked {
                if device.recording { device.capture(video: true) }
                else if !device.busy { finish(.cancelled) }
            }
        }
    }
}

private struct CameraPreview: NSViewRepresentable {
    final class Preview: NSView {
        let preview = AVCaptureVideoPreviewLayer()
        override func layout() { super.layout(); preview.frame = bounds }
    }
    let session: AVCaptureSession
    func makeNSView(context: Context) -> Preview {
        let view = Preview()
        view.wantsLayer = true
        view.preview.session = session
        view.preview.videoGravity = .resizeAspect
        view.layer?.addSublayer(view.preview)
        return view
    }
    func updateNSView(_ view: Preview, context: Context) {}
}

@MainActor
private final class MacCamera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "Daymark.camera")
    private let photo = AVCapturePhotoOutput()
    private let movie = AVCaptureMovieFileOutput()
    private var callback: ((Camera.Outcome) -> Void)?
    @Published var ready = false
    @Published var busy = false
    @Published var start: Date?
    var recording: Bool { start != nil }

    func configure(video: Bool, finish: @escaping (Camera.Outcome) -> Void) {
        callback = finish
        do {
            let devices: [AVMediaType] = video ? [.video, .audio] : [.video]
            for type in devices {
                guard let device = AVCaptureDevice.default(for: type) else {
                    complete(.failed(type == .video ? "没有可用摄像头。" : "没有可用麦克风。"))
                    return
                }
                let input = try AVCaptureDeviceInput(device: device)
                guard session.canAddInput(input) else { throw JournalError.invalid }
                session.addInput(input)
            }
            let output: AVCaptureOutput = video ? movie : photo
            guard session.canAddOutput(output) else { throw JournalError.invalid }
            session.addOutput(output)
            let capture = session
            queue.async {
                capture.startRunning()
                Task { @MainActor in
                    if capture.isRunning { self.ready = true }
                    else { self.complete(.failed("无法启动摄像头，请检查权限和设备。")) }
                }
            }
        } catch { complete(.failed(error.localizedDescription)) }
    }

    func capture(video: Bool) {
        if recording {
            busy = true
            movie.stopRecording()
        } else if video {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            movie.maxRecordedFileSize = Int64(VisualMedia.limit - 1024 * 1024)
            start = Date()
            movie.startRecording(to: url, recordingDelegate: self)
        } else {
            busy = true
            photo.capturePhoto(with: AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg]), delegate: self)
        }
    }

    func shutdown() {
        callback = nil
        let capture = session
        queue.async { capture.stopRunning() }
    }

    private func complete(_ result: Camera.Outcome) {
        let finish = callback
        shutdown()
        finish?(result)
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        Task { @MainActor in
            guard let data, error == nil else { complete(.failed("拍照失败，请重试。")); return }
            do { complete(.captured(try VisualMedia.image(data, camera: true))) }
            catch { complete(.failed(error.localizedDescription)) }
        }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
                                from connections: [AVCaptureConnection], error: Error?) {
        Task { @MainActor in
            start = nil
            busy = true
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                if let error, (error as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool != true { throw error }
                complete(.captured(try await VisualMedia.movie(url)))
            } catch { complete(.failed(error.localizedDescription)) }
        }
    }
}
