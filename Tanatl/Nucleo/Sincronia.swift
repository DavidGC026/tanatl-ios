import CryptoKit
import Foundation

/// Devices share the vault through one encrypted file in Nextcloud. Each device remembers the last copy it shared, so it can tell what
/// changed here, what changed there and what was deleted. No clock takes part. Android uses the same file and the same rules.
struct Cloud: Equatable {
    var content: VaultContent
    /// The name of this copy.
    var rev: String
    /// The names of the copies it comes from.
    var seen: [String]
}

extension Cloud: Codable {
    init(from decoder: Decoder) throws { self = try VaultCodec.cloud(try decoder.singleValueContainer().decode(Data.self)) }
    func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        try box.encode(try VaultCodec.encode(self))
    }
}

/// `base` is the last copy that this iPhone and Nextcloud had in common. It is nil until the first round ends.
struct SyncState: Codable {
    var account: CloudAccount
    var salt: Data
    var key: Data
    var base: Cloud?
    var at: Date?
}

enum Winner { case mine, theirs }

/// Two devices that change different things keep both changes. What only makes sense together travels together.
enum VaultMerge {
    private struct Part<T> {
        let same: (T, T) -> Bool
        let take: (inout T, T) -> Void
    }
    private struct Host: Identifiable, Equatable {
        let id: String
        var value: HostSettings
    }

    private static func field<T, V: Equatable>(_ path: WritableKeyPath<T, V>) -> Part<T> {
        Part(same: { $0[keyPath: path] == $1[keyPath: path] }, take: { $0[keyPath: path] = $1[keyPath: path] })
    }

    /// A name and everything else: address, user, password, key and fingerprint of a server never mix.
    private static func named<T: Equatable>(_ name: WritableKeyPath<T, String>) -> [Part<T>] {
        let rest = Part<T>(same: { one, two in
            var one = one
            one[keyPath: name] = two[keyPath: name]
            return one == two
        }, take: { item, other in
            let kept = item[keyPath: name]
            item = other
            item[keyPath: name] = kept
        })
        return [field(name), rest]
    }

    private static func index<T: Identifiable>(_ list: [T]) -> [String: T] where T.ID == String {
        Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    private static func hosts(_ content: VaultContent) -> [Host] { content.hosts.map { Host(id: $0.key, value: $0.value) } }

    static func same(_ a: VaultContent, _ b: VaultContent) -> Bool {
        index(a.servers) == index(b.servers) && index(a.keys) == index(b.keys) && index(a.snippets) == index(b.snippets) &&
            index(a.tunnels) == index(b.tunnels) && a.hosts == b.hosts
    }

    /// Without a `base` nothing counts as deleted. An edit always survives a deletion made elsewhere.
    static func merge(base: VaultContent?, mine: VaultContent, theirs: VaultContent, winner: Winner) -> VaultContent {
        let old = base ?? VaultContent()
        var result = VaultContent()
        result.servers = join(old.servers, mine.servers, theirs.servers, winner, named(\Server.label))
        // Two devices may have added the same key, each one with its own id.
        var known = Set<String>()
        result.keys = join(old.keys, mine.keys, theirs.keys, winner, named(\VaultKey.name)).filter { known.insert($0.publicLine).inserted }
        result.snippets = join(old.snippets, mine.snippets, theirs.snippets, winner, named(\Snippet.name))
        let servers = Set(result.servers.map(\.id))
        result.tunnels = join(old.tunnels, mine.tunnels, theirs.tunnels, winner, named(\Tunnel.name)).filter { servers.contains($0.account) }
        let settings: [Part<Host>] = [field(\Host.value.group), field(\Host.value.startup), field(\Host.value.persistent), field(\Host.value.desktop)]
        for host in join(hosts(old), hosts(mine), hosts(theirs), winner, settings) where servers.contains(host.id) {
            result.hosts[host.id] = host.value
        }
        return result
    }

    private static func join<T: Identifiable & Equatable>(_ base: [T], _ mine: [T], _ theirs: [T], _ winner: Winner,
                                                          _ parts: [Part<T>]) -> [T] where T.ID == String {
        let before = index(base), here = index(mine), there = index(theirs)
        let ids = theirs.map(\.id) + mine.map(\.id).filter { there[$0] == nil }
        var result: [T] = []
        for id in ids {
            let old = before[id]
            if let local = here[id], let remote = there[id] {
                var item = remote
                for part in parts where !part.same(local, remote) {
                    let takesLocal: Bool
                    if let old, part.same(old, local) { takesLocal = false }
                    else if let old, part.same(old, remote) { takesLocal = true }
                    else { takesLocal = winner == .mine }
                    if takesLocal { part.take(&item, local) }
                }
                result.append(item)
            } else if let only = here[id] ?? there[id], old != only { result.append(only) }
        }
        return result
    }
}

/// The file in Nextcloud. Its password never leaves the iPhone, so the server only sees encrypted bytes.
enum SyncFile {
    static let folder = "Tanatl"
    static let name = "boveda.tanatlsync"
    /// A device that missed more rounds than these joins again instead of deleting.
    static let history = 500
    private static let magic = Data("TANATLS1".utf8)

