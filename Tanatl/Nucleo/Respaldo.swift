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

    private static func key(_ password: String, _ salt: Data) throws -> SymmetricKey {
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
        let box = try AES.GCM.seal(try VaultCodec.encode(content), using: try key(password, salt), authenticating: magic + salt)
        return magic + salt + Data(box.nonce) + box.ciphertext + box.tag
    }

    static func open(_ file: Data, password: String) throws -> VaultContent {
        let data = Data(file)
        guard data.count >= 52, data.count <= limit, data.prefix(8) == magic else {
            throw Problem("El archivo no es un respaldo de la bóveda de Tanatl.")
        }
        let plain: Data
        do {
            let box = try AES.GCM.SealedBox(combined: Data(data[24...]))
            plain = try AES.GCM.open(box, using: try key(password, Data(data[8..<24])), authenticating: Data(data[..<24]))
        } catch {
            throw Problem("La contraseña no es correcta o el respaldo está dañado.")
        }
        do { return try VaultCodec.decode(plain) } catch {
            throw Problem("El respaldo tiene datos que esta versión de Tanatl no puede leer.")
        }
    }
}
