import SwiftUI
import UIKit

private struct DesktopHost: UIViewRepresentable {
    let view: DesktopView
    func makeUIView(context: Context) -> DesktopView { view }
    func updateUIView(_ view: DesktopView, context: Context) {}
}

/// The desktop of a server and the notices that take its place.
struct DesktopScreen: View {
    @EnvironmentObject private var desktops: Desktops
    @ObservedObject var desktop: RemoteDesktop
    @Environment(\.verticalSizeClass) private var tall
    @AppStorage("desktopMode") private var mode = DesktopView.Mode.touch
    @AppStorage("desktopExplained") private var explained = false
    @State private var held: [Int] = []
    @State private var typing = false
    @State private var asking = false
    @State private var ask: Ask?

    private static let pasteLimit = 4096
    private var low: Bool { tall == .compact }

    var body: some View {
        VStack(spacing: 0) {
            // In landscape the keyboard needs the place of the header.
            if !(low && typing) { header }
            ZStack {
                DesktopHost(view: desktop.view).opacity(isOpen ? 1 : 0)
                if !isOpen { notice }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Dvg.base)
            if typing { keys }
        }
        .background(Dvg.rail.ignoresSafeArea())
        .asking($ask)
        .sheet(isPresented: $asking) {
            DesktopPasswordForm(desktop: desktop)
                .presentationDetents([.medium, .large])
                .presentationBackground(Dvg.rail)
        }
        .onAppear {
            desktop.view.mode = mode
            desktop.view.modifiersChanged = { held = desktop.view.held }
            desktop.view.typingChanged = { typing = $0 }
            typing = desktop.view.isFirstResponder
            held = desktop.view.held
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            desktop.view.letGo()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: mode) { _, now in desktop.view.mode = now }
        .onChange(of: desktop.state, initial: true) { _, now in
            if case .password = now { asking = true }
            desktop.view.isAccessibilityElement = isOpen
            if isOpen { explainOnce() } else { desktop.view.resignFirstResponder() }
        }
    }

