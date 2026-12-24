import SwiftTerm
import XCTest
@testable import Tanatl

/// The data of scripts/laboratorio.sh, which starts a real OpenSSH server.
struct Lab: Decodable {
    let puerto: Int, usuario: String, clave: String, frase: String, ecdsa: String, ed25519: String, tmux: String, escritorio: String, nube: String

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

    func testAuthorizesAnotherComputer() async throws {
        let (lab, _) = try Lab.open()
        let laptop = try SshKey.create(name: "sin usar")
        let key = try PublicSshKey("\u{FEFF}\(laptop.publicLine)  mi 'laptop'; rm \r\n")
        XCTAssertEqual(key.type, "Ed25519")
        XCTAssertEqual(key.line, "\(laptop.publicLine) mi-laptop-rm")
        XCTAssertEqual(key.fingerprint.count, 50)
        let connection = try await SshConnection.open(lab.server)
        let status = try await connection.run(try installScript(key.line))
        connection.close()
        XCTAssertEqual(status, 0)
        var other = lab.server
        other.privateKey = laptop.text
        other.password = ""
        try await SshConnection.open(other).close()

        func refused(_ text: String) -> String {
            do { _ = try PublicSshKey(text); return "aceptada" } catch { return (error as? Problem)?.text ?? "\(error)" }
        }
        let line = laptop.publicLine
        XCTAssertTrue(refused(laptop.text).contains("privada"))
        XCTAssertTrue(refused(String(line.dropLast(12))).contains("incompleta"))
        XCTAssertTrue(refused("\(line.prefix(40))\n\(line.dropFirst(40))").contains("una sola línea"))
        XCTAssertTrue(refused("command=\"id\" \(line)").contains("una sola línea"))
        XCTAssertTrue(refused("\(line)\n\(line)").contains("varias"))
        XCTAssertTrue(PublicSshKey.looksPublic(" \(line)"))
        XCTAssertFalse(PublicSshKey.looksPublic(laptop.text))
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
        let session = TerminalSession(server: lab.server, settings: HostSettings(startup: "echo inicio-$((3+4))"))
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

    // MARK: Persistent sessions

    /// Runs something on the server from another connection, as a person would from a computer.
    private func outside(_ lab: Lab, _ script: String) async throws -> Int {
        let connection = try await SshConnection.open(lab.server)
        defer { connection.close() }
        return try await connection.run("PATH=\"$PATH:/opt/homebrew/bin:/usr/local/bin\"\n\(script)\n")
    }

    /// The process of the server that holds the connection of a tab. Without it, the network is lost for that tab.
    private func signal(_ signal: String, _ name: String) -> String {
        "kill -\(signal) $(ps -o ppid= -p $(tmux list-clients -t '=\(name)' -F '#{client_pid}' | head -n 1))"
    }

    @MainActor private func screen(_ session: TerminalSession) -> String {
        String(decoding: session.view.getTerminal().getBufferAsData(), as: UTF8.self)
    }

    @MainActor private func enter(_ session: TerminalSession, _ text: String) {
        session.insert(text)
        session.send("\r")
    }

    @MainActor func testPersistentSession() async throws {
        let (lab, folder) = try Lab.open()
        _ = try await outside(lab, "tmux kill-server")
        let file = folder.appendingPathComponent("salida/inicios")
        func starts() -> Int { ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").count }
        let first = TerminalSession(server: lab.server, settings: HostSettings(startup: "echo inicio >> \(file.path)", persistent: true))
        let second = TerminalSession(server: lab.server, settings: HostSettings(startup: "tmux new -A -s otra", persistent: true), number: 2)
        defer {
            first.close()
            second.close()
        }
        first.connect()
        second.connect()
        try await wait("sesiones abiertas") { first.state == .open && second.state == .open }
        XCTAssertTrue(first.safe)
        XCTAssertNil(first.advice)
        try await wait("comando al conectar") { starts() == 1 }

        // Each tab has its own session.
        enter(first, "trabajo=$((40+2))")
        enter(first, "echo listo-$trabajo")
        try await wait("trabajo") { self.screen(first).contains("listo-42") }
        enter(second, "echo \"otra-<$trabajo>\"")
        try await wait("segunda sesión") { self.screen(second).contains("otra-<>") }

        // The network is lost. The tab returns on its own to the same shell and does not repeat the command.
        var status = try await outside(lab, signal("KILL", "tanatl"))
        XCTAssertEqual(status, 0)
        try await wait("corte") { first.retrying }
        XCTAssertTrue(first.live)
        try await wait("regreso") { first.state == .open && !first.retrying }
        enter(first, "echo sigue-$trabajo")
        try await wait("mismo trabajo") { self.screen(first).contains("sigue-42") }
        XCTAssertNil(first.advice)
        XCTAssertEqual(second.state, .open)

        // The iPhone wakes up with a connection that nobody answers.
        status = try await outside(lab, signal("STOP", "tanatl"))
        XCTAssertEqual(status, 0)
        first.awake = false
        first.awake = true
        try await wait("conexión sin respuesta") { first.retrying }
        try await wait("segundo regreso") { first.state == .open && !first.retrying }
        enter(first, "echo despierta-$trabajo")
        try await wait("mismo trabajo otra vez") { self.screen(first).contains("despierta-42") }

        // A lost tab waits while the app is not in front. When the server lost the session too, the person knows.
        second.awake = false
        status = try await outside(lab, signal("KILL", "tanatl-2") + "; tmux kill-session -t '=tanatl-2'")
        XCTAssertEqual(status, 0)
        try await wait("segundo corte") { second.retrying }
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(second.state, .ended)
        second.awake = true
        try await wait("sesión nueva") { second.state == .open }
        XCTAssertEqual(second.advice, .replaced)

        // Leaving with exit is not a loss.
        XCTAssertEqual(starts(), 1)
        enter(first, "exit")
        try await wait("salida normal") { first.state == .ended }
        XCTAssertNil(first.failure)
        XCTAssertFalse(first.live)
        first.connect()
        try await wait("sesión nueva a propósito") { first.state == .open && starts() == 2 }
        XCTAssertNil(first.advice)
    }

    @MainActor func testTellsWhenACommandEnds() async throws {
        let (lab, _) = try Lab.open()
        _ = try? await outside(lab, "tmux kill-session -t '=tanatl-7'")
        let session = TerminalSession(server: lab.server, settings: HostSettings(persistent: true), number: 7)
        var ends = 0
        session.finished = { ends += 1 }
        defer { session.close() }
        session.connect()
        try await wait("conexión") { session.state == .open }
        enter(session, "echo listo-$((40+2))")
        try await wait("la terminal") { self.screen(session).contains("listo-42") }

        session.watch()
        try await wait("saber que no hay nada") { !session.watching }
        guard case .note(let text) = session.advice else { return XCTFail("Falta la explicación") }
        XCTAssertTrue(text.hasPrefix("No hay nada corriendo"), text)
        XCTAssertEqual(ends, 0)

        // A list of commands counts as one.
        enter(session, "for n in 1 2 3 4 5 6; do sleep 1; done; echo ya-$((1+1))")
        try await Task.sleep(for: .seconds(1))
        session.watch()
        XCTAssertNil(session.advice)
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(ends, 0)
        XCTAssertTrue(session.watching)
        try await wait("el aviso") { ends == 1 }
        XCTAssertTrue(screen(session).contains("ya-2"))
        XCTAssertFalse(session.watching)

        // The connection is lost, and the command ends before the tab comes back.
        enter(session, "sleep 5")
        try await Task.sleep(for: .seconds(1))
        session.watch()
        try await Task.sleep(for: .seconds(2))
        session.awake = false
        let status = try await outside(lab, signal("KILL", "tanatl-7"))
        XCTAssertEqual(status, 0)
        try await wait("el corte") { session.retrying }
        XCTAssertTrue(session.watching)
        try await Task.sleep(for: .seconds(5))
        XCTAssertEqual(ends, 1)
        session.awake = true
        try await wait("el aviso al volver") { ends == 2 }
        XCTAssertNil(session.advice)

        // Without the bell, nothing is said.
        enter(session, "sleep 4")
        try await Task.sleep(for: .seconds(1))
        session.watch()
        session.unwatch()
        try await Task.sleep(for: .seconds(8))
        XCTAssertEqual(ends, 2)
        XCTAssertNil(session.advice)
        enter(session, "exit")
        try await wait("la salida") { session.state == .ended }
    }

    @MainActor func testServerWithoutTmux() async throws {
        let (lab, _) = try Lab.open()
        // It is a link of Homebrew on a computer that disappears after the tests.
        let hidden = lab.tmux + "-fuera"
        try FileManager.default.moveItem(atPath: lab.tmux, toPath: hidden)
        defer { try? FileManager.default.moveItem(atPath: hidden, toPath: lab.tmux) }
        let session = TerminalSession(server: lab.server, settings: HostSettings(startup: "echo inicio-$((3+4))", persistent: true))
        defer { session.close() }
        session.connect()
        try await wait("terminal normal") { session.state == .open && self.screen(session).contains("inicio-7") }
        XCTAssertFalse(session.safe)
        XCTAssertEqual(session.advice, .missing("brew install tmux"))
        session.offerInstall()
        XCTAssertEqual(session.advice, .installing)
        try await wait("comando escrito") { self.screen(session).contains("brew install tmux") }
        session.watch()
        XCTAssertFalse(session.watching)
        if case .note(let text) = session.advice { XCTAssertTrue(text.contains("sesión persistente"), text) } else { XCTFail("Falta la explicación") }
        session.press(.interrupt)
        enter(session, "kill -9 $PPID")
        try await wait("corte") { session.state == .ended }
        XCTAssertFalse(session.retrying, "Sin tmux no queda nada a lo que volver")
    }

    func testReadsWhatTheServerHas() {
        XCTAssertEqual(Tmux.found(10), .running)
        XCTAssertEqual(Tmux.found(11), .ready)
        XCTAssertEqual(Tmux.found(21), .missing("sudo apt install tmux"))
        XCTAssertEqual(Tmux.found(44), .missing("pacman -S tmux"))
        XCTAssertEqual(Tmux.found(27), .missing("brew install tmux"))
        for status in [0, 12, 20, 29, 40, 49, 127, 255] { XCTAssertEqual(Tmux.found(status), .missing(""), "\(status)") }
        XCTAssertTrue(Tmux.opensAnother("exec tmux attach"))
        XCTAssertFalse(Tmux.opensAnother("cd tmux && ls"))
    }

    @MainActor func testTabsKeepTheirNumber() {
        let terminals = Terminals()
        let server = Server(label: "Casa", address: "sftp://127.0.0.1:1", user: "ana", password: "x")
        for _ in 0..<3 { terminals.open(server, HostSettings(persistent: true)) }
        XCTAssertEqual(terminals.all.map(terminals.title), ["Casa 1", "Casa 2", "Casa 3"])
        terminals.close(terminals.all[1])
        terminals.open(server, HostSettings(persistent: true))
        XCTAssertEqual(terminals.all.map(\.number), [1, 3, 2])
        terminals.closeAll()
        terminals.open(server, HostSettings())
        XCTAssertEqual(terminals.all.map(terminals.title), ["Casa"])
        terminals.closeAll()
    }
}
