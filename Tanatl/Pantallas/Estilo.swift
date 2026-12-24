import SwiftUI

/// The palette of Tanatl: coal, crimson, gold and ivory.
enum Dvg {
    static let base = rgb(16, 14, 14)
    static let rail = rgb(23, 20, 20)
    static let card = rgb(34, 29, 28)
    static let line = rgb(65, 53, 47)
    static let ivory = rgb(255, 247, 230)
    static let soft = rgb(216, 203, 182)
    static let muted = rgb(190, 173, 157)
    static let gold = rgb(231, 198, 106)
    static let wine = rgb(77, 28, 33)
    static let red = rgb(166, 27, 36)
    static let danger = rgb(255, 152, 145)

    private static func rgb(_ red: Double, _ green: Double, _ blue: Double) -> Color {
        Color(.sRGB, red: red / 255, green: green / 255, blue: blue / 255)
    }
}

struct PillStyle: ButtonStyle {
    var tint = Dvg.gold
    var fill = Dvg.wine
    var wide = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 16)
            .frame(maxWidth: wide ? .infinity : nil, minHeight: 46)
            .background(fill, in: RoundedRectangle(cornerRadius: 12))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A round button for an icon alone. The name is what VoiceOver reads.
struct IconButton: View {
    let icon: String
    let name: String
    var tint = Dvg.soft
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 19, weight: .medium)).foregroundStyle(tint).frame(width: 44, height: 44)
        }
        .accessibilityLabel(name)
    }
}

/// One key of the row above the keyboard. The name is what VoiceOver reads.
struct KeyCap: View {
    let text: String
    let name: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(on ? Dvg.base : Dvg.ivory)
                .padding(.horizontal, 9).frame(minWidth: 44, minHeight: 44)
                .background(on ? Dvg.gold : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A fingerprint in two halves. Left alone, iOS breaks it with a hyphen that is not part of it.
func inLines(_ fingerprint: String) -> String {
    let half = (fingerprint.count + 1) / 2
    return "\(fingerprint.prefix(half))\n\(fingerprint.dropFirst(half))"
}

/// One row of the vault.
struct Tile<Options: View>: View {
    let icon: String
    var tint = Dvg.gold
    let title: String
    let detail: String
    var mono = false
    let open: () -> Void
    @ViewBuilder var options: () -> Options

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 14) {
                    Image(systemName: icon).font(.system(size: 19, weight: .medium)).foregroundStyle(tint).frame(width: 26)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.body.weight(.semibold)).foregroundStyle(Dvg.ivory).lineLimit(2)
                        if !detail.isEmpty {
                            Text(detail).font(mono ? .footnote.monospaced() : .footnote).foregroundStyle(Dvg.soft).lineLimit(3)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if Options.self != EmptyView.self {
                Menu(content: options) {
                    Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).foregroundStyle(Dvg.muted).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Opciones de \(title)")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: 62)
        .background(Dvg.card, in: RoundedRectangle(cornerRadius: 14))
        .contextMenu(menuItems: options)
    }
}

extension Tile where Options == EmptyView {
    init(icon: String, tint: Color = Dvg.gold, title: String, detail: String, mono: Bool = false, open: @escaping () -> Void) {
        self.init(icon: icon, tint: tint, title: title, detail: detail, mono: mono, open: open, options: { EmptyView() })
    }
}

/// A question with one action. Cancel is always present.
struct Ask: Identifiable {
    let id = UUID()
    let title: String
    let text: String
    var button = "Entendido"
    var destructive = false
    var action: (() -> Void)?
}

extension View {
    func asking(_ ask: Binding<Ask?>) -> some View {
        alert(ask.wrappedValue?.title ?? "", isPresented: Binding(get: { ask.wrappedValue != nil }, set: { if !$0 { ask.wrappedValue = nil } }),
              presenting: ask.wrappedValue) { item in
            if let action = item.action {
                Button(item.button, role: item.destructive ? .destructive : nil, action: action)
                Button("Cancelar", role: .cancel) {}
            } else {
                Button(item.button, role: .cancel) {}
            }
        } message: { Text($0.text) }
    }
}
