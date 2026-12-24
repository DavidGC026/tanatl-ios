import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// The key of the vault. The Keychain gives it only after Face ID, Touch ID or the code of the iPhone.
private enum DeviceKey {
    private static let place: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.dvguzman.tanatl.boveda",
                                                 kSecAttrAccount: "v1", kSecUseDataProtectionKeychain: true]

    static func read(_ context: LAContext) throws -> SymmetricKey? {
        var query = place
        query[kSecReturnData] = true
        query[kSecUseAuthenticationContext] = context
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data, data.count == 32 else {
            throw Problem("El iPhone no entregó la clave de la bóveda (\(status)). Vuelve a intentar.")
        }
        return SymmetricKey(data: data)
    }

    static func create(_ context: LAContext) throws -> SymmetricKey {
        let key = SymmetricKey(size: .bits256)
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, nil) else {
            throw Problem("El iPhone no pudo proteger la bóveda.")
        }
        SecItemDelete(place as CFDictionary)
        var item = place
        item[kSecAttrAccessControl] = access
        item[kSecUseAuthenticationContext] = context
        item[kSecValueData] = key.withUnsafeBytes { Data($0) }
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Problem("El iPhone no pudo guardar la clave de la bóveda (\(status)).") }
        return key
    }
}

/// The whole vault is one encrypted file, so an interrupted write keeps the previous one whole.
private enum VaultFile {
    private static let mark = Data("com.dvguzman.tanatl.boveda.v1".utf8)
    private static let syncMark = Data("com.dvguzman.tanatl.sincronia.v1".utf8)

    private static func place(_ name: String = "boveda.bin") throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent("Boveda", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The key never leaves this iPhone, so a copy of the file in iCloud would be useless.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder.appendingPathComponent(name)
    }

    static func open(_ context: LAContext) throws -> (SymmetricKey, VaultContent) {
        let place = try place()
        guard FileManager.default.fileExists(atPath: place.path) else { return (try DeviceKey.create(context), VaultContent()) }
        guard let key = try DeviceKey.read(context) else {
            throw Problem("Este iPhone ya no tiene la clave de la bóveda. Pasa si instalaste Tanatl con otro Apple ID. Vacíala y restaura tu respaldo.")
        }
        do {
            let box = try AES.GCM.SealedBox(combined: Data(contentsOf: place))
            return (key, try VaultCodec.decode(AES.GCM.open(box, using: key, authenticating: mark)))
        } catch { throw Problem("No se pudo abrir la bóveda en este iPhone.") }
    }

    static func save(_ content: VaultContent, _ key: SymmetricKey) throws {
        let plain = try VaultCodec.encode(content)
        do {
            // Never write something that could not be read later.
            _ = try VaultCodec.decode(plain)
            guard let sealed = try AES.GCM.seal(plain, using: key, authenticating: mark).combined else { throw Problem("") }
            try sealed.write(to: try place(), options: [.atomic, .completeFileProtection])
        } catch { throw Problem("No se pudo guardar la bóveda cifrada.") }
    }

    /// Uses the same key, so it is lost together with the vault. An empty vault must never look like one where everything was deleted.
    static func sync(_ key: SymmetricKey) -> SyncState? {
        guard let place = try? place("sincronia.bin"), let data = try? Data(contentsOf: place),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key, authenticating: syncMark) else { return nil }
        return try? JSONDecoder().decode(SyncState.self, from: plain)
    }

    static func save(_ state: SyncState?, _ key: SymmetricKey) throws {
        do {
            let place = try place("sincronia.bin")
            guard let state else {
                if FileManager.default.fileExists(atPath: place.path) { try FileManager.default.removeItem(at: place) }
                return
            }
            guard let sealed = try AES.GCM.seal(try JSONEncoder().encode(state), using: key, authenticating: syncMark).combined else { throw Problem("") }
            try sealed.write(to: place, options: [.atomic, .completeFileProtection])
        } catch { throw Problem("No se pudo guardar el estado de la sincronización.") }
    }

    static func clear() throws {
        let sync = try place("sincronia.bin")
        if FileManager.default.fileExists(atPath: sync.path) { try FileManager.default.removeItem(at: sync) }
        try FileManager.default.removeItem(at: try place())
    }
}

/// Everything stays in memory only while the vault is open.
@MainActor final class Vault: ObservableObject {
    enum Phase: Equatable { case locked, opening, open, broken(String) }

