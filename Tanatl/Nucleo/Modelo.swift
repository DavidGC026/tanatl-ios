import Foundation

/// An error whose text is shown to the person as it is.
struct Problem: LocalizedError, Equatable {
    let text: String
    /// Whether the same attempt can work later, as when the network is lost.
    let passing: Bool
    init(_ text: String, passing: Bool = false) {
        self.text = text
        self.passing = passing
    }
    var errorDescription: String? { text }
}

enum Limit {
    static let name = 80
    static let user = 256
    static let command = 8 * 1024
    static let key = 16 * 1024
    static let items = 1000
}

func newId() -> String { UUID().uuidString.lowercased() }

/// Without a private `text` it is the public key of another computer: it can enter a server, but Tanatl cannot use it to enter.
struct VaultKey: Identifiable, Equatable, Codable {
    var id = newId()
    var name: String
    var publicLine: String
    var text: String
    var phrase: String

    enum CodingKeys: String, CodingKey { case id, name, publicLine = "public", text, phrase }

    var isForeign: Bool { text.isEmpty }
    var fingerprint: String { (try? PublicSshKey(publicLine))?.fingerprint ?? "" }

    var type: String {
        let name = publicLine.prefix { $0 != " " }
        switch name {
        case "ssh-ed25519": return "Ed25519"
        case "ssh-rsa": return "RSA"
        default: return name.hasPrefix("ecdsa-") ? "ECDSA" : name.hasPrefix("sk-") ? "Llave de seguridad" : String(name)
        }
    }

    /// The line for authorized_keys.
    var line: String {
        let comment = name.replacingOccurrences(of: "[^\\p{L}\\p{N}._@-]+", with: "-", options: .regularExpression)
        return "\(publicLine) \(comment)"
    }
}

struct Snippet: Identifiable, Equatable, Codable {
    var id = newId()
    var name: String
    var command: String
    var run: Bool
}

/// This version keeps the tunnels of a backup but does not open them.
struct Tunnel: Identifiable, Equatable, Codable {
    var id: String
    var name: String
    var account: String
    var kind: Kind
    var port: Int
    var host: String
    var target: Int

    enum Kind: String, Codable { case local = "LOCAL", dynamic = "DYNAMIC", remote = "REMOTE" }
}

/// `startup` runs when a session opens, for example «df -h». `persistent` keeps each tab in its own tmux session of the server.
/// `desktop` is the password of its VNC server.
struct HostSettings: Equatable {
    var group = ""
    var startup = ""
    var persistent = false
    var desktop = ""
}

/// When `privateKey` is present, `password` holds its passphrase.
struct Server: Identifiable, Equatable, Codable {
    var id = newId()
    var label: String
    var provider = "SFTP"
    var address: String
    var user: String
    var password: String
    var uid = ""
    var fingerprint = ""
    var mount: [String] = []
    var privateKey = ""

    enum CodingKeys: String, CodingKey {
        case id, label, provider, address = "url", user, password = "pwd", uid
        case fingerprint = "key", mount, privateKey = "ssh"
    }

    var place: SshAddress? { try? SshAddress(address) }
    var detail: String { "\(user)@\(place?.host ?? address)" }
}

extension Server {
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        label = try box.decode(String.self, forKey: .label)
        provider = try box.decode(String.self, forKey: .provider)
        address = try box.decode(String.self, forKey: .address)
        user = try box.decode(String.self, forKey: .user)
        password = try box.decode(String.self, forKey: .password)
        uid = try box.decodeIfPresent(String.self, forKey: .uid) ?? ""
        fingerprint = try box.decodeIfPresent(String.self, forKey: .fingerprint) ?? ""
        mount = try box.decodeIfPresent([String].self, forKey: .mount) ?? []
        privateKey = try box.decodeIfPresent(String.self, forKey: .privateKey) ?? ""
    }
}

/// «sftp://equipo:22/ruta». Only the host and the port matter to the terminal. The path is kept for Tanatl on Android.
struct SshAddress: Equatable {
    let host: String
    let port: Int
    let path: String

