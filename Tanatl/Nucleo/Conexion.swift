import CryptoKit
import Foundation
import Network
import NIOCore
import NIOSSH
import NIOTransportServices
import UIKit

/// The server is not verified yet. Nothing was sent to it apart from the key exchange.
struct UnknownHost: Error { let fingerprint: String }

/// An authenticated connection. It verifies the server before it sends any credential.
final class SshConnection: @unchecked Sendable {
    private let channel: Channel
    private let watcher: Watcher

    private init(channel: Channel, watcher: Watcher) {
        self.channel = channel
        self.watcher = watcher
    }

    /// A `watchful` connection notices in about thirty seconds that the network was lost, so that something can return to it.
    static func open(_ server: Server, watchful: Bool = false) async throws -> SshConnection {
        let place = try SshAddress(server.address)
        let access: Access = server.privateKey.isEmpty ? .password(server.password)
            : .key(try await Task.detached { try SshKey.read(server.privateKey, phrase: server.password).key }.value)
        do { return try await open(server, place, access, watchful) } catch {
            guard place.isLocal, isUnreachable(error) else { throw readable(error, place) }
            // The first connection to the local network fails while iOS shows its permission question.
            await answeredPermission()
            do { return try await open(server, place, access, watchful) } catch { throw readable(error, place) }
        }
    }

