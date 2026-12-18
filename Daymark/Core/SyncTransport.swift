import Foundation
import Network
import Security
import CryptoKit

struct SyncTransport {
    static let type = "_daymark-v1._tcp"
    static let chunk = 32 * 1024
    let connection: NWConnection
    let journal: Journal
    let cache: URL
    var healthEnabled = false

    static func parameters(_ secret: Data) throws -> NWParameters {
        guard secret.count == 32 else { throw JournalError.invalid }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let identity = Data("Daymark-v1".utf8)
        sec_protocol_options_add_pre_shared_key(options, secret.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData,
            identity.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.includePeerToPeer = false
        return parameters
    }

    private func send(_ bytes: Data) async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: bytes, completion: .contentProcessed { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            })
        }
    }

    private func read(_ count: Int) async throws -> Data {
        try Task.checkCancellation()
        guard count > 0, count <= 32 * 1024 * 1024 else { throw JournalError.invalid }
        return try await withCheckedThrowingContinuation { c in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count { c.resume(returning: data) }
                else { c.resume(throwing: error ?? JournalError.invalid) }
            }
        }
    }

    private func put<T: Encodable>(_ value: T) async throws {
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= 32 * 1024 * 1024 else { throw JournalError.invalid }
        try await send(withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Data($0) } + bytes)
    }

    private func get<T: Decodable>(_ type: T.Type) async throws -> T {
        let size = try await read(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        guard size <= 32 * 1024 * 1024 else { throw JournalError.invalid }
        var bytes = Data()
        while bytes.count < Int(size) {
            bytes.append(try await read(min(Self.chunk, Int(size) - bytes.count)))
        }
        return try JSONDecoder().decode(type, from: bytes)
    }

    private func upload() async throws -> (Int, SyncIndex) {
        let peer = try await get(SyncIndex.self)
        let rows = try await journal.delta(for: peer)
        try await put(rows)
        for row in rows where peer.hashes[row.event.id] == nil {
            let event = row.event
            for i in event.files.indices {
                let length = event.parts?[i].bytes ?? event.bytes
                var offset = try await get(Int.self)
                guard (0...length).contains(offset) else { throw JournalError.invalid }
                let file = try FileHandle(forReadingFrom: await journal.syncSource(event, part: i))
                defer { try? file.close() }
                try file.seek(toOffset: UInt64(offset))
                while offset < length {
                    guard let data = try file.read(upToCount: min(Self.chunk, length-offset)), !data.isEmpty
                    else { throw JournalError.missing }
                    try await send(data)
                    offset += data.count
                }
            }
        }
        return (try await get(Int.self), peer)
    }

    private func download(offer: Bool = false, source: UUID? = nil) async throws -> Int {
        var index = try await journal.syncIndex()
        index.acceptsHealthV1 = offer ? true : nil
        index.healthSource = source
        try await put(index)
        let rows = try await get([SyncEntry].self)
        let fm = FileManager.default
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let incoming = rows.filter { index.hashes[$0.event.id] == nil }
        let names = Set(incoming.flatMap { $0.event.files })
        for url in try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
            where !names.contains(url.lastPathComponent) { try fm.removeItem(at: url) }
        for row in incoming {
            let event = row.event
            for (i, name) in event.files.enumerated() {
                let length = event.parts?[i].bytes ?? event.bytes
                guard length > 0, length <= 100 * 1024 * 1024 else { throw JournalError.invalid }
                let url = cache.appendingPathComponent(name)
                if !fm.fileExists(atPath: url.path) {
                    #if os(iOS)
                    try Data().write(to: url, options: .completeFileProtection)
                    #else
                    try Data().write(to: url)
                    #endif
                }
                let file = try FileHandle(forWritingTo: url)
                defer { try? file.close() }
                var offset = Int(try file.seekToEnd())
                if offset > length { try file.truncate(atOffset: 0); offset = 0 }
                try await put(offset)
                while offset < length {
                    let data = try await read(min(Self.chunk, length-offset))
                    try file.write(contentsOf: data)
                    offset += data.count
                }
            }
        }
        // Keep partial downloads on interruption, discard completed staging even on a bad digest.
        defer { try? fm.removeItem(at: cache) }
        let conflicts = try await journal.merge(rows, from: cache)
        try await put(conflicts)
        return conflicts
    }

    func exchange(server: Bool) async throws -> Int {
        // Negotiate in the two existing index frames. Legacy peers never see extra frames.
        if server {
            let first = try await download(offer: healthEnabled)
            let (second, peer) = try await upload()
            if healthEnabled, let source = peer.healthSource {
                try await put(journal.healthCursor(source))
                while let page = try await get(HealthTransfer?.self) {
                    try Task.checkCancellation()
                    try await journal.receiveHealth(page, source: source)
                }
                try await put(true)
            }
            return max(first, second)
        }
        let (first, peer) = try await upload()
        let source = healthEnabled && peer.acceptsHealthV1 == true ? try await journal.healthSource() : nil
        let second = try await download(source: source)
        if source != nil {
            var cursor = try await get(Int64.self)
            guard cursor >= 0 else { throw JournalError.invalid }
            while let page = try await journal.healthPage(after: cursor) {
                try Task.checkCancellation()
                try await put(page)
                cursor = page.sequence
            }
            try await put(HealthTransfer?.none)
            guard try await get(Bool.self) else { throw JournalError.invalid }
        }
        return max(first, second)
    }
}

// Some networks return Bonjour results but never resolve the .local hostname.
// Only group members can read or authenticate the optional LAN address hint.
extension SyncTransport {
    private static func hintKey(_ secret: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret),
            info: Data("Daymark Bonjour endpoint v1".utf8), outputByteCount: 32)
    }

    private static func privateLAN(_ address: IPv4Address) -> Bool {
        let b = Array(address.rawValue)
        return b[0] == 10 || (b[0] == 192 && b[1] == 168) || (b[0] == 172 && (16...31).contains(b[1]))
    }

    static func advertisement(key: Data, port: NWEndpoint.Port) -> NWTXTRecord {
        var list: UnsafeMutablePointer<ifaddrs>?
        var fields = [String:String]()
        if getifaddrs(&list) == 0 {
            defer { freeifaddrs(list) }
            var it = list
            while let row = it?.pointee {
                it = row.ifa_next
                guard String(cString: row.ifa_name).hasPrefix("en"),
                      let addr = row.ifa_addr, addr.pointee.sa_family == AF_INET else { continue }
                let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                guard let address = withUnsafeBytes(of: ip, { IPv4Address(Data($0)) }),
                      privateLAN(address) else { continue }
                let data = address.rawValue + withUnsafeBytes(of: port.rawValue.bigEndian) { Data($0) }
                if let box = try? AES.GCM.seal(data, using: hintKey(key)), let bytes = box.combined {
                    fields["lan"] = bytes.base64EncodedString()
                    break
                }
            }
        }
        return NWTXTRecord(fields)
    }

    static func endpoint(_ result: NWBrowser.Result, key: Data) -> NWEndpoint {
        guard case .bonjour(let record) = result.metadata,
              let value = record.dictionary["lan"], let bytes = Data(base64Encoded: value),
              let box = try? AES.GCM.SealedBox(combined: bytes),
              let data = try? AES.GCM.open(box, using: hintKey(key)), data.count == 6,
              let address = IPv4Address(Data(data.prefix(4))), privateLAN(address),
              let port = NWEndpoint.Port(rawValue: UInt16(data[4]) << 8 | UInt16(data[5])), port.rawValue != 0
        else { return result.endpoint }
        return .hostPort(host: .ipv4(address), port: port)
    }
}
