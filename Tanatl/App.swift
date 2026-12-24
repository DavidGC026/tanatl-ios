import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let tanatlVault = UTType(exportedAs: "com.dvguzman.tanatl.boveda", conformingTo: .data)
}

@main struct TanatlApp: App {
    @StateObject private var vault = Vault()
    @StateObject private var terminals = Terminals()
    @StateObject private var desktops = Desktops()
    @StateObject private var syncing = Syncing()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(vault)
                .environmentObject(terminals)
                .environmentObject(desktops)
                .environmentObject(syncing)
                .preferredColorScheme(.dark)
                .tint(Dvg.gold)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var vault: Vault
    @EnvironmentObject private var terminals: Terminals
    @EnvironmentObject private var desktops: Desktops
    @EnvironmentObject private var syncing: Syncing
    @Environment(\.scenePhase) private var phase
    @State private var cover = PrivacyCover()
    /// A backup opened from Files or another app. It waits until the vault is open.
    @State private var received: BackupFile?

    var body: some View {
        ZStack {
            Dvg.base.ignoresSafeArea()
            // Removing these views also closes their forms, so nothing of the vault stays on the screen.
            if vault.phase != .open { LockScreen() }
            else if let desktop = desktops.current { DesktopScreen(desktop: desktop) }
            else if terminals.showing, terminals.current != nil { TerminalScreen() }
            else { VaultScreen(received: $received) }
        }
        .overlay(alignment: .top) { if vault.phase == .open { FinishedNotice() } }
        .task { await vault.unlock() }
        .onChange(of: phase == .active && vault.phase == .open, initial: true) { _, now in
            terminals.awake = now
            desktops.awake = now
            if now { syncing.start(vault) }
        }
        // A change made on any screen leaves right away. What a round brings is already shared, so it starts nothing.
        .onChange(of: vault.content) { if vault.phase == .open, vault.unshared { syncing.start(vault) } }
        .onOpenURL { url in
            terminals.showing = false
            desktops.close()
            received = BackupFile(url: url)
        }
        .onChange(of: phase) { _, now in
            switch now {
            case .active:
                cover.hide()
                terminals.returned()
                if vault.returned() { Task { await vault.unlock() } }
            case .background:
                cover.show()
                vault.left()
                terminals.left()
            default:
                cover.show()
            }
        }
    }
}

struct LockScreen: View {
    @EnvironmentObject private var vault: Vault
    @State private var ask: Ask?

    var body: some View {
        VStack(spacing: 14) {
            Image("Marca").resizable().scaledToFit().frame(width: 104, height: 104).accessibilityHidden(true)
            switch vault.phase {
            case .broken(let reason):
                Text("Bóveda no disponible").font(.title3.bold()).foregroundStyle(Dvg.ivory)
                Text(reason).foregroundStyle(Dvg.soft)
                Button { Task { await vault.unlock() } } label: { Label("Reintentar", systemImage: "arrow.clockwise") }
                    .buttonStyle(PillStyle())
                Button {
                    ask = Ask(title: "Vaciar la bóveda", text: "Se borrarán los servidores, las llaves y los comandos de este iPhone. Solo podrás recuperarlos con un respaldo o con la copia de tu Nextcloud.",
                              button: "Vaciar", destructive: true) { vault.clear() }
                } label: { Label("Vaciar la bóveda", systemImage: "trash") }
                    .buttonStyle(PillStyle(tint: Dvg.danger, fill: Dvg.card))
            case .opening:
                Text("Tanatl").font(.title3.bold()).foregroundStyle(Dvg.ivory)
                ProgressView()
            default:
                Text("Bóveda bloqueada").font(.title3.bold()).foregroundStyle(Dvg.ivory)
                Text(vault.hint ?? "Usa Face ID o el código del iPhone.").foregroundStyle(Dvg.soft)
                Button { Task { await vault.unlock() } } label: { Label("Desbloquear", systemImage: "faceid") }
                    .buttonStyle(PillStyle())
            }
        }
        .multilineTextAlignment(.center)
        .padding(28)
        .asking($ask)
    }
}

/// Hides servers and terminals in the app switcher. It is another window, so it also covers the open forms.
@MainActor final class PrivacyCover {
    private var window: UIWindow?

    func show() {
        guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let cover = UIWindow(windowScene: scene)
        cover.windowLevel = .alert + 1
        cover.rootViewController = UIHostingController(rootView: ZStack {
            Dvg.base.ignoresSafeArea()
            Image("Marca").resizable().scaledToFit().frame(width: 104, height: 104)
        }.accessibilityHidden(true))
        cover.isHidden = false
        window = cover
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}
