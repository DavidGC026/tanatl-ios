import CryptoKit
import Foundation

/// What the code of «Conectar celular» says. Its key only lets this iPhone ask, once and for five minutes.
struct PcOffer {
    let id: String
    let name: String
    let user: String
    let addresses: [String]
    let port: Int
    let prints: Set<String>
    let key: String

    private static let prefix = "tanatl-pc:"
    private struct Version: Decodable { let v: Int }
    private struct Code: Decodable {
        let id: String, name: String, user: String, at: [String], port: Int, host: [String], key: String
    }

    static func matches(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(prefix) }

    init(_ source: String) throws {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(PcOffer.prefix), text.utf16.count <= 4096 else {
            throw Problem("Este código no es de «Conectar celular» de Tanatl para PC.")
        }
        let broken = Problem("El código está incompleto. Vuelve a escanearlo.")
        let data = Data(text.dropFirst(PcOffer.prefix.count).utf8)
        guard let version = try? JSONDecoder().decode(Version.self, from: data) else { throw broken }
        guard version.v <= 1 else { throw Problem("Actualiza Tanatl en este iPhone para leer el código.") }
        guard let code = try? JSONDecoder().decode(Code.self, from: data) else { throw broken }
        let name = code.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.id.wholeMatch(of: #/[A-Za-z0-9]{8,64}/#) != nil, isPlain(name, max: Limit.name),
              !code.user.trimmingCharacters(in: .whitespaces).isEmpty, !code.user.contains(":"), isPlain(code.user, max: Limit.user),
              (1...8).contains(code.at.count), (1...8).contains(code.host.count), (1...65535).contains(code.port),
              code.at.allSatisfy({ address in
                  guard let place = try? SshAddress(address) else { return false }
                  return place.host == address && place.path.isEmpty
              }),
              code.host.allSatisfy({ PcOffer.decode($0)?.count == 32 }),
              let seed = PcOffer.decode(code.key.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")),
              let secret = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else { throw broken }
        id = code.id
        self.name = name.isEmpty ? "PC" : name
        user = code.user
        addresses = code.at
        port = code.port
        prints = Set(code.host.map { "SHA256:" + $0 })
        key = SshKey.text(secret)
    }

    /// Base64 without its padding.
    private static func decode(_ text: String) -> Data? {
        Data(base64Encoded: text + String(repeating: "=", count: (4 - text.count % 4) % 4))
    }

    fileprivate func server(_ address: String) -> Server {
        let host = address.contains(":") ? "[\(address)]" : address
        return Server(label: name, address: "sftp://\(host)" + (port == 22 ? "" : ":\(port)"), user: user, password: "", privateKey: key)
    }
}

/// Six digits that both screens calculate on their own. Another key gives other digits.
func linkCode(_ id: String, _ publicLine: String) -> String {
    let blob = Data(base64Encoded: String(publicLine.split(separator: " ")[1])) ?? Data()
    let hash = SHA256.hash(data: Data("tanatl-pc-1\0\(id)\0".utf8) + blob)
    let digits = String(hash.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000)
    return String(repeating: "0", count: 6 - digits.count) + digits
}

/// A computer that already accepted this iPhone.
struct LinkedPc {
    let server: Server
    let key: VaultKey
    /// The computer has tmux.
    let persistent: Bool
    let desktop: Bool

    /// A computer that was already here keeps its name, group and commands, and gets the new key.
    func save(in content: inout VaultContent) -> Server {
        var server = self.server
        if let before = content.servers.first(where: {
            $0.provider == server.provider && $0.user == server.user && $0.fingerprint == server.fingerprint && $0.mount.isEmpty
        }) {
            server.id = before.id
            server.label = before.label
        }
        content.keys.append(key)
        content.servers.put(server)
        content.hosts[server.id, default: HostSettings()].persistent = persistent
        return server
    }
}

/// Asks a computer to accept a new key of this iPhone.
enum PcLink {
    private struct Request: Encodable { let v = 1, name: String, key: String }
    private struct Answer: Decodable { let state: String, tmux: Bool?, desktop: Bool? }

    /// `waiting` receives the digits that the person compares.
    static func ask(_ offer: PcOffer, device: String, waiting: @escaping @MainActor (String) -> Void) async throws -> LinkedPc {
        var server = try await find(offer)
        var name = "Llave de \(offer.name)"
        while name.utf16.count > Limit.name { name.removeLast() }
        let key = try SshKey.create(name: name)
        let answer = try await talk(server, offer, Request(name: String(device.prefix(40)), key: key.publicLine)) {
            waiting(linkCode(offer.id, key.publicLine))
        }
        server.privateKey = key.text
        // The person already accepted. This confirms that the key works before it is saved.
        try await SshConnection.open(server).close()
        try Task.checkCancellation()
        return LinkedPc(server: server, key: key, persistent: answer.tmux ?? false, desktop: answer.desktop ?? false)
    }

    private static func talk(_ server: Server, _ offer: PcOffer, _ request: Request, waiting: @escaping @MainActor () -> Void) async throws -> Answer {
        let connection: SshConnection
        do { connection = try await SshConnection.open(server) } catch let problem as Problem where !problem.passing {
            // The address and the fingerprint were already right, so only the key can be wrong.
            throw Problem("El código venció o ya se usó. Muestra otro en la PC.")
        }
        defer { connection.close() }
        try Task.checkCancellation()
        guard let line = try await connection.program("tanatl", mark: "@@tanatl:link") else {
            throw Problem("La PC no respondió. Muestra otro código y vuelve a intentar.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        // The channel stays open: closing it tells the computer that this iPhone left.
        line.write([UInt8](try encoder.encode(request)) + [10])
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result { try follow(line.queue, offer, waiting) }) }
            }
        } onCancel: { line.close() }
    }

