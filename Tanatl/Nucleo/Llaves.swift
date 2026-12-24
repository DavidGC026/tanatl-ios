import CommonCrypto
import CryptoKit
import Foundation
import NIOSSH

/// Reads private keys and creates new ones in the format of ssh-keygen.
enum SshKey {
    struct Parsed {
        let key: NIOSSHPrivateKey
        /// «type base64», as in a .pub file without its comment.
        var publicLine: String { String(openSSHPublicKey: key.publicKey) }
    }

    private static let magic = Array("openssh-key-v1\0".utf8)
    private static let header = "-----BEGIN OPENSSH PRIVATE KEY-----"
    private static let footer = "-----END OPENSSH PRIVATE KEY-----"
    private static let oldHeader = "-----BEGIN EC PRIVATE KEY-----"
    private static let rsa = Problem("Las llaves RSA todavía no funcionan en el iPhone. Crea una Ed25519 en Llaves e instálala en el servidor.")

    static func looksPrivate(_ text: String) -> Bool { text.contains("-----BEGIN") && text.contains("PRIVATE KEY-----") }

    static func read(_ source: String, phrase: String) throws -> Parsed {
        let text = source.replacingOccurrences(of: "\u{FEFF}", with: "").replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf16.count <= Limit.key else { throw Problem("El archivo es demasiado grande para ser una llave SSH.") }
        if text.hasPrefix("ssh-") || text.hasPrefix("ecdsa-") || text.hasPrefix("---- BEGIN SSH2 PUBLIC") {
            throw Problem("Esa es la llave pública. Elige la privada, el archivo sin «.pub».")
        }
        if text.hasPrefix("PuTTY-User-Key-File-") {
            throw Problem("Es una llave de PuTTY. Expórtala desde PuTTYgen con «Export OpenSSH key» y vuelve a elegirla.")
        }
        guard text.hasPrefix("-----BEGIN") else { throw Problem("El archivo no contiene una llave privada SSH.") }
        if text.contains("BEGIN RSA PRIVATE KEY") { throw rsa }
        if text.hasPrefix(header) { return Parsed(key: try openSSH(text, phrase)) }
        if text.contains("ENCRYPTED") {
            throw Problem("La llave usa otro cifrado. Conviértela en tu computadora con «ssh-keygen -p -f tu_llave» y vuelve a elegirla.")
        }
        if text.contains(oldHeader) { return Parsed(key: try sec1(text)) }
        if let key = try? P256.Signing.PrivateKey(pemRepresentation: text) { return Parsed(key: .init(p256Key: key)) }
        if let key = try? P384.Signing.PrivateKey(pemRepresentation: text) { return Parsed(key: .init(p384Key: key)) }
        if let key = try? P521.Signing.PrivateKey(pemRepresentation: text) { return Parsed(key: .init(p521Key: key)) }
        throw Problem("Usa una llave Ed25519 o ECDSA en formato OpenSSH. Puedes convertirla con «ssh-keygen -p -f tu_llave».")
    }

