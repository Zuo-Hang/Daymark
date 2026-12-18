#if os(iOS)
import Foundation
import WatchConnectivity

final class WatchInbox: NSObject, WCSessionDelegate, @unchecked Sendable {
    @MainActor private weak var library: Library?
    @MainActor private var draining = false
    @MainActor private var again = false
    private let destination: String
    private let folder = URL.applicationSupportDirectory.appendingPathComponent("WatchInbox")

    override init() {
        let key = "watch.receiver.v1"
        destination = UserDefaults.standard.string(forKey: key) ?? UUID().uuidString
        UserDefaults.standard.set(destination, forKey: key)
        super.init()
    }

    @MainActor func setActive(_ library: Library?) {
        self.library = library
        guard library != nil, WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        if session.activationState == .activated { advertise(session) }
        else { session.activate() }
    }

    private func advertise(_ session: WCSession) {
        if session.isPaired && session.isWatchAppInstalled {
            try? session.updateApplicationContext(["receiver": destination])
        }
        Task { @MainActor in await drain() }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        if state == .activated { advertise(session) }
    }
    func sessionWatchStateDidChange(_ session: WCSession) { advertise(session) }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // WC removes the incoming URL when this callback returns.
        guard file.metadata?["receiver"] as? String == destination,
              let hash = file.metadata?["hash"] as? String else { return }
        do {
            let item = try WristPacket.read(file.fileURL, hash: hash)
            let inbox = try WristQueue(folder)
            try inbox.store(Data(contentsOf: file.fileURL), id: item.id)
            Task { @MainActor in await drain() }
        } catch {
            Task { @MainActor in library?.service.notice = "手表记录接收失败，请在手表上重试。" }
        }
    }

    @MainActor private func drain() async {
        guard library != nil, WCSession.default.activationState == .activated else { return }
        if draining { again = true; return }
        draining = true
        defer { draining = false }
        repeat {
            again = false
            do {
                let inbox = try WristQueue(folder)
                for url in try inbox.pending() {
                    guard let library, WCSession.default.activationState == .activated else { return }
                    do {
                        let hash = url.deletingPathExtension().pathExtension
                        let item = try WristPacket.read(url, hash: hash)
                        let added = try await library.journal.importWrist(item)
                        if added {
                            await library.refresh()
                            if item.audio != nil, let event = library.events.first(where: { $0.id == item.id }) {
                                await library.service.submit(event, automaticRequest: true)
                            }
                        }
                        let present = await library.journal.events.contains { $0.id == item.id }
                        WCSession.default.transferUserInfo(["receipt":item.id.uuidString, "hash":hash,
                                                            "receiver":destination, "deleted": !present])
                        try FileManager.default.removeItem(at: url)
                    } catch {
                        library.service.notice = "手表记录尚未入库，已保留待重试。"
                    }
                }
            } catch { library?.service.notice = "手表收件箱暂不可读，请解锁后重试。" }
        } while again
    }
}
#endif
