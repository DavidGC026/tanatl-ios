import SwiftTerm
import SwiftUI
import UIKit

/// Its own paste goes through the same question as the button.
final class ServerTerminalView: TerminalView {
    var pasting: (() -> Void)?
    override func paste(_ sender: Any?) { pasting?() }
}

@MainActor final class TerminalSession: ObservableObject, Identifiable {
    enum State { case ready, connecting, open, ended }

    let id = UUID()
    let server: Server
    let view: ServerTerminalView
    @Published private(set) var state = State.ready
    @Published private(set) var failure: String?
    @Published var ctrl = false { didSet { if view.controlModifier != ctrl { view.controlModifier = ctrl } } }
    @Published var alt = false { didSet { if view.metaModifier != alt { view.metaModifier = alt } } }
    /// Text with several lines that waits for a confirmation.
    @Published var waiting: String?

    /// A blinking cursor is an animation that never ends and spends battery. Programs can still ask for one.
    private static let steadyCursor = "\u{1b}[2 q"
    private let startup: String
    private var connection: SshConnection?
    private var shell: SshShell?
    private var attempt = 0
    private var observers: [NSObjectProtocol] = []
    private static let sizeKey = "terminalSize"
    private(set) static var fontSize: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: sizeKey)
        return saved == 0 ? 12 : min(max(saved, 7), 28)
    }()

    init(server: Server, startup: String) {
        self.server = server
        self.startup = startup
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
        for (name, reset) in [(Notification.Name.terminalViewControlModifierReset, \TerminalSession.ctrl),
                              (Notification.Name.terminalViewMetaModifierReset, \TerminalSession.alt)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self, self[keyPath: reset] { self[keyPath: reset] = false } }
            })
        }
    }

    var live: Bool { state == .connecting || state == .open }

    func connect() {
        guard !live else { return }
        // Keep the previous text, but leave full screen mode, mouse tracking and colors from the lost session.
        if state == .ended { view.feed(text: "\u{1b}[?1049l\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?2004l\u{1b}[?1l\u{1b}[?25h\u{1b}[0m\r\n" + TerminalSession.steadyCursor) }
        attempt += 1
        let mine = attempt
        failure = nil
        state = .connecting
        Task {
            do {
                let connection = try await SshConnection.open(server)
                guard mine == attempt else { return connection.close() }
                self.connection = connection
                let terminal = view.getTerminal()
                let size = (terminal.cols, terminal.rows)
                let shell = try await connection.shell(columns: size.0, rows: size.1,
                    received: { [weak self] bytes in if let self, mine == self.attempt { self.view.feed(byteArray: bytes[...]) } },
                    ended: { [weak self] reason in if let self, mine == self.attempt { self.end(reason) } })
                guard mine == attempt else { return connection.close() }
                self.shell = shell
                // The view may have changed size while the connection was opening.
                if size != (terminal.cols, terminal.rows) { shell.resize(columns: terminal.cols, rows: terminal.rows) }
                state = .open
                if !startup.isEmpty { enter(startup + "\n") }
            } catch {
                if mine == attempt { end(SshConnection.message(error)) }
            }
        }
    }

    private func end(_ reason: String?) {
        connection?.close()
        connection = nil
        shell = nil
        failure = reason
        state = .ended
        ctrl = false
        alt = false
    }

    func close() {
        attempt += 1
        end(nil)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        view.resignFirstResponder()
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
    private var rest = UIBackgroundTaskIdentifier.invalid

    var current: TerminalSession? { all.first { $0.id == active } }

    func open(_ server: Server, startup: String) {
        let session = TerminalSession(server: server, startup: startup)
        all.append(session)
        active = session.id
        showing = true
        session.connect()
    }

    func close(_ session: TerminalSession) {
        guard let index = all.firstIndex(where: { $0.id == session.id }) else { return }
        session.close()
        all.remove(at: index)
        if active == session.id { active = all.isEmpty ? nil : all[min(index, all.count - 1)].id }
        if all.isEmpty { showing = false }
    }

    func closeAll() { all.forEach(close) }

    /// Two sessions of the same server need different names on their tabs.
    func title(_ session: TerminalSession) -> String {
        let same = all.filter { $0.server.id == session.server.id }
        guard same.count > 1, let place = same.firstIndex(where: { $0.id == session.id }) else { return session.server.label }
        return "\(session.server.label) \(place + 1)"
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
