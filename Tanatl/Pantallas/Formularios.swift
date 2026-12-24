import SwiftUI
import UniformTypeIdentifiers

/// When a form closes with a password in it, iOS offers to save it outside of the vault, on top of the terminal. There is no setting
/// for that, so every form empties its passwords first.
@MainActor func empty(_ secrets: [Binding<String>]) async {
    guard secrets.contains(where: { !$0.wrappedValue.isEmpty }) else { return }
    secrets.forEach { $0.wrappedValue = "" }
    try? await Task.sleep(for: .milliseconds(120))
}

/// The frame of every form: title, cancel, one main action and its error.
struct FormFrame<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    var hint = ""
    var button = "Guardar"
    @Binding var error: String?
    var working: String?
    var secrets: [Binding<String>] = []
    let submit: () -> Void
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        NavigationStack {
            Form {
                if !hint.isEmpty { Text(hint).font(.subheadline).foregroundStyle(Dvg.soft).listRowBackground(Color.clear) }
                Group(content: fields).listRowBackground(Dvg.card)
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Dvg.danger).listRowBackground(Dvg.card)
                        .accessibilityIdentifier("error")
                }
            }
            .foregroundStyle(Dvg.ivory)
            .scrollContentBackground(.hidden)
            .background(Dvg.rail)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        Task {
                            await empty(secrets)
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working != nil { ProgressView() } else { Button(button, action: submit).fontWeight(.semibold) }
                }
            }
            .disabled(working != nil)
        }
        .interactiveDismissDisabled(working != nil || secrets.contains { !$0.wrappedValue.isEmpty })
        .onChange(of: error) { _, now in if let now { UIAccessibility.post(notification: .announcement, argument: now) } }
        .overlay { if let working { Working(text: working) } }
    }
}

/// A field with its name above, so the name stays visible after typing.
struct Field: View {
    let name: String
    let example: String
    @Binding var text: String
    var secret = false
    var mono = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(Dvg.muted).accessibilityHidden(true)
            Group {
                // This type keeps iOS from suggesting a password for a website.
                if secret { SecureField(example, text: $text).textContentType(.oneTimeCode) }
                else if mono { TextField(example, text: $text, axis: .vertical).font(.body.monospaced()).lineLimit(2...8) }
                else { TextField(example, text: $text) }
            }
            .accessibilityLabel(name)
        }
    }
}

extension View {
    /// For addresses, users and commands, where a correction by the keyboard would be an error.
    func literal() -> some View { textInputAutocapitalization(.never).autocorrectionDisabled() }
}

// MARK: Servers