    private static func open(_ server: Server, _ place: SshAddress, _ access: Access, _ watchful: Bool) async throws -> SshConnection {
        let watcher = Watcher()
        let saved = server.fingerprint, user = server.user
        var bootstrap = NIOTSConnectionBootstrap(group: NIOTSEventLoopGroup.singleton)
            .connectTimeout(.seconds(12))
            .channelOption(NIOTSChannelOptions.waitForActivity, value: false)
            .channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), TCP_NODELAY), value: 1)
            .channelOption(ChannelOptions.socket(SocketOptionLevel(SOL_SOCKET), SO_KEEPALIVE), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    var settings = SSHClientConfiguration(userAuthDelegate: Login(user: user, access: access),
                                                          serverAuthDelegate: HostCheck(saved: saved))
                    // The window is 64 times this size. A smaller one lets Control C stop a long output sooner.
                    settings.maximumPacketSize = 32 * 1024
                    let ssh = NIOSSHHandler(role: .client(settings), allocator: channel.allocator, inboundChildChannelInitializer: nil)
                    try channel.pipeline.syncOperations.addHandlers([ssh, watcher])
                }
            }
        let pace = watchful ? [(TCP_KEEPALIVE, 10), (TCP_KEEPINTVL, 5), (TCP_KEEPCNT, 4), (TCP_RXT_CONNDROPTIME, 30)] : [(TCP_KEEPALIVE, 20)]
        for (name, value) in pace {
            bootstrap = bootstrap.channelOption(ChannelOptions.socket(SocketOptionLevel(IPPROTO_TCP), name), value: CInt(value))
        }
        let channel = try await bootstrap.connect(host: place.host, port: place.port).get()
        let connection = SshConnection(channel: channel, watcher: watcher)
        do {
            // The server accepts a session only after the login.
            let probe = try await connection.session { _ in }
            watcher.ready(channel.eventLoop)
            probe.close(promise: nil)
            return connection
        } catch {
            connection.close()
            throw error
        }
    }

    /// Opens a channel. `setUp` runs on its event loop before the server answers.
    private func session(_ type: SSHChannelType = .session, _ setUp: @escaping @Sendable (Channel) throws -> Void) async throws -> Channel {
        let channel = self.channel, watcher = self.watcher
        let promise = channel.eventLoop.makePromise(of: Channel.self)
        channel.eventLoop.execute {
            guard channel.isActive else { return promise.fail(watcher.error ?? ChannelError.ioOnClosedChannel) }
            do {
                try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self).createChannel(promise, channelType: type) { child, _ in
                    child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMap {
                        child.eventLoop.makeCompletedFuture { try setUp(child) }
                    }
                }
            } catch { promise.fail(error) }
        }
        return try await promise.futureResult.flatMapErrorThrowing { throw watcher.error ?? $0 }.get()
    }

    /// Closes the connection when the server does not answer soon. An iPhone that wakes up can keep one that is already dead.
    func check() {
        let channel = self.channel
        let limit = channel.eventLoop.scheduleTask(in: .seconds(6)) { channel.close(promise: nil) }
        Task {
            let probe = try? await session { _ in }
            limit.cancel()
            probe?.close(promise: nil)
        }
    }

    /// Opens a terminal with the login shell or with `command`. `received` and `ended` run on the main thread.
    /// The server slows down when the screen cannot keep up.
    func shell(columns: Int, rows: Int, command: String? = nil, received: @escaping @MainActor ([UInt8]) -> Void,
               ended: @escaping @MainActor (String?) -> Void) async throws -> SshShell {
        let ready = channel.eventLoop.makePromise(of: Void.self)
        let child: Channel
        do {
            child = try await session { child in
                let handler = ShellHandler(columns: columns, rows: rows, command: command, ready: ready, received: received, ended: ended)
                try child.pipeline.syncOperations.addHandler(handler)
                child.setOption(ChannelOptions.autoRead, value: false).whenFailure { child.pipeline.fireErrorCaught($0) }
            }
        } catch {
            ready.fail(error)
            throw error
        }
        try await ready.futureResult.get()
        return SshShell(channel: child)
    }

    /// Runs a script with `sh`. It travels by standard input, so any login shell works. Returns its exit status.
    /// Without a `limit` it can take hours. Cancelling the task closes its channel.
    func run(_ script: String, limit: TimeAmount? = .seconds(20)) async throws -> Int {
        let status = channel.eventLoop.makePromise(of: Int.self)
        let child: Channel
        do {
            child = try await session { try $0.pipeline.syncOperations.addHandler(ScriptHandler(script: script, status: status)) }
        } catch {
            status.fail(error)
            throw error
        }
        let end = limit.map { child.eventLoop.scheduleTask(in: $0) { child.close(promise: nil) } }
        defer { end?.cancel() }
        return try await withTaskCancellationHandler { try await status.futureResult.get() } onCancel: { child.close(promise: nil) }
    }

    /// SSH does not let this user reach the ports of the server.
    struct Forbidden: Error {}

    /// A channel to a desktop of the server itself, in a port or shared by Tanatl. Nil when nothing there greets as one.
    func line(to port: Int) async throws -> PortLine? {
        let found: PortLine?
        if port == RemoteDesktop.shared { found = try await program("tanatl --desktop-link", mark: "@@tanatl:vnc", greeting: 12) } else {
            let here = try SocketAddress(ipAddress: "127.0.0.1", port: 0)
            found = try await stream(.directTCPIP(.init(targetHost: "127.0.0.1", targetPort: port, originatorAddress: here)), port: port, greeting: 12)
        }
        guard let line = found else { return nil }
        if Rfb.version(line.banner) != nil { return line }
        line.close()
        return nil
    }

    /// Runs a program and talks to it. What the shell of the account prints comes before the line that ends with `mark`.
    /// Nil when the program is not there.
    func program(_ command: String, mark: String, greeting: Int = 0) async throws -> PortLine? {
        try await stream(.session, command: command, mark: mark, port: 0, greeting: greeting)
    }

    private func stream(_ type: SSHChannelType, command: String? = nil, mark: String? = nil, port: Int, greeting size: Int) async throws -> PortLine? {
        let greeting = channel.eventLoop.makePromise(of: String.self)
        let queue = ByteQueue()
        let child: Channel
        do {
            child = try await session(type) { child in
                try child.pipeline.syncOperations.addHandler(LineHandler(command: command, mark: mark, size: size, greeting: greeting, queue: queue))
                child.setOption(ChannelOptions.autoRead, value: false).whenFailure { child.pipeline.fireErrorCaught($0) }
            }
        } catch {
            greeting.fail(error)
            guard let ssh = error as? NIOSSHError, ssh.type == .channelSetupRejected else { throw error }
            if ssh.description.contains("Reason: 1 ") { throw Forbidden() }
            return nil
        }
        // Something that never greets would keep this waiting.
        let limit = child.eventLoop.scheduleTask(in: .seconds(6)) { child.close(promise: nil) }
        defer { limit.cancel() }
        guard let banner = try? await greeting.futureResult.get() else {
            child.close(promise: nil)
            return nil
        }
        return PortLine(port: port, banner: banner, queue: queue, channel: child)
    }

    var isActive: Bool { channel.isActive }
    func close() { channel.close(promise: nil) }

    /// The fingerprint that the server presents now. No credentials are sent.
    static func fingerprint(of server: Server) async throws -> String {
        var probe = server
        probe.fingerprint = ""
        probe.privateKey = ""
        probe.password = ""
        do {
            let connection = try await open(probe)
            connection.close()
            throw Problem("No se pudo leer la huella del servidor.")
        } catch let host as UnknownHost { return host.fingerprint }
    }

    // MARK: Errors

    private static func isUnreachable(_ error: Error) -> Bool {
        switch error as? NWError {
        case .posix(let code): return [.EHOSTUNREACH, .ENETUNREACH, .ENETDOWN, .EHOSTDOWN, .EPERM, .EACCES].contains(code)
        case .dns: return true
        default: return false
        }
    }

    @MainActor private static func answeredPermission() async {
        try? await Task.sleep(for: .milliseconds(800))
        for _ in 0..<60 where UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .seconds(1)) }
        try? await Task.sleep(for: .milliseconds(400))
    }

    private static func readable(_ error: Error, _ place: SshAddress) -> Error {
        if error is Problem || error is UnknownHost { return error }
        if place.isLocal, isUnreachable(error) {
            return Problem("No se encontró el servidor en tu red. Revisa la dirección, el Wi-Fi y que Tanatl esté activo en Ajustes → Privacidad y seguridad → Red local.", passing: true)
        }
        let type = (error as? NIOSSHError)?.type
        return Problem(message(error), passing: type != .keyExchangeNegotiationFailure && type != .invalidExchangeHashSignature)
    }

    /// Whether it is worth trying again without asking.
    static func isPassing(_ error: Error) -> Bool { error is UnknownHost ? false : (error as? Problem)?.passing ?? true }

    static func message(_ error: Error) -> String {
        if let problem = error as? Problem { return problem.text }
        if error is UnknownHost { return "Falta verificar la huella del servidor. Hazlo en Huellas." }
        if let network = error as? NWError {
            switch network {
            case .dns: return "No se encontró el servidor. Revisa la dirección y la red."
            case .posix(.ECONNREFUSED): return "El servidor rechazó la conexión. Comprueba el puerto y que SSH esté activo."
            case .posix(.ETIMEDOUT): return "El servidor tardó demasiado en responder."
            default: return "No se pudo conectar. Comprueba la red, el servidor y el puerto."
            }
        }
        if let ssh = error as? NIOSSHError {
            if ssh.type == .keyExchangeNegotiationFailure {
                return "El servidor no ofrece un cifrado compatible. Tanatl usa AES-GCM y servidores con llave Ed25519 o ECDSA."
            }
            if ssh.type == .invalidExchangeHashSignature { return "El servidor no pudo demostrar su identidad. Se bloqueó la conexión." }
        }
        if let channel = error as? ChannelError {
            if case .connectTimeout = channel { return "El servidor tardó demasiado en responder." }
            return "El servidor cerró la conexión. Vuelve a intentar."
        }
        return "No se pudo abrir la conexión SSH. Revisa el puerto y la configuración del servidor."
    }
}

