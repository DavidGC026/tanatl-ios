import UIKit
import XCTest

/// Uses the app as a person would, against the real server of scripts/laboratorio.sh.
final class RecorridoTests: XCTestCase {
    private struct Lab: Decodable { let puerto: Int, usuario: String, clave: String, ecdsa: String, tmux: String, escritorio: String, nube: String }
    private let app = XCUIApplication()
    private var folder = URL(fileURLWithPath: "/")

    override func setUp() { continueAfterFailure = false }

    private func shot(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    private func find(_ element: XCUIElement, _ seconds: Double = 15, line: UInt = #line) -> XCUIElement {
        if !element.waitForExistence(timeout: seconds) {
            shot("falta")
            XCTFail("Falta \(element)", line: line)
        }
        return element
    }

    private func tap(_ name: String, line: UInt = #line) { find(app.buttons[name].firstMatch, line: line).tap() }

    private func fill(_ name: String, _ text: String, secret: Bool = false, line: UInt = #line) {
        let field = find(secret ? app.secureTextFields[name] : app.textFields[name].exists ? app.textFields[name] : app.textViews[name], line: line)
        field.tap()
        field.typeText(text)
    }

    /// What the server wrote, read from outside of the app.
    private func written(_ name: String, _ text: String, line: UInt = #line) {
        let file = folder.appendingPathComponent("salida/\(name)")
        let end = Date().addingTimeInterval(15)
        while Date() < end {
            if (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == text { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        shot("falta-\(name)")
        XCTFail("El servidor no escribió \(name)", line: line)
    }

    private func connected(line: UInt = #line) {
        let state = app.staticTexts["estado"]
        let done = expectation(for: NSPredicate(format: "label CONTAINS 'Conectado'"), evaluatedWith: state)
        if XCTWaiter.wait(for: [done], timeout: 25) != .completed {
            shot("sin-conexion")
            XCTFail("No se conectó: \(state.exists ? state.label : "")", line: line)
        }
    }

    /// A form explains why it does not accept something. Its icon has the same identifier, so this looks for the text.
    private func rejected(_ text: String, line: UInt = #line) {
        _ = find(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch, 20, line: line)
    }

    private var terminal: XCUIElement { app.descendants(matching: .any)["terminal"].firstMatch }

    /// iOS asks once whether the app may use Face ID.
    private func allowFaceID() {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let question = system.alerts.firstMatch
        if question.waitForExistence(timeout: 6) { question.buttons.element(boundBy: question.buttons.count - 1).tap() }
    }

    private func server(_ format: String = "label BEGINSWITH 'Servidor de prueba'") -> XCUIElement {
        app.buttons.matching(NSPredicate(format: format)).firstMatch
    }

    /// Opens the vault and adds the server the first time. Each test can also run on its own.
    private func prepare() throws -> Lab {
        guard let path = ProcessInfo.processInfo.environment["TANATL_LAB"] else { throw XCTSkip("Necesita scripts/laboratorio.sh") }
        folder = URL(fileURLWithPath: path)
        let lab = try JSONDecoder().decode(Lab.self, from: Data(contentsOf: folder.appendingPathComponent("datos.json")))
        app.launch()
        if !app.staticTexts["Bóveda SSH"].waitForExistence(timeout: 5) { allowFaceID() }
        _ = find(app.staticTexts["Bóveda SSH"], 30)
        if server().waitForExistence(timeout: 2) { return lab }

        shot("01-boveda-vacia")
        keepsAKeyWithoutServers()
        tap("Agregar servidor")
        fill("Dirección", "127.0.0.1:\(lab.puerto)")
        fill("Usuario", lab.usuario)
        fill("Nombre · Opcional", "Servidor de prueba")
        fill("Contraseña", lab.clave, secret: true)
        shot("02-servidor")
        tap("Conectar")
        XCTAssertEqual(find(app.staticTexts["huella"], 20).label, lab.ecdsa)
        shot("03-huella")
        tap("La huella coincide · Conectar")
        _ = find(server(), 25)
        noPasswordOffer()
        return lab
    }

    private let laptop = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBmqgk8XhENYrR+YY+uEXv3YlkF8siAZ+RezCBmJ/dOz mi-laptop"

    /// iOS asks before an app reads what another one copied.
    private func allowPaste() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons
            .matching(NSPredicate(format: "label IN {'Allow Paste', 'Permitir pegar'}")).firstMatch
        if allow.waitForExistence(timeout: 5) { allow.tap() }
    }

    private func saveLaptop() {
        UIPasteboard.general.string = laptop
        tap("Agregar")
        tap("Pegar una llave")
        allowPaste()
        let print = app.descendants(matching: .any)["huella"].firstMatch
        XCTAssertTrue(find(print, 20).label.contains("Ed25519"), print.label)
    }

    /// A key is saved first, and the servers that use it are chosen later.
    private func keepsAKeyWithoutServers() {
        tap("Llaves")
        saveLaptop()
        shot("38-guardar-llave")
        tap("Guardar")
        find(server("label BEGINSWITH 'mi-laptop' AND label CONTAINS 'De otra computadora'")).tap()
        shot("39-llave-sin-servidores")
        tap("Ir a Servidores")
        _ = find(app.buttons["Agregar servidor"].firstMatch)
        tap("Llaves")
        tap("Opciones de mi-laptop")
        tap("Eliminar llave")
        app.alerts.buttons["Eliminar"].tap()
        tap("Servidores")
    }

    /// iOS can show its own question some seconds after a form closes. It is a failure, but the rest of the test still says something.
    private func noPasswordOffer(line: UInt = #line) {
        let offer = app.staticTexts.matching(NSPredicate(format: "label IN {'Save Password?', '¿Guardar contraseña?'}")).firstMatch
        guard offer.waitForExistence(timeout: 14) else { return }
        shot("ofrece-guardar")
        continueAfterFailure = true
        XCTFail("iOS ofreció guardar la contraseña fuera de la bóveda", line: line)
        continueAfterFailure = false
        app.buttons.matching(NSPredicate(format: "label IN {'Not Now', 'Ahora no'}")).firstMatch.tap()
    }

    func testTerminal() throws {
        _ = try prepare()
        let path = folder.path
        server().tap()
        connected()
        terminal.typeText("echo hola-$((40+2)) > \(path)/salida/uno\n")
        written("uno", "hola-42")
        shot("04-terminal")

        // Control C from the row of keys, and Control plus a letter of the keyboard.
        terminal.typeText("sleep 300\n")
        tap("Interrumpir, Control C")
        terminal.typeText("sleep 300\n")
        tap("Control")
        terminal.typeText("c")
        terminal.typeText("echo libre > \(path)/salida/dos\n")
        written("dos", "libre")
        tap("Arriba")
        terminal.typeText("; echo flecha > \(path)/salida/tres\n")
        written("tres", "flecha")

        tap("Más opciones")
        tap("Nueva terminal")
        find(server()).tap()
        _ = find(app.buttons["Sesión Servidor de prueba 2"])
        connected()
        terminal.typeText("echo segunda > \(path)/salida/cuatro\n")
        written("cuatro", "segunda")
        XCTAssertTrue(app.buttons["Sesión Servidor de prueba 1"].exists)
        shot("05-pestanas")
    }

    /// Its name puts it last, because it changes the settings of the server that the other tests use.
    func testVolverSolo() throws {
        let lab = try prepare()
        let path = folder.path
        tap("Opciones de Servidor de prueba")
        tap("Ajustes de la terminal")
        let option = find(app.switches["Sesión persistente"].firstMatch)
        option.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(option.value as? String, "1")
        shot("14-sesion-persistente")
        tap("Guardar")
        find(server("label CONTAINS 'Persistente'")).tap()
        connected()
        terminal.typeText("seq 1 300; trabajo=42\n")
        shot("15-en-tmux")
        terminal.swipeDown()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("16-historial")
        tap("Interrumpir, Control C")

        // The process of the server that holds this connection ends, as when the network is lost.
        terminal.typeText("t=\(lab.tmux); kill -9 $(ps -o ppid= -p $($t display -p \\#\\{client_pid\\}))\n")
        if app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Se perdió la conexión'")).firstMatch.waitForExistence(timeout: 8) {
            shot("17-reconectando")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        connected()
        terminal.typeText("echo sigue-$trabajo > \(path)/salida/seis\n")
        written("seis", "sigue-42")

        // Closing the tab leaves the work on the server.
        tap("Más opciones")
        tap("Cerrar esta sesión")
        _ = find(app.alerts.firstMatch)
        shot("18-cerrar")
        app.alerts.buttons["Cerrar terminal"].tap()
        find(server("label CONTAINS 'Persistente'")).tap()
        connected()
        terminal.typeText("echo vuelve-$trabajo > \(path)/salida/siete\n")
        written("siete", "vuelve-42")
    }

    func testEscritorio() throws {
        let lab = try prepare()
        let log = folder.appendingPathComponent("salida/escritorio.txt")
        func events() -> [Substring] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n") }
        func arrived(_ text: String, line: UInt = #line) {
            let end = Date().addingTimeInterval(10)
            while Date() < end {
                if events().contains(where: { $0.hasPrefix(text) }) { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
            shot("falta-evento")
            XCTFail("No llegó «\(text)». Últimos: \(events().suffix(6))", line: line)
        }
        func watch() {
            tap("Opciones de Servidor de prueba")
            tap("Ver escritorio")
            // The Mac of the tests can share its own screen too.
            let ours = server("label BEGINSWITH 'Pantalla :3'")
            if ours.waitForExistence(timeout: 4) { ours.tap() }
        }
        watch()
        fill("Contraseña del escritorio", "no es", secret: true)
        shot("20-clave-del-escritorio")
        tap("Entrar")
        rejected("no es correcta")
        app.secureTextFields["Contraseña del escritorio"].tap()
        app.secureTextFields["Contraseña del escritorio"].typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8) + lab.escritorio)
        tap("Entrar")
        connected()
        // From here each step says something on its own.
        continueAfterFailure = true
        find(app.alerts.firstMatch).buttons["Entendido"].tap()
        let desktop = find(app.descendants(matching: .any)["escritorio"].firstMatch)
        let middle = desktop.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.tap()
        arrived("izquierdo 6")
        middle.withOffset(CGVector(dx: 40, dy: 20)).press(forDuration: 1)
        arrived("derecho 7")
        shot("21-escritorio")

        tap("Teclado")
        for letter in ["h", "o", "l", "a"] { find(app.keys[letter]).tap() }
        tap("Control")
        find(app.keys["c"]).tap()
        for symbol in ["68", "6f", "6c", "61", "ffe3", "63"] { arrived("tecla \(symbol) 1") }
        shot("22-teclado")
        tap("Ocultar teclado")

        desktop.pinch(withScale: 2.5, velocity: 2)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot("23-ampliado")
        XCUIDevice.shared.orientation = .landscapeLeft
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        tap("Ampliar o ver completo")
        shot("24-horizontal")
        XCUIDevice.shared.orientation = .portrait
        RunLoop.current.run(until: Date().addingTimeInterval(2))

        // The password is in the vault now.
        tap("Volver")
        watch()
        connected()
        XCTAssertFalse(app.secureTextFields["Contraseña del escritorio"].exists)
        noPasswordOffer()
        tap("Volver")
        _ = find(app.staticTexts["Bóveda SSH"])
    }

    func testLlavesYComandos() throws {
        _ = try prepare()
        tap("Opciones de Servidor de prueba")
        tap("Autorizar otra computadora")
        fill("Llave pública", "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ5qrD3ppe+27LmaY6Il1wpwmkWekJcLH5Fn0tRkfZRM laptop")
        let print = app.descendants(matching: .any)["huella"].firstMatch
        XCTAssertTrue(find(print).label.contains("laptop  ·  Ed25519"), print.label)
        shot("19-autorizar")
        tap("Autorizar")
        _ = find(app.staticTexts["Llave agregada a Servidor de prueba"], 25)

        tap("Llaves")
        tap("Crear una llave")
        tap("Crear")
        find(server("label BEGINSWITH 'iPhone'")).tap()
        tap("Instalar")
        _ = find(server("label CONTAINS '1 servidor'"), 30)
        saveLaptop()
        tap("Guardar")
        shot("06-llaves")
        find(server("label BEGINSWITH 'mi-laptop'")).tap()
        shot("40-dar-acceso")
        tap("Dar acceso")
        _ = find(app.staticTexts["Llave agregada a Servidor de prueba"], 25)
        tap("Servidores")
        tap("Opciones de Servidor de prueba")
        tap("Autorizar otra computadora")
        XCTAssertTrue(find(print).label.contains("mi-laptop  ·  Ed25519"), print.label)
        shot("41-elegir-computadora")
        tap("Cancelar")

        tap("Comandos")
        tap("Agregar comando")
        fill("Nombre", "Escribir")
        fill("Comando", "echo guardado > \(folder.path)/salida/cinco")
        app.switches["Ejecutar al tocarlo"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        shot("07-comando")
        tap("Guardar")
        tap("Servidores")
        find(server("label CONTAINS '·  Llave'")).tap()
        connected()
        tap("Comandos guardados")
        find(server("label BEGINSWITH 'Escribir'")).tap()
        written("cinco", "guardado")
    }

    func testHuellaYBloqueo() throws {
        let lab = try prepare()
        server().tap()
        connected()
        tap("Volver sin cerrar la sesión")
        tap("Huellas")
        find(server("label CONTAINS '\(lab.ecdsa.prefix(20))'")).tap()
        _ = find(app.alerts["La huella coincide"], 20)
        shot("08-huella")
        app.alerts.buttons["Entendido"].tap()

        // Locking hides everything. The session stays open.
        tap("Más opciones")
        tap("Bloquear ahora")
        _ = find(app.staticTexts["Bóveda bloqueada"])
        shot("09-bloqueada")
        XCTAssertFalse(app.staticTexts["Bóveda SSH"].exists)
        tap("Desbloquear")
        _ = find(app.staticTexts["Bóveda SSH"], 30)
        tap("Servidores")
        find(server("label BEGINSWITH 'Volver a las terminales'")).tap()
        connected()
        shot("10-de-vuelta")

        // The vault is still there after the process ends.
        app.terminate()
        app.launch()
        _ = find(app.staticTexts["Bóveda SSH"], 30)
        _ = find(server())
    }

    /// The code of a computer, up to its terminal and its desktop. See scripts/tanatl-pc.sh.
    func testPcConCodigo() throws {
        _ = try prepare()
        UIPasteboard.general.string = try String(contentsOf: folder.appendingPathComponent("codigo.txt"), encoding: .utf8)
        tap("Agregar")
        tap("Conectar una PC")
        shot("32-conectar-una-pc")
        tap("Pegar el código")
        allowPaste()
        let number = find(app.staticTexts["numero"], 20)
        let known = expectation(for: NSPredicate(format: "label MATCHES '([0-9] ){5}[0-9]'"), evaluatedWith: number)
        XCTAssertEqual(XCTWaiter.wait(for: [known], timeout: 25), .completed, number.exists ? number.label : "")
        shot("33-numero")
        _ = find(app.staticTexts["PC de prueba está conectada"], 25)
        shot("34-conectada")
        tap("Abrir terminal")
        connected()
        XCTAssertTrue(app.images["Sesión persistente"].exists)

        terminal.typeText("sleep 16\n")
        tap("Más opciones")
        shot("35-pedir-aviso")
        tap("Avisarme cuando termine")
        _ = find(app.images["Avisará al terminar"])
        tap("Volver sin cerrar la sesión")
        _ = find(app.staticTexts["Terminó el comando"], 35)
        shot("36-aviso")
        tap("Ver")
        connected()
        XCTAssertFalse(app.staticTexts["Terminó el comando"].exists)
        tap("Volver sin cerrar la sesión")

        tap("Opciones de PC de prueba")
        tap("Ver escritorio")
        find(server("label BEGINSWITH 'Compartido con Tanatl para PC'")).tap()
        connected()
        // The explanation of the gestures appears only once.
        if app.alerts.firstMatch.waitForExistence(timeout: 4) { app.alerts.buttons["Entendido"].tap() }
        shot("37-escritorio-de-la-pc")
        tap("Volver")

        // Nothing of this computer stays for the other tests.
        find(server("label BEGINSWITH 'Volver a las terminales'")).tap()
        tap("Más opciones")
        tap("Cerrar esta sesión")
        app.alerts.buttons["Cerrar terminal"].tap()
        tap("Opciones de PC de prueba")
        tap("Eliminar")
        app.alerts.buttons["Eliminar"].tap()
        tap("Llaves")
        tap("Opciones de Llave de PC de prueba")
        tap("Eliminar llave")
        app.alerts.buttons["Eliminar"].tap()
        tap("Servidores")
        _ = find(server())
        XCTAssertFalse(server("label BEGINSWITH 'PC de prueba'").exists)
    }

    func testRespaldo() throws {
        _ = try prepare()
        let password = "respaldo-\(Int.random(in: 100_000...999_999))"
        tap("Más opciones")
        tap("Guardar respaldo cifrado")
        fill("Contraseña del respaldo", password, secret: true)
        fill("Repite la contraseña", password, secret: true)
        tap("Guardar")

        // The screens of Files belong to iOS and use the language of the simulator, which is English.
        tapInFiles("label == 'Save'", shot: "11-guardar-respaldo")
        // iOS can take longer to close Files than the notice «Respaldo guardado» stays on screen. The form only closes
        // when the file was saved, and restoring it below proves what it has.
        _ = find(app.buttons["Opciones de Servidor de prueba"].firstMatch, 30)

        tap("Opciones de Servidor de prueba")
        tap("Eliminar")
        app.alerts.buttons["Eliminar"].tap()
        _ = find(app.staticTexts["Servidor eliminado"])
        // The empty vault offers it without opening the menu.
        tap("Restaurar respaldo")
        // A new simulator opens Files in its empty list of recent documents.
        let backup = "label CONTAINS 'Tanatl-boveda'", anything = app.descendants(matching: .any)
        func listed() -> Bool { anything.matching(NSPredicate(format: backup)).firstMatch.waitForExistence(timeout: 6) }
        if !listed() { tapInFiles("label == 'Browse'", shot: "12-archivos") }
        if !listed() { tapInFiles("label == 'On My iPhone'", in: anything, shot: "12-ubicaciones") }
        tapInFiles(backup, in: anything, shot: "12-elegir-respaldo")
        fill("Contraseña del respaldo", "no es la contraseña", secret: true)
        tap("Restaurar")
        rejected("La contraseña no es correcta")
        app.secureTextFields["Contraseña del respaldo"].tap()
        app.secureTextFields["Contraseña del respaldo"].typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + password)
        shot("13-restaurar")
        tap("Restaurar")
        _ = find(app.staticTexts["Agregado: 1 servidor, 0 llaves y 0 comandos"], 20)
        noPasswordOffer()
        find(server()).tap()
        connected()
    }

    func testSincronia() throws {
        let lab = try prepare()
        let password = "nube-\(Int.random(in: 100_000_000...999_999_999))"
        let state = app.buttons["sincronia"].firstMatch
        func synced(_ text: String = "Sincronizada con localhost", line: UInt = #line) {
            let done = expectation(for: NSPredicate(format: "label BEGINSWITH %@", text), evaluatedWith: state)
            if XCTWaiter.wait(for: [done], timeout: 20) != .completed {
                shot("falta-sincronizar")
                XCTFail("Se esperaba «\(text)»: \(state.exists ? state.label : "")", line: line)
            }
        }
        /// What another device changes in the shared vault. See scripts/nube.mjs.
        func other(_ order: [String: String]) throws {
            try JSONEncoder().encode(order.merging(["clave": password]) { $1 }).write(to: folder.appendingPathComponent("salida/orden.json"))
            find(state).tap()
            tap("Sincronizar ahora")
        }
        func cloud() -> String { (try? String(contentsOf: folder.appendingPathComponent("salida/nube.txt"), encoding: .utf8)) ?? "" }

        tap("Más opciones")
        tap("Sincronizar con Nextcloud")
        fill("Dirección de Nextcloud", lab.nube)
        shot("25-nube")
        tap("Continuar")
        tapInFiles("label == 'Autorizar'", in: app.descendants(matching: .button), shot: "26-autorizar")
        fill("Contraseña de la bóveda", "corta", secret: true)
        tap("Crear")
        rejected("Usa al menos 12 caracteres")
        app.secureTextFields["Contraseña de la bóveda"].tap()
        app.secureTextFields["Contraseña de la bóveda"].typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + password)
        fill("Repite la contraseña", password, secret: true)
        shot("27-contraseña-de-la-boveda")
        tap("Crear")
        synced()
        noPasswordOffer()
        shot("28-sincronizada")

        try other(["agrega": "Desde otro equipo"])
        _ = find(server("label BEGINSWITH 'Desde otro equipo'"), 20)
        synced()
        shot("29-llega-de-otro-equipo")

        // Without a network the vault still works, and the change leaves later.
        let offline = folder.appendingPathComponent("salida/sin-red")
        try Data().write(to: offline)
        tap("Comandos")
        // The one of the title bar is there with and without saved commands.
        tap("Agregar")
        fill("Nombre", "Sin red")
        fill("Comando", "uptime")
        tap("Guardar")
        synced("Sin sincronizar")
        shot("30-sin-red")
        try FileManager.default.removeItem(at: offline)
        find(state).tap()
        tap("Sincronizar ahora")
        synced()

        // The connection with the cloud survives the end of the process, and a deletion arrives on its own.
        app.terminate()
        try JSONEncoder().encode(["clave": password, "borra": "Desde otro equipo"]).write(to: folder.appendingPathComponent("salida/orden.json"))
        app.launch()
        _ = find(app.staticTexts["Bóveda SSH"], 30)
        tap("Servidores")
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: server("label BEGINSWITH 'Desde otro equipo'"))
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 25), .completed)
        synced()
        _ = find(server())

        find(state).tap()
        shot("31-opciones-de-la-nube")
        tap("Dejar de sincronizar aquí")
        app.alerts.buttons["Dejar de sincronizar"].tap()
        _ = find(app.staticTexts["Sincronización desactivada"])
        XCTAssertFalse(state.exists)
        _ = find(server())
        // Nextcloud also forgot the access of this iPhone.
        let end = Date().addingTimeInterval(10)
        while Date() < end, !cloud().contains("DELETE /ocs/v2.php/core/apppassword 200") { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertTrue(cloud().contains("DELETE /ocs/v2.php/core/apppassword 200"))
        tap("Comandos")
        tap("Opciones de Sin red")
        tap("Eliminar")
        app.alerts.buttons["Eliminar"].tap()
    }

    /// Files runs in another process. XCTest sees its buttons but does not know that they can be touched, so this uses their place.
    private func tapInFiles(_ format: String, in query: XCUIElementQuery? = nil, shot name: String, line: UInt = #line) {
        let item = find((query ?? app.buttons).matching(NSPredicate(format: format)).firstMatch, 30, line: line)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shot(name)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
}
