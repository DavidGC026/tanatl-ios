import SwiftUI
import UIKit

/// The picture of one connection. The reading thread paints it and the screen takes copies.
final class DesktopPicture: RfbScreen, @unchecked Sendable {
    private let lock = NSLock()
    private var pixels: UnsafeMutablePointer<UInt32>?
    private(set) var width = 0, height = 0
    private var late = false
    /// These run on the main thread.
    var resized: (@MainActor (Int, Int) -> Void)?
    var changed: (@MainActor () -> Void)?
    var pointed: (@MainActor (CGImage?, CGPoint) -> Void)?

    deinit { pixels?.deallocate() }

    func resize(_ width: Int, _ height: Int) {
        let fresh = UnsafeMutablePointer<UInt32>.allocate(capacity: width * height)
        fresh.initialize(repeating: 0xFF00_0000, count: width * height)
        lock.lock()
        pixels?.deallocate()
        pixels = fresh
        self.width = width
        self.height = height
        lock.unlock()
        DispatchQueue.main.async { MainActor.assumeIsolated { self.resized?(width, height) } }
    }

    func put(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ source: UnsafePointer<UInt32>) {
        lock.lock()
        defer { lock.unlock() }
        guard let pixels else { return }
        for row in 0..<height { (pixels + (y + row) * self.width + x).update(from: source + row * width, count: width) }
    }

    func copy(fromX: Int, fromY: Int, x: Int, y: Int, _ width: Int, _ height: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard let pixels else { return }
        // Both areas can overlap, so the first rows to move are those that would be painted over.
        for step in 0..<height {
            let row = fromY < y ? height - 1 - step : step
            memmove(pixels + (y + row) * self.width + x, pixels + (fromY + row) * self.width + fromX, width * 4)
        }
    }

    func cursor(_ width: Int, _ height: Int, hotX: Int, hotY: Int, _ pixels: [UInt32]) {
        let data = pixels.withUnsafeBytes { Data($0) }
        let image = width > 0 && height > 0 ? DesktopPicture.image(data, width, height, .premultipliedFirst) : nil
        DispatchQueue.main.async { MainActor.assumeIsolated { self.pointed?(image, CGPoint(x: hotX, y: hotY)) } }
    }

    func shown() {
        lock.lock()
        let wait = late
        late = true
        lock.unlock()
        // If the screen is late, it will take the newest picture anyway.
        if !wait { DispatchQueue.main.async { MainActor.assumeIsolated { self.changed?() } } }
    }

    func image() -> CGImage? {
        lock.lock()
        late = false
        let size = (width, height)
        let data = pixels.map { Data(bytes: $0, count: size.0 * size.1 * 4) }
        lock.unlock()
        return data.flatMap { DesktopPicture.image($0, size.0, size.1, .noneSkipFirst) }
    }

    private static func image(_ data: Data, _ width: Int, _ height: Int, _ alpha: CGImageAlphaInfo) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Red, green and blue of a point.
    func color(_ x: Int, _ y: Int) -> UInt32? {
        lock.lock()
        defer { lock.unlock() }
        guard let pixels, (0..<width).contains(x), (0..<height).contains(y) else { return nil }
        return pixels[y * width + x] & 0xFF_FFFF
    }
}

/// Which part of the desktop is seen. `x` and `y` are the position of its corner in the view.
struct Viewport {
    private(set) var view = CGSize.zero
    private(set) var width = 0, height = 0
    private(set) var scale: CGFloat = 1
    private(set) var x: CGFloat = 0, y: CGFloat = 0

    private var ready: Bool { view.width > 0 && view.height > 0 && width > 0 && height > 0 }
    private var whole: CGFloat { min(view.width / CGFloat(width), view.height / CGFloat(height)) }
    /// Whether the whole desktop is seen.
    var fits: Bool { !ready || scale <= whole * 1.001 }
    var frame: CGRect { CGRect(x: x, y: y, width: CGFloat(width) * scale, height: CGFloat(height) * scale) }

    mutating func desktop(_ width: Int, _ height: Int) {
        self.width = width
        self.height = height
        fit()
    }

