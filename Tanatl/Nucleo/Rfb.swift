import CommonCrypto
import Foundation
import zlib

/// Where the picture is kept. Every call comes from the reading thread. Pixels are 0xFFRRGGBB.
protocol RfbScreen: AnyObject {
    /// A new black picture. It is called before any of its pixels.
    func resize(_ width: Int, _ height: Int)
    func put(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ pixels: UnsafePointer<UInt32>)
    func copy(fromX: Int, fromY: Int, x: Int, y: Int, _ width: Int, _ height: Int)
    /// The pointer that the server wants. Transparent pixels are 0. An empty one means that it is hidden.
    func cursor(_ width: Int, _ height: Int, hotX: Int, hotY: Int, _ pixels: [UInt32])
    /// A complete picture can be shown.
    func shown()
}

struct DesktopPassword: Error { let wrong: Bool }
/// The other side ended without saying why.
struct ChannelEnded: Error {}

/// The bits of a pointer event. The wheel is made of buttons that are pressed and released.
enum MouseButton {
    static let left = 1, middle = 2, right = 4, up = 8, down = 16, towardsLeft = 32, towardsRight = 64
}

/// Bytes that arrive on one thread and are read on another, which waits for them.
final class ByteQueue: @unchecked Sendable {
    private let lock = NSCondition()
    private var parts: [[UInt8]] = []
    private var at = 0
    private var size = 0
    private var ended = false
    private var room: (() -> Void)?
    private static let enough = 1 << 20

    func feed(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        lock.lock()
        parts.append(bytes)
        size += bytes.count
        lock.signal()
        lock.unlock()
    }

    /// What was already received can still be read.
    func end() {
        lock.lock()
        ended = true
        room = nil
        lock.broadcast()
        lock.unlock()
    }

    /// Runs `work` now or when the reader catches up, so a server does not fill the memory.
    func whenRoom(_ work: @escaping () -> Void) {
        lock.lock()
        let now = size < ByteQueue.enough
        if !now { room = work }
        lock.unlock()
        if now { work() }
    }

    /// Waits for a whole line. Meant for the few short answers of a program.
    func line(max: Int) throws -> String {
        var bytes: [UInt8] = [], next: UInt8 = 0
        while true {
            _ = try read(&next, 1)
            if next == 10 { return String(decoding: bytes, as: UTF8.self) }
            guard bytes.count < max else { throw Problem("El servidor respondió algo que esta versión de Tanatl no entiende.") }
            bytes.append(next)
        }
    }

    /// Waits for something and returns how much it wrote, up to `count`.
    fileprivate func read(_ target: UnsafeMutablePointer<UInt8>, _ count: Int) throws -> Int {
        lock.lock()
        while parts.isEmpty, !ended { lock.wait() }
        guard let part = parts.first else {
            lock.unlock()
            throw ChannelEnded()
        }
        let taken = min(count, part.count - at)
        part.withUnsafeBufferPointer { target.update(from: $0.baseAddress! + at, count: taken) }
        at += taken
        if at == part.count {
            parts.removeFirst()
            at = 0
        }
        size -= taken
        var work: (() -> Void)?
        if size < ByteQueue.enough / 2 { swap(&work, &room) }
        lock.unlock()
        work?()
        return taken
    }
}

/// Numbers and blocks out of a queue. Only for the reading thread.
private final class Input {
    private let queue: ByteQueue
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Input.room)
    private var at = 0, limit = 0
    private static let room = 64 * 1024

    init(_ queue: ByteQueue) { self.queue = queue }
    deinit { buffer.deallocate() }

    func byte() throws -> Int {
        if at == limit {
            limit = try queue.read(buffer, Input.room)
            at = 0
        }
        defer { at += 1 }
        return Int(buffer[at])
    }

    func short() throws -> Int { try byte() << 8 | byte() }
    func int() throws -> Int { Int(Int32(truncatingIfNeeded: try short() << 16 | short())) }

    func take(_ target: UnsafeMutablePointer<UInt8>, _ count: Int) throws {
        var done = min(count, limit - at)
        target.update(from: buffer + at, count: done)
        at += done
        while done < count { done += try queue.read(target + done, count - done) }
    }

    func bytes(_ count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        var list = [UInt8](repeating: 0, count: count)
        try list.withUnsafeMutableBufferPointer { try take($0.baseAddress!, count) }
        return list
    }

    func skip(_ count: Int) throws {
        var left = count
        while left > 0 {
            if at == limit { _ = try byte(); at -= 1 }
            let part = min(left, limit - at)
            at += part
            left -= part
        }
    }
}

