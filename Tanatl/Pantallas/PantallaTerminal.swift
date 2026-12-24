import SwiftUI
import UIKit

private struct TerminalHost: UIViewRepresentable {
    let session: TerminalSession
    func makeUIView(context: Context) -> ServerTerminalView {
        session.fitFont()
        return session.view
    }
    func updateUIView(_ view: ServerTerminalView, context: Context) {}
}

struct TerminalScreen: View {
    @EnvironmentObject private var terminals: Terminals
    @EnvironmentObject private var vault: Vault
    @State private var ask: Ask?
    @State private var choosing: Choosing?

    fileprivate enum Choosing: Identifiable {
        case snippet, server
        var id: Self { self }
    }

    var body: some View {
        if let session = terminals.current {
            VStack(spacing: 0) {
                TerminalHeader(session: session, choosing: $choosing, close: close)
                if terminals.all.count > 1 { tabs }
                TerminalHost(session: session).id(session.id).padding(.horizontal, 6).background(Dvg.base)
                TerminalFooter(session: session, close: close).id(session.id)
            }
            .background(Dvg.rail.ignoresSafeArea())
            .asking($ask)
            .sheet(item: $choosing) { item in
                Group {
                    switch item {
                    case .snippet: SnippetChooser { session.run($0) }
                    case .server: ServerChooser { terminals.open($0, vault.content.host($0.id)) }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationBackground(Dvg.rail)
            }
        }
    }

    private var tabs: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(terminals.all) { item in
                        TerminalTab(session: item, current: item.id == terminals.active) { close(item) }.id(item.id)
                    }
                    IconButton(icon: "plus", name: "Nueva terminal", tint: Dvg.gold) { choosing = .server }
                }
                .padding(.horizontal, 8)
            }
            .onChange(of: terminals.active, initial: true) { _, now in if let now { reader.scrollTo(now) } }
        }
        .padding(.bottom, 4)
    }

    private func close(_ session: TerminalSession) {
        guard session.live else { return terminals.close(session) }
        if session.safe {
            ask = Ask(title: "Cerrar «\(terminals.title(session))»", text: "Lo que esté corriendo sigue en el servidor y vuelves a verlo al abrir otra terminal aquí. Para terminarlo del todo, escribe exit antes de cerrar.",
                      button: "Cerrar terminal") { terminals.close(session) }
            return
        }
        ask = Ask(title: "Cerrar «\(terminals.title(session))»", text: "Se detendrán los programas que no corran en segundo plano o en tmux.",
                  button: "Cerrar sesión", destructive: true) { terminals.close(session) }
    }
}

private struct TerminalTab: View {
    @EnvironmentObject private var terminals: Terminals
    @ObservedObject var session: TerminalSession
    let current: Bool
    let close: () -> Void

    var body: some View {
        let name = terminals.title(session)
        Button { terminals.active = session.id } label: {
            HStack(spacing: 8) {
                Circle().fill(session.state == .open ? Dvg.gold : session.state == .ended ? Dvg.danger : Dvg.muted).frame(width: 8, height: 8)
                Text(name).font(.subheadline.weight(current ? .semibold : .regular)).foregroundStyle(current ? Dvg.ivory : Dvg.soft)
                    .lineLimit(1).frame(maxWidth: 150)
            }
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(current ? Dvg.wine : Dvg.card, in: RoundedRectangle(cornerRadius: 10))
        }
        .accessibilityLabel("Sesión \(name)")
        .accessibilityAddTraits(current ? .isSelected : [])
        .contextMenu { Button(role: .destructive, action: close) { Label("Cerrar esta sesión", systemImage: "xmark") } }
    }
}

private struct TerminalHeader: View {
    @EnvironmentObject private var terminals: Terminals
    @ObservedObject var session: TerminalSession
    @Binding var choosing: TerminalScreen.Choosing?
    let close: (TerminalSession) -> Void

