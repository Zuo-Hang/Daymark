import Foundation
import CryptoKit
import CommonCrypto
import Security

enum BackupCipher {
    private struct Envelope: Codable {
        let format: String
        let salt: Data
        let combined: Data
    }
    private static let format = "Daymark-PBKDF2-SHA256-600000-AES256GCM-v1"
    enum Failure: LocalizedError {
        case invalid, short
        var errorDescription: String? {
            switch self {
            case .invalid: "密码错误、备份已损坏或格式不受支持。资料库未改变。"
            case .short: "请设置至少 12 个字符的备份密码。"
            }
        }
    }
    private static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        guard salt.count == 16, !password.isEmpty else { throw Failure.invalid }
        var bytes = [UInt8](repeating: 0, count: 32)
        defer { bytes.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) } }
        let pass = password.precomposedStringWithCanonicalMapping.utf8CString
        let result = pass.withUnsafeBufferPointer { ptr in
            salt.withUnsafeBytes { raw in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), ptr.baseAddress, pass.count - 1,
                    raw.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &bytes, 32)
            }
        }
        guard result == kCCSuccess else { throw Failure.invalid }
        return SymmetricKey(data: bytes)
    }
    static func seal(_ data: Data, password: String) throws -> Data {
        guard password.count >= 12 else { throw Failure.short }
        var salt = Data(count: 16)
        guard salt.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess
        else { throw Failure.invalid }
        let box = try AES.GCM.seal(data, using: key(password, salt: salt), authenticating: Data(format.utf8))
        guard let combined = box.combined else { throw Failure.invalid }
        return try JSONEncoder().encode(Envelope(format: format, salt: salt, combined: combined))
    }
    static func open(_ data: Data, password: String) throws -> Data {
        do {
            let envelope = try JSONDecoder().decode(Envelope.self, from: data)
            guard envelope.format == format else { throw Failure.invalid }
            return try AES.GCM.open(.init(combined: envelope.combined), using: key(password, salt: envelope.salt),
                                    authenticating: Data(format.utf8))
        } catch { throw Failure.invalid }
    }
}