    init(_ input: String) throws {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf16.count <= 2048, isPlain(text, max: 2048) else {
            throw Problem("Escribe la dirección del servidor.")
        }
        if let scheme = text.range(of: "^(ssh|sshfs|sftp)://", options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(scheme)
        }
        let wrong = Problem("Escribe una IP o nombre de equipo y un puerto válido.")
        guard !text.contains("://"), text.rangeOfCharacter(from: CharacterSet(charactersIn: "?#\\")) == nil else { throw wrong }
        let slash = text.firstIndex(of: "/") ?? text.endIndex
        let authority = String(text[..<slash])
        path = String(text[slash...])
        if authority.contains("@") { throw Problem("Escribe el usuario en su propio campo.") }
        let name: String
        var number: Substring?
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { throw wrong }
            name = String(authority[authority.index(after: authority.startIndex)..<close])
            let rest = authority[authority.index(after: close)...]
            guard rest.isEmpty || rest.hasPrefix(":") else { throw wrong }
            if !rest.isEmpty { number = rest.dropFirst() }
            guard SshAddress.isIPv6(name) else { throw wrong }
        } else if SshAddress.isIPv6(authority) {
            name = authority
        } else {
            let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { throw wrong }
            name = String(parts[0])
            if parts.count == 2 { number = parts[1] }
            guard SshAddress.isName(name) else { throw wrong }
        }
        if let number {
            guard number.allSatisfy({ ("0"..."9").contains($0) }), let value = Int(number), (1...65535).contains(value) else { throw wrong }
            port = value
        } else { port = 22 }
        host = name
    }

    /// The form that Android reads.
    var text: String {
        "sftp://" + (host.contains(":") ? "[\(host)]" : host) + (port == 22 ? "" : ":\(port)") + path
    }

    /// What the form shows, without the scheme or the path.
    var short: String {
        port == 22 ? host : (host.contains(":") ? "[\(host)]" : host) + ":\(port)"
    }

    /// iOS asks for permission before an app connects to these.
    var isLocal: Bool {
        if host.contains(":") {
            let text = host.lowercased()
            return text.hasPrefix("fe80") || text.hasPrefix("fc") || text.hasPrefix("fd")
        }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            return parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) ||
                (parts[0] == 192 && parts[1] == 168) || (parts[0] == 169 && parts[1] == 254)
        }
        return !host.contains(".") || host.lowercased().hasSuffix(".local")
    }

    private static func isIPv6(_ text: String) -> Bool {
        var address = in6_addr()
        return text.contains(":") && inet_pton(AF_INET6, text, &address) == 1
    }

    // The same rule as java.net.URI. Android could not restore a backup with any other name.
    private static func isName(_ text: String) -> Bool {
        guard text.utf16.count <= 253 else { return false }
        if text.range(of: "^[0-9.]+$", options: .regularExpression) != nil {
            var address = in_addr()
            return inet_pton(AF_INET, text, &address) == 1
        }
        let label = "[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?"
        return text.range(of: "^(\(label)\\.)*[A-Za-z]([A-Za-z0-9-]*[A-Za-z0-9])?\\.?$", options: .regularExpression) != nil
    }
}

/// Without control characters or marks that change the direction of the text.
func isPlain(_ text: String, max: Int) -> Bool {
    text.utf16.count <= max && text.unicodeScalars.allSatisfy {
        !isControl($0) && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value)
    }
}

private func isControl(_ scalar: Unicode.Scalar) -> Bool { scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) }

func checkedName(_ text: String) throws -> String {
    let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, isPlain(name, max: Limit.name) else {
        throw Problem("Escribe un nombre de hasta \(Limit.name) caracteres.")
    }
    return name
}

func checkedCommand(_ text: String) throws -> String {
    guard text.utf16.count <= Limit.command,
          text.unicodeScalars.allSatisfy({ !isControl($0) || $0 == "\n" || $0 == "\t" }) else {
        throw Problem("El comando es demasiado largo o contiene caracteres de control.")
    }
    return text
}

struct VaultContent: Equatable {
    var keys: [VaultKey] = []
    var snippets: [Snippet] = []
    var tunnels: [Tunnel] = []
    var hosts: [String: HostSettings] = [:]
    var servers: [Server] = []

    func host(_ id: String) -> HostSettings { hosts[id] ?? HostSettings() }
    func uses(_ key: VaultKey) -> Int { key.isForeign ? 0 : servers.filter { $0.privateKey == key.text }.count }

    /// Adds a key, or completes the one that was here only as a .pub file.
    mutating func add(_ key: VaultKey) throws {
        guard let same = keys.first(where: { $0.publicLine == key.publicLine }) else { return keys.append(key) }
        guard same.isForeign, !key.isForeign else { throw Problem("Esta llave ya está en la bóveda.") }
        var whole = key
        whole.id = same.id
        keys.put(whole)
    }

    /// Adds what is new. An element that already exists here keeps its current content.
    func merged(_ other: VaultContent) -> VaultContent {
        func join<T, K: Hashable>(_ list: [T], _ key: (T) -> K) -> [T] {
            var seen = Set<K>()
            return list.filter { seen.insert(key($0)).inserted }
        }
        return VaultContent(
            keys: join(keys + other.keys) { $0.id }.onePerKey(),
            snippets: join(snippets + other.snippets) { $0.id },
            tunnels: join(tunnels + other.tunnels) { $0.id },
            hosts: hosts.merging(other.hosts) { mine, _ in mine },
            servers: join(servers + other.servers) { $0.id })
    }

