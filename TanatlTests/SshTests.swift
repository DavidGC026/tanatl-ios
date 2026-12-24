import SwiftTerm
import XCTest
@testable import Tanatl

/// The data of scripts/laboratorio.sh, which starts a real OpenSSH server.
struct Lab: Decodable {
    let puerto: Int, usuario: String, clave: String, frase: String, ecdsa: String, ed25519: String

    static func open() throws -> (Lab, URL) {
        guard let path = ProcessInfo.processInfo.environment["TANATL_LAB"] else { throw XCTSkip("Necesita scripts/laboratorio.sh") }
        let folder = URL(fileURLWithPath: path)
        return (try JSONDecoder().decode(Lab.self, from: Data(contentsOf: folder.appendingPathComponent("datos.json"))), folder)
    }

    var server: Server {
        Server(label: "Prueba", address: "sftp://127.0.0.1:\(puerto)", user: usuario, password: clave, fingerprint: ecdsa)
    }
}

final class SshTests: XCTestCase {
    private func problem(_ job: () async throws -> Void) async -> String {
        do {
            try await job()
            return ""
        } catch { return SshConnection.message(error) }
    }

    func testKeysFromSshKeygen() throws {
        let (lab, folder) = try Lab.open()
        for name in ["ed25519", "ed25519-frase", "ecdsa256-frase", "ecdsa384", "ecdsa521-cbc-frase", "ecdsa256-pem", "ecdsa384-pkcs8"] {
            let file = folder.appendingPathComponent("llaves/\(name)")
            let text = try String(contentsOf: file, encoding: .utf8)
            let known = try String(contentsOf: file.appendingPathExtension("pub"), encoding: .utf8).split(separator: " ").prefix(2).joined(separator: " ")
            let phrase = name.hasSuffix("frase") ? lab.frase : ""
            XCTAssertEqual(try SshKey.read(text, phrase: phrase).publicLine, known, name)
            XCTAssertEqual(try SshKey.read("\u{FEFF}" + text.replacingOccurrences(of: "\n", with: "\r\n"), phrase: phrase).publicLine, known, name)
            if !phrase.isEmpty {
                XCTAssertThrowsError(try SshKey.read(text, phrase: ""), name)
                XCTAssertThrowsError(try SshKey.read(text, phrase: phrase + "x"), name)
            }
            XCTAssertThrowsError(try SshKey.read(known, phrase: ""), name)
        }
        let rsa = try String(contentsOf: folder.appendingPathComponent("llaves/rsa"), encoding: .utf8)
        XCTAssertThrowsError(try SshKey.read(rsa, phrase: "")) { XCTAssertTrue(($0 as? Problem)?.text.contains("RSA") == true) }
    }

    func testCreatesKeys() throws {
        let key = try SshKey.create(name: "Mi iPhone de casa")
        XCTAssertEqual(key.type, "Ed25519")
        XCTAssertEqual(try SshKey.read(key.text, phrase: "").publicLine, key.publicLine)
        XCTAssertTrue(key.line.hasSuffix(" Mi-iPhone-de-casa"))
        guard let (_, folder) = try? Lab.open() else { return }
        // The workflow reads this one with ssh-keygen.
        try key.text.write(to: folder.appendingPathComponent("salida/creada"), atomically: true, encoding: .utf8)
        try (key.publicLine + "\n").write(to: folder.appendingPathComponent("salida/creada.pub"), atomically: true, encoding: .utf8)
    }

    func testVerifiesTheServerFirst() async throws {
        let (lab, _) = try Lab.open()
        // Android asks for this same key first. See scripts/preparar-dependencias.sh.
        let print = try await SshConnection.fingerprint(of: lab.server)
        XCTAssertEqual(print, lab.ecdsa)
        XCTAssertNotEqual(print, lab.ed25519)
        var server = lab.server
        server.fingerprint = "SHA256:" + String(repeating: "a", count: 43)
        let text = await problem { try await SshConnection.open(server).close() }
        XCTAssertTrue(text.hasPrefix("Cambió la huella SSH."), text)
    }