    @Published private(set) var phase = Phase.locked
    @Published private(set) var content = VaultContent()
    /// Nil when this iPhone does not share its vault.
    @Published private(set) var sync: SyncState?
    /// Why the last attempt did not open the vault.
    @Published private(set) var hint: String?
    private var key: SymmetricKey?
    private var leftAt: ContinuousClock.Instant?
    private static let relock = Duration.seconds(5 * 60)

    func unlock() async {
        guard phase != .open, phase != .opening else { return }
        phase = .opening
        hint = nil
        let context = LAContext()
        var problem: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            hint = "Activa un código en Ajustes → Face ID y código. Tanatl lo usa para cifrar tus servidores."
            phase = .locked
            return
        }
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Abre la bóveda con tus servidores y llaves.") else {
                phase = .locked
                return
            }
        } catch {
            phase = .locked
            return
        }
        do {
            let (key, content, sync) = try await Task.detached {
                let (key, content) = try VaultFile.open(context)
                return (key, content, VaultFile.sync(key))
            }.value
            self.key = key
            self.content = content
            self.sync = sync
            leftAt = nil
            phase = .open
        } catch { phase = .broken(SshConnection.message(error)) }
    }

    func lock() {
        key = nil
        phase = .locked
        content = VaultContent()
        sync = nil
    }

    func left() { if phase == .open, leftAt == nil { leftAt = .now } }

    /// Returns true when the vault was closed because too much time passed.
    func returned() -> Bool {
        defer { leftAt = nil }
        guard phase == .open, let leftAt, ContinuousClock.now - leftAt > Vault.relock else { return false }
        lock()
        return true
    }

    func change(_ edit: (inout VaultContent) throws -> Void) throws {
        guard phase == .open, let key else { throw Problem("La bóveda está bloqueada.") }
        var next = content
        try edit(&next)
        try VaultFile.save(next, key)
        content = next
    }

    /// Whether something changed here that the other devices do not have.
    var unshared: Bool {
        guard let sync else { return false }
        return sync.base.map { !VaultMerge.same(content, $0.content) } ?? true
    }

    func set(sync state: SyncState?) throws {
        guard phase == .open, let key else { throw Problem("La bóveda está bloqueada.") }
        // The key only stays when there is a vault, and an empty one may not have been saved yet.
        if sync == nil { try VaultFile.save(content, key) }
        try VaultFile.save(state, key)
        sync = state
    }

    /// Only for a vault that this iPhone cannot open any more.
    func clear() {
        do {
            try VaultFile.clear()
            lock()
        } catch { phase = .broken("No se pudo vaciar la bóveda.") }
    }
}

extension Vault: SyncLocal {
    func commit(taken: VaultContent, merged: VaultContent, state: SyncState) throws {
        // It was locked, turned off or connected again in the meantime. The next round reaches the same result.
        guard phase == .open, let current = sync, current.salt == state.salt, current.account == state.account else { return }
        let now = content
        let target = VaultMerge.same(now, taken) ? merged : VaultMerge.merge(base: taken, mine: now, theirs: merged, winner: .mine)
        if !VaultMerge.same(now, target) { try change { $0 = target } }
        try set(sync: state)
    }
}

/// One round at a time. It runs when the vault opens, when the app returns and after each change.
@MainActor final class Syncing: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var problem: String?
    /// The file is no longer in Nextcloud.
    @Published private(set) var missing = false
    private var again = false

    func start(_ vault: Vault) { Task { await run(vault) } }

    /// Returns why it failed, or nil.
    @discardableResult func run(_ vault: Vault, recreate: Bool = false) async -> String? {
        guard vault.sync != nil else { return nil }
        if running {
            again = true
            return nil
        }
        running = true
        repeat {
            again = false
            guard let account = vault.sync?.account else { break }
            do {
                try await VaultSync.round(vault, CloudVault(account: account), recreate: recreate)
                problem = nil
                missing = false
            } catch is CancellationError {
            } catch is CloudMissing {
                missing = true
                problem = "La bóveda ya no está en Nextcloud. Este iPhone conserva la suya."
            } catch {
                missing = false
                problem = SshConnection.message(error)
            }
        } while again
        running = false
        return problem
    }

    /// Waits for the round in progress.
    func settle() async { while running { try? await Task.sleep(for: .milliseconds(100)) } }

    /// For the person, who waits for the answer.
    func now(_ vault: Vault, recreate: Bool = false) async -> String? {
        await settle()
        return await run(vault, recreate: recreate)
    }

    func forget() {
        problem = nil
        missing = false
    }
}