    static func random(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8.random(in: .min ... .max) }) }
    static func newRev() -> String {
        random(9).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    static func next(_ content: VaultContent, base: Cloud?, theirs: Cloud?) -> Cloud {
        var known = Set<String>()
        let seen = [base, theirs].compactMap { $0 }.flatMap { $0.seen + [$0.rev] }.filter { known.insert($0).inserted }
        return Cloud(content: content, rev: newRev(), seen: Array(seen.suffix(history)))
    }

    static func seal(_ cloud: Cloud, _ state: SyncState) throws -> Data {
        let plain: Data
        do {
            plain = try VaultCodec.encode(cloud)
            // Never share something that another device could not read.
            _ = try VaultCodec.cloud(plain)
        } catch { throw Problem("La bóveda tiene datos que no se pueden sincronizar.") }
        let file = try VaultBackup.lock(plain, mark: magic, salt: state.salt, key: SymmetricKey(data: state.key))
        guard file.count <= VaultBackup.limit else { throw Problem("La bóveda es demasiado grande para sincronizarla.") }
        return file
    }

    static func salt(_ file: Data) throws -> Data {
        let data = Data(file)
        guard data.count >= 52, data.count <= VaultBackup.limit, data.prefix(8) == magic else {
            throw Problem("El archivo «\(folder)/\(name)» de Nextcloud no es una bóveda de Tanatl.")
        }
        return Data(data[8..<24])
    }

    static func open(_ file: Data, key: Data) throws -> Cloud {
        _ = try salt(file)
        guard let plain = VaultBackup.unlock(file, key: SymmetricKey(data: key)) else {
            throw Problem("La contraseña no es correcta o la bóveda de Nextcloud está dañada.")
        }
        do { return try VaultCodec.cloud(plain) } catch {
            throw Problem("Actualiza Tanatl en este iPhone para leer la bóveda de Nextcloud.")
        }
    }

    static func open(_ file: Data, _ state: SyncState) throws -> Cloud {
        guard try salt(file) == state.salt else {
            throw Problem("La bóveda de Nextcloud se creó de nuevo con otra contraseña. Deja de sincronizar aquí y vuelve a conectar.")
        }
        return try open(file, key: state.key)
    }
}

/// Someone deleted the file. Uploading it again is a decision for the person.
struct CloudMissing: Error {}

struct SyncedFile: Sendable {
    let data: Data
    let version: String
}

protocol SyncRemote: Sendable {
    func get() async throws -> SyncedFile?
    /// Writes only over that version, or only when there is no file. False when another device wrote first.
    func put(_ data: Data, over version: String?) async throws -> Bool
}

@MainActor protocol SyncLocal: AnyObject {
    var sync: SyncState? { get }
    var content: VaultContent { get }
    /// Leaves `merged` on this iPhone, with whatever changed here since `taken`, and then remembers `state`.
    func commit(taken: VaultContent, merged: VaultContent, state: SyncState) throws
}

enum VaultSync {
    private static let attempts = 5

    /// One round. It can stop at any point: the next one starts from the same `base` and reaches the same result.
    @MainActor static func round(_ local: SyncLocal, _ remote: SyncRemote, recreate: Bool = false, wait: Bool = true) async throws {
        for attempt in 1...attempts {
            try Task.checkCancellation()
            guard var state = local.sync else { throw CancellationError() }
            let mine = local.content, base = state.base
            // Nextcloud repeats the version of a file written twice in one second, so the version alone never means «nothing new».
            let file = try await remote.get()
            if file == nil, base != nil, !recreate { throw CloudMissing() }
            let theirs = try file.map { try SyncFile.open($0.data, state) }
            let merged: VaultContent
            if let theirs {
                if let base, theirs.rev == base.rev || theirs.seen.contains(base.rev) {
                    merged = VaultMerge.merge(base: base.content, mine: mine, theirs: theirs.content, winner: .mine)
                } else {
                    // An older or parallel copy does not descend from what this iPhone knows. Everything is joined and nothing is deleted.
                    merged = VaultMerge.merge(base: nil, mine: mine, theirs: theirs.content, winner: base == nil ? .theirs : .mine)
                }
            } else { merged = mine }
            var cloud = theirs ?? SyncFile.next(merged, base: base, theirs: nil)
            if theirs == nil || !VaultMerge.same(merged, cloud.content) {
                if theirs != nil { cloud = SyncFile.next(merged, base: base, theirs: theirs) }
                guard try await remote.put(try SyncFile.seal(cloud, state), over: file?.version) else {
                    if wait, attempt < attempts { try await Task.sleep(for: .milliseconds(200 * attempt + Int.random(in: 0...200))) }
                    continue
                }
            }
            state.base = cloud
            state.at = Date()
            return try local.commit(taken: mine, merged: merged, state: state)
        }
        throw Problem("Otro dispositivo está sincronizando. Inténtalo en un momento.", passing: true)
    }
}