    private static func openSSH(_ text: String, _ phrase: String) throws -> NIOSSHPrivateKey {
        let broken = Problem(phrase.isEmpty ? "No se pudo leer la llave. Si tiene frase de contraseña, escríbela."
            : "No se pudo leer la llave. Revisa la frase de contraseña y el formato.")
        let body = text.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let data = Data(base64Encoded: body, options: .ignoreUnknownCharacters), Array(data.prefix(magic.count)) == magic else { throw broken }
        var outer = Reader(Array(data.dropFirst(magic.count)))
        guard let cipher = outer.text(), let derivation = outer.text(), let options = outer.bytes(),
              outer.number() == 1, outer.bytes() != nil, let sealed = outer.bytes() else { throw broken }

        let plain: [UInt8]
        if cipher == "none" {
            plain = sealed
        } else {
            guard cipher == "aes256-ctr" || cipher == "aes256-cbc", derivation == "bcrypt" else {
                throw Problem("La llave usa un cifrado que Tanatl no admite. Conviértela con «ssh-keygen -p -f tu_llave».")
            }
            if phrase.isEmpty { throw Problem("La llave tiene frase de contraseña. Escríbela para usarla.") }
            var settings = Reader(options)
            // A hostile file could ask for hours of work. ssh-keygen uses 24 rounds or less by default.
            guard let salt = settings.bytes(), !salt.isEmpty, let rounds = settings.number(), (1...1000).contains(rounds),
                  !sealed.isEmpty, sealed.count % 16 == 0 else { throw broken }
            let secret = BcryptPbkdf.derive(password: Array(phrase.utf8), salt: salt, count: 48, rounds: Int(rounds))
            guard let open = decrypt(sealed, key: Array(secret[..<32]), iv: Array(secret[32...]), counter: cipher == "aes256-ctr") else { throw broken }
            plain = open
        }

        var inner = Reader(plain)
        guard let first = inner.number(), first == inner.number(), let type = inner.text() else { throw broken }
        switch type {
        case "ssh-ed25519":
            guard inner.bytes() != nil, let pair = inner.bytes(), pair.count == 64,
                  let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: pair[..<32]),
                  Array(key.publicKey.rawRepresentation) == Array(pair[32...]) else { throw broken }
            return NIOSSHPrivateKey(ed25519Key: key)
        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            guard inner.bytes() != nil, inner.bytes() != nil, let number = inner.bytes() else { throw broken }
            do {
                switch type {
                case "ecdsa-sha2-nistp256": return .init(p256Key: try .init(rawRepresentation: padded(number, 32)))
                case "ecdsa-sha2-nistp384": return .init(p384Key: try .init(rawRepresentation: padded(number, 48)))
                default: return .init(p521Key: try .init(rawRepresentation: padded(number, 66)))
                }
            } catch { throw broken }
        case "ssh-rsa": throw rsa
        default: throw Problem("Usa una llave Ed25519 o ECDSA. Las llaves DSA y de seguridad física no se admiten.")
        }
    }

    /// The number of an ECDSA key with the size of its curve. A wrong size fails when the key is created.
    private static func padded(_ number: [UInt8], _ size: Int) -> [UInt8] {
        let value = Array(number.drop { $0 == 0 })
        return [UInt8](repeating: 0, count: max(0, size - value.count)) + value
    }

    /// The older ECDSA format, from «ssh-keygen -m PEM» and OpenSSL. CryptoKit does not read every variant.
    private static func sec1(_ text: String) throws -> NIOSSHPrivateKey {
        let broken = Problem("No se pudo leer la llave. Conviértela en tu computadora con «ssh-keygen -p -f tu_llave» y vuelve a elegirla.")
        guard let start = text.range(of: oldHeader),
              let end = text.range(of: "-----END EC PRIVATE KEY-----", range: start.upperBound..<text.endIndex),
              let data = Data(base64Encoded: String(text[start.upperBound..<end.lowerBound]), options: .ignoreUnknownCharacters) else { throw broken }
        var file = Der(Array(data))
        guard let body = file.value(0x30) else { throw broken }
        var fields = Der(body)
        guard fields.value(0x02) == [1], let number = fields.value(0x04) else { throw broken }
        _ = fields.value(0xA0)
        guard var last = fields.value(0xA1).map({ Der($0) }), let point = last.value(0x03) else { throw broken }
        // The public point gives the size, and also shows whether the curve is the expected one.
        func check(_ known: Data) throws { guard point == [0] + known else { throw broken } }
        do {
            switch point.count {
            case 66:
                let key = try P256.Signing.PrivateKey(rawRepresentation: padded(number, 32))
                try check(key.publicKey.x963Representation)
                return .init(p256Key: key)
            case 98:
                let key = try P384.Signing.PrivateKey(rawRepresentation: padded(number, 48))
                try check(key.publicKey.x963Representation)
                return .init(p384Key: key)
            case 134:
                let key = try P521.Signing.PrivateKey(rawRepresentation: padded(number, 66))
                try check(key.publicKey.x963Representation)
                return .init(p521Key: key)
            default: throw broken
            }
        } catch { throw broken }
    }

    private static func decrypt(_ data: [UInt8], key: [UInt8], iv: [UInt8], counter: Bool) -> [UInt8]? {
        var cryptor: CCCryptorRef?
        let mode = counter ? CCMode(kCCModeCTR) : CCMode(kCCModeCBC)
        guard CCCryptorCreateWithMode(CCOperation(kCCDecrypt), mode, CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding), iv, key, key.count,
                                      nil, 0, 0, CCModeOptions(counter ? kCCModeOptionCTR_BE : 0), &cryptor) == kCCSuccess,
              let cryptor else { return nil }
        defer { CCCryptorRelease(cryptor) }
        var out = [UInt8](repeating: 0, count: data.count)
        var written = 0
        guard CCCryptorUpdate(cryptor, data, data.count, &out, out.count, &written) == kCCSuccess, written == data.count else { return nil }
        return out
    }

    /// A new Ed25519 key. The vault encrypts it, so it has no passphrase of its own.
    static func create(name: String) throws -> VaultKey {
        let text = SshKey.text(Curve25519.Signing.PrivateKey())
        return VaultKey(name: name, publicLine: try read(text, phrase: "").publicLine, text: text, phrase: "")
    }

    /// The same format as ssh-keygen, without a passphrase.
    static func text(_ key: Curve25519.Signing.PrivateKey) -> String {
        let open = Array(key.publicKey.rawRepresentation)
        func field(_ bytes: [UInt8]) -> [UInt8] { number(UInt32(bytes.count)) + bytes }
        func number(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.bigEndian) { Array($0) } }
        let type = field(Array("ssh-ed25519".utf8))
        let check = number(UInt32.random(in: .min ... .max))
        var secret = check + check + type + field(open) + field(Array(key.rawRepresentation) + open) + field([])
        secret += (1...8).prefix((8 - secret.count % 8) % 8).map { UInt8($0) }
        let none = field(Array("none".utf8))
        let blob = magic + none + none + field([]) + number(1) + field(type + field(open)) + field(secret)
        let encoded = Array(Data(blob).base64EncodedString())
        let lines = stride(from: 0, to: encoded.count, by: 70).map { String(encoded[$0..<min($0 + 70, encoded.count)]) }
        return header + "\n" + lines.joined(separator: "\n") + "\n" + footer + "\n"
    }

    /// Reads the tagged fields of a PEM file.
    private struct Der {
        private let data: [UInt8]
        private var place = 0
        init(_ data: [UInt8]) { self.data = data }

        /// Returns nil and stays in place when the next field has another tag.
        mutating func value(_ tag: UInt8) -> [UInt8]? {
            guard data.count - place >= 2, data[place] == tag else { return nil }
            var size = Int(data[place + 1]), start = place + 2
            if size > 0x7F {
                let count = size & 0x7F
                guard (1...2).contains(count), data.count - start >= count else { return nil }
                size = data[start..<start + count].reduce(0) { $0 << 8 | Int($1) }
                start += count
            }
            guard size <= data.count - start else { return nil }
            place = start + size
            return Array(data[start..<place])
        }
    }

    /// Reads the length-prefixed fields of SSH.
    private struct Reader {
        private let data: [UInt8]
        private var place = 0
        init(_ data: [UInt8]) { self.data = data }

        mutating func number() -> UInt32? {
            guard data.count - place >= 4 else { return nil }
            defer { place += 4 }
            return data[place..<place + 4].reduce(0) { $0 << 8 | UInt32($1) }
        }

        mutating func bytes() -> [UInt8]? {
            guard let size = number(), Int(size) <= data.count - place else { return nil }
            defer { place += Int(size) }
            return Array(data[place..<place + Int(size)])
        }

        mutating func text() -> String? { bytes().flatMap { String(bytes: $0, encoding: .utf8) } }
    }
}