/// The client of a VNC server (RFC 6143). It has no cipher of its own: it must travel inside SSH.
/// `greet` and `follow` block and run on one thread. The other methods can be called from any thread.
final class Rfb: @unchecked Sendable {
    private let input: Input
    private let write: ([UInt8]) -> Void
    private let screen: RfbScreen
    private let inflater: ZlibPart
    private let lock = NSLock()
    private var width = 0, height = 0
    private var resting = false, owed = false
    private let tile = UnsafeMutablePointer<UInt32>.allocate(capacity: Rfb.side * Rfb.side)
    private var palette = [UInt32](repeating: 0, count: 128)
    private(set) var name = ""

    init(_ queue: ByteQueue, screen: RfbScreen, write: @escaping ([UInt8]) -> Void) {
        input = Input(queue)
        inflater = ZlibPart(input)
        self.screen = screen
        self.write = write
    }

    deinit { tile.deallocate() }

    // MARK: Greeting

    /// `banner` is the version that the server sent when the channel opened.
    func greet(_ banner: String, _ password: String) throws {
        guard let minor = Rfb.version(banner) else { throw Problem("Ese puerto no es de un escritorio VNC.") }
        write(Array("RFB 003.00\(minor)\n".utf8))
        var kinds: [Int] = []
        if minor == 3 { kinds = [try input.int()] } else { for _ in 0..<(try input.byte()) { kinds.append(try input.byte()) } }
        if kinds.isEmpty || kinds == [0] { throw refusal(try text(input.int())) }
        // The channel is already encrypted, so the simplest accepted type is enough.
        let protected: Bool
        if kinds.contains(Kind.open) { protected = false } else if kinds.contains(Kind.password) { protected = true }
        else if kinds.contains(Kind.apple) {
            throw Problem("La Mac pide su propio acceso. En Ajustes → General → Compartir → Compartir pantalla, activa que los visores VNC entren con una contraseña.")
        } else {
            throw Problem("El escritorio pide un tipo de acceso que Tanatl no admite. Configúralo sin acceso o con contraseña VNC. La conexión ya va cifrada por SSH.")
        }
        // Leaving here does not count as a failed attempt with a password.
        if protected, password.isEmpty { throw DesktopPassword(wrong: false) }
        if minor > 3 { write([UInt8(protected ? Kind.password : Kind.open)]) }
        if protected { write(try Rfb.answer(input.bytes(16), password)) }
        if protected || minor == 8 {
            let result = try input.int()
            if result != 0 {
                let reason = try minor == 8 ? text(input.int()) : ""
                if result != 2, !Rfb.isBlocked(reason), protected { throw DesktopPassword(wrong: true) }
                throw refusal(result == 2 ? "too many" : reason)
            }
        }
        write([1]) // Other viewers stay connected.
        let size = (try input.short(), try input.short())
        try input.skip(16)
        name = try text(input.int())
        _ = try resized(size.0, size.1)
        // 32 bits, 24 used, little endian, 8 for each color: blue, green, red.
        write([0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0])
        let kindsOfPart = [Part.copy, Part.zrle, Part.hextile, Part.raw, Part.cursor, Part.size, Part.screens, Part.last]
        var wanted: [UInt8] = [2, 0]
        wanted += Rfb.two(kindsOfPart.count)
        for kind in kindsOfPart { wanted += Rfb.four(kind) }
        write(wanted)
        ask(incremental: false)
    }

    private static func isBlocked(_ reason: String) -> Bool { reason.lowercased().contains("too many") }

    private func refusal(_ reason: String) -> Problem {
        Problem(Rfb.isBlocked(reason) ? "El escritorio bloqueó los intentos por un rato. Espera un momento y vuelve a intentar."
            : "El escritorio no aceptó la conexión.")
    }