    private var isOpen: Bool { if case .open = desktop.state { return true } else { return false } }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 0) {
            IconButton(icon: "chevron.left", name: "Volver") { desktops.close() }
            VStack(alignment: .leading, spacing: 2) {
                Text(desktop.server.label).font(.headline).foregroundStyle(Dvg.ivory).lineLimit(1)
                Text(status).font(.caption).foregroundStyle(isOpen ? Dvg.gold : Dvg.muted).lineLimit(1).accessibilityIdentifier("estado")
            }
            Spacer(minLength: 4)
            IconButton(icon: "keyboard", name: "Teclado", tint: isOpen && mode != .watch ? Dvg.gold : Dvg.muted) {
                _ = typing ? desktop.view.resignFirstResponder() : desktop.view.becomeFirstResponder()
            }
            .disabled(!isOpen || mode == .watch)
            Menu {
                Picker("Cómo tocar", selection: $mode) {
                    ForEach(DesktopView.Mode.allCases) { item in Label(item.title, systemImage: item.icon).tag(item) }
                }
                Button { explain() } label: { Label("Cómo se usa", systemImage: "questionmark.circle") }
            } label: { icon(mode.icon) }
            .accessibilityLabel("Cómo tocar")
            IconButton(icon: "arrow.up.left.and.arrow.down.right", name: "Ampliar o ver completo") { desktop.view.toggleFit() }.disabled(!isOpen)
            Menu {
                if isOpen, mode != .watch {
                    Button(action: paste) { Label("Escribir el texto copiado", systemImage: "doc.on.clipboard") }
                    Button { desktop.view.strokeSecure() } label: { Label("Ctrl + Alt + Supr", systemImage: "command") }
                }
                Button { desktop.connect() } label: { Label("Volver a conectar", systemImage: "arrow.clockwise") }
                Button { desktop.searchAgain() } label: { Label("Buscar otro escritorio", systemImage: "display.2") }
                if !desktop.saved.isEmpty {
                    Button(role: .destructive) { desktop.forget() } label: { Label("Olvidar la contraseña guardada", systemImage: "trash") }
                }
            } label: { icon("ellipsis") }
            .accessibilityLabel("Más opciones")
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 52)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 19, weight: .medium)).foregroundStyle(Dvg.soft).frame(width: 44, height: 44)
    }

    private var status: String {
        switch desktop.state {
        case .open(let name): return (mode == .watch ? "Solo ver" : "Conectado") + "  ·  " + (name.isEmpty ? place : name)
        case .ended where desktop.retrying: return "Reconectando…"
        case .ended, .missing: return "Sin conexión"
        case .searching, .several, .password: return "Conectando…"
        }
    }

    private var place: String { desktop.port == RemoteDesktop.shared ? "Tanatl para PC" : "Puerto \(desktop.port ?? 0)" }

    private func title(_ port: Int) -> String {
        port == RemoteDesktop.shared ? "Compartido con Tanatl para PC" : "Pantalla :\(port - RemoteDesktop.ports.lowerBound)  ·  Puerto \(String(port))"
    }

    private var gestures: String {
        "Mantén el dedo quieto para el clic derecho y arrástralo después para mover ventanas o seleccionar. Con dos dedos usas la rueda, y al separarlos amplías."
    }

    private func explain() { ask = Ask(title: mode.title, text: "\(mode.hint)\n\n\(gestures)") }

    private func explainOnce() {
        guard !explained else { return }
        Task {
            // The form of the password may still be closing.
            try? await Task.sleep(for: .seconds(1))
            guard isOpen, !explained else { return }
            explained = true
            explain()
        }
    }

    private func paste() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return ask = Ask(title: "No hay texto copiado", text: "Copia algo y vuelve a intentar.") }
        guard text.unicodeScalars.count <= DesktopScreen.pasteLimit else {
            return ask = Ask(title: "El texto es demasiado largo", text: "Se pueden escribir hasta \(DesktopScreen.pasteLimit) caracteres. Para algo más largo, pásalo como archivo.")
        }
        let lines = text.trimmingCharacters(in: .newlines).components(separatedBy: .newlines).count
        if lines == 1 { return desktop.view.write(text) }
        ask = Ask(title: "Escribir \(lines) líneas", text: "Cada línea termina con Intro. En una terminal o un chat se puede ejecutar o enviar.", button: "Escribir") {
            desktop.view.write(text)
        }
    }

    // MARK: Notices

    @ViewBuilder private var notice: some View {
        switch desktop.state {
        case .open: EmptyView()
        case .searching:
            message("EscritorioRemoto", desktop.port == nil ? "Buscando un escritorio…" : "Abriendo el escritorio…", "La imagen viaja cifrada por SSH.") {}
        case .password:
            message("EscritorioRemoto", "Falta la contraseña del escritorio", "") {
                Button { asking = true } label: { Label("Escribirla", systemImage: "key") }.buttonStyle(PillStyle(wide: true))
                leave
            }
        case .several(let ports):
            message("EscritorioRemoto", "Hay \(ports.count) escritorios", "Elige cuál quieres ver.") {
                ForEach(ports, id: \.self) { port in
                    Button { desktop.choose(port) } label: { Label(title(port), systemImage: "display") }
                        .buttonStyle(PillStyle(wide: true))
                }
            }
        case .missing(closed: true):
            message("EscritorioNoDisponible", "Este servidor no deja llegar a sus puertos",
                    "Revisa AllowTcpForwarding en la configuración de SSH de «\(desktop.server.label)».") {
                again
                leave
            }
        case .missing:
            message("EscritorioNoDisponible", "No hay un escritorio disponible",
                    "Si «\(desktop.server.label)» tiene Tanatl para PC, abre ahí Centro de control → Conectar celular y activa «Compartir el escritorio».\n\nTambién sirve un servidor VNC entre los puertos 5900 y 5910: TigerVNC, o Compartir pantalla en una Mac. Basta con que escuche en 127.0.0.1, sin abrir puertos.") {
                again
                leave
            }
        case .ended where desktop.retrying:
            message("Reconectando", "Se perdió la conexión", "Tanatl está intentando volver.") {
                Button { desktop.connect() } label: { Label("Reconectar ya", systemImage: "arrow.clockwise") }.buttonStyle(PillStyle(wide: true))
                leave
            }
        case .ended(let reason):
            message("EscritorioNoDisponible", "No se pudo ver el escritorio", reason) {
                again
                leave
            }
        }
    }

    private var again: some View {
        Button { desktop.connect() } label: { Label("Volver a intentar", systemImage: "arrow.clockwise") }.buttonStyle(PillStyle(wide: true))
    }

    private var leave: some View { Button("Volver") { desktops.close() }.buttonStyle(PillStyle(tint: Dvg.soft, wide: true)) }

    private func message<Buttons: View>(_ image: String, _ title: String, _ text: String, @ViewBuilder _ buttons: () -> Buttons) -> some View {
        ScrollView {
            VStack(spacing: low ? 8 : 14) {
                Image(image).resizable().scaledToFit().frame(width: low ? 56 : 104, height: low ? 56 : 104).accessibilityHidden(true)
                Text(title).font(.title3.bold()).foregroundStyle(Dvg.ivory).accessibilityIdentifier("aviso")
                if !text.isEmpty { Text(text).font(.subheadline).foregroundStyle(Dvg.soft) }
                VStack(spacing: 8, content: buttons).frame(maxWidth: 300).padding(.top, 6)
            }
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center)
    }

    // MARK: Keys

    private var keys: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    key("Esc", "Escape", KeySymbol.escape)
                    key("Tab", "Tabulador", KeySymbol.tab)
                    modifier("Ctrl", "Control", KeySymbol.control)
                    modifier("Alt", "Alt", KeySymbol.alt)
                    modifier("Mayús", "Mayúsculas", KeySymbol.shift)
                    modifier("Súper", "Tecla de Windows o Comando", KeySymbol.command)
                    Group {
                        key("←", "Izquierda", KeySymbol.left)
                        key("↑", "Arriba", KeySymbol.up)
                        key("↓", "Abajo", KeySymbol.down)
                        key("→", "Derecha", KeySymbol.right)
                        key("Supr", "Suprimir", KeySymbol.delete)
                    }
                    .buttonRepeatBehavior(.enabled)
                    key("Inicio", "Inicio", KeySymbol.home)
                    key("Fin", "Fin", KeySymbol.end)
                    key("RePág", "Página anterior", KeySymbol.pageUp)
                    key("AvPág", "Página siguiente", KeySymbol.pageDown)
                    ForEach(1..<13) { number in key("F\(number)", "F\(number)", KeySymbol.f1 + number - 1) }
                }
                .padding(.horizontal, 6)
            }
            IconButton(icon: "keyboard.chevron.compact.down", name: "Ocultar teclado") { desktop.view.resignFirstResponder() }
        }
        .frame(height: 48)
    }

    private func key(_ text: String, _ name: String, _ symbol: Int) -> some View {
        KeyCap(text: text, name: name, on: false) { desktop.view.stroke(symbol) }
    }

    private func modifier(_ text: String, _ name: String, _ symbol: Int) -> some View {
        KeyCap(text: text, name: name, on: held.contains(symbol)) { desktop.view.toggle(symbol) }
    }
}
