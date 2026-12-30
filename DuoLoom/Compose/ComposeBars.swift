import SwiftUI

/// Top bar of the compose panel: the direction and the reading window button on the left; a
/// group with the style and model menus and one with pin and settings on the right (SPEC §2.1).
struct ComposeTopBar: View {
    let model: ComposeModel
    let services: ServiceStore
    let pin: WindowPin
    let openReading: () -> Void
    let openSettings: (SettingsTab?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            direction
                .fixedSize()
                .layoutPriority(3)
            IconButton(systemName: "rectangle.split.2x1", label: "Open Reader", size: 14, side: 28, action: openReading)
                .layoutPriority(3)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                styleMenu
                    .layoutPriority(2)
                Rectangle()
                    .fill(.primary.opacity(0.15))
                    .frame(width: 1, height: 13)
                modelMenu
                    .layoutPriority(1)
            }
            .padding(.horizontal, 12)
            .frame(height: ComposeMetrics.controlHeight)
            .controlGroup()
            HStack(spacing: 4) {
                PinButton(pin: pin, size: 14, side: 26)
                IconButton(systemName: "gearshape", label: "Settings", size: 14, side: 26) { openSettings(nil) }
            }
            .padding(2)
            .controlGroup()
            .layoutPriority(3)
        }
        .padding(.horizontal, ComposeMetrics.horizontalMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowDragArea())
    }

    /// The only text of the interface that is not English (SPEC §2).
    private var direction: some View {
        Text("中 → EN")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color(nsColor: .quietText))
            .accessibilityLabel("Chinese to English")
            .accessibilityAddTraits(.isHeader)
    }

    /// The five styles with the current one checked. Disabled while the input method is
    /// composing.
    private var styleMenu: some View {
        Menu {
            Picker("Translation Style", selection: styleSelection) {
                ForEach(ComposeStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            MenuLabel(text: model.style.title, fontSize: ComposeMetrics.barFontSize)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.session.isComposing)
        .accessibilityLabel("Translation Style")
        .accessibilityValue(model.style.title)
    }

    private var styleSelection: Binding<ComposeStyle> {
        Binding(get: { model.style }, set: { model.selectStyle($0) })
    }

    /// The model name is the first thing to truncate when space runs out.
    private var modelMenu: some View {
        ModelMenu(mode: .compose, services: services, fontSize: ComposeMetrics.barFontSize, manage: { openSettings(.services) })
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}

/// Bottom bar of the compose panel: status on the left, the state-dependent primary
/// action on the right (SPEC §2.3).
struct ComposeBottomBar: View {
    let model: ComposeModel
    /// Receives the action the button displayed when it was clicked.
    let performPrimaryAction: (ComposeModel.Footer.Action) -> Void
    let copyTranslation: () -> Void
    let openServices: () -> Void

    var body: some View {
        let footer = model.footer
        HStack(spacing: 8) {
            StatusLabel(status: footer.status, finding: footer.finding, fontSize: ComposeMetrics.barFontSize, successTint: .mint, lineLimit: 4)
                .layoutPriority(1)
            Spacer(minLength: 0)
            if footer.showsCopyButton {
                IconButton(
                    systemName: "square.on.square", label: "Copy Translation", size: 14, side: 28,
                    tint: AnyShapeStyle(Color(nsColor: .quietText)), action: copyTranslation
                )
            }
            if footer.showsSettingsButton {
                Button(action: openServices) { BarButtonLabel { Text("Settings…") } }
                    .font(.system(size: ComposeMetrics.barFontSize))
                    .barButton(isProminent: false)
                    .controlSize(.large)
                    .fixedSize()
                    .layoutPriority(2)
            }
            Button(action: { performPrimaryAction(footer.action) }) {
                BarButtonLabel {
                    HStack(spacing: 6) {
                        if footer.action == .copy { Image(systemName: "square.on.square") }
                        Text(footer.action.title).fontWeight(.medium)
                        if let shortcut = footer.action.shortcut {
                            Text(shortcut).opacity(0.85)
                        }
                    }
                }
                .font(.system(size: ComposeMetrics.barFontSize))
            }
            .barButton(isProminent: footer.isActionProminent)
            .controlSize(.large)
            .disabled(!footer.isActionEnabled)
            .accessibilityLabel(footer.action.name)
            .fixedSize()
            .layoutPriority(2)
        }
        .frame(minHeight: ComposeMetrics.controlHeight)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .padding(.horizontal, ComposeMetrics.horizontalMargin)
        .frame(maxWidth: .infinity)
        .background(WindowDragArea())
    }
}