    /// Text from outside. It is only shown as the name of the desktop.
    private func text(_ size: Int) throws -> String {
        guard (0...Limits.text).contains(size) else { throw Rfb.broken }
        let whole = String(decoding: try input.bytes(size), as: UTF8.self)
        return String(String(String.UnicodeScalarView(whole.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })).prefix(Limit.name))
    }

    // MARK: Pictures

    /// Receives pictures until the channel closes.
    func follow() throws -> Never {
        while true {
            switch try input.byte() {
            case 0: try picture()
            case 1:
                try input.skip(3)
                try input.skip(input.short() * 6)
            case 2: break
            case 3: // The clipboard of the server stays there.
                try input.skip(3)
                try input.skip(abs(input.int()))
            default: throw Rfb.broken
            }
        }
    }

    private func picture() throws {
        try input.skip(1)
        let count = try input.short()
        var all = false
        for _ in 0..<count {
            let x = try input.short(), y = try input.short(), w = try input.short(), h = try input.short(), kind = try input.int()
            if kind == Part.last { break }
            switch kind {
            case Part.cursor:
                try cursor(x, y, w, h)
                continue
            case Part.size:
                all = try resized(w, h) || all
                continue
            case Part.screens:
                let screens = try input.byte()
                try input.skip(3 + screens * 16)
                // The vertical position says whether a change that someone asked for failed.
                if y == 0 { all = try resized(w, h) || all }
                continue
            default: break
            }
            guard x + w <= width, y + h <= height else { throw Rfb.broken }
            switch kind {
            case Part.raw: try raw(x, y, w, h)
            case Part.copy:
                let fromX = try input.short(), fromY = try input.short()
                guard fromX + w <= width, fromY + h <= height else { throw Rfb.broken }
                if w > 0, h > 0 { screen.copy(fromX: fromX, fromY: fromY, x: x, y: y, w, h) }
            case Part.hextile: try hextile(x, y, w, h)
            case Part.zrle: try zrle(x, y, w, h)
            default: throw Rfb.broken
            }
        }
        screen.shown()
        lock.lock()
        let wait = resting && !all
        if wait { owed = true }
        lock.unlock()
        if !wait { ask(incremental: !all) }
    }

    /// Returns whether the picture was lost, so the server must send all of it again.
    private func resized(_ w: Int, _ h: Int) throws -> Bool {
        if w == width, h == height { return false }
        guard w > 0, h > 0, w * h <= Limits.pixels else { throw Problem("El escritorio es demasiado grande para verlo aquí.") }
        lock.lock()
        width = w
        height = h
        lock.unlock()
        screen.resize(w, h)
        return true
    }

    private func raw(_ x: Int, _ y: Int, _ w: Int, _ h: Int) throws {
        guard w > 0, h > 0 else { return }
        let rows = min(max(Limits.row / (w * 4), 1), h)
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: rows * w)
        defer { pixels.deallocate() }
        var done = 0
        while done < h {
            let part = min(rows, h - done)
            try pixels.withMemoryRebound(to: UInt8.self, capacity: part * w * 4) { try input.take($0, part * w * 4) }
            for i in 0..<part * w { pixels[i] = UInt32(littleEndian: pixels[i]) | Rfb.opaque }
            screen.put(x, y + done, w, part, pixels)
            done += part
        }
    }

    private func pixel() throws -> UInt32 {
        let color = try input.byte() | input.byte() << 8 | input.byte() << 16
        _ = try input.byte()
        return UInt32(color) | Rfb.opaque
    }

    private func tiles(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ size: Int, _ paint: (Int, Int) throws -> Void) throws {
        for top in stride(from: 0, to: h, by: size) {
            for left in stride(from: 0, to: w, by: size) {
                let tw = min(size, w - left), th = min(size, h - top)
                try paint(tw, th)
                screen.put(x + left, y + top, tw, th, tile)
            }
        }
    }

    private func hextile(_ x: Int, _ y: Int, _ w: Int, _ h: Int) throws {
        var back = Rfb.opaque, front = Rfb.opaque
        try tiles(x, y, w, h, 16) { tw, th in
            let kind = try input.byte()
            if kind & 1 != 0 {
                for i in 0..<tw * th { tile[i] = try pixel() }
                return
            }
            if kind & 2 != 0 { back = try pixel() }
            if kind & 4 != 0 { front = try pixel() }
            tile.update(repeating: back, count: tw * th)
            guard kind & 8 != 0 else { return }
            for _ in 0..<(try input.byte()) {
                let color = try kind & 16 != 0 ? pixel() : front
                let place = try input.byte(), size = try input.byte()
                let left = place >> 4, top = place & 15, wide = size >> 4 + 1, bottom = top + size & 15 + 1
                guard left + wide <= tw, bottom <= th else { throw Rfb.broken }
                for row in top..<bottom { (tile + row * tw + left).update(repeating: color, count: wide) }
            }
        }
    }

    private func zrle(_ x: Int, _ y: Int, _ w: Int, _ h: Int) throws {
        try inflater.start(input.int())
        try tiles(x, y, w, h, Rfb.side) { tw, th in
            let total = tw * th, kind = try inflater.read()
            switch kind {
            case 0: for i in 0..<total { tile[i] = try compact() }
            case 1: tile.update(repeating: try compact(), count: total)
            case 2...16:
                for i in 0..<kind { palette[i] = try compact() }
                let bits = kind == 2 ? 1 : kind <= 4 ? 2 : 4
                for row in 0..<th {
                    var byte = 0, left = 0
                    for column in 0..<tw {
                        if left == 0 {
                            byte = try inflater.read()
                            left = 8
                        }
                        left -= bits
                        let index = (byte >> left) & ((1 << bits) - 1)
                        guard index < kind else { throw Rfb.broken }
                        tile[row * tw + column] = palette[index]
                    }
                }
            case 128:
                var i = 0
                while i < total { i = try run(compact(), i, total) }
            case 130...255:
                let size = kind - 128
                for i in 0..<size { palette[i] = try compact() }
                var i = 0
                while i < total {
                    let index = try inflater.read()
                    guard index & 127 < size else { throw Rfb.broken }
                    if index < 128 {
                        tile[i] = palette[index]
                        i += 1
                    } else { i = try run(palette[index & 127], i, total) }
                }
            default: throw Rfb.broken
            }
        }
        try inflater.finish()
    }

    private func compact() throws -> UInt32 {
        let color = try inflater.read() | inflater.read() << 8 | inflater.read() << 16
        return UInt32(color) | Rfb.opaque
    }

    /// Paints a run whose length comes next. Returns the position after it.
    private func run(_ color: UInt32, _ from: Int, _ total: Int) throws -> Int {
        var size = 1, part = 0
        repeat {
            part = try inflater.read()
            size += part
            guard from + size <= total else { throw Rfb.broken }
        } while part == 255
        (tile + from).update(repeating: color, count: size)
        return from + size
    }

    private func cursor(_ hotX: Int, _ hotY: Int, _ w: Int, _ h: Int) throws {
        guard w * h <= Limits.cursor else { throw Rfb.broken }
        let line = (w + 7) / 8
        let bytes = try input.bytes(w * h * 4), mask = try input.bytes(line * h)
        var pixels = [UInt32](repeating: 0, count: w * h)
        for row in 0..<h {
            for column in 0..<w {
                let bit: UInt8 = 0x80 >> (column % 8)
                guard mask[row * line + column / 8] & bit != 0 else { continue }
                let i = row * w + column
                let blue = UInt32(bytes[i * 4]), green = UInt32(bytes[i * 4 + 1]), red = UInt32(bytes[i * 4 + 2])
                pixels[i] = Rfb.opaque | (red << 16) | (green << 8) | blue
            }
        }
        screen.cursor(w, h, hotX: hotX, hotY: hotY, pixels)
    }

    // MARK: What the person does

    func pointer(_ x: Int, _ y: Int, _ buttons: Int) { write([5, UInt8(truncatingIfNeeded: buttons)] + Rfb.two(x) + Rfb.two(y)) }

    /// `symbol` is an X11 keysym.
    func key(_ symbol: Int, _ down: Bool) { write([4, down ? 1 : 0, 0, 0] + Rfb.four(symbol)) }

    /// Stops asking for pictures while nobody looks.
    func rest(_ on: Bool) {
        lock.lock()
        resting = on
        let late = !on && owed
        if late { owed = false }
        lock.unlock()
        if late { ask(incremental: true) }
    }

    private func ask(incremental: Bool) {
        lock.lock()
        let size = Rfb.two(width) + Rfb.two(height)
        lock.unlock()
        write([3, incremental ? 1 : 0, 0, 0, 0, 0] + size)
    }

    private static func two(_ value: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)] }
    private static func four(_ value: Int) -> [UInt8] { two(value >> 16) + two(value) }

    private enum Kind { static let open = 1, password = 2, apple = 30 }
    private enum Part { static let raw = 0, copy = 1, hextile = 5, zrle = 16, size = -223, last = -224, cursor = -239, screens = -308 }
    private enum Limits { static let row = 256 * 1024, text = 64 * 1024, cursor = 512 * 512, pixels = 1 << 24 }
    private static let side = 64
    private static let opaque: UInt32 = 0xFF00_0000

    static let broken = Problem("El escritorio envió datos que Tanatl no entiende.")

    /// The version to use with a server: 3, 7 or 8. Nil when it does not speak VNC.
    static func version(_ banner: String) -> Int? {
        guard let match = banner.wholeMatch(of: #/RFB (\d{3})\.(\d{3})\n/#), let major = Int(match.1), let minor = Int(match.2) else { return nil }
        return major > 3 || minor >= 8 ? 8 : minor == 7 ? 7 : 3
    }

    /// VNC passwords have up to eight characters and their bits are used in reverse.
    static func answer(_ challenge: [UInt8], _ password: String) throws -> [UInt8] {
        var key: [UInt8] = password.unicodeScalars.prefix(8).map { $0.value < 256 ? UInt8($0.value) : UInt8(ascii: "?") }
        key += [UInt8](repeating: 0, count: 8 - key.count)
        for i in key.indices {
            var flipped: UInt8 = 0
            for bit in 0..<8 where key[i] & (UInt8(1) << bit) != 0 { flipped |= UInt8(0x80) >> bit }
            key[i] = flipped
        }
        var result = [UInt8](repeating: 0, count: challenge.count), count = 0
        // The protocol fixes this cipher. SSH protects the exchange.
        let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode), key, kCCKeySizeDES, nil,
                             challenge, challenge.count, &result, result.count, &count)
        guard status == kCCSuccess, count == challenge.count else { throw Problem("No se pudo preparar la contraseña del escritorio.") }
        return result
    }
}

