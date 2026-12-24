import SwiftUI
import UniformTypeIdentifiers

enum VaultSection: String, CaseIterable, Identifiable {
    case servers = "Servidores", keys = "Llaves", snippets = "Comandos", prints = "Huellas"
    var id: Self { self }
    var icon: String {
        switch self {
        case .servers: return "server.rack"
        case .keys: return "key.fill"
        case .snippets: return "bolt.fill"
        case .prints: return "checkmark.shield"
        }
    }
}

struct BackupFile: Identifiable {
    let id = UUID()
    let url: URL
}

enum VaultSheet: Identifiable {
    case link, server(Server?), settings(Server), newKey, importKey(text: String, name: String), renameKey(VaultKey), snippet(Snippet?)
    case saveOther(PublicSshKey, name: String), useKey(VaultKey), authorize(Server), backup, restore(data: Data, name: String), sync, about

    var id: String {
        switch self {
        case .link: return "link"
        case .server: return "server"
        case .settings: return "settings"
        case .newKey: return "newKey"
        case .importKey: return "importKey"
        case .renameKey: return "renameKey"
        case .snippet: return "snippet"
        case .saveOther: return "saveOther"
        case .useKey: return "useKey"
        case .authorize: return "authorize"
        case .backup: return "backup"
        case .restore: return "restore"
        case .sync: return "sync"
        case .about: return "about"
        }
    }
}

struct VaultScreen: View {
    @EnvironmentObject private var vault: Vault
    @EnvironmentObject private var terminals: Terminals
    @EnvironmentObject private var desktops: Desktops
    @EnvironmentObject private var syncing: Syncing
    @Binding var received: BackupFile?
    @SceneStorage("section") private var section = VaultSection.servers
    @State private var sheet: VaultSheet?
    /// What opens another screen waits until the sheet is gone.
    @State private var next: (() -> Void)?
    @State private var ask: Ask?
    @State private var note: String?
    @State private var busy: String?
    @State private var importing = false
    @State private var kind = Importing.backup

    private enum Importing { case backup, key }