    /// The part around `point` of the desktop stays visible.
    mutating func resize(_ size: CGSize, around point: CGPoint) {
        // With the keyboard open the whole desktop could be too small to read, so it keeps its size.
        let keyboard = ready && size.width == view.width && size.height < view.height
        let before = fits
        view = size
        if before, !keyboard { return fit() }
        zoom(1, at: .zero)
        follow(point)
    }

    mutating func fit() {
        guard ready else { return }
        scale = whole
        settle()
    }

    /// Fills the view around a point of the desktop.
    mutating func fill(_ point: CGPoint) {
        guard ready else { return }
        // A desktop with the shape of the view would not change.
        let wanted = max(view.width / CGFloat(width), view.height / CGFloat(height))
        scale = wanted < whole * 1.2 ? whole * 2 : wanted
        x = view.width / 2 - point.x * scale
        y = view.height / 2 - point.y * scale
        settle()
    }

    mutating func zoom(_ factor: CGFloat, at point: CGPoint) {
        guard ready else { return }
        let next = min(max(scale * factor, whole), max(whole * 2, 6))
        x = point.x - (point.x - x) * next / scale
        y = point.y - (point.y - y) * next / scale
        scale = next
        settle()
    }

    mutating func pan(_ dx: CGFloat, _ dy: CGFloat) {
        x += dx
        y += dy
        settle()
    }

    /// Moves only what is needed to see a point of the desktop and something around it.
    mutating func follow(_ point: CGPoint) {
        let margin = min(view.width, view.height) / 6
        let px = x + point.x * scale, py = y + point.y * scale
        x += min(max(px, margin), max(margin, view.width - margin)) - px
        y += min(max(py, margin), max(margin, view.height - margin)) - py
        settle()
    }

    private mutating func settle() {
        guard ready else { return }
        func place(_ at: CGFloat, _ size: CGFloat, _ room: CGFloat) -> CGFloat { size <= room ? (room - size) / 2 : min(max(at, room - size), 0) }
        x = place(x, CGFloat(width) * scale, view.width)
        y = place(y, CGFloat(height) * scale, view.height)
    }

    func toDesktop(_ point: CGPoint) -> CGPoint { inside(CGPoint(x: (point.x - x) / scale, y: (point.y - y) / scale)) }

    func inside(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), CGFloat(max(0, width - 1))), y: min(max(point.y, 0), CGFloat(max(0, height - 1))))
    }
}

/// Shows the desktop and turns fingers and keyboards into events for it.
final class DesktopView: UIView, UIKeyInput {
    enum Mode: String, CaseIterable, Identifiable {
        case touch, mouse, watch
        var id: Self { self }
        var title: String {
            switch self {
            case .touch: return "Tocar"
            case .mouse: return "Mover el ratón"
            case .watch: return "Solo ver"
            }
        }
        var hint: String {
            switch self {
            case .touch: return "Toca donde quieras hacer clic. Un dedo mueve la vista si la ampliaste."
            case .mouse: return "El dedo mueve la flecha como en un panel táctil. Toca para hacer clic donde esté la flecha."
            case .watch: return "Nada de lo que toques llega al equipo."
            }
        }
        var icon: String {
            switch self {
            case .touch: return "hand.tap"
            case .mouse: return "cursorarrow.motionlines"
            case .watch: return "eye"
            }
        }
    }

    /// Position in the desktop and pressed buttons.
    var pointer: ((Int, Int, Int) -> Void)?
    var key: ((Int, Bool) -> Void)?
    var modifiersChanged: (() -> Void)?
    var typingChanged: ((Bool) -> Void)?
    var mode = Mode.touch {
        didSet {
            letGo()
            place()
        }
    }
    private(set) var picture = DesktopPicture()
    private var port = Viewport()
    private var at = CGPoint.zero
    private let canvas = CALayer()
    private let arrow = CALayer()
    private var shape: (image: CGImage, hot: CGPoint)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        clipsToBounds = true
        backgroundColor = UIColor(Dvg.base)
        canvas.contentsGravity = .resize
        arrow.contentsGravity = .resize
        layer.addSublayer(canvas)
        layer.addSublayer(arrow)
        isAccessibilityElement = true
        accessibilityIdentifier = "escritorio"
        // VoiceOver lets the fingers reach the desktop.
        accessibilityTraits = .allowsDirectInteraction
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: The picture