private enum Access {
    case password(String)
    case key(NIOSSHPrivateKey)
}

/// Offers the only credential once.
private final class Login: NIOSSHClientUserAuthenticationDelegate {
    private let user: String
    private let access: Access
    private var offered = false

    init(user: String, access: Access) {
        self.user = user
        self.access = access
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        switch access {
        case .password(let password):
            if !availableMethods.contains(.password) {
                return nextChallengePromise.fail(Problem("El servidor no permite entrar con contraseña. Usa una llave."))
            }
            if offered { return nextChallengePromise.fail(Problem("No se aceptó el usuario o la contraseña. Comprueba que SSH permita ese acceso.")) }
            offered = true
            nextChallengePromise.succeed(.init(username: user, serviceName: "", offer: .password(.init(password: password))))
        case .key(let key):
            if offered || !availableMethods.contains(.publicKey) {
                return nextChallengePromise.fail(Problem("El servidor no aceptó la llave. Comprueba el usuario y que la llave pública esté en authorized_keys."))
            }
            offered = true
            nextChallengePromise.succeed(.init(username: user, serviceName: "", offer: .privateKey(.init(privateKey: key))))
        }
    }
}

private final class HostCheck: NIOSSHClientServerAuthenticationDelegate {
    private let saved: String
    init(saved: String) { self.saved = saved }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let parts = String(openSSHPublicKey: hostKey).split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else {
            return validationCompletePromise.fail(Problem("No se pudo leer la huella del servidor."))
        }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
        let now = "SHA256:" + digest
        if saved.isEmpty { validationCompletePromise.fail(UnknownHost(fingerprint: now)) }
        else if saved == now { validationCompletePromise.succeed(()) }
        else {
            validationCompletePromise.fail(Problem("Cambió la huella SSH. Se bloqueó la conexión. Compárala en Huellas antes de volver a entrar."))
        }
    }
}