struct ServerForm: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let original: Server?
    let done: (String) -> Void
    @State private var label = ""
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var key = ""
    @State private var error: String?
    @State private var working: String?
    @State private var trust: Trust?

    private struct Trust: Identifiable {
        let id = UUID()
        let server: Server
        let fingerprint: String
    }

    init(original: Server?, done: @escaping (String) -> Void) {
        self.original = original
        self.done = done
        guard let original else { return }
        _label = State(initialValue: original.label)
        _address = State(initialValue: original.place?.short ?? original.address)
        _user = State(initialValue: original.user)
        _password = State(initialValue: original.privateKey.isEmpty ? original.password : "")
        _key = State(initialValue: original.privateKey)
    }

    private var keys: [VaultKey] { vault.content.keys.filter { !$0.isForeign && $0.type != "RSA" } }

    var body: some View {
        FormFrame(title: original == nil ? "Agregar servidor" : "Editar servidor", button: original == nil ? "Conectar" : "Guardar",
                  error: $error, working: working, secrets: [$password], submit: submit) {
            Section {
                Field(name: "Dirección", example: "192.168.1.20 o equipo:2222", text: $address).literal().keyboardType(.URL)
                Field(name: "Usuario", example: "Usuario del servidor", text: $user).literal()
                Field(name: "Nombre · Opcional", example: "Ej. Servidor de casa", text: $label)
            }
            Section {
                Picker("Entrar con", selection: $key) {
                    Text("Contraseña").tag("")
                    ForEach(keys) { Text($0.name).tag($0.text) }
                    if !key.isEmpty, !keys.contains(where: { $0.text == key }) { Text("Llave actual").tag(key) }
                }
                if key.isEmpty { Field(name: "Contraseña", example: "Contraseña del servidor", text: $password, secret: true) }
            }
        }
        .sheet(item: $trust) { item in
            TrustSheet(host: item.server.place?.short ?? "", fingerprint: item.fingerprint) {
                var server = item.server
                server.fingerprint = item.fingerprint
                connect(server)
            }
            .presentationDetents([.fraction(0.68), .large])
            .presentationBackground(Dvg.rail)
        }
    }

    private func submit() {
        error = nil
        do {
            let place = try SshAddress(address)
            guard place.path.isEmpty || place.path == "/" else { throw Problem("Escribe solo el equipo y el puerto, sin carpetas.") }
            let name = user.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, isPlain(name, max: Limit.user) else { throw Problem("Escribe el usuario del servidor.") }
            if key.isEmpty, password.isEmpty { throw Problem("Escribe la contraseña o elige una llave.") }
            let title = label.trimmingCharacters(in: .whitespacesAndNewlines)
            // The folder of the server is not on this screen, so an edit must not lose it.
            let folder = original?.place?.path ?? ""
            var server = original ?? Server(label: "", address: "", user: "", password: "")
            let same = original?.place.map { $0.host == place.host && $0.port == place.port } ?? false
            server.label = title.isEmpty ? String(place.host.prefix(Limit.name)) : try checkedName(title)
            server.address = try SshAddress(place.text).text.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + folder
            server.user = name
            server.privateKey = key
            server.password = key.isEmpty ? password : phrase()
            if !same { server.fingerprint = "" }
            connect(server)
        } catch { self.error = SshConnection.message(error) }
    }

    private func phrase() -> String {
        vault.content.keys.first { $0.text == key }?.phrase ?? original?.password ?? ""
    }

    private func connect(_ server: Server) {
        working = server.fingerprint.isEmpty ? "Consultando el servidor…" : "Iniciando sesión…"
        Task {
            defer { working = nil }
            do {
                try await SshConnection.open(server).close()
                try vault.change { $0.servers.put(server) }
                await empty([$password])
                done(original == nil ? "Servidor agregado" : "Servidor actualizado")
                dismiss()
            } catch let host as UnknownHost {
                trust = Trust(server: server, fingerprint: host.fingerprint)
            } catch { self.error = SshConnection.message(error) }
        }
    }
}

private struct TrustSheet: View {
    @Environment(\.dismiss) private var dismiss
    let host: String
    let fingerprint: String
    let accept: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("Verifica la huella", systemImage: "checkmark.shield").font(.title3.bold()).foregroundStyle(Dvg.gold)
                Text("Es la primera vez que este iPhone se conecta a \(host). Compara esta huella con la del servidor antes de enviar tu contraseña o tu llave.")
                    .foregroundStyle(Dvg.soft)
                Text(inLines(fingerprint)).font(.callout.monospaced()).foregroundStyle(Dvg.ivory).lineLimit(2).minimumScaleFactor(0.4)
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Dvg.card, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel(fingerprint)
                    .accessibilityIdentifier("huella")
                Text("En el servidor puedes verla con:").font(.footnote).foregroundStyle(Dvg.muted)
                Text("ssh-keygen -lf /etc/ssh/ssh_host_ecdsa_key.pub\nssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub")
                    .font(.footnote.monospaced()).foregroundStyle(Dvg.soft).textSelection(.enabled)
                Button {
                    dismiss()
                    accept()
                } label: { Text("La huella coincide · Conectar") }.buttonStyle(PillStyle(wide: true))
                Button("Cancelar") { dismiss() }.buttonStyle(PillStyle(tint: Dvg.soft, fill: Dvg.card, wide: true))
            }
            .padding(22)
        }
    }
}

struct SettingsForm: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let server: Server
    let done: (String) -> Void
    @State private var group = ""
    @State private var startup = ""
    @State private var persistent = false
    @State private var error: String?

    private var groups: [String] { Array(Set(vault.content.hosts.values.map(\.group)).subtracting([""]).sorted().prefix(6)) }

    var body: some View {
        FormFrame(title: server.label, error: $error, submit: save) {
            Section {
                Toggle("Sesión persistente", isOn: $persistent)
            } footer: {
                Text("Tu trabajo sigue en el servidor aunque se corte la conexión, y Tanatl vuelve a él por su cuenta. Necesita tmux en el servidor.")
            }
            Section {
                Field(name: "Grupo · Opcional", example: "Ej. Casa", text: $group)
                ForEach(groups, id: \.self) { name in Button { group = name } label: { Label(name, systemImage: "folder").foregroundStyle(Dvg.soft) } }
            }
            Section {
                Field(name: "Comando al conectar · Opcional", example: "Ej. cd proyecto && git status", text: $startup, mono: true).literal()
            } footer: {
                Text(persistent ? "Se escribe solo al crear la sesión, no al volver a ella." : "Se escribe solo cada vez que se abre la terminal.")
            }
        }
        .onAppear {
            let settings = vault.content.host(server.id)
            group = settings.group
            startup = settings.startup
            persistent = settings.persistent
        }
    }

    private func save() {
        do {
            let name = group.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isPlain(name, max: Limit.name) else { throw Problem("Usa un grupo de hasta \(Limit.name) caracteres.") }
            let command = try checkedCommand(startup.trimmingCharacters(in: .whitespacesAndNewlines))
            var settings = vault.content.host(server.id)
            settings.group = name
            settings.startup = command
            settings.persistent = persistent
            try vault.change { $0.hosts[server.id] = settings }
            done("Servidor actualizado")
            dismiss()
        } catch { self.error = SshConnection.message(error) }
    }
}

