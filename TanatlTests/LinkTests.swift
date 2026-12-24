import XCTest
@testable import Tanatl

final class LinkTests: XCTestCase {
    private static let print = "R5YAIp7eWcJ3k5nJ7mqjI0V8yTqv3T8o2n1aB4cD5eE"
    /// The bytes 0 to 31, as in the tests of Tanatl para PC and Tanatl para Android.
    private static let seed = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"

    private func code(_ changes: [String: Any] = [:]) throws -> String {
        var all: [String: Any] = ["v": 1, "id": "ejemplo123", "name": "pc", "user": "ana", "at": ["192.0.2.7", "fd7a::1"], "port": 22,
                                  "host": [LinkTests.print], "key": LinkTests.seed, "until": 1]
        all.merge(changes) { $1 }
        return "tanatl-pc:" + String(decoding: try JSONSerialization.data(withJSONObject: all), as: UTF8.self)
    }

    private func refused(_ text: String) -> String {
        do { _ = try PcOffer(text); return "aceptado" } catch { return (error as? Problem)?.text ?? "\(error)" }
    }

    func testReadsTheCode() throws {
        let offer = try PcOffer(" \n" + code() + "\n")
        XCTAssertEqual(offer.name, "pc")
        XCTAssertEqual(offer.addresses, ["192.0.2.7", "fd7a::1"])
        XCTAssertEqual(offer.prints, ["SHA256:" + LinkTests.print])
        XCTAssertEqual(try PcOffer(code(["name": "  "])).name, "PC")
        let line = try SshKey.read(offer.key, phrase: "").publicLine
        XCTAssertEqual(line, "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAOhB7/zzhC+HXDdGOdLwJln5NYwm6UNXx3chmQSVTG4")
        XCTAssertEqual(linkCode(offer.id, line), "906493")
        XCTAssertNotEqual(linkCode("ejemplo124", line), "906493")

        XCTAssertTrue(refused("https://ejemplo.com").hasPrefix("Este código no es"))
        XCTAssertTrue(refused(try code(["v": 2, "at": 5])).hasPrefix("Actualiza Tanatl"))
        XCTAssertTrue(refused(String(try code().dropLast(9))).hasPrefix("El código está incompleto"))
        let wrong: [[String: Any]] = [["id": "corto"], ["id": "con espacio 123"], ["user": ""], ["user": "a:b"], ["user": "a\u{202E}b"], ["at": [String]()],
                                      ["at": ["casa/otra"]], ["at": ["casa:2222"]], ["at": ["a@b"]], ["port": 0], ["port": 70000], ["host": [String]()],
                                      ["host": ["AAAA"]], ["key": "AAAA"], ["key": "no es base64"], ["name": "a\nb"]]
        for change in wrong { XCTAssertTrue(refused(try code(change)).hasPrefix("El código está incompleto"), "\(change)") }
    }

    func testAComputerIsNotRepeated() throws {
        let home = "0b9c5a4e-0000-4000-8000-000000000001"
        let known = Server(id: home, label: "Mi laptop", address: "sftp://192.168.1.20", user: "ana", password: "x", fingerprint: "SHA256:a")
        let other = Server(id: "0b9c5a4e-0000-4000-8000-000000000002", label: "Otra", address: "sftp://192.168.1.21", user: "eva", password: "x", fingerprint: "SHA256:a")
        var content = VaultContent(hosts: [home: HostSettings(group: "Casa", startup: "ls")], servers: [other, known])
        let key = try SshKey.create(name: "Llave de pc")
        let new = Server(label: "pc", address: "sftp://192.0.2.7", user: "ana", password: "", fingerprint: "SHA256:a", privateKey: key.text)
        let saved = LinkedPc(server: new, key: key, persistent: true, desktop: false).save(in: &content)
        XCTAssertEqual(content.servers.count, 2)
        XCTAssertEqual(content.servers[1], saved)
        XCTAssertEqual([saved.id, saved.label, saved.address, saved.password, saved.privateKey], [home, "Mi laptop", "sftp://192.0.2.7", "", key.text])
        XCTAssertEqual(content.host(home), HostSettings(group: "Casa", startup: "ls", persistent: true))
        XCTAssertEqual(content.keys, [key])

        var stranger = new
        stranger.fingerprint = "SHA256:b"
        _ = LinkedPc(server: stranger, key: key, persistent: false, desktop: false).save(in: &content)
        XCTAssertEqual(content.servers.count, 3)
        XCTAssertFalse(content.host(stranger.id).persistent)
        // What was saved is what Android reads.
        XCTAssertEqual(try VaultCodec.decode(VaultCodec.encode(content)).servers, content.servers)
    }

