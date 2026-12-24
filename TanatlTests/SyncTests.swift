import CryptoKit
import XCTest
@testable import Tanatl

/// The file of the cloud. Like Nextcloud, it repeats the version when two writes happen in the same second.
@MainActor private final class Memory: SyncRemote {
    var data: Data?
    var version = 0
    var writes = 0
    var sameSecond: () -> Bool = { false }
    /// Runs once, right before the next write.
    var before: (() async throws -> Void)?
    var failAfterWrite = false

    func get() async throws -> SyncedFile? { data.map { SyncedFile(data: $0, version: "\"\(version)\"") } }

    func put(_ data: Data, over version: String?) async throws -> Bool {
        if let job = before {
            before = nil
            try await job()
        }
        guard version == self.data.map({ _ in "\"\(self.version)\"" }) else { return false }
        if self.data == nil || !sameSecond() { self.version += 1 }
        self.data = data
        writes += 1
        if failAfterWrite {
            failAfterWrite = false
            throw Problem("Se cortó la red.", passing: true)
        }
        return true
    }
}

@MainActor private final class Device: SyncLocal {
    var content: VaultContent
    var sync: SyncState?
    var beforeCommit: (() -> Void)?

    init(_ content: VaultContent = VaultContent(), account: CloudAccount = CloudAccount(address: "https://nube.ejemplo.com", user: "ana", password: "x"),
         salt: Data = Data(0..<16), key: Data = Data(100..<132)) {
        self.content = content
        sync = SyncState(account: account, salt: salt, key: key)
    }

    func commit(taken: VaultContent, merged: VaultContent, state: SyncState) throws {
        beforeCommit?()
        beforeCommit = nil
        let now = content
        content = VaultMerge.same(now, taken) ? merged : VaultMerge.merge(base: taken, mine: now, theirs: merged, winner: .mine)
        sync = state
    }

    func round(_ remote: SyncRemote, recreate: Bool = false) async throws {
        try await VaultSync.round(self, remote, recreate: recreate, wait: !(remote is Memory))
    }

    var names: [String] { content.servers.map(\.label).sorted() }
}

/// The same numbers for the same seed, so a failure can be repeated.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

@MainActor final class SyncTests: XCTestCase {
    private func server(_ name: String, password: String = "clave") -> Server {
        Server(label: name, address: "sftp://casa:2222/srv", user: "ana", password: password, fingerprint: "SHA256:abc")
    }

    private func problem(_ job: () async throws -> Void) async -> String {
        do {
            try await job()
            return ""
        } catch is CloudMissing { return "falta" } catch { return SshConnection.message(error) }
    }

