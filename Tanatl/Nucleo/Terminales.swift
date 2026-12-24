import SwiftTerm
import SwiftUI
import UIKit

final class ServerTerminalView: TerminalView {
    var pasting: (() -> Void)?
    private var wheel: UIPanGestureRecognizer?
    private var dragged: CGFloat = 0

    /// Its own paste goes through the same question as the button.
    override func paste(_ sender: Any?) { pasting?() }

    /// In tmux and other programs with mouse support, the finger moves the wheel. SwiftTerm would drag the left button,
    /// which never reaches the text that already went by.
    override func mouseModeChanged(source: Terminal) {
        let on = source.mouseMode != .off
        isScrollEnabled = !on
        if on, wheel == nil {
            let gesture = UIPanGestureRecognizer(target: self, action: #selector(turnWheel))
            addGestureRecognizer(gesture)
            wheel = gesture
        } else if !on, let gesture = wheel {
            removeGestureRecognizer(gesture)
            wheel = nil
        }
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        gesture === wheel ? !hasActiveSelection : super.gestureRecognizerShouldBegin(gesture)
    }

    @objc private func turnWheel(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { dragged = 0 }
        guard gesture.state == .changed else { return }
        dragged += gesture.translation(in: self).y
        gesture.setTranslation(.zero, in: self)
        let terminal = getTerminal()
        let row = bounds.height / CGFloat(max(terminal.rows, 1)), column = bounds.width / CGFloat(max(terminal.cols, 1))
        // A step of the wheel moves several lines, so it takes three rows of the finger.
        let steps = Int(dragged / (row * 3))
        guard steps != 0 else { return }
        dragged -= CGFloat(steps) * row * 3
        let place = gesture.location(in: self)
        let x = min(max(Int(place.x / column), 0), terminal.cols - 1), y = min(max(Int((place.y - contentOffset.y) / row), 0), terminal.rows - 1)
        // The finger that goes down brings back what came before.
        let button = terminal.encodeButton(button: steps > 0 ? 4 : 5, release: false, shift: false, meta: false, control: false)
        for _ in 0..<abs(steps) { terminal.sendEvent(buttonFlags: button, x: x, y: y) }
    }
}

@MainActor final class TerminalSession: ObservableObject, Identifiable {
    enum State { case ready, connecting, open, ended }
    /// What the person should know about a persistent session.
    enum Advice: Equatable { case missing(String), installing, replaced, note(String) }

    let id = UUID()
    let server: Server
    /// Tells apart the tabs of the same server.
    let number: Int
    let view: ServerTerminalView
    @Published private(set) var state = State.ready
    @Published private(set) var failure: String?
    /// Whether the programs of this tab stay on the server without the connection.
    @Published private(set) var safe = false
    /// The connection was lost and it is coming back on its own.
    @Published private(set) var retrying = false
    @Published private(set) var advice: Advice?
    /// The person asked to know when the program in front ends.
    @Published private(set) var watching = false
    var finished: () -> Void = {}
    @Published var ctrl = false { didSet { if view.controlModifier != ctrl { view.controlModifier = ctrl } } }
    @Published var alt = false { didSet { if view.metaModifier != alt { view.metaModifier = alt } } }
    /// Text with several lines that waits for a confirmation.
    @Published var waiting: String?