    func show(_ next: DesktopPicture) {
        picture.resized = nil
        picture.changed = nil
        picture.pointed = nil
        picture = next
        next.resized = { [weak self] width, height in
            guard let self else { return }
            self.port.desktop(width, height)
            self.at = CGPoint(x: width / 2, y: height / 2)
            self.place()
        }
        next.changed = { [weak self] in
            guard let self else { return }
            self.still { self.canvas.contents = self.picture.image() }
        }
        next.pointed = { [weak self] image, hot in
            self?.shape = image.map { ($0, hot) }
            self?.place()
        }
        shape = nil
        still { canvas.contents = nil }
    }

    private func still(_ work: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        work()
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if port.view != bounds.size { port.resize(bounds.size, around: at) }
        place()
    }

    private func place() {
        still {
            canvas.frame = port.frame
            let tip = CGPoint(x: port.x + at.x * port.scale, y: port.y + at.y * port.scale)
            if let shape {
                arrow.contents = shape.image
                arrow.frame = CGRect(x: tip.x - shape.hot.x * port.scale, y: tip.y - shape.hot.y * port.scale,
                                     width: CGFloat(shape.image.width) * port.scale, height: CGFloat(shape.image.height) * port.scale)
            } else {
                // The server draws its own arrow or hides it, but the person needs to know where it is.
                arrow.contents = DesktopView.ownArrow.cgImage
                arrow.frame = CGRect(origin: CGPoint(x: tip.x - 1, y: tip.y - 1), size: DesktopView.ownArrow.size)
            }
            arrow.isHidden = port.width == 0 || (shape == nil && mode != .mouse)
        }
    }

    private static let ownArrow = UIGraphicsImageRenderer(size: CGSize(width: 15, height: 20)).image { _ in
        let path = UIBezierPath()
        for (index, point) in [(1, 1), (1, 18), (5.5, 14), (13, 13.5)].enumerated() {
            let place = CGPoint(x: point.0, y: point.1)
            if index == 0 { path.move(to: place) } else { path.addLine(to: place) }
        }
        path.close()
        path.lineWidth = 1.5
        path.lineJoinStyle = .round
        UIColor(Dvg.ivory).setFill()
        path.fill()
        UIColor(Dvg.base).setStroke()
        path.stroke()
    }

    /// Alternates between the whole desktop and a view that fills the screen.
    func toggleFit() {
        if port.fits { port.fill(at) } else { port.fit() }
        place()
    }

    // MARK: The pointer

    private var pressed = 0

    private func report() { if mode != .watch { pointer?(Int(at.x), Int(at.y), pressed) } }

    private func hold(_ buttons: Int) {
        pressed = buttons
        report()
    }

    private func click(_ button: Int) {
        hold(0)
        hold(button)
        hold(0)
    }

    private func touch(_ point: CGPoint) {
        at = port.toDesktop(point)
        place()
    }

    private func move(_ dx: CGFloat, _ dy: CGFloat) {
        at = port.inside(CGPoint(x: at.x + dx, y: at.y + dy))
        port.follow(at)
        place()
        report()
    }

    /// Lets go of everything, so that no button or key stays pressed in the desktop.
    func letGo() {
        waiting?.cancel()
        phase = .done
        if pressed != 0 { hold(0) }
        down.values.forEach { key?($0, false) }
        down = [:]
    }

    // MARK: Fingers