    func testLoginErrors() async throws {
        let (lab, _) = try Lab.open()
        try await SshConnection.open(lab.server).close()
        var server = lab.server
        server.password = "otra"
        var text = await problem { try await SshConnection.open(server).close() }
        XCTAssertTrue(text.hasPrefix("No se aceptó el usuario o la contraseña."), text)
        server.privateKey = try SshKey.create(name: "x").text
        server.password = ""
        text = await problem { try await SshConnection.open(server).close() }
        XCTAssertTrue(text.hasPrefix("El servidor no aceptó la llave."), text)
        server = lab.server
        server.address = "sftp://127.0.0.1:2223"
        let start = Date()
        text = await problem { try await SshConnection.open(server).close() }
        XCTAssertTrue(text.hasPrefix("El servidor rechazó la conexión."), text)
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
        server.address = "sftp://no-existe.invalid"
        text = await problem { try await SshConnection.open(server).close() }
        XCTAssertTrue(text.hasPrefix("No se encontró el servidor."), text)
    }

    func testInstallsKeyOnce() async throws {
        let (lab, _) = try Lab.open()
        let key = try SshKey.create(name: "Llave instalada")
        let connection = try await SshConnection.open(lab.server)
        for _ in 0..<2 {
            let status = try await connection.run(try installScript(key.line))
            XCTAssertEqual(status, 0)
        }
        let body = key.publicLine.split(separator: " ")[1]
        let count = try await connection.run("exit $(grep -cF '\(body)' ~/.ssh/authorized_keys)\n")
        XCTAssertEqual(count, 1)
        connection.close()
        var server = lab.server
        server.privateKey = key.text
        server.password = ""
        try await SshConnection.open(server).close()
    }

    @MainActor private func wait(_ what: String, seconds: Double = 20, _ ready: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !ready() {
            if Date() > end { throw Problem("No pasó a tiempo: \(what)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @MainActor func testShell() async throws {
        let (lab, _) = try Lab.open()
        let connection = try await SshConnection.open(lab.server)
        var output: [UInt8] = []
        var end: String??
        let shell = try await connection.shell(columns: 91, rows: 33, received: { output += $0 }, ended: { end = .some($0) })
        func text() -> String { String(decoding: output, as: UTF8.self) }
        shell.write(Array("stty size; echo $TERM; echo eñe-$((40+2))\r".utf8))
        try await wait("tamaño y texto") { text().contains("33 91") && text().contains("xterm-256color") && text().contains("eñe-42") }
        shell.resize(columns: 120, rows: 40)
        shell.write(Array("stty size\r".utf8))
        try await wait("cambio de tamaño") { text().contains("40 120") }

        // More than the SSH window, so it also checks that reading continues.
        output = []
        shell.write(Array("seq 1 700000; echo fin-$((1+1))\r".utf8))
        try await wait("salida larga", seconds: 90) { output.count > 4_700_000 && text().contains("fin-2") }
        XCTAssertTrue(text().contains("\r\n699999\r\n700000\r\n"))

        shell.write(Array("exit\r".utf8))
        try await wait("salida normal") { end != nil }
        XCTAssertEqual(end, .some(nil))
        connection.close()
    }

    @MainActor func testSessionReconnects() async throws {
        let (lab, _) = try Lab.open()
        let session = TerminalSession(server: lab.server, startup: "echo inicio-$((3+4))")
        func screen() -> String { String(decoding: session.view.getTerminal().getBufferAsData(), as: UTF8.self) }
        session.connect()
        try await wait("primera conexión") { session.state == .open && screen().contains("inicio-7") }
        // The server ends its side as when the network is lost.
        session.insert("kill -9 $PPID")
        session.send("\r")
        try await wait("corte") { session.state == .ended }
        session.connect()
        try await wait("segunda conexión") { session.state == .open }
        session.run(Snippet(name: "x", command: "echo comando-$((5*5))", run: true))
        try await wait("comando guardado") { screen().contains("comando-25") }
        session.press(.interrupt)
        session.send("exit\r")
        try await wait("cierre normal") { session.state == .ended }
        XCTAssertNil(session.failure)
        session.close()
    }
}