/// Stays open until the desktop accepts the password.
struct DesktopPasswordForm: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var desktop: RemoteDesktop
    @State private var password = ""
    @State private var keep = true
    @State private var sent = false
    @State private var error: String?

    var body: some View {
        FormFrame(title: "Contraseña VNC", hint: "Es la del escritorio de «\(desktop.server.label)», que puede ser distinta de la de tu usuario.",
                  button: "Entrar", error: $error, working: sent ? "Entrando…" : nil, secrets: [$password], submit: submit) {
            Section {
                Field(name: "Contraseña del escritorio", example: "Contraseña", text: $password, secret: true)
                Toggle("Guardar en la bóveda", isOn: $keep)
            }
        }
        .onAppear { if desktop.state == .password(wrong: true) { error = "La contraseña guardada ya no es correcta." } }
        .onChange(of: desktop.state) { _, now in
            guard sent, now != .searching else { return }
            sent = false
            if case .password = now { return error = "La contraseña no es correcta." }
            Task {
                await empty([$password])
                dismiss()
            }
        }
    }

    private func submit() {
        guard !password.isEmpty else { return error = "Escribe la contraseña." }
        error = nil
        sent = true
        desktop.enter(password, keep: keep)
    }
}

// MARK: Keys

struct NewKeyForm: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let done: (String) -> Void
    @State private var name = "iPhone"
    @State private var error: String?

    var body: some View {
        FormFrame(title: "Crear llave", hint: "Se crea una llave Ed25519 en este iPhone. Después puedes instalarla en tus servidores.",
                  button: "Crear", error: $error, submit: save) {
            Field(name: "Nombre", example: "Ej. Mi iPhone", text: $name)
        }
    }

    private func save() {
        do {
            let key = try SshKey.create(name: try checkedName(name))
            try vault.change { $0.keys.append(key) }
            done("Llave creada")
            dismiss()
        } catch { self.error = SshConnection.message(error) }
    }
}

struct ImportKeyForm: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let text: String
    let done: (String) -> Void
    @State private var name: String
    @State private var phrase = ""
    @State private var error: String?
    @State private var working: String?

    init(text: String, name: String, done: @escaping (String) -> Void) {
        self.text = text
        self.done = done
        _name = State(initialValue: String(name.prefix(Limit.name)))
    }

    var body: some View {
        FormFrame(title: "Importar llave", error: $error, working: working, secrets: [$phrase], submit: save) {
            Field(name: "Nombre", example: "Ej. Servidor de casa", text: $name)
            Field(name: "Frase de la llave · Opcional", example: "Frase de la llave", text: $phrase, secret: true)
        }
    }

    private func save() {
        error = nil
        let source = text, secret = phrase
        working = "Leyendo la llave…"
        Task {
            defer { working = nil }
            do {
                let title = try checkedName(name)
                let line = try await Task.detached { try SshKey.read(source, phrase: secret).publicLine }.value
                try vault.change { try $0.add(VaultKey(name: title, publicLine: line, text: source, phrase: secret)) }
                await empty([$phrase])
                done("Llave guardada")
                dismiss()
            } catch { self.error = SshConnection.message(error) }
        }
    }
}