    /// A blinking cursor is an animation that never ends and spends battery. Programs can still ask for one.
    private static let steadyCursor = "\u{1b}[2 q"
    private let settings: HostSettings
    /// The command that waits until the server is ready to read it.
    private var greeting: String?
    private var heard = false
    /// Whether there should be work of this tab on the server.
    private var expected = false
    private var used = false
    private var tries = 0
    private var pause: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var connection: SshConnection?
    private var shell: SshShell?
    private var attempt = 0
    private var observers: [NSObjectProtocol] = []
    private static let sizeKey = "terminalSize"
    private(set) static var fontSize: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: sizeKey)
        return saved == 0 ? 12 : min(max(saved, 7), 28)
    }()

    init(server: Server, settings: HostSettings, number: Int = 1) {
        self.server = server
        self.settings = settings
        self.number = number
        view = ServerTerminalView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), font: TerminalSession.font)
        view.inputAccessoryView = nil
        view.nativeBackgroundColor = UIColor(Dvg.base)
        view.nativeForegroundColor = UIColor(Dvg.ivory)
        view.caretColor = UIColor(Dvg.gold)
        view.keyboardAppearance = .dark
        view.contentInsetAdjustmentBehavior = .never
        view.accessibilityIdentifier = "terminal"
        view.terminalDelegate = self
        view.feed(text: TerminalSession.steadyCursor)
        view.pasting = { [weak self] in self?.paste() }
        for control in [true, false] {
            let name: Notification.Name = control ? .terminalViewControlModifierReset : .terminalViewMetaModifierReset
            observers.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if control, self.ctrl { self.ctrl = false }
                    if !control, self.alt { self.alt = false }
                }
            })
        }
    }

    /// Closing it interrupts something, now or when it comes back.
    var live: Bool { state == .connecting || state == .open || retrying }

    func connect() {
        guard state != .connecting, state != .open else { return }
        pause?.cancel()
        attempt += 1
        let mine = attempt
        failure = nil
        advice = nil
        state = .connecting
        Task {
            do {
                let connection = try await SshConnection.open(server, watchful: settings.persistent)
                guard mine == attempt else { return connection.close() }
                self.connection = connection
                let command = try await prepare(connection)
                guard mine == attempt else { return connection.close() }
                // Keep the previous text, but leave full screen mode, mouse tracking and colors from the lost session.
                if used { view.feed(text: "\u{1b}[?1049l\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1006l\u{1b}[?2004l\u{1b}[?1l\u{1b}[?25h\u{1b}[0m\r\n" + TerminalSession.steadyCursor) }
                let terminal = view.getTerminal()
                let size = (terminal.cols, terminal.rows)
                heard = false
                let shell = try await connection.shell(columns: size.0, rows: size.1, command: command,
                    received: { [weak self] bytes in if let self, mine == self.attempt { self.receive(bytes) } },
                    ended: { [weak self] reason in if let self, mine == self.attempt { self.end(reason, lost: reason != nil) } })
                // A program that ends at once can report it before this line.
                guard mine == attempt, state == .connecting else { return connection.close() }
                self.shell = shell
                // The view may have changed size while the connection was opening.
                if size != (terminal.cols, terminal.rows) { shell.resize(columns: terminal.cols, rows: terminal.rows) }
                state = .open
                used = true
                retrying = false
                tries = 0
                greet()
                // A session that is new has nothing to wait for.
                if watching { if advice == .replaced { watching = false } else { follow(again: true) } }
            } catch {
                if mine == attempt { end(SshConnection.message(error), lost: SshConnection.isPassing(error)) }
            }
        }
    }

    /// Finds out what the server can keep. Returns the command that opens the session, or nothing for a normal terminal.
    private func prepare(_ connection: SshConnection) async throws -> String? {
        greeting = settings.startup.isEmpty ? nil : settings.startup
        guard settings.persistent else { return nil }
        let name = Tmux.name(number)
        let found: Tmux.Found
        do { found = Tmux.found(try await connection.run(Tmux.probe(name))) }
        // Some servers only allow a terminal.
        catch where !SshConnection.isPassing(error) { found = .missing("") }
        if case .missing(let install) = found {
            safe = false
            advice = .missing(install)
            return nil
        }
        if found == .running { greeting = nil } else if expected { advice = .replaced }
        if Tmux.opensAnother(settings.startup) { greeting = nil }
        safe = true
        return Tmux.command(name)
    }

    private func receive(_ bytes: [UInt8]) {
        view.feed(byteArray: bytes[...])
        if !heard {
            heard = true
            greet()
        }
    }

    /// What is written before tmux draws its first screen could be lost.
    private func greet() {
        guard let text = greeting, shell != nil, heard || !safe else { return }
        greeting = nil
        enter(text + "\n")
    }

    private func end(_ reason: String?, lost: Bool = false) {
        if state == .open { expected = lost && safe }
        watcher?.cancel()
        pause?.cancel()
        connection?.close()
        connection = nil
        shell = nil
        failure = reason
        state = .ended
        ctrl = false
        alt = false
        retrying = lost && safe && expected
        if retrying, awake { wait() }
        if !retrying { watching = false }
    }

    /// Tells the person when the program in front ends. The server waits, so the iPhone does not ask again and again.
    func watch() {
        guard state == .open, !watching else { return }
        guard safe else {
            return advice = .note("Para avisarte, esta terminal necesita una sesión persistente. Actívala en la bóveda, en Ajustes de la terminal, y vuelve a abrirla.")
        }
        advice = nil
        watching = true
        follow(again: false)
    }

    func unwatch() {
        watching = false
        watcher?.cancel()
    }

    private func follow(again: Bool) {
        guard let connection else { return }
        let mine = attempt
        watcher = Task { [weak self, number] in
            let status = try? await connection.run(Tmux.watch(Tmux.name(number)), limit: nil)
            // A lost connection says it a moment later. Then the tab returns and waits again.
            if status == nil { try? await Task.sleep(for: .seconds(1)) }
            guard let self, !Task.isCancelled, mine == self.attempt, self.watching, self.state == .open else { return }
            self.watching = false
            switch status {
            case 0: self.finished()
            case 12, 13:
                if again { self.finished() }
                else { self.advice = .note("No hay nada corriendo en esta terminal. Inicia un comando y vuelve a pedir el aviso.") }
            default: self.advice = .note("El servidor no permitió esperar a que termine.")
            }
        }
    }

    /// The first attempt is quick, because many losses last a moment. The next ones leave the server alone.
    private func wait() {
        let seconds = min(1 << min(tries, 4), 10)
        tries += 1
        pause = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.retry() }
        }
    }

    private func retry() { if retrying, awake { connect() } }

    /// Comes back now instead of waiting for the next attempt.
    func hurry() {
        tries = 0
        retry()
    }

    /// Stops coming back. The work stays on the server.
    func rest() {
        attempt += 1
        unwatch()
        expected = true
        end("Se perdió la conexión. Tu trabajo sigue en el servidor.")
    }

    /// Whether the app is in front with the vault open. A lost session comes back only then.
    var awake = true {
        didSet {
            guard awake, !oldValue else { return }
            if retrying { hurry() } else if state == .open, safe { connection?.check() }
        }
    }

    func dismissAdvice() { advice = nil }

    /// Writes the command that installs tmux. The person decides whether to run it.
    func offerInstall() {
        guard case .missing(let command) = advice else { return }
        advice = .installing
        insert(command)
    }

    func reopen() {
        attempt += 1
        unwatch()
        end(nil)
        connect()
    }

    func close() {
        attempt += 1
        unwatch()
        end(nil)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        _ = view.resignFirstResponder()
        view.updateUiClosed()
        view.removeFromSuperview()
    }

    // MARK: Input

    private func write(_ bytes: [UInt8]) { shell?.write(bytes) }
    func send(_ text: String) { view.send(txt: text) }

    /// The server reads it like typed text, so it also works with programs such as tmux.
    private func enter(_ text: String) { send(text.replacingOccurrences(of: "\n", with: "\r")) }

    /// Programs that support it receive the text as one paste, so several lines do not run by accident.
    func insert(_ text: String) {
        guard state == .open else { return }
        let clean = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{1b}", with: "")
        if view.getTerminal().bracketedPasteMode { send("\u{1b}[200~" + clean + "\u{1b}[201~") } else { enter(clean) }
    }

    func run(_ snippet: Snippet) {
        insert(snippet.command)
        if snippet.run, state == .open { send("\r") }
    }

    func paste() {
        guard state == .open, let text = UIPasteboard.general.string?.trimmingCharacters(in: .newlines), !text.isEmpty else { return }
        if text.contains(where: \.isNewline) { waiting = text } else { insert(text) }
    }

    enum Key { case escape, tab, interrupt, up, down, left, right, home, end, pageUp, pageDown }

    func press(_ key: Key) {
        let mode = 1 + (alt ? 2 : 0) + (ctrl ? 4 : 0)
        func arrow(_ letter: String) -> String {
            if mode > 1 { return "\u{1b}[1;\(mode)\(letter)" }
            return (view.getTerminal().applicationCursor ? "\u{1b}O" : "\u{1b}[") + letter
        }
        func page(_ number: Int) -> String { mode > 1 ? "\u{1b}[\(number);\(mode)~" : "\u{1b}[\(number)~" }
        switch key {
        case .escape: send("\u{1b}")
        case .tab: send(mode > 1 ? "\u{1b}[Z" : "\t")
        case .interrupt: send("\u{03}")
        case .up: send(arrow("A"))
        case .down: send(arrow("B"))
        case .right: send(arrow("C"))
        case .left: send(arrow("D"))
        case .home: send(arrow("H"))
        case .end: send(arrow("F"))
        case .pageUp: send(page(5))
        case .pageDown: send(page(6))
        }
        ctrl = false
        alt = false
    }

    private static var font: UIFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }

    func zoom(_ step: CGFloat) {
        TerminalSession.fontSize = min(max(TerminalSession.fontSize + step, 7), 28)
        UserDefaults.standard.set(Double(TerminalSession.fontSize), forKey: TerminalSession.sizeKey)
        view.font = TerminalSession.font
    }

    func fitFont() { if view.font.pointSize != TerminalSession.fontSize { view.font = TerminalSession.font } }
}