    private enum Phase { case waiting, moving, held, dragging, pair, pinching, wheel, done }
    private var phase = Phase.done
    private var fingers: [UITouch] = []
    private var waiting: DispatchWorkItem?
    private var start = CGPoint.zero, last = CGPoint.zero
    private var apart: CGFloat = 0, firstApart: CGFloat = 0
    private var turned = CGPoint.zero
    private var tapTime: TimeInterval = 0
    private var tapPlace = CGPoint.zero
    private static let slop: CGFloat = 9, wheelStep: CGFloat = 24

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let before = fingers.count
        fingers += touches
        if before == 0 {
            phase = .waiting
            start = fingers[0].location(in: self)
            last = start
            let hold = DispatchWorkItem { [weak self] in
                guard let self, self.phase == .waiting else { return }
                self.phase = .held
                if self.mode != .watch { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
            }
            waiting = hold
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: hold)
        }
        if before < 2, fingers.count >= 2, phase != .dragging {
            waiting?.cancel()
            phase = .pair
            pair()
            start = last
            firstApart = apart
            turned = .zero
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let first = fingers.first else { return }
        if fingers.count >= 2, phase != .dragging { two() } else { one(first.location(in: self)) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let first = fingers.first else { return }
        let before = fingers.count
        fingers.removeAll { touches.contains($0) }
        if phase == .dragging {
            guard touches.contains(first) else { return }
            hold(0)
            phase = .done
        } else if before >= 2 {
            // Two fingers that did not move are also a right click.
            if phase == .pair, before == 2 { second(start) }
            phase = .done
        } else {
            waiting?.cancel()
            if phase == .waiting { tap(first) } else if phase == .held { second(start) }
            phase = .done
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        fingers.removeAll { touches.contains($0) }
        letGo()
    }

    private func one(_ point: CGPoint) {
        let moved = hypot(point.x - start.x, point.y - start.y) > DesktopView.slop
        let dx = point.x - last.x, dy = point.y - last.y
        if phase == .waiting, moved {
            waiting?.cancel()
            phase = .moving
        }
        if phase == .held, moved, mode != .watch {
            phase = .dragging
            if mode == .touch { touch(start) }
            hold(0)
            hold(MouseButton.left)
        }
        switch phase {
        case .moving where mode != .mouse:
            port.pan(dx, dy)
            place()
        case .dragging where mode == .touch:
            touch(point)
            report()
        case .moving, .dragging: move(dx / port.scale, dy / port.scale)
        default: return // The start of a movement is not lost.
        }
        last = point
    }

    private func pair() {
        let a = fingers[0].location(in: self), b = fingers[1].location(in: self)
        last = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        apart = hypot(a.x - b.x, a.y - b.y)
    }

    private func two() {
        let from = last, before = apart
        pair()
        if phase == .pair {
            if abs(apart - firstApart) > DesktopView.slop * 2 { phase = .pinching }
            else if hypot(last.x - start.x, last.y - start.y) > DesktopView.slop { phase = mode == .watch ? .pinching : .wheel }
        }
        if phase == .pinching {
            if before > 0 { port.zoom(apart / before, at: from) }
            port.pan(last.x - from.x, last.y - from.y)
            place()
        }
        if phase == .wheel {
            if mode == .touch { touch(start) }
            turned.x += last.x - from.x
            turned.y += last.y - from.y
            // The content follows the fingers.
            let step = DesktopView.wheelStep
            while abs(turned.y) >= step {
                click(turned.y > 0 ? MouseButton.up : MouseButton.down)
                turned.y -= turned.y > 0 ? step : -step
            }
            while abs(turned.x) >= step {
                click(turned.x > 0 ? MouseButton.towardsLeft : MouseButton.towardsRight)
                turned.x -= turned.x > 0 ? step : -step
            }
        }
    }

    private func tap(_ finger: UITouch) {
        guard mode != .watch else { return }
        if mode == .touch {
            let point = finger.location(in: self)
            // The second tap of a double click rarely lands on the same pixel.
            let again = finger.timestamp - tapTime < 0.35 && hypot(point.x - tapPlace.x, point.y - tapPlace.y) < DesktopView.slop * 3
            if !again { touch(point) }
            tapTime = finger.timestamp
            tapPlace = point
        }
        click(MouseButton.left)
    }

    private func second(_ point: CGPoint) {
        guard mode != .watch else { return }
        if mode == .touch { touch(point) }
        click(MouseButton.right)
    }

    // MARK: Keys

    /// Modifiers of the key bar. They apply to the next key.
    private(set) var held: [Int] = []
    private var down: [UIKeyboardHIDUsage: Int] = [:]

    func toggle(_ symbol: Int) {
        if let index = held.firstIndex(of: symbol) { held.remove(at: index) } else { held.append(symbol) }
        modifiersChanged?()
    }

    func stroke(_ symbol: Int) {
        guard mode != .watch, let key else { return }
        // Some servers only write a capital letter with Shift pressed.
        let with = (held + ((0x41...0x5A).contains(symbol) ? [KeySymbol.shift] : [])).filter { !down.values.contains($0) }
        with.forEach { key($0, true) }
        key(symbol, true)
        key(symbol, false)
        with.reversed().forEach { key($0, false) }
        if !held.isEmpty {
            held = []
            modifiersChanged?()
        }
    }

    /// Control, Alt and Delete at once.
    func strokeSecure() {
        held = [KeySymbol.control, KeySymbol.alt]
        stroke(KeySymbol.delete)
    }

    func write(_ text: String) {
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars where scalar.value >= 32 || scalar == "\n" || scalar == "\t" {
            stroke(KeySymbol.of(scalar))
        }
    }

    // The keyboard sends each text as it is, without corrections that would alter commands.
    var autocorrectionType = UITextAutocorrectionType.no
    var autocapitalizationType = UITextAutocapitalizationType.none
    var spellCheckingType = UITextSpellCheckingType.no
    var smartQuotesType = UITextSmartQuotesType.no
    var smartDashesType = UITextSmartDashesType.no
    var smartInsertDeleteType = UITextSmartInsertDeleteType.no
    var keyboardAppearance = UIKeyboardAppearance.dark

    var hasText: Bool { true }
    func insertText(_ text: String) { write(text) }
    func deleteBackward() { stroke(KeySymbol.backspace) }

    override var canBecomeFirstResponder: Bool { true }

    @discardableResult override func becomeFirstResponder() -> Bool {
        let done = super.becomeFirstResponder()
        typingChanged?(isFirstResponder)
        return done
    }

    @discardableResult override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        typingChanged?(isFirstResponder)
        return done
    }

    /// Keys of a real keyboard that write no text. The others arrive as text, already with their accents.
    private func symbol(_ key: UIKey) -> Int? {
        let code = key.keyCode
        if let known = DesktopView.symbols[code] { return known }
        if (UIKeyboardHIDUsage.keyboardF1.rawValue...UIKeyboardHIDUsage.keyboardF12.rawValue).contains(code.rawValue) {
            return KeySymbol.f1 + code.rawValue - UIKeyboardHIDUsage.keyboardF1.rawValue
        }
        // Right Alt writes characters such as @ and # on Spanish keyboards.
        guard !key.modifierFlags.isDisjoint(with: [.control, .command]) || down[.keyboardLeftAlt] != nil else { return nil }
        return key.charactersIgnoringModifiers.unicodeScalars.first.map(KeySymbol.of)
    }

    private static let symbols: [UIKeyboardHIDUsage: Int] = [
        .keyboardDeleteOrBackspace: KeySymbol.backspace, .keyboardDeleteForward: KeySymbol.delete, .keyboardReturnOrEnter: KeySymbol.enter,
        .keypadEnter: KeySymbol.enter, .keyboardTab: KeySymbol.tab, .keyboardEscape: KeySymbol.escape, .keyboardLeftArrow: KeySymbol.left,
        .keyboardUpArrow: KeySymbol.up, .keyboardRightArrow: KeySymbol.right, .keyboardDownArrow: KeySymbol.down, .keyboardHome: KeySymbol.home,
        .keyboardEnd: KeySymbol.end, .keyboardPageUp: KeySymbol.pageUp, .keyboardPageDown: KeySymbol.pageDown, .keyboardInsert: KeySymbol.insert,
        .keyboardLeftShift: KeySymbol.shift, .keyboardRightShift: KeySymbol.shift, .keyboardLeftControl: KeySymbol.control,
        .keyboardRightControl: KeySymbol.control, .keyboardLeftAlt: KeySymbol.alt, .keyboardLeftGUI: KeySymbol.command,
        .keyboardRightGUI: KeySymbol.command
    ]

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var others: Set<UIPress> = []
        for press in presses {
            guard mode != .watch, let real = press.key, let symbol = self.symbol(real) else {
                others.insert(press)
                continue
            }
            if held.isEmpty {
                down[real.keyCode] = symbol
                key?(symbol, true)
            } else { stroke(symbol) }
        }
        if !others.isEmpty { super.pressesBegan(others, with: event) }
    }

    private func lift(_ presses: Set<UIPress>) -> Set<UIPress> {
        presses.filter { press in
            guard let code = press.key?.keyCode, let symbol = down.removeValue(forKey: code) else { return true }
            key?(symbol, false)
            return false
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let others = lift(presses)
        if !others.isEmpty { super.pressesEnded(others, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let others = lift(presses)
        if !others.isEmpty { super.pressesCancelled(others, with: event) }
    }
}