/// The .pub file of another computer. It waits in the vault until it is given access to a server.
struct SaveOtherForm: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let key: PublicSshKey
    let done: (String) -> Void
    @State private var name: String
    @State private var error: String?

    init(key: PublicSshKey, name: String, done: @escaping (String) -> Void) {
        self.key = key
        self.done = done
        _name = State(initialValue: String((key.comment.isEmpty ? name : key.comment).prefix(Limit.name)))
    }

    var body: some View {
        FormFrame(title: "Llave de otra computadora",
                  hint: "Es una llave pública: sirve para que esa computadora entre a tus servidores, no para entrar desde este iPhone.",
                  error: $error, submit: save) {
            Field(name: "Nombre", example: "Ej. Mi laptop", text: $name)
            Fingerprint(title: key.type, text: key.fingerprint)
        }
    }

    private func save() {
        do {
            let title = try checkedName(name)
            try vault.change { try $0.add(VaultKey(name: title, publicLine: key.publicLine, text: "", phrase: "")) }
            done("Llave guardada")
            dismiss()
        } catch { self.error = SshConnection.message(error) }
    }
}

private struct Fingerprint: View {
    let title: String
    let text: String
    var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(text).font(.footnote.monospaced()).foregroundStyle(Dvg.soft).textSelection(.enabled)
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(Dvg.muted) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("huella")
    }
}

private let howToRevoke = "Para quitar el acceso, borra su línea de ~/.ssh/authorized_keys."

struct RenameKeyForm: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let key: VaultKey
    let done: (String) -> Void
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        FormFrame(title: "Nombre de la llave", error: $error, submit: save) { Field(name: "Nombre", example: "Nombre", text: $name) }
            .onAppear { name = key.name }
    }

    private func save() {
        do {
            var next = key
            next.name = try checkedName(name)
            try vault.change { $0.keys.put(next) }
            done("Nombre actualizado")
            dismiss()
        } catch { self.error = SshConnection.message(error) }
    }
}

/// Asks in which servers a key will be used. The key is already saved, so this can wait until there is a server.
struct UseKeyForm: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let key: VaultKey
    let done: (String) -> Void
    let addServer: () -> Void
    @State private var chosen = Set<String>()
    @State private var error: String?
    @State private var working: String?

    private var servers: [Server] { key.isForeign ? vault.content.servers : vault.content.servers.filter { $0.privateKey != key.text } }

    private var hint: String {
        if vault.content.servers.isEmpty { return "«\(key.name)» ya está guardada. Cuando agregues un servidor, toca la llave para elegir dónde usarla." }
        if servers.isEmpty { return "Todos tus servidores ya entran con «\(key.name)»." }
        return key.isForeign ? "Quien use «\(key.name)» podrá abrir terminales y ver archivos en los servidores que elijas."
            : "Elige en qué servidores usarás «\(key.name)». Se agregará a ~/.ssh/authorized_keys y, si después se puede entrar con ella, el servidor la usará en lugar de su acceso actual."
    }

    var body: some View {
        FormFrame(title: key.isForeign ? "Dar acceso" : "Instalar llave", hint: hint,
                  button: servers.isEmpty ? "Listo" : key.isForeign ? "Dar acceso" : "Instalar", error: $error, working: working, submit: submit) {
            if servers.isEmpty {
                Button { addServer(); dismiss() } label: { Label("Ir a Servidores", systemImage: "server.rack").foregroundStyle(Dvg.gold) }
            } else {
                Section {
                    ForEach(servers) { server in
                        Toggle(isOn: Binding(get: { chosen.contains(server.id) }, set: { on in choose(server, on) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.label)
                                Text("\(server.user)@\(server.place?.short ?? server.address)").font(.footnote).foregroundStyle(Dvg.soft)
                            }
                        }
                        .tint(Dvg.gold)
                    }
                }
                if key.isForeign { Section { Fingerprint(title: key.type, text: key.fingerprint, note: howToRevoke) } }
            }
        }
        .onAppear { if servers.count == 1 { chosen = [servers[0].id] } }
    }

    private func choose(_ server: Server, _ on: Bool) {
        if on { _ = chosen.insert(server.id) } else { _ = chosen.remove(server.id) }
    }

    private func submit() {
        if servers.isEmpty { return dismiss() }
        let targets = servers.filter { chosen.contains($0.id) }
        if targets.isEmpty {
            error = "Elige al menos un servidor."
            return
        }
        error = nil
        working = "Agregando la llave…"
        Task {
            defer { working = nil }
            var ready: [String] = []
            var failed: [String] = []
            // A server that fails does not stop the others.
            for (number, server) in targets.enumerated() {
                if targets.count > 1 { working = "\(server.label)  ·  \(number + 1) de \(targets.count)" }
                do {
                    try await install(server)
                    ready.append(server.label)
                    choose(server, false)
                } catch { failed.append("\(server.label): \(SshConnection.message(error))") }
            }
            let good = ready.isEmpty ? "" : (key.isForeign ? "Llave agregada a " : "La llave ya funciona en ") + ready.joined(separator: ", ")
            if failed.isEmpty {
                done(good)
                dismiss()
            } else { error = (good.isEmpty ? failed : [good] + failed).joined(separator: "\n\n") }
        }
    }

    private func install(_ server: Server) async throws {
        let script = try installScript(try PublicSshKey(key.line).line)
        if !key.isForeign { _ = try SshKey.read(key.text, phrase: key.phrase) }
        let connection = try await SshConnection.open(server)
        defer { connection.close() }
        guard try await connection.run(script) == 0 else { throw Problem("El servidor no permitió guardar la llave en ~/.ssh/authorized_keys.") }
        if key.isForeign { return }
        var next = server
        next.privateKey = key.text
        next.password = key.phrase
        do { try await SshConnection.open(next).close() } catch {
            throw Problem("La llave se agregó, pero el servidor no la aceptó. La conexión sigue con su acceso anterior.")
        }
        try vault.change { $0.servers.put(next) }
    }
}

