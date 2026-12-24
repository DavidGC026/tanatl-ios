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

    private static func place() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent("Boveda", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The key never leaves this iPhone, so a copy of the file in iCloud would be useless.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder.appendingPathComponent("boveda.bin")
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

    static func clear() throws { try FileManager.default.removeItem(at: try place()) }
}

/// Everything stays in memory only while the vault is open.
@MainActor final class Vault: ObservableObject {
    enum Phase: Equatable { case locked, opening, open, broken(String) }

    @Published private(set) var phase = Phase.locked
    @Published private(set) var content = VaultContent()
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
            let (key, content) = try await Task.detached { try VaultFile.open(context) }.value
            self.key = key
            self.content = content
            leftAt = nil
            phase = .open
        } catch { phase = .broken(SshConnection.message(error)) }
    }

    func lock() {
        key = nil
        content = VaultContent()
        phase = .locked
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

    /// Only for a vault that this iPhone cannot open any more.
    func clear() {
        do {
            try VaultFile.clear()
            lock()
        } catch { phase = .broken("No se pudo vaciar la bóveda.") }
    }
}