    var body: some View {
        HStack(spacing: 0) {
            IconButton(icon: "chevron.left", name: "Volver sin cerrar la sesión") { terminals.showing = false }
            VStack(alignment: .leading, spacing: 2) {
                Text(terminals.title(session)).font(.headline).foregroundStyle(Dvg.ivory).lineLimit(1)
                HStack(spacing: 5) {
                    Text(session.server.detail + "  ·  " + state).font(.caption).foregroundStyle(session.state == .open ? Dvg.gold : Dvg.muted).lineLimit(1)
                        .accessibilityIdentifier("estado")
                    if session.safe {
                        Image(systemName: "infinity").font(.caption.bold()).foregroundStyle(Dvg.gold).accessibilityLabel("Sesión persistente")
                    }
                    if session.watching {
                        Image(systemName: "bell.fill").font(.caption).foregroundStyle(Dvg.gold).accessibilityLabel("Avisará al terminar")
                    }
                }
            }
            Spacer(minLength: 4)
            IconButton(icon: "bolt.fill", name: "Comandos guardados", tint: Dvg.gold) { choosing = .snippet }
            IconButton(icon: "doc.on.clipboard", name: "Pegar") { session.paste() }
            Menu {
                Button { choosing = .server } label: { Label("Nueva terminal", systemImage: "plus") }
                if session.watching { Button { session.unwatch() } label: { Label("Quitar el aviso", systemImage: "bell.slash") } }
                else if session.state == .open { Button { session.watch() } label: { Label("Avisarme cuando termine", systemImage: "bell") } }
                if !session.live { Button { session.connect() } label: { Label("Reconectar", systemImage: "arrow.clockwise") } }
                Button { session.zoom(1) } label: { Label("Aumentar letra", systemImage: "textformat.size.larger") }
                Button { session.zoom(-1) } label: { Label("Reducir letra", systemImage: "textformat.size.smaller") }
                Button(role: .destructive) { close(session) } label: { Label("Cerrar esta sesión", systemImage: "xmark") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 19, weight: .semibold)).foregroundStyle(Dvg.soft).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Más opciones")
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 52)
    }

    private var state: String {
        if session.retrying { return "Reconectando…" }
        switch session.state {
        case .ready, .connecting: return "Conectando…"
        case .open: return "Conectado"
        case .ended: return "Desconectado"
        }
    }
}

/// The notices of the session and the keys that the keyboard of the iPhone does not have.
private struct TerminalFooter: View {
    @ObservedObject var session: TerminalSession
    let close: (TerminalSession) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let text = session.waiting {
                notice("El texto tiene \(text.split(whereSeparator: \.isNewline).count) líneas. El servidor puede ejecutar cada una al pegarlas.") {
                    Button("Pegar") {
                        session.waiting = nil
                        session.insert(text)
                    }.buttonStyle(PillStyle(wide: true))
                    Button("Cancelar") { session.waiting = nil }.buttonStyle(PillStyle(tint: Dvg.soft, wide: true))
                }
            } else if session.retrying {
                notice("Se perdió la conexión. Tu trabajo sigue en el servidor.", image: "Reconectando") {
                    Button("Reconectar ya") { session.hurry() }.buttonStyle(PillStyle(wide: true))
                    Button("Detener") { session.rest() }.buttonStyle(PillStyle(tint: Dvg.soft, wide: true))
                }
            } else if session.state == .ended {
                notice(session.failure ?? (session.safe ? "Saliste de la sesión. Si la dejaste abierta en el servidor, al reconectar vuelves a ella." : "La sesión terminó.")) {
                    Button("Reconectar") { session.connect() }.buttonStyle(PillStyle(wide: true))
                    Button("Cerrar") { close(session) }.buttonStyle(PillStyle(tint: Dvg.soft, wide: true))
                }
            } else if session.state == .open, let advice = session.advice {
                switch advice {
                case .missing(let install):
                    notice("Falta tmux en este servidor. Sin él, lo que esté corriendo se detiene si se corta la conexión.", image: "SesionPersistente") {
                        if !install.isEmpty {
                            Button("Escribir instalación") { session.offerInstall() }.buttonStyle(PillStyle(wide: true))
                        }
                        Button("Seguir sin él") { session.dismissAdvice() }.buttonStyle(PillStyle(tint: Dvg.soft, wide: true))
                    }
                case .installing:
                    notice("Revisa el comando y presiona Intro. Cuando termine, vuelve a abrir la sesión.", image: "SesionPersistente") {
                        Button("Volver a abrir") { session.reopen() }.buttonStyle(PillStyle(wide: true))
                        Button("Ahora no") { session.dismissAdvice() }.buttonStyle(PillStyle(tint: Dvg.soft, wide: true))
                    }
                case .replaced: note("Tu sesión anterior ya no estaba en el servidor. Se abrió una nueva.")
                case .note(let text): note(text)
                }
            }
            keys
        }
        // The keyboard appears when this session opens or its tab is chosen, not when another one changes.
        .onChange(of: session.state) { _, now in if now == .open { _ = session.view.becomeFirstResponder() } }
        .onAppear { if session.state == .open { _ = session.view.becomeFirstResponder() } }
    }

    private func note(_ text: String) -> some View {
        notice(text) { Button("Entendido") { session.dismissAdvice() }.buttonStyle(PillStyle(wide: true)) }
    }

    private func notice<Buttons: View>(_ text: String, image: String? = nil, @ViewBuilder buttons: () -> Buttons) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if let image { Image(image).resizable().scaledToFit().frame(width: 40, height: 40).accessibilityHidden(true) }
                Text(text).foregroundStyle(Dvg.ivory).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("aviso")
            }
            HStack(spacing: 8, content: buttons)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Dvg.card)
    }

    private var keys: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                key("Esc", "Escape") { session.press(.escape) }
                key("Tab", "Tabulador") { session.press(.tab) }
                key("Ctrl", "Control", on: session.ctrl) { session.ctrl.toggle() }
                key("Alt", "Alt", on: session.alt) { session.alt.toggle() }
                key("Ctrl+C", "Interrumpir, Control C") { session.press(.interrupt) }
                Group {
                    key("←", "Izquierda") { session.press(.left) }
                    key("↑", "Arriba") { session.press(.up) }
                    key("↓", "Abajo") { session.press(.down) }
                    key("→", "Derecha") { session.press(.right) }
                }
                .buttonRepeatBehavior(.enabled)
                ForEach([("/", "Diagonal"), ("-", "Guion"), ("|", "Barra vertical"), ("~", "Tilde")], id: \.0) { item in
                    key(item.0, item.1) { session.view.insertText(item.0) }
                }
                key("Inicio", "Inicio de línea") { session.press(.home) }
                key("Fin", "Fin de línea") { session.press(.end) }
                Group {
                    key("RePág", "Página anterior") { session.press(.pageUp) }
                    key("AvPág", "Página siguiente") { session.press(.pageDown) }
                }
                .buttonRepeatBehavior(.enabled)
                IconButton(icon: "keyboard.chevron.compact.down", name: "Ocultar teclado") { _ = session.view.resignFirstResponder() }
            }
            .padding(.horizontal, 6)
        }
        .frame(height: 48)
    }

    private func key(_ text: String, _ name: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        KeyCap(text: text, name: name, on: on, action: action)
    }
}