    /// ejemplos-android.json was written by the Kotlin code of Tanatl for Android with invented data.
    func testAgreesWithAndroid() throws {
        let place = try XCTUnwrap(Bundle(for: SyncTests.self).url(forResource: "ejemplos-android", withExtension: "json"))
        let sample = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: place)) as? [String: Any])
        func vault(_ value: Any?) throws -> VaultContent? {
            guard let value, !(value is NSNull) else { return nil }
            return try VaultCodec.decode(JSONSerialization.data(withJSONObject: value))
        }
        let file = try XCTUnwrap((sample["archivo"] as? String).flatMap { Data(base64Encoded: $0) })
        let password = try XCTUnwrap(sample["clave"] as? String), content = try XCTUnwrap(vault(sample["contenido"]))
        let key = try VaultBackup.key(password, try SyncFile.salt(file)).withUnsafeBytes { Data($0) }
        let cloud = try SyncFile.open(file, key: key)
        XCTAssertEqual(cloud.content, content)
        XCTAssertEqual(cloud.rev, sample["rev"] as? String)
        XCTAssertEqual(cloud.seen, sample["seen"] as? [String])

        // Both apps must join the same changes in the same way, or two devices could correct each other forever.
        let cases = try XCTUnwrap(sample["uniones"] as? [[String: Any]])
        XCTAssertEqual(cases.count, 58)
        for (number, item) in cases.enumerated() {
            let merged = VaultMerge.merge(base: try vault(item["base"]), mine: try XCTUnwrap(vault(item["mine"])), theirs: try XCTUnwrap(vault(item["theirs"])),
                                          winner: item["winner"] as? String == "MINE" ? .mine : .theirs)
            let expected = try XCTUnwrap(vault(item["merged"]))
            XCTAssertTrue(VaultMerge.same(merged, expected), "Caso \(number)")
        }

        // Android reads this one outside of the workflow.
        guard let (_, folder) = try? Lab.open() else { return }
        let salt = SyncFile.random(16)
        let state = SyncState(account: CloudAccount(address: "", user: "", password: ""), salt: salt,
                              key: try VaultBackup.key(password, salt).withUnsafeBytes { Data($0) })
        try SyncFile.seal(SyncFile.next(content, base: cloud, theirs: nil), state).write(to: folder.appendingPathComponent("salida/iphone.tanatlsync"))
    }

    func testChangesOfBothSurvive() async throws {
        let cloud = Memory(), home = server("Casa"), old = server("Viejo")
        let phone = Device(VaultContent(servers: [home, old])), other = Device(VaultContent(servers: [server("Trabajo")]))
        try await phone.round(cloud)
        try await other.round(cloud)
        try await phone.round(cloud)
        XCTAssertEqual(phone.names, ["Casa", "Trabajo", "Viejo"])
        let writes = cloud.writes
        try await phone.round(cloud)
        try await other.round(cloud)
        XCTAssertEqual(cloud.writes, writes, "Sin cambios no se escribe nada")

        // A name here, a password there, and a deletion.
        func place(_ device: Device, _ id: String) -> Int { device.content.servers.firstIndex { $0.id == id } ?? 0 }
        phone.content.servers[place(phone, home.id)].label = "Mi casa"
        phone.content.hosts[home.id] = HostSettings(persistent: true)
        other.content.servers[place(other, home.id)].password = "nueva"
        other.content.hosts[home.id] = HostSettings(group: "Familia")
        other.content.remove(server: old.id)
        for device in [phone, other, phone] { try await device.round(cloud) }
        XCTAssertTrue(VaultMerge.same(phone.content, other.content))
        XCTAssertEqual(phone.names, ["Mi casa", "Trabajo"])
        XCTAssertEqual(phone.content.servers[place(phone, home.id)].password, "nueva")
        XCTAssertEqual(phone.content.host(home.id).group, "Familia")

        // One deletes it while the other changes it.
        phone.content.remove(server: home.id)
        other.content.servers[place(other, home.id)].label = "Casa nueva"
        for device in [phone, other, phone] { try await device.round(cloud) }
        XCTAssertEqual(phone.names, ["Casa nueva", "Trabajo"])
    }

    func testRacesAndCuts() async throws {
        let cloud = Memory(), home = server("Casa")
        let phone = Device(VaultContent(servers: [home])), other = Device()
        try await phone.round(cloud)
        try await other.round(cloud)
        let first = cloud.data

        // Another device writes in the middle.
        phone.content.servers.append(server("Uno"))
        other.content.servers.append(server("Dos"))
        cloud.before = { try await other.round(cloud) }
        try await phone.round(cloud)
        XCTAssertEqual(phone.names, ["Casa", "Dos", "Uno"])

        // The person keeps editing during the round.
        try await other.round(cloud)
        other.content.servers.append(server("Remoto"))
        try await other.round(cloud)
        phone.beforeCommit = { phone.content.servers.append(self.server("Editado")) }
        try await phone.round(cloud)
        XCTAssertEqual(phone.names, ["Casa", "Dos", "Editado", "Remoto", "Uno"])

        // The write arrived but its answer did not.
        cloud.failAfterWrite = true
        let cut = await problem { try await phone.round(cloud) }
        XCTAssertEqual(cut, "Se cortó la red.")
        try await phone.round(cloud)
        try await other.round(cloud)
        XCTAssertTrue(VaultMerge.same(phone.content, other.content))
        XCTAssertEqual(phone.names.count, 5)

        // Someone puts back an old copy in Nextcloud. It must not delete anything.
        cloud.data = first
        cloud.version += 1
        try await phone.round(cloud)
        try await other.round(cloud)
        XCTAssertEqual(phone.names.count, 5)
        XCTAssertTrue(VaultMerge.same(phone.content, other.content))

        // The file is gone.
        cloud.data = nil
        let gone = await problem { try await phone.round(cloud) }
        XCTAssertEqual(gone, "falta")
        XCTAssertEqual(phone.names.count, 5)
        try await phone.round(cloud, recreate: true)
        try await other.round(cloud)
        XCTAssertEqual(other.names.count, 5)
    }

    func testRandomHistoriesConverge() async throws {
        for seed in 1...40 as ClosedRange<UInt64> {
            var dice = Dice(state: seed)
            var seconds = Dice(state: seed &* 977)
            let cloud = Memory(), devices = [Device(), Device(), Device()]
            cloud.sameSecond = { Int.random(in: 0..<4, using: &seconds) == 0 }
            var alive = Set<String>()
            for step in 0..<60 {
                let device = devices[Int.random(in: 0..<3, using: &dice)]
                let chosen = device.content.servers.indices.randomElement(using: &dice)
                switch Int.random(in: 0..<10, using: &dice) {
                case 0...2:
                    let new = server("S\(step)")
                    alive.insert(new.id)
                    device.content.servers.append(new)
                case 3:
                    guard let chosen else { continue }
                    let id = device.content.servers[chosen].id
                    alive.remove(id)
                    device.content.remove(server: id)
                case 4: if let chosen { device.content.servers[chosen].label = "R\(step)" }
                case 5: if let chosen { device.content.hosts[device.content.servers[chosen].id, default: HostSettings()].startup = "echo \(step)" }
                case 6:
                    let other = devices[Int.random(in: 0..<3, using: &dice)]
                    cloud.before = { try await other.round(cloud) }
                    try? await device.round(cloud)
                case 7:
                    cloud.failAfterWrite = Bool.random(using: &dice)
                    try? await device.round(cloud)
                    cloud.failAfterWrite = false
                default: try await device.round(cloud)
                }
            }
            cloud.before = nil
            for device in devices + devices { try await device.round(cloud) }
            for device in devices { XCTAssertTrue(VaultMerge.same(device.content, devices[0].content), "Semilla \(seed)") }
            XCTAssertTrue(alive.isSubset(of: devices[0].content.servers.map(\.id)), "Semilla \(seed)")
        }
    }

    func testTheFileRevealsNothing() async throws {
        let hidden = "no-se-debe-ver", cloud = Memory(), phone = Device(VaultContent(servers: [server("Casa", password: hidden)]))
        try await phone.round(cloud)
        let file = try XCTUnwrap(cloud.data)
        for word in [hidden, "Casa", "sftp", "ana"] { XCTAssertNil(file.range(of: Data(word.utf8)), word) }

        cloud.data?[file.count / 2] ^= 1
        let altered = await problem { try await phone.round(cloud) }
        XCTAssertTrue(altered.contains("no es correcta"), altered)
        cloud.data = Data("otra cosa".utf8)
        let strange = await problem { try await phone.round(cloud) }
        XCTAssertTrue(strange.contains("no es una bóveda de Tanatl"), strange)
        // Created again with another password.
        cloud.data = nil
        try await Device(salt: Data(repeating: 9, count: 16)).round(cloud)
        let another = await problem { try await phone.round(cloud) }
        XCTAssertTrue(another.contains("otra contraseña"), another)
        XCTAssertEqual(phone.names, ["Casa"])

        let state = try XCTUnwrap(phone.sync), copy = try JSONDecoder().decode(SyncState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(copy.base, state.base)
        XCTAssertEqual(copy.key, state.key)
        XCTAssertEqual(copy.account, state.account)
    }

    func testAddressesOfNextcloud() throws {
        XCTAssertEqual(try Nextcloud(" nube.ejemplo.com/ ").base.absoluteString, "https://nube.ejemplo.com")
        XCTAssertEqual(try Nextcloud("https://ejemplo.com:8443/nube").place(["remote.php", "dav", "Ana López"]).absoluteString,
                       "https://ejemplo.com:8443/nube/remote.php/dav/Ana%20L%C3%B3pez")
        for wrong in ["", "http://nube.ejemplo.com", "https://", "https://nube.ejemplo.com/?a=b"] { XCTAssertThrowsError(try Nextcloud(wrong), wrong) }
    }

    /// The whole conversation with the cloud of scripts/nube.mjs, over HTTPS.
    func testTalksWithNextcloud() async throws {
        let (lab, _) = try Lab.open()
        let cloud = try Nextcloud(lab.nube)
        let challenge = try await cloud.begin()
        let early = try await cloud.poll(challenge)
        XCTAssertNil(early)
        // The person authorizes it on the page.
        var press = URLRequest(url: challenge.login)
        press.httpMethod = "POST"
        _ = try await URLSession.shared.data(for: press)
        let answer = try await cloud.poll(challenge)
        let account = try await cloud.identified(XCTUnwrap(answer))
        XCTAssertEqual(account.uid, "ana")

        let vault = CloudVault(account: account)
        try await vault.delete()
        let nothing = try await vault.get()
        XCTAssertNil(nothing)
        let created = try await vault.put(Data("uno".utf8), over: nil)
        XCTAssertTrue(created)
        let twice = try await vault.put(Data("dos".utf8), over: nil)
        XCTAssertFalse(twice)
        let read = try await vault.get()
        let file = try XCTUnwrap(read)
        XCTAssertEqual(file.data, Data("uno".utf8))
        let stale = try await vault.put(Data("dos".utf8), over: "\"otra\"")
        XCTAssertFalse(stale)
        let current = try await vault.put(Data("dos".utf8), over: file.version)
        XCTAssertTrue(current)
        try await vault.delete()

        let devices = (0..<3).map { Device(VaultContent(servers: [server("Equipo \($0)")]), account: account) }
        for device in devices + devices { try await device.round(vault) }
        XCTAssertEqual(devices[0].names, ["Equipo 0", "Equipo 1", "Equipo 2"])
        try await vault.delete()
        await vault.revoke()
        let revoked = await problem { _ = try await vault.get() }
        XCTAssertTrue(revoked.contains("ya no acepta el acceso"), revoked)
    }
}