    private static func follow(_ queue: ByteQueue, _ offer: PcOffer, _ waiting: @escaping @MainActor () -> Void) throws -> Answer {
        while true {
            let text: String
            do { text = try queue.line(max: 4096) } catch is ChannelEnded {
                throw Problem("La PC cerró la conexión. Muestra otro código y vuelve a intentar.")
            }
            let answer = try? JSONDecoder().decode(Answer.self, from: Data(text.utf8))
            switch answer?.state {
            case "waiting": DispatchQueue.main.async { MainActor.assumeIsolated { waiting() } }
            case "accepted": return answer!
            case "rejected": throw Problem("Se rechazó la conexión en \(offer.name).")
            case "busy": throw Problem("Otro equipo está usando este código. Muestra otro en la PC.")
            case "expired": throw Problem("El código venció. Muestra otro en la PC.")
            default: throw Problem("La PC no aceptó la petición. Actualiza Tanatl en los dos equipos.")
            }
        }
    }

    private enum Reply { case found(Int, Server), other(Int), nothing(Int), late }

    /// Tries every address at once and prefers the first ones of the code. The server must show one of its fingerprints:
    /// in another network the same address can belong to another computer. The key of the code is not sent here.
    private static func find(_ offer: PcOffer) async throws -> Server {
        let (replies, inbox) = AsyncStream.makeStream(of: Reply.self)
        for (place, address) in offer.addresses.enumerated() {
            Task {
                var server = offer.server(address)
                var reply = Reply.nothing(place)
                if let print = try? await SshConnection.fingerprint(of: server) {
                    server.fingerprint = print
                    reply = offer.prints.contains(print) ? .found(place, server) : .other(place)
                }
                inbox.yield(reply)
            }
        }
        var found: [Int: Server] = [:], pending = Set(offer.addresses.indices), stranger = false, late = false
        // It ends early when the person cancels.
        for await reply in replies {
            switch reply {
            case .found(let place, let server):
                pending.remove(place)
                if found.isEmpty {
                    // How long a preferred address can still answer.
                    Task {
                        try? await Task.sleep(for: .milliseconds(2500))
                        inbox.yield(.late)
                    }
                }
                found[place] = server
            case .other(let place):
                pending.remove(place)
                stranger = true
            case .nothing(let place): pending.remove(place)
            case .late: late = true
            }
            if let best = found.keys.min(), late || !pending.contains(where: { $0 < best }) { return found[best]! }
            if pending.isEmpty { break }
        }
        try Task.checkCancellation()
        if stranger { throw Problem("En esa dirección respondió otro equipo. Conecta el iPhone a la misma red que la PC.") }
        throw Problem("No se pudo llegar a \(offer.name). Conecta el iPhone a la misma red, o activa tu VPN en los dos equipos.")
    }
}