private struct SnippetChooser: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let choose: (Snippet) -> Void

    var body: some View {
        Chooser(title: "Comandos guardados",
                hint: vault.content.snippets.isEmpty ? "Todavía no hay comandos. Agrégalos en la bóveda, en Comandos."
                    : "Los que tienen ▷ se ejecutan al tocarlos. Los demás solo se escriben.") {
            ForEach(vault.content.snippets.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { item in
                Tile(icon: item.run ? "play.fill" : "bolt.fill", title: item.name, detail: item.command, mono: true) {
                    dismiss()
                    choose(item)
                }
            }
        }
    }
}

private struct ServerChooser: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let choose: (Server) -> Void

    var body: some View {
        Chooser(title: "Nueva terminal", hint: "") {
            ForEach(vault.content.servers) { item in
                Tile(icon: "server.rack", title: item.label, detail: item.detail) {
                    dismiss()
                    choose(item)
                }
            }
        }
    }
}

private struct Chooser<Rows: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let hint: String
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !hint.isEmpty { Text(hint).font(.subheadline).foregroundStyle(Dvg.soft).padding(.bottom, 4) }
                    rows()
                }
                .padding(14)
            }
            .background(Dvg.rail)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } } }
        }
    }
}

/// Says that a command ended, on any screen of the app.
struct FinishedNotice: View {
    @EnvironmentObject private var terminals: Terminals
    @EnvironmentObject private var desktops: Desktops

    var body: some View {
        if let session = terminals.finished.first {
            let here = desktops.current == nil && terminals.showing && terminals.active == session.id
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(Dvg.gold).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Terminó el comando").font(.subheadline.weight(.semibold)).foregroundStyle(Dvg.ivory)
                    Text(terminals.title(session)).font(.footnote).foregroundStyle(Dvg.soft).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(here ? "Entendido" : "Ver") {
                    terminals.seen(session)
                    guard !here else { return }
                    desktops.close()
                    terminals.show(session)
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(Dvg.gold).frame(minWidth: 44, minHeight: 44)
                if !here { IconButton(icon: "xmark", name: "Quitar aviso") { terminals.seen(session) } }
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(Dvg.wine, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 12)
            .padding(.top, 56)
            .frame(maxWidth: 520)
        }
    }
}