// SwiftTerm calls its delegate on the main thread.
extension TerminalSession: TerminalViewDelegate {
    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        MainActor.assumeIsolated { write(bytes) }
    }
    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { shell?.resize(columns: newCols, rows: newRows) }
    }
    nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        // The server chooses the address of a link, so it must not reach other apps through their own schemes.
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        MainActor.assumeIsolated { UIApplication.shared.open(url) }
    }
    // A server must not replace the clipboard on its own. Copying is always a choice of the person.
    nonisolated func clipboardCopy(source: TerminalView, content: Data) {}
    nonisolated func clipboardRead(source: TerminalView) -> Data? { nil }
    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func scrolled(source: TerminalView, position: Double) {}
    nonisolated func bell(source: TerminalView) {}
    nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

@MainActor final class Terminals: ObservableObject {
    @Published private(set) var all: [TerminalSession] = []
    @Published var active: TerminalSession.ID?
    /// Whether the terminals are on the screen instead of the vault.
    @Published var showing = false
    /// The ones whose command ended and the person has not seen yet.
    @Published private(set) var finished: [TerminalSession] = []
    private var rest = UIBackgroundTaskIdentifier.invalid

    var current: TerminalSession? { all.first { $0.id == active } }

    /// Whether the app is in front with the vault open.
    var awake = true { didSet { for session in all { session.awake = awake } } }