/// Keeps the first error, which says more than the closed channel that follows. Used only on the event loop.
private final class Watcher: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any
    private(set) var error: Error?
    private var limit: Scheduled<Void>?

    func handlerAdded(context: ChannelHandlerContext) {
        let channel = context.channel
        limit = context.eventLoop.scheduleTask(in: .seconds(40)) { [weak self] in
            self?.error = self?.error ?? Problem("El servidor tardó demasiado en responder.", passing: true)
            channel.close(promise: nil)
        }
    }

    func ready(_ loop: EventLoop) { loop.execute { self.limit?.cancel() } }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        self.error = self.error ?? error
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        limit?.cancel()
        context.fireChannelInactive()
    }
}

/// An interactive shell. Every method can be called from any thread and does nothing after the end.
final class SshShell: @unchecked Sendable {
    private let channel: Channel
    fileprivate init(channel: Channel) { self.channel = channel }

    func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: bytes))), promise: nil)
    }

    func resize(columns: Int, rows: Int) {
        channel.triggerUserOutboundEvent(SSHChannelRequestEvent.WindowChangeRequest(terminalCharacterWidth: columns, terminalRowHeight: rows,
            terminalPixelWidth: 0, terminalPixelHeight: 0), promise: nil)
    }
}

private final class ShellHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    private let columns: Int, rows: Int, command: String?
    private var ready: EventLoopPromise<Void>?
    private let received: @MainActor ([UInt8]) -> Void
    private let ended: @MainActor (String?) -> Void
    private var answers = 0
    private var opened = false
    private var normal = false
    private var pending: [UInt8] = []

    init(columns: Int, rows: Int, command: String?, ready: EventLoopPromise<Void>, received: @escaping @MainActor ([UInt8]) -> Void,
         ended: @escaping @MainActor (String?) -> Void) {
        self.columns = columns
        self.rows = rows
        self.command = command
        self.ready = ready
        self.received = received
        self.ended = ended
    }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.PseudoTerminalRequest(wantReply: true, term: "xterm-256color",
            terminalCharacterWidth: columns, terminalRowHeight: rows, terminalPixelWidth: 0, terminalPixelHeight: 0,
            terminalModes: SSHTerminalModes([:])), promise: nil)
        if let command { context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true), promise: nil) }
        else { context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true), promise: nil) }
        context.fireChannelActive()
        context.read()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            answers += 1
            if answers == 2 {
                opened = true
                finish(nil)
            }
        case is ChannelFailureEvent:
            finish(Problem("El servidor no permitió abrir una terminal."))
            context.close(promise: nil)
        case is SSHChannelRequestEvent.ExitStatus, is SSHChannelRequestEvent.ExitSignal:
            normal = true
        case let event as ChannelEvent where event == .inputClosed:
            context.close(promise: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .byteBuffer(let buffer) = unwrapInboundIn(data).data else { return }
        pending += buffer.readableBytesView
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        let channel = context.channel
        guard !pending.isEmpty else { return channel.read() }
        let bytes = pending
        pending = []
        let received = self.received
        // The next read waits for the screen.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { received(bytes) }
            channel.read()
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(error)
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish(Problem("El servidor cerró la terminal al abrirla.", passing: true))
        let reason = normal ? nil : "Se perdió la conexión con el servidor."
        let ended = self.ended
        if opened { DispatchQueue.main.async { MainActor.assumeIsolated { ended(reason) } } }
        context.fireChannelInactive()
    }

    private func finish(_ error: Error?) {
        if let error { ready?.fail(error) } else { ready?.succeed(()) }
        ready = nil
    }
}