    mutating func remove(server id: String) {
        servers.removeAll { $0.id == id }
        tunnels.removeAll { $0.account == id }
        hosts[id] = nil
    }
}

extension Array where Element == VaultKey {
    /// The same key may come as a .pub file and as a private key. The one that can enter a server stays.
    func onePerKey() -> [VaultKey] {
        let own = Set(filter { !$0.isForeign }.map(\.publicLine))
        var known = Set<String>()
        return filter { !$0.isForeign || !own.contains($0.publicLine) }.filter { known.insert($0.publicLine).inserted }
    }
}

extension Array where Element: Identifiable {
    /// Replaces the element with the same id or adds it at the end.
    mutating func put(_ item: Element) {
        if let index = firstIndex(where: { $0.id == item.id }) { self[index] = item } else { append(item) }
    }
}

/// The JSON that Tanatl uses on Android. Reading checks everything, because a backup is a file from outside.
enum VaultCodec {
    private struct Host: Codable { var id: String; var group: String; var startup: String; var persistent: Bool?; var desktop: String? }
    private struct Document: Codable {
        var version: Int
        var keys: [VaultKey]?
        var snippets: [Snippet]?
        var tunnels: [Tunnel]?
        var hosts: [Host]?
        var accounts: [Server]?
        // Only in the copy that devices share. Any field added from now on needs another version, because older apps would drop it.
        var rev: String?
        var seen: [String]?
    }

    static func encode(_ content: VaultContent) throws -> Data { try write(document(content)) }

    static func encode(_ cloud: Cloud) throws -> Data {
        var shared = document(cloud.content)
        shared.rev = cloud.rev
        shared.seen = cloud.seen
        return try write(shared)
    }

    private static func write(_ document: Document) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return try encoder.encode(document)
    }

    private static func document(_ content: VaultContent) -> Document {
        Document(version: 1, keys: content.keys, snippets: content.snippets, tunnels: content.tunnels,
            hosts: content.hosts.sorted { $0.key < $1.key }.map {
                Host(id: $0.key, group: $0.value.group, startup: $0.value.startup, persistent: $0.value.persistent, desktop: $0.value.desktop)
            },
            accounts: content.servers)
    }

    static func decode(_ data: Data) throws -> VaultContent { try content(try JSONDecoder().decode(Document.self, from: data)) }

    static func cloud(_ data: Data) throws -> Cloud {
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard let rev = document.rev, let seen = document.seen else { throw Problem("Dato no válido.") }
        try need(seen.count <= SyncFile.history && (seen + [rev]).allSatisfy { (8...64).contains($0.utf16.count) })
        return Cloud(content: try content(document), rev: rev, seen: seen)
    }

    private static func content(_ document: Document) throws -> VaultContent {
        try need(document.version == 1)
        var content = VaultContent()
        content.keys = try list(document.keys) { item in
            var key = item
            key.id = try id(item.id)
            try need(isPlain(key.name, max: Limit.name) && isPlain(key.publicLine, max: Limit.key) && key.text.utf16.count <= Limit.key)
            return key
        }
        content.snippets = try list(document.snippets) { item in
            var snippet = item
            snippet.id = try id(item.id)
            try need(isPlain(snippet.name, max: Limit.name))
            _ = try checkedCommand(snippet.command)
            return snippet
        }
        content.tunnels = try list(document.tunnels) { item in
            var tunnel = item
            tunnel.id = try id(item.id)
            tunnel.account = try id(item.account)
            try need(isPlain(tunnel.name, max: Limit.name) && (1...65535).contains(tunnel.port) && isPlain(tunnel.host, max: 253))
            return tunnel
        }
        for item in try list(document.hosts, { $0 }) {
            try need(isPlain(item.group, max: Limit.name) && (item.desktop ?? "").utf16.count <= 256)
            content.hosts[try id(item.id)] = HostSettings(group: item.group, startup: try checkedCommand(item.startup),
                                                              persistent: item.persistent ?? false, desktop: item.desktop ?? "")
        }
        content.servers = try list(document.accounts) { item in
            var server = item
            server.id = try id(item.id)
            try need(server.provider == "SFTP" && isPlain(server.label, max: Limit.name) && isPlain(server.user, max: Limit.user) &&
                server.privateKey.utf16.count <= Limit.key)
            _ = try SshAddress(server.address)
            return server
        }
        return content
    }

    private static func need(_ condition: Bool) throws { if !condition { throw Problem("Dato no válido.") } }

    private static func id(_ text: String) throws -> String {
        guard let value = UUID(uuidString: text) else { throw Problem("Dato no válido.") }
        return value.uuidString.lowercased()
    }

    private static func list<T, R>(_ items: [T]?, _ read: (T) throws -> R) throws -> [R] {
        let items = items ?? []
        try need(items.count <= Limit.items)
        return try items.map(read)
    }
}
