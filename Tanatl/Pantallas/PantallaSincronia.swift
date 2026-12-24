import SafariServices
import SwiftUI

/// The state of the shared vault. Quiet at the end of the list while everything works, and on top when something fails.
struct SyncRow: View {
    @EnvironmentObject private var vault: Vault
    @EnvironmentObject private var syncing: Syncing
    let options: () -> SyncChoices

    private var text: String {
        let place = vault.sync?.account.host ?? "Nextcloud"
        if syncing.running { return "Sincronizando con \(place)…" }
        if let problem = syncing.problem { return "Sin sincronizar. \(problem)" }
        guard let at = vault.sync?.at else { return "Pendiente de sincronizar" }
        let calendar = Calendar.current, hour = at.formatted(date: .omitted, time: .shortened)
        let day = calendar.isDateInToday(at) ? "Hoy, \(hour)" : calendar.isDateInYesterday(at) ? "Ayer, \(hour)"
            : at.formatted(date: .abbreviated, time: .omitted)
        return "Sincronizada con \(place)  ·  \(day)"
    }

    var body: some View {
        let failed = syncing.problem != nil && !syncing.running
        Menu(content: options) {
            HStack(spacing: 12) {
                Image(systemName: failed ? "exclamationmark.icloud" : "icloud").font(.system(size: 17, weight: .medium)).frame(width: 26)
                Text(text).font(.footnote).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .foregroundStyle(failed ? Dvg.danger : Dvg.muted)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(text)
        .accessibilityIdentifier("sincronia")
    }
}

struct SyncChoices: View {
    let missing: Bool
    let run: (_ recreate: Bool) -> Void
    let stop: () -> Void
    let erase: () -> Void

    var body: some View {
        if missing { Button { run(true) } label: { Label("Volver a subir la bóveda", systemImage: "icloud.and.arrow.up") } }
        else { Button { run(false) } label: { Label("Sincronizar ahora", systemImage: "arrow.triangle.2.circlepath") } }
        Button(action: stop) { Label("Dejar de sincronizar aquí", systemImage: "icloud.slash") }
        Button(role: .destructive, action: erase) { Label("Borrar la copia de Nextcloud", systemImage: "trash") }
    }
}

/// First the access of Nextcloud, then the password of the shared vault.
struct SyncForm: View {
    @EnvironmentObject private var vault: Vault
    @EnvironmentObject private var syncing: Syncing
    @Environment(\.dismiss) private var dismiss
    let done: (String) -> Void
    @State private var address = ""
    @State private var first = ""
    @State private var second = ""
    @State private var error: String?
    @State private var working: String?
    /// Stays while Tanatl waits for the authorization. The page of Nextcloud closes before the rest is ready.
    @State private var attempt: Attempt?
    @State private var page: Attempt?
    @State private var closed = false
    @State private var account: CloudAccount?
    @State private var file: Data?
    @State private var saved = false

    private struct Attempt: Identifiable {
        let id = UUID()
        let cloud: Nextcloud
        let challenge: Nextcloud.Challenge
    }

    private var hint: String {
        if account == nil {
            return "Tanatl guarda en tu Nextcloud una copia cifrada de la bóveda para compartirla con tus otros dispositivos. Inicia sesión en la página de Nextcloud: Tanatl recibe un acceso propio y nunca ve tu contraseña."
        }
        if file == nil {
            return "Tus servidores, contraseñas, llaves y comandos se guardarán en «\(SyncFile.folder)/\(SyncFile.name)». Van cifrados con esta contraseña, que Nextcloud nunca recibe. Escríbela igual en tus otros dispositivos. Tanatl no puede recuperarla."
        }
        return "Ya hay una bóveda en tu Nextcloud. Escribe la contraseña que elegiste al crearla. Se unirá con la de este iPhone sin borrar nada."
    }

    var body: some View {
        FormFrame(title: "Sincronizar", hint: hint, button: account == nil ? "Continuar" : file == nil ? "Crear" : "Conectar",
                  error: $error, working: working, secrets: [$first, $second], submit: submit) {
            if account == nil {
                Field(name: "Dirección de Nextcloud", example: "nube.ejemplo.com", text: $address).literal().keyboardType(.URL)
            } else {
                Field(name: "Contraseña de la bóveda", example: file == nil ? "Al menos \(VaultBackup.minPassword) caracteres" : "Contraseña",
                      text: $first, secret: true)
                if file == nil { Field(name: "Repite la contraseña", example: "Escríbela otra vez", text: $second, secret: true) }
            }
        }
        .sheet(item: $page, onDismiss: { closed = true }) { item in
            SafariPage(url: item.challenge.login) { page = nil }.ignoresSafeArea()
        }
        .task(id: attempt?.id) { if let attempt { await wait(attempt) } }
        .onDisappear {
            // An access that is not going to be used should not stay in Nextcloud.
            if let account, !saved { Task { await CloudVault(account: account).revoke() } }
        }
    }

    private func submit() {
        error = nil
        if account == nil { begin() } else { finish() }
    }

    private func begin() {
        working = "Conectando…"
        Task {
            do {
                let cloud = try Nextcloud(address)
                let next = Attempt(cloud: cloud, challenge: try await cloud.begin())
                working = "Esperando tu autorización…"
                closed = false
                attempt = next
                page = next
            } catch { fail(error) }
        }
    }

    private func cancel() {
        attempt = nil
        working = nil
    }

    private func fail(_ problem: Error) {
        page = nil
        cancel()
        error = SshConnection.message(problem)
    }

    private func wait(_ attempt: Attempt) async {
        do {
            let end = ContinuousClock.now + .seconds(20 * 60)
            var last = 3
            while ContinuousClock.now < end {
                try await Task.sleep(for: .seconds(2))
                let found: CloudAccount?
                // The network can fail for a moment while the person changes to another app to copy a password.
                do { found = try await attempt.cloud.poll(attempt.challenge) } catch let problem as Problem where problem.passing { found = nil }
                guard let found else {
                    // The person may close the page right after authorizing, before Nextcloud answers here.
                    if closed { last -= 1 }
                    if last == 0 { return cancel() }
                    continue
                }
                let ready = try await attempt.cloud.identified(found)
                let copy = try await CloudVault(account: ready).get()
                if let copy { _ = try SyncFile.salt(copy.data) }
                file = copy?.data
                account = ready
                working = nil
                page = nil
                return
            }
            throw Problem("La autorización venció. Vuelve a intentar.")
        } catch is CancellationError {
        } catch { fail(error) }
    }

    private func finish() {
        guard let account else { return }
        if file == nil {
            if first.utf16.count < VaultBackup.minPassword { error = "Usa al menos \(VaultBackup.minPassword) caracteres." }
            else if first != second { error = "Las contraseñas no coinciden." }
            guard error == nil else { return }
        }
        let secret = first, copy = file
        working = "Preparando la clave…"
        Task {
            do {
                let state = try await Task.detached {
                    let salt = try copy.map(SyncFile.salt) ?? SyncFile.random(16)
                    let key = try VaultBackup.key(secret, salt).withUnsafeBytes { Data($0) }
                    if let copy { _ = try SyncFile.open(copy, key: key) }
                    return SyncState(account: account, salt: salt, key: key)
                }.value
                try vault.set(sync: state)
                saved = true
                syncing.forget()
                working = "Sincronizando…"
                let problem = await syncing.now(vault)
                await empty([$first, $second])
                done(problem == nil ? "Bóveda sincronizada" : "Conectado. Falta sincronizar.")
                dismiss()
            } catch { fail(error) }
        }
    }
}

/// The page of Nextcloud. Tanatl cannot read what happens in it.
private struct SafariPage: UIViewControllerRepresentable {
    let url: URL
    let close: () -> Void

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let close: () -> Void
        init(_ close: @escaping () -> Void) { self.close = close }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { close() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(close) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let page = SFSafariViewController(url: url)
        page.preferredControlTintColor = UIColor(Dvg.gold)
        page.delegate = context.coordinator
        return page
    }
    func updateUIViewController(_ page: SFSafariViewController, context: Context) {}
}