/// One compressed stream that arrives in parts, each one with its size.
private final class ZlibPart {
    private let input: Input
    // The library keeps this address, so it cannot be a property of Swift.
    private let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    private let packed = UnsafeMutablePointer<UInt8>.allocate(capacity: ZlibPart.room)
    private let plain = UnsafeMutablePointer<UInt8>.allocate(capacity: ZlibPart.room)
    private let ready: Bool
    private var left = 0, at = 0, end = 0
    private static let room = 32 * 1024

    init(_ input: Input) {
        self.input = input
        stream.initialize(to: z_stream())
        ready = inflateInit_(stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
    }

    deinit {
        if ready { inflateEnd(stream) }
        stream.deallocate()
        packed.deallocate()
        plain.deallocate()
    }

    func start(_ size: Int) throws {
        guard ready, size >= 0 else { throw Rfb.broken }
        left = size
    }

    func read() throws -> Int {
        if at == end, try !more() { throw Rfb.broken }
        defer { at += 1 }
        return Int(plain[at])
    }

    /// The rest can still change the state of the stream, so it is not skipped.
    func finish() throws {
        at = end
        while try more() { at = end }
    }

    private func more() throws -> Bool {
        while true {
            stream.pointee.next_out = plain
            stream.pointee.avail_out = UInt32(ZlibPart.room)
            let result = inflate(stream, Z_SYNC_FLUSH)
            guard result == Z_OK || result == Z_BUF_ERROR || result == Z_STREAM_END else { throw Rfb.broken }
            let count = ZlibPart.room - Int(stream.pointee.avail_out)
            if count > 0 {
                at = 0
                end = count
                return true
            }
            guard result != Z_STREAM_END else { throw Rfb.broken }
            if left == 0 { return false }
            let part = min(left, ZlibPart.room)
            try input.take(packed, part)
            stream.pointee.next_in = packed
            stream.pointee.avail_in = UInt32(part)
            left -= part
        }
    }
}

/// X11 names of the keys.
enum KeySymbol {
    static let backspace = 0xFF08, tab = 0xFF09, enter = 0xFF0D, escape = 0xFF1B, home = 0xFF50, left = 0xFF51, up = 0xFF52, right = 0xFF53,
        down = 0xFF54, pageUp = 0xFF55, pageDown = 0xFF56, end = 0xFF57, insert = 0xFF63, f1 = 0xFFBE, shift = 0xFFE1, control = 0xFFE3,
        alt = 0xFFE9, command = 0xFFEB, delete = 0xFFFF

    static func of(_ scalar: Unicode.Scalar) -> Int {
        switch scalar.value {
        case 10, 13: return enter
        case 9: return tab
        case 0x20...0x7E, 0xA0...0xFF: return Int(scalar.value)
        default: return 0x100_0000 | Int(scalar.value)
        }
    }
}