private final class ScriptHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    private let script: String
    private var status: EventLoopPromise<Int>?

    init(script: String, status: EventLoopPromise<Int>) {
        self.script = script
        self.status = status
    }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: "sh", wantReply: true), promise: nil)
        context.fireChannelActive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            let channel = context.channel
            channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(string: script)))).whenComplete { _ in
                channel.close(mode: .output, promise: nil)
            }
        case is ChannelFailureEvent:
            finish(.failure(Problem("El servidor no permitió ejecutar el comando.")))
            context.close(promise: nil)
        case let exit as SSHChannelRequestEvent.ExitStatus:
            finish(.success(exit.exitStatus))
            context.close(promise: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        finish(.failure(error))
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        finish(.failure(Problem("El servidor cerró la conexión antes de terminar.", passing: true)))
        context.fireChannelInactive()
    }

    private func finish(_ result: Result<Int, Error>) {
        status?.completeWith(result)
        status = nil
    }
}

/// A channel to a port or a program of the server. Every method can be called from any thread and does nothing after the end.
final class PortLine: @unchecked Sendable {
    let port: Int
    /// The first bytes, which are not in the queue.
    let banner: String
    let queue: ByteQueue
    private let channel: Channel

    fileprivate init(port: Int, banner: String, queue: ByteQueue, channel: Channel) {
        self.port = port
        self.banner = banner
        self.queue = queue
        self.channel = channel
    }

    func write(_ bytes: [UInt8]) {
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: bytes))), promise: nil)
    }

    func close() {
        queue.end()
        channel.close(promise: nil)
    }
}

private final class LineHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    private let command: String?
    private var mark: [UInt8]?
    private let size: Int
    private var greeting: EventLoopPromise<String>?
    private let queue: ByteQueue
    private var first: [UInt8] = []
    private var noise = 0

    /// `greeting` receives the first `size` bytes after the line that ends with `mark`.
    init(command: String?, mark: String?, size: Int, greeting: EventLoopPromise<String>, queue: ByteQueue) {
        self.command = command
        self.mark = mark.map { Array($0.utf8) }
        self.size = size
        self.greeting = greeting
        self.queue = queue
    }

    func channelActive(context: ChannelHandlerContext) {
        if let command { context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true), promise: nil) }
        context.fireChannelActive()
        context.read()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        // The errors of a program are not part of what it says.
        guard part.type == .channel, case .byteBuffer(let buffer) = part.data else { return }
        guard greeting != nil else { return queue.feed(Array(buffer.readableBytesView)) }
        first += buffer.readableBytesView
        if mark != nil { skipNoise() }
        if noise + first.count > 64 * 1024 { return context.close(promise: nil) }
        guard mark == nil, first.count >= size else { return }
        queue.feed(Array(first.dropFirst(size)))
        greeting?.succeed(String(decoding: first.prefix(size), as: UTF8.self))
        greeting = nil
    }

    private func skipNoise() {
        while let mark, let end = first.firstIndex(of: 10) {
            let line = first[..<end].last == 13 ? first[..<(end - 1)] : first[..<end]
            if line.suffix(mark.count).elementsEqual(mark) { self.mark = nil }
            noise += end + 1
            first.removeSubrange(...end)
        }
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        let channel = context.channel
        // The server waits while the picture cannot keep up.
        queue.whenRoom { channel.read() }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let event = event as? ChannelEvent, event == .inputClosed { context.close(promise: nil) }
        else if event is ChannelFailureEvent { context.close(promise: nil) }
        else { context.fireUserInboundEventTriggered(event) }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }

    func channelInactive(context: ChannelHandlerContext) {
        greeting?.fail(ChannelEnded())
        greeting = nil
        queue.end()
        context.fireChannelInactive()
    }
}

/// Adds a public key to authorized_keys once.
func installScript(_ line: String) throws -> String {
    let parts = line.split(separator: " ")
    guard parts.count >= 2, isPlain(line, max: Limit.key), !line.contains("'") else { throw Problem("No se pudo preparar la llave pública.") }
    return """
    umask 077
    cd && mkdir -p .ssh && touch .ssh/authorized_keys || exit 1
    if ! grep -qF '\(parts[1])' .ssh/authorized_keys; then
      if [ -s .ssh/authorized_keys ] && [ -n "$(tail -c 1 .ssh/authorized_keys)" ]; then echo >> .ssh/authorized_keys || exit 1; fi
      printf '%s\\n' '\(line)' >> .ssh/authorized_keys || exit 1
    fi
    exit 0

    """
}