    var body: some View {
        VStack(spacing: 8) {
            header
            sections
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if vault.sync != nil, syncing.problem != nil { SyncRow { syncChoices } }
                    switch section {
                    case .servers: servers
                    case .keys: keys
                    case .snippets: snippets
                    case .prints: prints
                    }
                    if vault.sync != nil, syncing.problem == nil { SyncRow { syncChoices } }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 28)
                // Two sections list the same servers. Without this, the lazy stack keeps the rows of the previous one.
                .id(section)
            }
        }
        .background(Dvg.base.ignoresSafeArea())
        .overlay(alignment: .bottom) { toast }
        .overlay { if let busy { Working(text: busy) } }
        .sheet(item: $sheet, onDismiss: goOn) { form($0).presentationBackground(Dvg.rail) }
        .asking($ask)
        .fileImporter(isPresented: $importing, allowedContentTypes: kind == .backup ? [.tanatlVault, .data] : [.data, .text, .item]) { result in
            if case .success(let url) = result { take(url, kind) }
        }
        .onAppear(perform: takeReceived)
        .onChange(of: received?.id) { takeReceived() }
    }

    private var header: some View {
        HStack(spacing: 2) {
            Image("Marca").resizable().scaledToFit().frame(width: 38, height: 38).accessibilityHidden(true)
            Text("Bóveda SSH").font(.title2.bold()).foregroundStyle(Dvg.ivory).padding(.leading, 8)
            Spacer()
            switch section {
            case .servers: adding { serverChoices }
            case .keys: adding { keyChoices }
            case .snippets: IconButton(icon: "plus", name: "Agregar", tint: Dvg.gold) { sheet = .snippet(nil) }
            case .prints: EmptyView()
            }
            Menu {
                if vault.sync == nil {
                    Button { sheet = .sync } label: { Label("Sincronizar con Nextcloud", systemImage: "icloud") }
                } else {
                    Menu { syncChoices } label: { Label("Sincronización con Nextcloud", systemImage: "icloud") }
                }
                Button { sheet = .backup } label: { Label("Guardar respaldo cifrado", systemImage: "square.and.arrow.up") }
                Button { choose(.backup) } label: { Label("Restaurar respaldo", systemImage: "square.and.arrow.down") }
                Button { sheet = .about } label: { Label("Acerca de Tanatl", systemImage: "info.circle") }
                Button { vault.lock() } label: { Label("Bloquear ahora", systemImage: "lock") }
                if !terminals.all.isEmpty {
                    Button(role: .destructive) {
                        ask = Ask(title: "Cerrar todo", text: "Se cerrarán todas las terminales. Se detendrán los programas que no corran en segundo plano o en tmux.",
                                  button: "Cerrar todo", destructive: true) { terminals.closeAll() }
                    } label: { Label("Cerrar terminales", systemImage: "xmark") }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 20, weight: .semibold)).foregroundStyle(Dvg.soft).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Más opciones")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.top, 4)
    }

    private func adding<Choices: View>(@ViewBuilder _ choices: () -> Choices) -> some View {
        Menu(content: choices) {
            Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).foregroundStyle(Dvg.gold).frame(width: 44, height: 44)
        }
        .accessibilityLabel("Agregar")
    }

    /// The four of them always fit, so none stays hidden outside of the screen.
    private var sections: some View {
        HStack(spacing: 6) {
            ForEach(VaultSection.allCases) { item in
                let on = item == section
                Button { section = item } label: {
                    VStack(spacing: 5) {
                        Image(systemName: item.icon).font(.system(size: 17, weight: .medium)).frame(height: 20).accessibilityHidden(true)
                        Text(item.rawValue).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(on ? Dvg.gold : Dvg.soft)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(on ? Dvg.wine : Dvg.card, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12)
    }

    private func empty(_ text: String) -> some View {
        Text(text).foregroundStyle(Dvg.soft).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 36).padding(.horizontal, 20)
    }

    private func primary(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: "plus") }.buttonStyle(PillStyle()).frame(maxWidth: .infinity).padding(.top, 12)
    }

    // MARK: Servers

    @ViewBuilder private var serverChoices: some View {
        Button { sheet = .link } label: { Label("Conectar una PC", systemImage: "qrcode.viewfinder") }
        Button { sheet = .server(nil) } label: { Label("Escribir los datos de un servidor", systemImage: "server.rack") }
    }

    @ViewBuilder private var servers: some View {
        if !terminals.all.isEmpty { OpenTerminals() }
        if vault.content.servers.isEmpty {
            empty("Conecta una PC que tenga Tanatl, agrega un servidor SSH con sus datos o restaura el respaldo que guardaste en Tanatl para Android.")
            Button { sheet = .link } label: { Label("Conectar una PC", systemImage: "qrcode.viewfinder") }
                .buttonStyle(PillStyle()).frame(maxWidth: .infinity).padding(.top, 12)
            Button { sheet = .server(nil) } label: { Label("Agregar servidor", systemImage: "plus") }
                .buttonStyle(PillStyle(fill: Dvg.card)).frame(maxWidth: .infinity)
            Button { choose(.backup) } label: { Label("Restaurar respaldo", systemImage: "square.and.arrow.down") }
                .buttonStyle(PillStyle(tint: Dvg.soft, fill: Dvg.card)).frame(maxWidth: .infinity)
        }
        let groups = Dictionary(grouping: vault.content.servers) { vault.content.host($0.id).group }
        ForEach(groups.keys.sorted { ($0.isEmpty ? 1 : 0, $0.lowercased()) < ($1.isEmpty ? 1 : 0, $1.lowercased()) }, id: \.self) { name in
            if groups.count > 1 || !name.isEmpty {
                Text(name.isEmpty ? "Sin grupo" : name).font(.subheadline.bold()).foregroundStyle(Dvg.muted).padding(.top, 8).padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(groups[name] ?? []) { server in
                Tile(icon: "server.rack", title: server.label, detail: detail(server)) { open(server) } options: {
                    Button { open(server) } label: { Label("Abrir terminal", systemImage: "terminal") }
                    Button { watch(server) } label: { Label("Ver escritorio", systemImage: "display") }
                    Button { sheet = .settings(server) } label: { Label("Ajustes de la terminal", systemImage: "slider.horizontal.3") }
                    Button { sheet = .authorize(server) } label: { Label("Autorizar otra computadora", systemImage: "laptopcomputer") }
                    Button { sheet = .server(server) } label: { Label("Editar servidor", systemImage: "pencil") }
                    Button { copy(server) } label: { Label("Copiar dirección", systemImage: "doc.on.doc") }
                    Button(role: .destructive) { remove(server) } label: { Label("Eliminar", systemImage: "trash") }
                }
            }
        }
    }

    private func detail(_ server: Server) -> String {
        let settings = vault.content.host(server.id)
        let startup = settings.startup.split(separator: "\n").first.map { "\nAl conectar: \($0)" } ?? ""
        return server.detail + (server.privateKey.isEmpty ? "" : "  ·  Llave") + (settings.persistent ? "  ·  Persistente" : "") + startup
    }

    private func open(_ server: Server) { terminals.open(server, vault.content.host(server.id)) }

    private func watch(_ server: Server) {
        let vault = self.vault
        desktops.open(server, password: vault.content.host(server.id).desktop) { password in
            try? vault.change { $0.hosts[server.id, default: HostSettings()].desktop = password }
        }
    }

    private func copy(_ server: Server) {
        UIPasteboard.general.string = server.place?.short ?? server.address
        say("Dirección copiada")
    }

    private func remove(_ server: Server) {
        ask = Ask(title: "Eliminar «\(server.label)»", text: "Se quitará de este iPhone\(elsewhere) con su contraseña y sus ajustes. Las llaves de la bóveda se conservan.",
                  button: "Eliminar", destructive: true) { change("Servidor eliminado") { $0.remove(server: server.id) } }
    }

    // MARK: Keys

    @ViewBuilder private var keyChoices: some View {
        Button { sheet = .newKey } label: { Label("Crear una llave nueva", systemImage: "plus") }
        Button { choose(.key) } label: { Label("Importar un archivo", systemImage: "folder") }
        Button { pasteKey() } label: { Label("Pegar una llave", systemImage: "doc.on.clipboard") }
    }

    @ViewBuilder private var keys: some View {
        if vault.content.keys.isEmpty {
            empty("Crea una llave o agrega con + una que ya tengas. Después eliges en qué servidores usarla.")
            primary("Crear una llave") { sheet = .newKey }
        }
        ForEach(sorted(vault.content.keys, \.name)) { key in
            let uses = vault.content.uses(key)
            let use = key.isForeign ? "De otra computadora" : uses == 0 ? "Sin usar" : uses == 1 ? "1 servidor" : "\(uses) servidores"
            let old = key.type == "RSA" && !key.isForeign ? "\nLas llaves RSA todavía no funcionan en el iPhone." : ""
            Tile(icon: key.isForeign ? "laptopcomputer" : "key.fill", title: key.name,
                 detail: "\(key.type)  ·  \(use)" + (key.phrase.isEmpty ? "" : "  ·  Con frase") + old) { sheet = .useKey(key) } options: {
                Button { sheet = .useKey(key) } label: { Label(key.isForeign ? "Dar acceso a servidores" : "Instalar en servidores", systemImage: "server.rack") }
                Button {
                    UIPasteboard.general.string = key.line
                    say("Llave pública copiada")
                } label: { Label("Copiar llave pública", systemImage: "doc.on.doc") }
                Button { sheet = .renameKey(key) } label: { Label("Cambiar nombre", systemImage: "pencil") }
                Button(role: .destructive) { remove(key) } label: { Label("Eliminar llave", systemImage: "trash") }
            }
        }
    }

    private func remove(_ key: VaultKey) {
        if vault.content.uses(key) > 0 {
            ask = Ask(title: "La llave está en uso", text: "Edita o quita primero los servidores que entran con ella.")
        } else {
            ask = Ask(title: "Eliminar «\(key.name)»", text: "Se borrará de este iPhone\(elsewhere) y no se podrá recuperar sin un respaldo. En los servidores seguirá en authorized_keys hasta que la quites.",
                      button: "Eliminar", destructive: true) { change("Llave eliminada") { $0.keys.removeAll { $0.id == key.id } } }
        }
    }

    private func pasteKey() {
        guard let text = UIPasteboard.general.string, SshKey.looksPrivate(text) || PublicSshKey.looksPublic(text) else {
            return say("Copia primero la llave completa.")
        }
        addKey(text, name: PublicSshKey.looksPublic(text) ? "Otra computadora" : "Llave pegada")
    }

    private func addKey(_ text: String, name: String) {
        if !PublicSshKey.looksPublic(text) {
            sheet = .importKey(text: text, name: name)
            return
        }
        do { sheet = .saveOther(try PublicSshKey(text), name: name) } catch {
            ask = Ask(title: "No se pudo leer la llave", text: SshConnection.message(error))
        }
    }

    // MARK: Commands

    @ViewBuilder private var snippets: some View {
        if vault.content.snippets.isEmpty {
            empty("Guarda los comandos que más usas. En la terminal aparecen con el botón del rayo.")
            primary("Agregar comando") { sheet = .snippet(nil) }
        }
        ForEach(sorted(vault.content.snippets, \.name)) { item in
            Tile(icon: item.run ? "play.fill" : "bolt.fill", title: item.name, detail: item.command, mono: true) { sheet = .snippet(item) } options: {
                Button { sheet = .snippet(item) } label: { Label("Editar", systemImage: "pencil") }
                Button(role: .destructive) {
                    ask = Ask(title: "Eliminar «\(item.name)»", text: "Se quitará de los comandos guardados.", button: "Eliminar", destructive: true) {
                        change("Comando eliminado") { $0.snippets.removeAll { $0.id == item.id } }
                    }
                } label: { Label("Eliminar", systemImage: "trash") }
            }
        }
    }

    private func sorted<T>(_ list: [T], _ name: KeyPath<T, String>) -> [T] {
        list.sorted { $0[keyPath: name].localizedStandardCompare($1[keyPath: name]) == .orderedAscending }
    }

    // MARK: Fingerprints

    @ViewBuilder private var prints: some View {
        if vault.content.servers.isEmpty {
            empty("Aquí verás la huella de cada servidor que agregues.")
        } else {
            Text("Tanatl solo se conecta si la huella del servidor coincide con la guardada. Toca una para compararla ahora.")
                .font(.footnote).foregroundStyle(Dvg.muted).padding(.horizontal, 4).padding(.vertical, 4)
        }
        ForEach(vault.content.servers) { server in
            Tile(icon: "checkmark.shield", title: server.label, detail: inLines(server.fingerprint), mono: true) { compare(server) }
        }
    }

    private func compare(_ server: Server) {
        work("Consultando el servidor…") {
            let now = try await SshConnection.fingerprint(of: server)
            if now == server.fingerprint {
                ask = Ask(title: "La huella coincide", text: "\(server.label) presenta la huella que ya habías verificado.\n\n\(inLines(now))")
            } else {
                ask = Ask(title: "La huella cambió",
                          text: "Pasa si reinstalaste el servidor, pero también si otro equipo se hace pasar por él. Compara la nueva en el servidor antes de aceptarla.\n\nGuardada\n\(inLines(server.fingerprint))\n\nNueva\n\(inLines(now))",
                          button: "La verifiqué, usar la nueva", destructive: true) {
                    change("Huella actualizada") { content in
                        if let index = content.servers.firstIndex(where: { $0.id == server.id }) { content.servers[index].fingerprint = now }
                    }
                }
            }
        }
    }

    // MARK: Files

    private func choose(_ kind: Importing) {
        self.kind = kind
        importing = true
    }

    private func take(_ url: URL, _ kind: Importing) {
        let limit = kind == .backup ? VaultBackup.limit : Limit.key
        do {
            let allowed = url.startAccessingSecurityScopedResource()
            defer { if allowed { url.stopAccessingSecurityScopedResource() } }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= limit else { throw Problem("El archivo es demasiado grande.") }
            let data = try Data(contentsOf: url)
            switch kind {
            case .backup: sheet = .restore(data: data, name: url.lastPathComponent)
            case .key:
                guard let text = String(data: data, encoding: .utf8) else { throw Problem("El archivo no contiene una llave SSH.") }
                addKey(text, name: url.deletingPathExtension().lastPathComponent)
            }
        } catch {
            ask = Ask(title: "No se pudo abrir", text: (error as? Problem)?.text ?? "No se pudo leer el archivo.")
        }
    }

    private func takeReceived() {
        guard let file = received else { return }
        received = nil
        take(file.url, .backup)
    }

    // MARK: Shared vault

    private var syncChoices: SyncChoices {
        SyncChoices(missing: syncing.missing) { recreate in
            work("Sincronizando…") {
                if let problem = await syncing.now(vault, recreate: recreate) { throw Problem(problem) }
                say("Bóveda sincronizada")
            }
        } stop: {
            ask = Ask(title: "Dejar de sincronizar", text: "Este iPhone conserva su bóveda, pero ya no compartirá cambios con los demás dispositivos.",
                      button: "Dejar de sincronizar") { leave(erasing: false) }
        } erase: {
            ask = Ask(title: "Borrar la copia de Nextcloud",
                      text: "Ningún dispositivo pierde su bóveda, pero todos dejarán de compartirla. Para usar otra contraseña, borra la copia y conecta de nuevo cada dispositivo.",
                      button: "Borrar la copia", destructive: true) { leave(erasing: true) }
        }
    }

    private func leave(erasing: Bool) {
        guard let account = vault.sync?.account else { return }
        work(erasing ? "Borrando la copia…" : "Guardando…") {
            let cloud = CloudVault(account: account)
            await syncing.settle()
            if erasing { try await cloud.delete() }
            try vault.set(sync: nil)
            syncing.forget()
            say(erasing ? "Copia borrada de Nextcloud" : "Sincronización desactivada")
            Task { await cloud.revoke() }
        }
    }

    /// A deletion also reaches the other devices, and the question must say so.
    private var elsewhere: String { vault.sync == nil ? "" : " y, al sincronizar, de tus otros dispositivos," }

    // MARK: Shared

    private func goOn() {
        next?()
        next = nil
    }

    private func change(_ done: String, _ edit: (inout VaultContent) throws -> Void) {
        do {
            try vault.change(edit)
            say(done)
        } catch { ask = Ask(title: "No se pudo guardar", text: SshConnection.message(error)) }
    }

    private func work(_ title: String, _ job: @escaping @MainActor () async throws -> Void) {
        busy = title
        Task {
            do { try await job() } catch { ask = Ask(title: "No se pudo completar", text: SshConnection.message(error)) }
            busy = nil
        }
    }

    private func say(_ text: String) {
        withAnimation { note = text }
        UIAccessibility.post(notification: .announcement, argument: text)
        Task {
            try? await Task.sleep(for: .seconds(3))
            if note == text { withAnimation { note = nil } }
        }
    }

    @ViewBuilder private var toast: some View {
        if let note {
            Text(note).font(.subheadline.weight(.medium)).foregroundStyle(Dvg.ivory).padding(.horizontal, 18).padding(.vertical, 12)
                .background(Dvg.wine, in: Capsule()).padding(.bottom, 20).padding(.horizontal, 20).transition(.opacity)
        }
    }

    @ViewBuilder private func form(_ sheet: VaultSheet) -> some View {
        switch sheet {
        case .link: LinkScreen { server, screen in next = { screen == .terminal ? open(server) : watch(server) } }
        case .server(let server): ServerForm(original: server, done: say)
        case .settings(let server): SettingsForm(server: server, done: say)
        case .newKey: NewKeyForm(done: say)
        case .importKey(let text, let name): ImportKeyForm(text: text, name: name, done: say)
        case .renameKey(let key): RenameKeyForm(key: key, done: say)
        case .snippet(let item): SnippetForm(original: item, done: say)
        case .saveOther(let key, let name): SaveOtherForm(key: key, name: name, done: say)
        case .useKey(let key): UseKeyForm(key: key, done: say) { next = { section = .servers } }
        case .authorize(let server): AuthorizeForm(server: server, done: say)
        case .backup: BackupForm(done: say)
        case .restore(let data, let name): RestoreForm(data: data, name: name, done: say)
        case .sync: SyncForm(done: say)
        case .about: AboutScreen()
        }
    }
}

/// Watches each session, so the count changes when one ends.
private struct OpenTerminals: View {
    @EnvironmentObject private var terminals: Terminals
    var body: some View {
        let count = terminals.all.count
        Tile(icon: "terminal.fill", title: "Volver a las terminales", detail: count == 1 ? "1 sesión" : "\(count) sesiones") { terminals.showing = true }
    }
}

struct Working: View {
    let text: String
    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView()
                Text(text).foregroundStyle(Dvg.ivory)
            }
            .padding(26)
            .background(Dvg.card, in: RoundedRectangle(cornerRadius: 16))
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isModal)
    }
}
