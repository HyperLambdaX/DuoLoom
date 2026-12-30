import AppKit
import SwiftUI

/// Transparent area that moves its window when dragged. Controls placed above it keep
/// their own mouse handling, so only blank chrome acts as a drag region (SPEC §2.1).
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView {
        DragView()
    }

    func updateNSView(_ nsView: DragView, context: Context) {}
}

extension View {
    /// System glass behind a group of controls. Before macOS 26 a faint fill keeps them together
    /// (SPEC §2.6, §7).
    @ViewBuilder func controlGroup() -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.primary.opacity(0.05), in: .capsule)
        }
    }

    /// A button of a bottom bar. Only the recommended next step has the accent colour.
    @ViewBuilder func barButton(isProminent: Bool) -> some View {
        if #available(macOS 26.0, *) {
            if isProminent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else if isProminent {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
    }
}

/// Limits its content to a width and is otherwise as wide as the content. `frame(maxWidth:)` would
/// take the whole width.
struct WidthLimit: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Reserves at least `limit` when the content is at least that wide, without padding shorter
/// content out to `limit`.
struct MinimumWidth: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let ideal = child.sizeThatFits(.unspecified)
        guard let proposed = proposal.width else { return ideal }
        let floor = min(limit, ideal.width)
        return child.sizeThatFits(ProposedViewSize(width: max(proposed, floor), height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// In a window without the keyboard the system greys the label of a glass button until it looks
/// disabled. The button still works there, so its label stays readable (SPEC §2.6).
struct BarButtonLabel<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        if activeState == .inactive, isEnabled {
            content.foregroundStyle(Color(nsColor: .labelColor))
        } else {
            content
        }
    }
}

/// Borderless symbol button with an accessibility label.
struct IconButton: View {
    let systemName: String
    let label: String
    var size: CGFloat = 16
    /// Width and height of the clickable area.
    var side: CGFloat = 24
    var tint = AnyShapeStyle(.primary.opacity(0.72))
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .regular))
                .foregroundStyle(tint)
                .frame(width: side, height: side)
                .background(.primary.opacity(isHovered ? 0.08 : 0), in: .circle)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
    }
}

/// "Keep on Top" switch of one window. VoiceOver reads a fixed name and the state, so the
/// state does not depend on the symbol or its colour (SPEC §2.4).
struct PinButton: View {
    let pin: WindowPin
    let size: CGFloat
    let side: CGFloat

    var body: some View {
        IconButton(
            systemName: pin.isPinned ? "pin.fill" : "pin", label: "Keep on Top",
            size: size, side: side, tint: pin.isPinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.72)),
            action: pin.toggle
        )
        .accessibilityRepresentation {
            Toggle("Keep on Top", isOn: Binding(get: { pin.isPinned }, set: { _ in pin.toggle() }))
        }
    }
}

/// Text with a trailing chevron, used as the label of a borderless menu.
struct MenuLabel: View {
    let text: String
    var fontSize: CGFloat = 15
    /// In the reader, shorten the service before losing the model name.
    var serviceName: String?

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                if let serviceName {
                    MinimumWidth(limit: 40) {
                        Text(serviceName)
                            .truncationMode(.tail)
                    }
                    Text("·").fixedSize()
                }
                Text(text)
                    .layoutPriority(1)
                    .truncationMode(serviceName == nil ? .tail : .middle)
            }
            .font(.system(size: fontSize))
            .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: fontSize * 0.7, weight: .semibold))
                .fixedSize()
        }
        .foregroundStyle(.primary.opacity(0.78))
        .contentShape(Rectangle())
    }
}

/// Icon plus text for a window's status line. The text is always present so the state
/// is readable without relying on colour.
struct StatusLabel: View {
    let status: FooterStatus
    var finding: FooterFinding?
    var fontSize: CGFloat = 15
    var successTint: Color = .green
    var lineLimit = 2
    /// Puts the symbol of a warning beside its first line instead of its middle.
    var alignsWarningWithFirstLine = false

    var body: some View {
        if let text = status.text {
            HStack(alignment: alignsWarning ? .firstTextBaseline : .center, spacing: fontSize * 0.5) {
                icon
                label(text)
                    .font(.system(size: fontSize))
                    .lineLimit(lineLimit)
                    .truncationMode(.tail)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(fullText)
            // The bar names only the first place, and a very long text is cut off.
            .help(fullText)
        }
    }

    private var alignsWarning: Bool {
        if case .warning = status { alignsWarningWithFirstLine } else { false }
    }

    var fullText: String { status.fullText(with: finding) ?? "" }

    private func label(_ text: String) -> Text {
        let status = Text(text).foregroundStyle(textStyle)
        // The place is what the user decides on, so it stands out at least as much.
        if let place = finding?.place { return Text("\(status)\n\(Text(place).fontWeight(.medium).monospacedDigit())") }
        guard let note = finding?.note else { return status }
        return Text("\(status) \(Text("· \(note)").foregroundStyle(Color(nsColor: .quietText)))")
    }

    @ViewBuilder private var icon: some View {
        switch status {
        case .success:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: fontSize * 1.3))
                .foregroundStyle(successTint)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: fontSize))
                .foregroundStyle(.orange)
        case .progress:
            ProgressView()
                .controlSize(.small)
        case .info, .none:
            EmptyView()
        }
    }

    private var textStyle: Color {
        switch status {
        case .success, .warning: .primary
        case .info, .progress, .none: Color(nsColor: .quietText)
        }
    }
}

/// Lists the models of all services and marks the one `mode` uses. Without a model the
/// label asks for one, and the menu leads to the settings.
struct ModelMenu: View {
    let mode: TranslationMode
    let services: ServiceStore
    let fontSize: CGFloat
    let manage: () -> Void

    var body: some View {
        let current = services.model(for: mode)
        Menu {
            ForEach(services.groups, id: \.profile.id) { group in
                Section(group.title) {
                    ForEach(group.options) { option in
                        Toggle(isOn: selection(of: option)) {
                            Text(option.shortName == option.modelID ? option.modelID : "\(option.shortName) (\(option.modelID))")
                        }
                    }
                }
            }
            Section {
                Button(services.profiles.isEmpty ? "Set Up Provider…" : "Manage Services…", action: manage)
            }
        } label: {
            if let current, mode == .reading {
                MenuLabel(text: current.shortName, fontSize: fontSize, serviceName: current.serviceName)
            } else {
                MenuLabel(text: current?.displayName ?? (services.profiles.isEmpty ? "Set Up Provider" : "Choose Model"), fontSize: fontSize)
            }
        }
        .accessibilityLabel("Translation Model")
        .accessibilityValue(current.map { "\($0.serviceName), \($0.modelID), \(services.displayAddress(for: $0))" } ?? "None")
        .help(current.map { "\($0.serviceName) · \($0.modelID) · \(services.displayAddress(for: $0))" } ?? "")
    }

    private func selection(of option: ModelOption) -> Binding<Bool> {
        Binding(
            get: { services.model(for: mode)?.id == option.id },
            set: { isOn in
                if isOn { services.select(option.id, for: mode) }
            }
        )
    }
}
