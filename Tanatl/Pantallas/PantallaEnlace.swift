import AVFoundation
import SwiftUI
import UIKit

/// Connects a computer with the code of «Conectar celular» of Tanatl para PC.
struct LinkScreen: View {
    enum Screen { case terminal, desktop }
    private enum Step { case scan, join(PcOffer), linked(Server, LinkedPc), failed(String) }
    private enum Camera { case asking, ready, denied, missing }

    @EnvironmentObject private var vault: Vault
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.scan
    @State private var camera = Camera.asking
    @State private var problem: String?
    @State private var last = ""
    @State private var number: String?
    @State private var task: Task<Void, Never>?
    /// Runs after this screen is gone.
    let open: (Server, Screen) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    switch step {
                    case .scan: scan
                    case .join(let offer): join(offer)
                    case .linked(let server, let pc): linked(server, pc)
                    case .failed(let reason): failed(reason)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(Dvg.rail)
            .navigationTitle("Conectar una PC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(isLinked ? "Listo" : "Cancelar") { dismiss() } } }
        }
        .task { await prepareCamera() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            task?.cancel()
        }
    }

    private var isLinked: Bool { if case .linked = step { return true } else { return false } }

    // MARK: Code

    @ViewBuilder private var scan: some View {
        Text("En la PC abre Tanatl → Centro de control → Conectar celular" + (camera == .ready ? " y apunta la cámara al código." : ". Copia ahí el código y pégalo aquí."))
            .foregroundStyle(Dvg.soft)
        switch camera {
        case .ready:
            CodeCamera(found: use).aspectRatio(1, contentMode: .fit).frame(maxWidth: 320).clipShape(RoundedRectangle(cornerRadius: 14))
                .accessibilityLabel("Cámara")
        case .denied:
            Button("Permitir la cámara en Ajustes") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(PillStyle(wide: true))
        case .asking, .missing: EmptyView()
        }
        if let problem {
            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Dvg.danger).accessibilityIdentifier("error")
        }
        Button {
            last = ""
            let text = UIPasteboard.general.string ?? ""
            if PcOffer.matches(text) { use(text) } else { problem = "Copia primero el código completo en la PC con «Copiar código»." }
        } label: { Label("Pegar el código", systemImage: "doc.on.clipboard") }
            .buttonStyle(PillStyle(fill: Dvg.card, wide: true))
    }

    private func prepareCamera() async {
        guard AVCaptureDevice.default(for: .video) != nil else { return camera = .missing }
        camera = await AVCaptureDevice.requestAccess(for: .video) ? .ready : .denied
    }

    /// The camera reads the same code many times.
    private func use(_ text: String) {
        guard case .scan = step, text != last else { return }
        last = text
        do {
            let offer = try PcOffer(text)
            problem = nil
            number = nil
            step = .join(offer)
            task = Task { await ask(offer) }
        } catch { problem = SshConnection.message(error) }
    }

    // MARK: Conversation

    private func ask(_ offer: PcOffer) async {
        do {
            let pc = try await PcLink.ask(offer, device: UIDevice.current.name) { number = $0 }
            var server = pc.server
            try vault.change { server = pc.save(in: &$0) }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            step = .linked(server, pc)
        } catch { if !Task.isCancelled { step = .failed(SshConnection.message(error)) } }
    }

    @ViewBuilder private func join(_ offer: PcOffer) -> some View {
        Text(offer.name).font(.title3.bold()).foregroundStyle(Dvg.ivory)
        Text("Compara este número con el de la PC y acepta ahí la conexión.").foregroundStyle(Dvg.soft)
        Text(number.map { "\($0.prefix(3)) \($0.suffix(3))" } ?? "··· ···").font(.system(size: 44, weight: .bold, design: .monospaced))
            .foregroundStyle(number == nil ? Dvg.muted : Dvg.ivory).minimumScaleFactor(0.6).lineLimit(1).padding(.vertical, 12)
            .accessibilityLabel(number?.map(String.init).joined(separator: " ") ?? "Todavía sin número")
            .accessibilityIdentifier("numero")
        ProgressView()
        Text(number == nil ? "Buscando la PC…" : "Esperando que aceptes en la PC…").foregroundStyle(Dvg.gold)
    }

    @ViewBuilder private func linked(_ server: Server, _ pc: LinkedPc) -> some View {
        Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(Dvg.gold).accessibilityHidden(true)
        Text("\(server.label) está conectada").font(.title3.bold()).foregroundStyle(Dvg.ivory)
        VStack(spacing: 10) {
            Text("Ya puedes entrar con tu propia llave.")
            if pc.persistent { Text("La sesión persistente está activada: tu trabajo sigue en la PC si pierdes la conexión.") }
            if server.place?.host.hasPrefix("100.") == true { Text("Se guardó con la dirección de tu VPN, así que también funciona fuera de casa.") }
        }
        .foregroundStyle(Dvg.soft)
        Button { leave(server, .terminal) } label: { Label("Abrir terminal", systemImage: "terminal") }.buttonStyle(PillStyle(wide: true)).padding(.top, 8)
        if pc.desktop {
            Button { leave(server, .desktop) } label: { Label("Ver escritorio", systemImage: "display") }.buttonStyle(PillStyle(fill: Dvg.card, wide: true))
        }
    }

    private func leave(_ server: Server, _ screen: Screen) {
        open(server, screen)
        dismiss()
    }

    @ViewBuilder private func failed(_ reason: String) -> some View {
        Image(systemName: "exclamationmark.triangle").font(.system(size: 44)).foregroundStyle(Dvg.danger).accessibilityHidden(true)
        Text(reason).foregroundStyle(Dvg.ivory).accessibilityIdentifier("error")
        Button {
            last = ""
            step = .scan
        } label: { Label("Leer otro código", systemImage: "qrcode.viewfinder") }.buttonStyle(PillStyle(wide: true))
    }
}

/// The picture of the camera. `found` receives the text of each QR code, many times.
private struct CodeCamera: UIViewRepresentable {
    let found: (String) -> Void

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }

    final class Reader: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let session = AVCaptureSession()
        let found: (String) -> Void
        private let queue = DispatchQueue(label: "tanatl-camara")
        init(_ found: @escaping (String) -> Void) { self.found = found }

        func start() {
            queue.async { [self] in
                session.beginConfiguration()
                let output = AVCaptureMetadataOutput()
                if let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
                   session.canAddInput(input), session.canAddOutput(output) {
                    session.addInput(input)
                    session.addOutput(output)
                    output.setMetadataObjectsDelegate(self, queue: .main)
                    output.metadataObjectTypes = output.availableMetadataObjectTypes.filter { $0 == .qr }
                    // The newest iPhones do not focus close to the screen. With this the code looks bigger from farther away.
                    if (try? camera.lockForConfiguration()) != nil {
                        camera.videoZoomFactor = min(1.5, camera.activeFormat.videoMaxZoomFactor)
                        camera.unlockForConfiguration()
                    }
                }
                session.commitConfiguration()
                session.startRunning()
            }
        }

        func stop() { queue.async { [session] in session.stopRunning() } }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            for case let code as AVMetadataMachineReadableCodeObject in objects { if let text = code.stringValue { found(text) } }
        }
    }

    func makeCoordinator() -> Reader { Reader(found) }

    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        if let layer = view.layer as? AVCaptureVideoPreviewLayer {
            layer.session = context.coordinator.session
            layer.videoGravity = .resizeAspectFill
        }
        context.coordinator.start()
        return view
    }

    func updateUIView(_ view: Preview, context: Context) {}
    static func dismantleUIView(_ view: Preview, coordinator: Reader) { coordinator.stop() }
}
