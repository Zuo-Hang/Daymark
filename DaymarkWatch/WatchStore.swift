import AVFoundation
import WatchConnectivity
import WatchKit
import SwiftUI

@MainActor final class WatchStore: NSObject, ObservableObject, WCSessionDelegate, AVAudioRecorderDelegate {
    @Published var status = ""
    @Published var pending = 0
    @Published var recording: Date?
    @Published var starting = false
    @Published var offered = ""
    @Published var bound = UserDefaults.standard.string(forKey: "receiver") ?? ""
    @Published var damaged = 0
    private var recorder: AVAudioRecorder?
    private var monitoring: Task<Void,Never>?
    private let folder = URL.applicationSupportDirectory.appendingPathComponent("WatchCaptures")
    private let session = WCSession.default
    private let audio = AVAudioSession.sharedInstance()
    private var queue: WristQueue { get throws { try WristQueue(folder) } }
    private struct Draft: Codable {
        let id: UUID
        let date: Date
        let zone: String
    }

    func handleConnectivity() async {
        session.delegate = self
        if session.activationState != .activated { session.activate() }
        for _ in 0..<40 {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(100))
            if session.activationState == .activated && !session.hasContentPending { return }
        }
    }

    func disconnect() {
        bound = ""
        UserDefaults.standard.removeObject(forKey: "receiver")
        for transfer in session.outstandingFileTransfers { transfer.cancel() }
        status = "已暂停，已发送的内容无法撤回"
    }

    func resume() {
        session.delegate = self
        recover()
        if session.activationState == .activated { connect() }
        else { session.activate() }
    }

    private func connect() {
        offered = session.receivedApplicationContext["receiver"] as? String ?? ""
        sync()
    }

    func authorize() {
        guard !offered.isEmpty else { return }
        bound = offered
        UserDefaults.standard.set(bound, forKey: "receiver")
        sync()
    }

    func sync() {
        do {
            let files = try queue.pending()
            pending = files.count
            guard !bound.isEmpty, offered == bound, session.activationState == .activated else { return }
            let busy = Set(session.outstandingFileTransfers.compactMap { $0.file.metadata?["hash"] as? String })
            var invalid = false
            for url in files {
                let hash = url.deletingPathExtension().pathExtension
                guard !busy.contains(hash) else { continue }
                guard (try? WristPacket.read(url, hash: hash)) != nil else {
                    invalid = true
                    continue
                }
                session.transferFile(url, metadata: ["receiver":bound, "hash":hash])
            }
            if invalid { status = "部分记录校验失败，已保留原件" }
        } catch { status = "队列读取异常，已保留原件" }
    }

    func mark() {
        do {
            try queue.save(WristPacket())
            status = "已标记当下 · 存于手表"
            WKInterfaceDevice.current().play(.success)
            sync()
        } catch { status = "标记未保存，请检查空间" }
    }

    func start() async {
        guard recorder == nil, !starting else { return }
        starting = true
        defer { starting = false }
        guard await AVAudioApplication.requestRecordPermission() else {
            status = "请在设置中允许麦克风访问"
            return
        }
        do {
            try audio.setCategory(.record, mode: .default)
            try audio.setActive(true)
            let draft = Draft(id: UUID(), date: Date(), zone: TimeZone.current.identifier)
            let base = try queue.root.appendingPathComponent(draft.id.uuidString)
            let mic = try AVAudioRecorder(url: base.appendingPathExtension("m4a"), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48000])
            mic.delegate = self
            let info = base.appendingPathExtension("draft")
            try JSONEncoder().encode(draft).write(to: info, options: .atomic)
            guard mic.record(forDuration: 300) else {
                try? FileManager.default.removeItem(at: info)
                throw CocoaError(.fileWriteUnknown)
            }
            recorder = mic
            recording = draft.date
            status = ""
            WKInterfaceDevice.current().play(.start)
            monitoring = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    if self?.recorder?.isRecording != true { self?.stop(); return }
                }
            }
        } catch {
            try? audio.setActive(false)
            status = "录音未启动，请检查麦克风和空间"
        }
    }

    func stop() {
        guard let mic = recorder else { return }
        monitoring?.cancel()
        recorder = nil
        recording = nil
        mic.stop()
        try? audio.setActive(false)
        recover()
        sync()
    }

    private func recover() {
        let fm = FileManager.default
        do {
            let paths = try fm.contentsOfDirectory(at: queue.root, includingPropertiesForKeys: nil)
            damaged = 0
            for info in paths where info.pathExtension == "draft" {
                let url = info.deletingPathExtension().appendingPathExtension("m4a")
                guard recorder?.url != url else { continue }
                do {
                    let draft = try JSONDecoder().decode(Draft.self, from: Data(contentsOf: info))
                    let file = try AVAudioFile(forReading: url)
                    let seconds = Double(file.length) / file.processingFormat.sampleRate
                    guard seconds > 0, seconds < 310 else { throw CocoaError(.fileReadCorruptFile) }
                    let packet = WristPacket(id: draft.id, date: draft.date, zone: draft.zone,
                                             audio: try Data(contentsOf: url), duration: seconds)
                    try queue.save(packet)
                    try fm.removeItem(at: info)
                    try? fm.removeItem(at: url)
                    status = "录音已存于手表"
                    WKInterfaceDevice.current().play(.success)
                } catch { damaged += 1 }
            }
            pending = try queue.pending().count
        } catch { status = "无法读取本地记录，请重试" }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in if self.recorder === recorder { stop() } }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            if state == .activated { connect() } else { status = "连接未就绪，记录保存在本机" }
        }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String:Any]) {
        Task { @MainActor in connect() }
    }
    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        if error != nil { Task { @MainActor in status = "传输未完成，请重试" } }
    }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String:Any]) {
        guard let raw = info["receipt"] as? String, let id = UUID(uuidString: raw),
              let hash = info["hash"] as? String, let receiver = info["receiver"] as? String else { return }
        let deleted = info["deleted"] as? Bool == true
        Task { @MainActor in
            guard bound == receiver else { return }
            do {
                try queue.acknowledge(id, hash: hash)
                pending = try queue.pending().count
                status = deleted ? "手机已删除该记录" : "iPhone 已保存"
            } catch { status = "回执校验失败，已保留记录" }
        }
    }
}
