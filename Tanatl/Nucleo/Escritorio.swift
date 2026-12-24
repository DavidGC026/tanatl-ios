import Foundation

/// The desktop of a server. VNC travels in a channel of the SSH connection, to a program of the server or to its 127.0.0.1,
/// so no port is opened.
@MainActor final class RemoteDesktop: ObservableObject {
    enum State: Equatable {
        case searching, password(wrong: Bool), open(name: String)
        /// Several desktops answered. Continue with `choose`.
        case several([Int])
        /// The server has no desktop that can be seen. `closed` says that SSH does not let anyone reach its ports.
        case missing(closed: Bool)
        case ended(String)
    }

    /// Display :0 of a VNC server uses 5900, :1 uses 5901 and so on.
    nonisolated static let ports = 5900...5910
    /// Stands for the desktop that Tanatl shares on a computer. It listens on a private socket, not on a port.
    nonisolated static let shared = 0

    let server: Server
    let view = DesktopView()
    @Published private(set) var state = State.searching
    /// The connection was lost and it is coming back on its own.
    @Published private(set) var retrying = false
    @Published private(set) var port: Int?
    @Published private(set) var saved: String
    private let save: @MainActor (String) -> Void
    private var password: String
    private var keep = false
    private var opened = false
    private var tries = 0
    private var attempt = 0
    private var pause: Task<Void, Never>?
    private var connection: SshConnection?
    private var line: PortLine?
    private var waiting: [PortLine] = []
    private var rfb: Rfb?

    /// `save` keeps a new password in the vault. An empty one forgets it.
    init(server: Server, password: String, save: @escaping @MainActor (String) -> Void) {
        self.server = server
        self.password = password
        saved = password
        self.save = save
        view.accessibilityLabel = "Escritorio de \(server.label)"
        view.pointer = { [weak self] in self?.rfb?.pointer($0, $1, $2) }
        view.key = { [weak self] in self?.rfb?.key($0, $1) }
    }

    func connect() {
        drop()
        let mine = attempt
        retrying = false
        state = .searching
        Task {
            do {
                let connection = try await SshConnection.open(server, watchful: true)
                guard mine == attempt else { return connection.close() }
                self.connection = connection
                if let port, let known = try? await connection.line(to: port) {
                    if mine == attempt { follow(known) } else { known.close() }
                } else { try await find(connection, mine) }
            } catch {
                if mine == attempt { end(SshConnection.message(error), passing: SshConnection.isPassing(error)) }
            }
        }
    }

    /// Every place is tried at once inside the same connection. The channels stay open until one is chosen.
    private func find(_ connection: SshConnection, _ mine: Int) async throws {
        let (lines, closed) = await withTaskGroup(of: (PortLine?, Bool).self) { group in
            for port in [RemoteDesktop.shared] + RemoteDesktop.ports {
                group.addTask {
                    do { return (try await connection.line(to: port), false) } catch { return (nil, error is SshConnection.Forbidden) }
                }
            }
            var lines: [PortLine] = [], refused = 0
            for await (line, forbidden) in group {
                if let line { lines.append(line) }
                if forbidden { refused += 1 }
            }
            return (lines.sorted { $0.port < $1.port }, refused == RemoteDesktop.ports.count)
        }
        guard mine == attempt else { return lines.forEach { $0.close() } }
        if lines.count == 1 { return follow(lines[0]) }
        if lines.isEmpty {
            guard connection.isActive else { throw Problem("Se perdió la conexión con el servidor.", passing: true) }
            drop()
            state = .missing(closed: closed)
        } else {
            waiting = lines
            state = .several(lines.map(\.port))
        }
    }

    func choose(_ port: Int) {
        guard let line = waiting.first(where: { $0.port == port }) else { return }
        for other in waiting where other !== line { other.close() }
        waiting = []
        follow(line)
    }

    func enter(_ password: String, keep: Bool) {
        guard case .password = state, let connection, let port else { return }
        self.password = password
        self.keep = keep
        state = .searching
        let mine = attempt
        Task {
            let next = try? await connection.line(to: port)
            guard mine == attempt else { next?.close(); return }
            if let next { follow(next) } else { end("El escritorio cerró la conexión.", passing: true) }
        }
    }

    private func follow(_ line: PortLine) {
        self.line = line
        port = line.port
        state = .searching
        let mine = attempt, password = self.password
        // Each connection has its own picture. An old one that still reads cannot paint on the new one.
        let picture = DesktopPicture()
        view.show(picture)
        let rfb = Rfb(line.queue, screen: picture, write: line.write)
        let thread = Thread { [weak self] in
            var failure: Error = ChannelEnded()
            do {
                try rfb.greet(line.banner, password)
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.started(rfb, mine) } }
                try rfb.follow()
            } catch { failure = error }
            line.close()
            let reason = failure
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finished(reason, mine) } }
        }
        thread.name = "tanatl-vnc"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func started(_ rfb: Rfb, _ mine: Int) {
        guard mine == attempt else { return }
        self.rfb = rfb
        rfb.rest(!awake)
        opened = true
        tries = 0
        state = .open(name: rfb.name)
        if keep, password != saved { remember(password) }
        keep = false
    }

    private func finished(_ error: Error, _ mine: Int) {
        guard mine == attempt else { return }
        if let need = error as? DesktopPassword { state = .password(wrong: need.wrong) }
        else if let problem = error as? Problem { end(problem.text, passing: problem.passing) }
        else { end(rfb == nil ? "El escritorio cerró la conexión." : "Se perdió la conexión con el escritorio.", passing: true) }
    }

    private func end(_ reason: String, passing: Bool) {
        drop()
        state = .ended(reason)
        retrying = passing && opened
        if retrying, awake { wait() }
    }

    private func wait() {
        let seconds = min(1 << min(tries, 4), 10)
        tries += 1
        pause = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled, let self, self.retrying, self.awake { self.connect() }
        }
    }

    /// Whether the app is in front with the vault open. Nothing is asked of the server the rest of the time.
    var awake = true {
        didSet {
            guard awake != oldValue else { return }
            if !awake { view.letGo() }
            rfb?.rest(!awake)
            guard awake else { return }
            // The iPhone may have lost the connection while it slept.
            if retrying { tries = 0; connect() } else if rfb != nil { connection?.check() }
        }
    }

    func searchAgain() {
        port = nil
        connect()
    }

    func forget() { remember("") }

    private func remember(_ value: String) {
        saved = value
        save(value)
    }

    /// Leaves the current attempt. What still arrives from it is ignored.
    private func drop() {
        attempt += 1
        pause?.cancel()
        view.letGo()
        rfb = nil
        line?.close()
        line = nil
        waiting.forEach { $0.close() }
        waiting = []
        connection?.close()
        connection = nil
    }

    func close() {
        drop()
        retrying = false
        view.resignFirstResponder()
    }
}

/// The desktop on the screen, if there is one.
@MainActor final class Desktops: ObservableObject {
    @Published private(set) var current: RemoteDesktop?
    var awake = true { didSet { current?.awake = awake } }

    func open(_ server: Server, password: String, save: @escaping @MainActor (String) -> Void) {
        close()
        let desktop = RemoteDesktop(server: server, password: password, save: save)
        current = desktop
        desktop.connect()
    }

    func close() {
        current?.close()
        current = nil
    }
}