/// Lets another computer enter a server with its own key: one from the vault, or a new one.
struct AuthorizeForm: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let server: Server
    let done: (String) -> Void
    @State private var known = ""
    @State private var text = ""
    @State private var error: String?
    @State private var working: String?

    private var others: [VaultKey] { vault.content.keys.filter(\.isForeign).sorted { $0.name.lowercased() < $1.name.lowercased() } }
    private var line: String { others.first { $0.id == known }?.line ?? text }

    var body: some View {
        FormFrame(title: "Autorizar equipo",
                  hint: "Elige o pega la llave pública de esa computadora, el archivo que termina en .pub. Podrá abrir terminales y ver archivos en «\(server.label)» como \(server.user).",
                  button: "Autorizar", error: $error, working: working, submit: authorize) {
            if !others.isEmpty {
                Picker("Computadora", selection: $known) {
                    ForEach(others) { Text($0.name).tag($0.id) }
                    Text("Otra llave").tag("")
                }
            }
            if known.isEmpty { Field(name: "Llave pública", example: "ssh-ed25519 AAAA… mi-laptop", text: $text, mono: true).literal() }
            if let key = try? PublicSshKey(line) {
                Fingerprint(title: (key.comment.isEmpty ? "Sin nombre" : key.comment) + "  ·  " + key.type, text: key.fingerprint, note: howToRevoke)
            } else {
                PasteButton(payloadType: String.self) { items in
                    let found = items.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    Task { @MainActor in text = found }
                }
                .tint(Dvg.wine)
            }
        }
        .onAppear { known = others.first?.id ?? "" }
    }

    private func authorize() {
        error = nil
        do {
            let script = try installScript(try PublicSshKey(line).line)
            working = "Agregando la llave…"
            Task {
                defer { working = nil }
                do {
                    let connection = try await SshConnection.open(server)
                    defer { connection.close() }
                    guard try await connection.run(script) == 0 else {
                        throw Problem("El servidor no permitió guardar la llave en ~/.ssh/authorized_keys.")
                    }
                    done("Llave agregada a \(server.label)")
                    dismiss()
                } catch { self.error = SshConnection.message(error) }
            }
        } catch { self.error = SshConnection.message(error) }
    }
}

// MARK: Commands

struct SnippetForm: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let original: Snippet?
    let done: (String) -> Void
    @State private var name = ""
    @State private var command = ""
    @State private var run = false
    @State private var error: String?

    var body: some View {
        FormFrame(title: original == nil ? "Agregar comando" : "Editar comando", error: $error, submit: save) {
            Field(name: "Nombre", example: "Ej. Ver espacio en disco", text: $name)
            Field(name: "Comando", example: "df -h", text: $command, mono: true).literal()
            Toggle("Ejecutar al tocarlo", isOn: $run)
        }
        .onAppear {
            guard let original else { return }
            name = original.name
            command = original.command
            run = original.run
        }
    }

    private func save() {
        do {
            let title = try checkedName(name)
            let text = try checkedCommand(command.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !text.isEmpty else { throw Problem("Escribe el comando.") }
            try vault.change { $0.snippets.put(Snippet(id: original?.id ?? newId(), name: title, command: text, run: run)) }
            done("Comando guardado")
            dismiss()
        } catch { self.error = SshConnection.message(error) }
    }
}

