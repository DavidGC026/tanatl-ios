import XCTest
import zlib
@testable import Tanatl

final class DesktopTests: XCTestCase {
    private func two(_ value: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)] }
    private func four(_ value: Int) -> [UInt8] { two(value >> 16) + two(value) }

    /// What the app says to a server that sends these bytes and ends.
    private func failure(_ bytes: [UInt8], password: String = "") -> Error? {
        let queue = ByteQueue()
        queue.feed(bytes)
        queue.end()
        let rfb = Rfb(queue, screen: DesktopPicture()) { _ in }
        do {
            try rfb.greet("RFB 003.008\n", password)
            try rfb.follow()
        } catch { return error }
    }

    private func text(_ error: Error?) -> String { (error as? Problem)?.text ?? "\(String(describing: error))" }

    func testRejectsBrokenPictures() {
        func packed(_ bytes: [UInt8]) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: 200), size = uLongf(200)
            XCTAssertEqual(compress(&out, &size, bytes, uLong(bytes.count)), Z_OK)
            return four(Int(size)) + out.prefix(Int(size))
        }
        func picture(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ kind: Int, _ rest: [UInt8] = []) -> Error? {
            let hello: [[UInt8]] = [[1, 1], four(0), two(20), two(10), [UInt8](repeating: 0, count: 16), four(0)]
            let area: [[UInt8]] = [[0, 0], two(1), two(x), two(y), two(w), two(h), four(kind), rest]
            return failure(Array((hello + area).joined()))
        }
        let cases = [
            picture(15, 0, 6, 1, 0), picture(0, 0, 5, 5, 1, two(16) + two(0)), picture(0, 0, 4, 4, 77),
            picture(0, 0, 4, 4, 5, [8, 1, 0x33, 0x11]), picture(0, 0, 4, 4, 16, four(3) + [1, 2, 3]),
            picture(0, 0, 4, 4, 16, packed([128, 1, 2, 3, 200])), picture(0, 0, 4, 4, 16, packed([131, 1, 2, 3, 1, 2, 3, 1, 2, 3, 5])),
            picture(0, 0, 4, 4, 16, packed([3, 1, 2, 3, 1, 2, 3, 1, 2, 3, 255])), picture(0, 0, 4, 4, 16, packed([1, 1])),
            picture(0, 0, 4, 4, 16, packed([17])), picture(0, 0, 900, 900, -239)
        ]
        for (index, error) in cases.enumerated() { XCTAssertEqual(text(error), "El escritorio envió datos que Tanatl no entiende.", "caso \(index)") }
        XCTAssertTrue(text(picture(0, 0, 9000, 9000, -223)).contains("demasiado grande"))
        // The channel ended in the middle.
        XCTAssertTrue(picture(0, 0, 4, 4, 0, [1]) is ChannelEnded)
    }

    func testPasswordsAndRefusals() throws {
        XCTAssertTrue(text(failure([1, 19])).contains("contraseña VNC"))
        XCTAssertTrue(text(failure([2, 30, 35])).contains("La Mac"))
        XCTAssertTrue(text(failure([0, 0, 0, 0, 8] + Array("Too many".utf8))).contains("bloqueó los intentos"))
        XCTAssertEqual((failure([1, 2]) as? DesktopPassword)?.wrong, false)
        let challenge = [UInt8](repeating: 0, count: 16)
        let refused: [[UInt8]] = [[1, 2], challenge, four(1), four(5), Array("wrong".utf8)]
        XCTAssertEqual((failure(Array(refused.joined()), password: "x") as? DesktopPassword)?.wrong, true)
        // Calculated with OpenSSL.
        XCTAssertEqual(try Rfb.answer(challenge, "secreto1").map { String(format: "%02x", $0) }.joined(), "e9cdbf7902abe717e9cdbf7902abe717")
        XCTAssertEqual(try Rfb.answer(challenge, "secreto12345"), try Rfb.answer(challenge, "secreto1"))
        XCTAssertEqual(["RFB 003.003\n", "RFB 003.007\n", "RFB 003.008\n", "RFB 003.889\n", "RFB 004.001\n", "RFB 003.005\n"].map(Rfb.version), [3, 7, 8, 8, 8, 3])
        XCTAssertNil(Rfb.version("SSH-2.0-Open"))
        let scalars: [Unicode.Scalar] = ["ñ", "€", "\n", "A"]
        XCTAssertEqual(scalars.map(KeySymbol.of), [0xF1, 0x10020AC, KeySymbol.enter, 0x41])
    }

    func testShowsAndFollowsThePartThatMatters() {
        var port = Viewport()
        port.desktop(1280, 720)
        port.resize(CGSize(width: 390, height: 700), around: .zero)
        XCTAssertTrue(port.fits)
        XCTAssertEqual(port.scale, 390 / 1280, accuracy: 0.0001)
        let middle = port.toDesktop(CGPoint(x: 195, y: 350))
        XCTAssertEqual(middle.x, 640, accuracy: 0.01)
        XCTAssertEqual(middle.y, 360, accuracy: 0.01)
        XCTAssertEqual(port.toDesktop(CGPoint(x: -50, y: 10)), .zero)
        port.zoom(3, at: CGPoint(x: 195, y: 350))
        XCTAssertFalse(port.fits)
        // What was under the fingers stays there, and the edges never enter the view.
        XCTAssertEqual(port.toDesktop(CGPoint(x: 195, y: 350)).x, 640, accuracy: 0.5)
        port.pan(100_000, 0)
        XCTAssertEqual(port.x, 0)
        port.follow(CGPoint(x: 1279, y: 700))
        XCTAssertTrue((0...390).contains(port.x + 1279 * port.scale))
        port.zoom(0.01, at: .zero)
        XCTAssertTrue(port.fits)
        // In landscape the keyboard leaves little room: the desktop keeps its size and comes back whole.
        port.resize(CGSize(width: 800, height: 340), around: CGPoint(x: 640, y: 360))
        let whole = port.scale
        port.resize(CGSize(width: 800, height: 90), around: CGPoint(x: 640, y: 360))
        XCTAssertEqual(port.scale, whole, accuracy: 0.0001)
        XCTAssertTrue((0...90).contains(port.y + 360 * port.scale))
        port.resize(CGSize(width: 800, height: 340), around: CGPoint(x: 640, y: 360))
        XCTAssertTrue(port.fits)
    }

    @MainActor private func wait(_ what: String, seconds: Double = 25, _ ready: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !ready() {
            guard Date() < end else { return XCTFail("Se acabó el tiempo: \(what)") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// The one that Tanatl shares on a computer arrives by a program and not by a port. It has no password.
    @MainActor func testDesktopSharedByTanatl() async throws {
        let (lab, _) = try Lab.open()
        let desktop = RemoteDesktop(server: lab.server, password: "") { _ in XCTFail("No hay contraseña que guardar") }
        desktop.view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        desktop.connect()
        try await wait("los escritorios") { desktop.state != .searching }
        guard case .several(let ports) = desktop.state else { return XCTFail("Deben aparecer los dos: \(desktop.state)") }
        XCTAssertEqual(ports.first, RemoteDesktop.shared)
        XCTAssertTrue(ports.contains(5903))
        desktop.choose(RemoteDesktop.shared)
        try await wait("el escritorio") { desktop.state == .open(name: "Escritorio de prueba") }
        XCTAssertEqual(desktop.port, RemoteDesktop.shared)
        try await wait("la imagen") { desktop.view.picture.color(1279, 719) ?? 0 != 0 }
        desktop.close()

        let connection = try await SshConnection.open(lab.server)
        defer { connection.close() }
        let nobody = try await connection.program("tanatl --otra-cosa", mark: "@@tanatl:vnc", greeting: 12)
        XCTAssertNil(nobody)
        let missing = try await connection.program("no-existe-este-programa", mark: "@@tanatl:vnc", greeting: 12)
        XCTAssertNil(missing)
    }

    /// Against scripts/escritorio.py, which sends every kind of picture and saves what should be seen.
    @MainActor func testDesktopInsideSsh() async throws {
        let (lab, folder) = try Lab.open()
        let log = folder.appendingPathComponent("salida/escritorio.txt")
        func events() -> [Substring] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n") }
        var kept: [String] = []
        let desktop = RemoteDesktop(server: lab.server, password: "") { kept.append($0) }
        func answer(_ seconds: Double = 25) async throws { try await wait("la respuesta", seconds: seconds) { desktop.state != .searching } }
        desktop.view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        // This is the first test that connects. A simulator that just started once needed 26 seconds here and 4 in the next test.
        let start = Date()
        desktop.connect()
        try await answer(90)
        print("Primera búsqueda del escritorio: \(Int(Date().timeIntervalSince(start))) s")
        // The Mac of the tests can share its own screen too.
        if case .several(let ports) = desktop.state {
            XCTAssertTrue(ports.contains(5903))
            desktop.choose(5903)
            try await answer()
        }
        XCTAssertEqual(desktop.state, .password(wrong: false))
        desktop.enter("otra", keep: true)
        try await answer()
        XCTAssertEqual(desktop.state, .password(wrong: true))
        XCTAssertEqual(kept, [])
        desktop.enter(lab.escritorio, keep: true)
        try await answer()
        XCTAssertEqual(desktop.state, .open(name: "Escritorio de prueba"))
        XCTAssertEqual(kept, [lab.escritorio])
        try await wait("la imagen") { desktop.view.picture.color(1279, 719) ?? 0 != 0 }

        for step in 0..<3 {
            for buttons in [MouseButton.left, 0] { desktop.view.pointer?(350 + step * 90, 300 + step * 7, buttons) }
            for wheel in [MouseButton.up, MouseButton.down, MouseButton.up] {
                desktop.view.pointer?(500, 400, wheel)
                desktop.view.pointer?(500, 400, 0)
                try await Task.sleep(for: .milliseconds(step == 0 ? 250 : 5))
            }
        }
        desktop.view.write("Ñ")
        desktop.view.stroke(KeySymbol.f1 + 11)
        try await wait("la copia del servidor") { events().contains("imagen 1280 720") }
        XCTAssertTrue(events().contains("izquierdo 530 314"))
        XCTAssertTrue(events().contains("tecla d1 1"))
        let saved = [UInt8](try Data(contentsOf: log.appendingPathExtension("bgr")))
        XCTAssertEqual(saved.count, 1280 * 720 * 3)
        var pixels = [UInt8](repeating: 255, count: 1280 * 720 * 4)
        for i in 0..<1280 * 720 {
            pixels[i * 4] = saved[i * 3]
            pixels[i * 4 + 1] = saved[i * 3 + 1]
            pixels[i * 4 + 2] = saved[i * 3 + 2]
        }
        let expected = Data(pixels)
        try await wait("una imagen idéntica") { desktop.view.picture.image()?.dataProvider?.data as Data? == expected }

        // The process of the server that carries this connection ends, as when the network is lost.
        let connection = try await SshConnection.open(lab.server)
        let nothing = try await connection.line(to: 5909), other = try await connection.line(to: lab.puerto)
        XCTAssertNil(nothing)
        XCTAssertNil(other)
        let status = try await connection.run("p=$(/usr/sbin/lsof -nP -a -u \(lab.usuario) -iTCP:5903 -sTCP:ESTABLISHED -t) && kill -9 $p\n")
        XCTAssertEqual(status, 0)
        connection.close()
        try await wait("el corte") { desktop.retrying }
        try await wait("el regreso") { desktop.state == .open(name: "Escritorio de prueba") }
        XCTAssertEqual(kept, [lab.escritorio])

        desktop.awake = false
        desktop.awake = true
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(desktop.state, .open(name: "Escritorio de prueba"))
        desktop.close()
        try await wait("el cierre") { events().last == "salió" }
    }
}