    /// The tab takes the first free number, so after opening the app again each one returns to its own session.
    func open(_ server: Server, _ settings: HostSettings) {
        let taken = Set(all.filter { $0.server.id == server.id }.map(\.number))
        let number = (1...(taken.count + 1)).first { !taken.contains($0) } ?? 1
        let session = TerminalSession(server: server, settings: settings, number: number)
        session.finished = { [weak self, weak session] in
            guard let self, let session else { return }
            self.seen(session)
            self.finished.append(session)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            UIAccessibility.post(notification: .announcement, argument: "Terminó el comando en \(self.title(session))")
        }
        all.append(session)
        show(session)
        session.connect()
    }

    func show(_ session: TerminalSession) {
        active = session.id
        showing = true
    }

    func seen(_ session: TerminalSession) { finished.removeAll { $0 === session } }

    func close(_ session: TerminalSession) {
        seen(session)
        guard let index = all.firstIndex(where: { $0.id == session.id }) else { return }
        session.close()
        all.remove(at: index)
        if active == session.id { active = all.isEmpty ? nil : all[min(index, all.count - 1)].id }
        if all.isEmpty { showing = false }
    }

    func closeAll() { all.forEach(close) }

    /// Two sessions of the same server need different names on their tabs.
    func title(_ session: TerminalSession) -> String {
        let alone = !all.contains { $0.server.id == session.server.id && $0.id != session.id }
        return alone && session.number == 1 ? session.server.label : "\(session.server.label) \(session.number)"
    }

    /// iOS gives about thirty seconds, enough to answer a message and come back without losing the connections.
    func left() {
        guard rest == .invalid, all.contains(where: \.live) else { return }
        rest = UIApplication.shared.beginBackgroundTask(withName: "Terminales") { [weak self] in
            MainActor.assumeIsolated { self?.returned() }
        }
    }

    func returned() {
        guard rest != .invalid else { return }
        UIApplication.shared.endBackgroundTask(rest)
        rest = .invalid
    }
}