    // MARK: Against scripts/tanatl-pc.sh

    private func offered(_ folder: URL, _ changes: [String: Any] = [:]) throws -> PcOffer {
        let text = try String(contentsOf: folder.appendingPathComponent("codigo.txt"), encoding: .utf8)
        var all = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.dropFirst("tanatl-pc:".count).utf8)) as? [String: Any])
        all.merge(changes) { $1 }
        return try PcOffer("tanatl-pc:" + String(decoding: JSONSerialization.data(withJSONObject: all), as: UTF8.self))
    }

    @MainActor private func problem(_ offer: PcOffer, _ device: String) async -> String {
        do {
            _ = try await PcLink.ask(offer, device: device) { _ in }
            return "aceptado"
        } catch { return SshConnection.message(error) }
    }

    @MainActor func testLinksWithAComputer() async throws {
        let (lab, folder) = try Lab.open()
        let offer = try offered(folder)
        var numbers: [String] = []
        let start = Date()
        let pc = try await PcLink.ask(offer, device: "iPhone «de» prueba/1") { numbers.append($0) }
        // The first address never answers, and the second one does not wait for it.
        XCTAssertLessThan(Date().timeIntervalSince(start), 11)
        XCTAssertEqual(numbers, [linkCode(offer.id, pc.key.publicLine)])
        XCTAssertEqual(pc.server.address, "sftp://127.0.0.1:2224")
        XCTAssertEqual(pc.server.fingerprint, offer.prints.first)
        XCTAssertEqual(pc.key.name, "Llave de PC de prueba")
        XCTAssertTrue(pc.persistent && pc.desktop)
        XCTAssertNotEqual(pc.server.privateKey, offer.key)
        let request = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("salida/enlace.json"))) as? [String: Any]
        XCTAssertEqual(request?["name"] as? String, "iPhone «de» prueba/1")
        XCTAssertEqual(request?["key"] as? String, pc.key.publicLine)
        XCTAssertEqual(request?["v"] as? Int, 1)
        let connection = try await SshConnection.open(pc.server)
        let status = try await connection.run("exit 7\n")
        connection.close()
        XCTAssertEqual(status, 7)
        XCTAssertEqual(pc.server.user, lab.usuario)
    }

    @MainActor func testRefusedLinks() async throws {
        let (lab, folder) = try Lab.open()
        let here: [String: Any] = ["at": ["127.0.0.1"]]
        var text = await problem(try offered(folder, here), "Rechazado")
        XCTAssertEqual(text, "Se rechazó la conexión en PC de prueba.")
        text = await problem(try offered(folder, here), "Se cierra")
        XCTAssertTrue(text.hasPrefix("La PC cerró la conexión."), text)
        text = await problem(try offered(folder, ["at": ["127.0.0.1"], "key": LinkTests.seed]), "x")
        XCTAssertTrue(text.hasPrefix("El código venció o ya se usó."), text)
        // Another computer answers in that address. It receives nothing.
        text = await problem(try offered(folder, ["at": ["127.0.0.1"], "port": lab.puerto]), "x")
        XCTAssertTrue(text.hasPrefix("En esa dirección respondió otro equipo."), text)
        text = await problem(try offered(folder, ["at": ["127.0.0.1"], "port": 2223]), "x")
        XCTAssertTrue(text.hasPrefix("No se pudo llegar a PC de prueba."), text)
    }

    @MainActor func testLeavingTellsTheComputer() async throws {
        let (_, folder) = try Lab.open()
        let left = folder.appendingPathComponent("salida/enlace-cancelado")
        let offer = try offered(folder, ["at": ["127.0.0.1"]])
        var asked = false
        let task = Task { try await PcLink.ask(offer, device: "Espera") { _ in asked = true } }
        for _ in 0..<200 where !asked { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(asked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.path))
        task.cancel()
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: left.path) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: left.path))
        if case .success = await task.result { XCTFail("Se canceló") }
    }
}