// MARK: Backup

private struct SealedDocument: FileDocument {
    static let readableContentTypes = [UTType.tanatlVault]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct BackupForm: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let done: (String) -> Void
    @State private var first = ""
    @State private var second = ""
    @State private var error: String?
    @State private var working: String?
    @State private var file: SealedDocument?

    private var name: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        return "Tanatl-boveda-\(format.string(from: Date()))"
    }

    var body: some View {
        FormFrame(title: "Respaldo cifrado",
                  hint: "Guarda un archivo con tus servidores, contraseñas, llaves y comandos. También sirve en Tanatl para Android. Quien tenga el archivo y esta contraseña podrá entrar a tus servidores. Tanatl no puede recuperarla.",
                  error: $error, working: working, secrets: [$first, $second], submit: save) {
            Field(name: "Contraseña del respaldo", example: "Al menos \(VaultBackup.minPassword) caracteres", text: $first, secret: true)
            Field(name: "Repite la contraseña", example: "Escríbela otra vez", text: $second, secret: true)
        }
        .fileExporter(isPresented: Binding(get: { file != nil }, set: { if !$0 { file = nil } }), document: file,
                      contentType: .tanatlVault, defaultFilename: name) { result in
            switch result {
            case .success:
                Task {
                    await empty([$first, $second])
                    done("Respaldo guardado")
                    dismiss()
                }
            case .failure: error = "No se pudo guardar el respaldo en esa ubicación."
            }
        }
    }

    private func save() {
        error = nil
        if first.utf16.count < VaultBackup.minPassword { error = "Usa al menos \(VaultBackup.minPassword) caracteres." }
        else if first != second { error = "Las contraseñas no coinciden." }
        guard error == nil else { return }
        let content = vault.content, password = first
        working = "Cifrando…"
        Task {
            defer { working = nil }
            do { file = SealedDocument(data: try await Task.detached { try VaultBackup.seal(content, password: password) }.value) }
            catch { self.error = SshConnection.message(error) }
        }
    }
}

struct RestoreForm: View {
    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    let data: Data
    let name: String
    let done: (String) -> Void
    @State private var password = ""
    @State private var error: String?
    @State private var working: String?

    var body: some View {
        FormFrame(title: "Restaurar respaldo", hint: "\(name)\n\nSe agregará lo que falte. No se reemplaza nada de este iPhone.",
                  button: "Restaurar", error: $error, working: working, secrets: [$password], submit: restore) {
            Field(name: "Contraseña del respaldo", example: "Contraseña", text: $password, secret: true)
        }
    }

    private func restore() {
        error = nil
        let file = data, secret = password
        working = "Descifrando…"
        Task {
            defer { working = nil }
            do {
                let found = try await Task.detached { try VaultBackup.open(file, password: secret) }.value
                let before = vault.content
                try vault.change { $0 = $0.merged(found) }
                let now = vault.content
                func count(_ number: Int, _ one: String, _ many: String) -> String { number == 1 ? "1 \(one)" : "\(number) \(many)" }
                let servers = count(now.servers.count - before.servers.count, "servidor", "servidores")
                let keys = count(now.keys.count - before.keys.count, "llave", "llaves")
                let snippets = count(now.snippets.count - before.snippets.count, "comando", "comandos")
                await empty([$password])
                done("Agregado: \(servers), \(keys) y \(snippets)")
                dismiss()
            } catch { self.error = SshConnection.message(error) }
        }
    }
}

// MARK: About

struct AboutScreen: View {
    @Environment(\.dismiss) private var dismiss
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    private let licenses = Bundle.main.url(forResource: "Licencias", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    Image("Marca").resizable().scaledToFit().frame(width: 88, height: 88).accessibilityHidden(true)
                    Text("Tanatl para iPhone").font(.title3.bold()).foregroundStyle(Dvg.ivory)
                    Text("Versión \(version) (\(build))").foregroundStyle(Dvg.muted)
                    Text("Se conecta solo a los servidores que agregues y, si lo activas, a tu Nextcloud. No tiene anuncios ni envía datos a nadie más.")
                        .multilineTextAlignment(.center).foregroundStyle(Dvg.soft)
                    // One Text with the whole file would be slow to lay out.
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(licenses.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, part in
                            Text(part).font(.caption2.monospaced()).foregroundStyle(Dvg.muted)
                        }
                    }
                    .padding(.top, 14)
                }
                .padding(20)
            }
            .background(Dvg.rail)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } } }
        }
    }
}
