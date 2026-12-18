import Foundation
import Network
import CryptoKit
@main struct Probe {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = Journal(root: dir.appendingPathComponent("a"))
        let b = Journal(root: dir.appendingPathComponent("b"))
        try await a.load()
        try await b.load()
        try await a.add(.text, text: "Synthetic", date: Date())
        let key = SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) }
        let listener = try NWListener(using: SyncTransport.parameters(key))
        let name = UUID().uuidString
        let service = "_dmtest-v1._tcp"

        listener.newConnectionHandler = { link in
            link.stateUpdateHandler = { print("server", $0) }
            link.start(queue:.global())
            Task {
                defer { link.cancel() }
                do { _ = try await SyncTransport(connection:link,journal:b,cache:dir.appendingPathComponent("ib")).exchange(server:true) } catch { print("server err",error) }
            }
        }
        listener.start(queue:.global())
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for:.milliseconds(50)) }
        guard let port = listener.port, port.rawValue > 0 else { throw JournalError.invalid }
        listener.service = .init(name: name, type: service, txtRecord: SyncTransport.advertisement(key: key, port: port))
        let browser = NWBrowser(for:.bonjourWithTXTRecord(type:service,domain:"local."),using:.tcp)
        browser.start(queue:.global())
        defer { listener.cancel(); browser.cancel() }
        for _ in 0..<80 {
            try await Task.sleep(for:.milliseconds(150))
            for item in browser.browseResults {
                guard case .service(let n,_,_,_) = item.endpoint, n == name else { continue }
                let opts = try SyncTransport.parameters(key)
                opts.preferNoProxies = true
                let c = NWConnection(to: SyncTransport.endpoint(item, key: key), using: opts)
                c.stateUpdateHandler = { print("client",$0) }
                c.start(queue:.global())
                DispatchQueue.global().asyncAfter(deadline:.now()+7) { c.cancel() }
                defer { c.cancel() }
                do { _ = try await SyncTransport(connection:c,journal:a,cache:dir.appendingPathComponent("ia")).exchange(server:false) } catch { print("client err",error); exit(1) }
                guard await b.events.count == 1 else { exit(2) }
                print("Bonjour / TLS / bidirectional protocol passed")
                return
            }
        }
        print("No Bonjour result"); exit(1)
    }
}
