import CryptoKit
import Foundation

/// The public key of another computer, as in a .pub file. It holds nothing secret.
struct PublicSshKey: Equatable {
    private let kind: String
    private let blob: Data
    let comment: String

    var type: String {
        if kind == "ssh-ed25519" { return "Ed25519" }
        if kind == "ssh-rsa" { return "RSA" }
        return kind.hasPrefix("sk-") ? "Llave de seguridad" : "ECDSA"
    }

    /// The same text that `ssh-keygen -lf` shows.
    var fingerprint: String {
        "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    /// «type base64», as the vault keeps it.
    var publicLine: String { "\(kind) \(blob.base64EncodedString())" }
    /// The line for authorized_keys.
    var line: String { publicLine + (comment.isEmpty ? "" : " \(comment)") }

    /// The number of fields after the name of each type.
    private static let kinds = ["ssh-ed25519": 1, "ssh-rsa": 2, "ecdsa-sha2-nistp256": 2, "ecdsa-sha2-nistp384": 2,
                                "ecdsa-sha2-nistp521": 2, "sk-ssh-ed25519@openssh.com": 2, "sk-ecdsa-sha2-nistp256@openssh.com": 3]
    private static let blank = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))

    static func looksPublic(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: blank)
        return text.utf16.count <= Limit.key && kinds.keys.contains { clean.hasPrefix($0 + " ") }
    }

    init(_ source: String) throws {
        if source.contains("PRIVATE KEY") || source.hasPrefix("PuTTY-User-Key-File-") {
            throw Problem("Esa es la llave privada y no debe salir de su computadora. Copia el archivo que termina en .pub.")
        }
        guard source.utf16.count <= Limit.key else { throw Problem("El texto es demasiado largo para ser una llave pública.") }
        let lines = source.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: Self.blank) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        if lines.count > 1, lines.allSatisfy(Self.looksPublic) { throw Problem("Hay varias llaves. Pega solo una.") }
        // A key copied from a narrow terminal can come in several pieces, which would lose its end.
        let parts = lines.count == 1 ? lines[0].split(maxSplits: 2, whereSeparator: \.isWhitespace).map(String.init) : []
        guard parts.count >= 2, let fields = Self.kinds[parts[0]] else {
            throw Problem("Pega la llave pública completa, en una sola línea. Empieza con ssh-ed25519, ssh-rsa o ecdsa-sha2.")
        }
        guard let blob = Data(base64Encoded: parts[1]), Self.fits([UInt8](blob), parts[0], fields) else {
            throw Problem("La llave pública está incompleta. Vuelve a copiarla.")
        }
        kind = parts[0]
        self.blob = blob
        let clean = (parts.count > 2 ? parts[2] : "").replacingOccurrences(of: "[^\\p{L}\\p{N}._@-]+", with: "-", options: .regularExpression)
        comment = String(clean.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(Limit.name))
    }

    /// The name of the type and its fields must fill the key exactly.
    private static func fits(_ blob: [UInt8], _ kind: String, _ fields: Int) -> Bool {
        var rest = blob[...]
        func next() -> ArraySlice<UInt8>? {
            guard rest.count >= 4 else { return nil }
            let size = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            rest = rest.dropFirst(4)
            guard size > 0, size <= rest.count else { return nil }
            defer { rest = rest.dropFirst(size) }
            return rest.prefix(size)
        }
        guard let name = next(), Array(name) == Array(kind.utf8) else { return false }
        for _ in 0..<fields where next() == nil { return false }
        return rest.isEmpty
    }
}
