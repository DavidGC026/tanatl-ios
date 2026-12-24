import CommonCrypto
import CryptoKit
import Foundation

/// A copy of the vault for another device. Only the password protects it. Android reads and writes the same file.
enum VaultBackup {
    static let fileExtension = "tanatlvault"
    static let minPassword = 12
    static let limit = 8 * 1024 * 1024
    private static let rounds: UInt32 = 600_000
    private static let magic = Data("TANATLV1".utf8)

    static func key(_ password: String, _ salt: Data) throws -> SymmetricKey {
        let secret = Array(password.utf8)
        var out = [UInt8](repeating: 0, count: 32)
        defer { out.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        let status = secret.withUnsafeBytes { bytes in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), bytes.bindMemory(to: CChar.self).baseAddress, secret.count,
                                 Array(salt), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &out, out.count)
        }
        guard status == kCCSuccess else { throw Problem("No se pudo preparar la contraseña del respaldo.") }
        return SymmetricKey(data: out)
    }

    static func seal(_ content: VaultContent, password: String) throws -> Data {
        guard password.utf16.count >= minPassword else { throw Problem("Usa al menos \(minPassword) caracteres.") }
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        return try lock(try VaultCodec.encode(content), mark: magic, salt: salt, key: try key(password, salt))
    }

    /// Mark, salt, nonce and the encrypted data. The header is authenticated too.
    static func lock(_ plain: Data, mark: Data, salt: Data, key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(plain, using: key, authenticating: mark + salt)
        return mark + salt + Data(box.nonce) + box.ciphertext + box.tag
    }

    /// Returns nil when the key is not the right one or the data was altered.
    static func unlock(_ file: Data, key: SymmetricKey) -> Data? {
        let data = Data(file)
        guard data.count >= 52, let box = try? AES.GCM.SealedBox(combined: Data(data[24...])) else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: Data(data[..<24]))
    }

    static func open(_ file: Data, password: String) throws -> VaultContent {
        let data = Data(file)
        guard data.count >= 52, data.count <= limit, data.prefix(8) == magic else {
            throw Problem("El archivo no es un respaldo de la bóveda de Tanatl.")
        }
        guard let plain = unlock(data, key: try key(password, Data(data[8..<24]))) else {
            throw Problem("La contraseña no es correcta o el respaldo está dañado.")
        }
        do { return try VaultCodec.decode(plain) } catch {
            throw Problem("El respaldo tiene datos que esta versión de Tanatl no puede leer.")
        }
    }
}
