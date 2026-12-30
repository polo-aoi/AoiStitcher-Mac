import AppKit
import SwiftUI

/// App-owned colors keep the editor's appearance stable across macOS releases.
/// Dynamic colors still follow the user's light, dark and increased-contrast appearance.
enum AppPalette {
    static func preferredScheme(_ theme: Int) -> ColorScheme? {
        switch theme {
        case 0: return nil
        case 2: return .dark
        default: return .light
        }
    }

    private static func adaptive(_ name: String, light: UInt32, dark: UInt32,
                                 highContrastLight: UInt32? = nil,
                                 highContrastDark: UInt32? = nil) -> NSColor {
        NSColor(name: NSColor.Name("AoiStitcher.\(name)")) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let highContrast = appearance.name.rawValue.contains("HighContrast")
            let rgb = isDark
                ? (highContrast ? highContrastDark ?? dark : dark)
                : (highContrast ? highContrastLight ?? light : light)
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
                           green: CGFloat((rgb >> 8) & 0xff) / 255,
                           blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
        }
    }

    static let nsAccent = adaptive("accent", light: 0x1766D2, dark: 0x2468C3,
                                  highContrastLight: 0x064BA9, highContrastDark: 0x1554A9)
    static let nsBackground = adaptive("background", light: 0xF4F5F7, dark: 0x202226)
    static let nsSurface = adaptive("surface", light: 0xFFFFFF, dark: 0x2B2E33)
    static let nsBorder = adaptive("border", light: 0xD4D8DF, dark: 0x505660,
                                  highContrastLight: 0x707780, highContrastDark: 0xA0A8B4)
    static let nsText = adaptive("text", light: 0x20242A, dark: 0xF0F2F6,
                                highContrastLight: 0x000000, highContrastDark: 0xFFFFFF)
    static let nsSecondaryText = adaptive("secondaryText", light: 0x606975, dark: 0xB6BEC9,
                                         highContrastLight: 0x383E47, highContrastDark: 0xD7DFEA)
    static let nsDanger = adaptive("danger", light: 0xB82732, dark: 0xFF858C)

    static let accent = Color(nsColor: nsAccent)
    static let background = Color(nsColor: nsBackground)
    static let surface = Color(nsColor: nsSurface)
    static let border = Color(nsColor: nsBorder)
    static let text = Color(nsColor: nsText)
    static let secondaryText = Color(nsColor: nsSecondaryText)
    static let danger = Color(nsColor: nsDanger)

    static let cornerRadius: CGFloat = 8
    static let panelCornerRadius: CGFloat = 12
}

struct AppButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive, toolbar }
    let kind: Kind

    init(_ kind: Kind = .secondary) { self.kind = kind }

    func makeBody(configuration: Configuration) -> some View {
        AppButtonBody(configuration: configuration, kind: kind)
    }

    private struct AppButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused
        @Environment(\.controlSize) private var controlSize
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var isHovered = false

        private var height: CGFloat {
            switch controlSize {
            case .mini: return 22
            case .small: return 26
            case .large, .extraLarge: return 36
            default: return 30
            }
        }

        private var foreground: Color {
            if kind == .primary { return .white }
            return kind == .destructive || configuration.role == .destructive
                ? AppPalette.danger : AppPalette.text
        }

        private var fill: Color {
            switch kind {
            case .primary: return AppPalette.accent
            case .secondary, .destructive: return AppPalette.surface
            case .toolbar: return .clear
            }
        }

        var body: some View {
            configuration.label
                .font(.system(size: controlSize == .mini ? 11 : 13, weight: .medium))
                .foregroundStyle(foreground.opacity(isEnabled ? 1 : 0.45))
                .padding(.horizontal, kind == .toolbar ? 6 : 10)
                .frame(minHeight: height)
                .background {
                    RoundedRectangle(cornerRadius: AppPalette.cornerRadius, style: .continuous)
                        .fill(fill.opacity(isEnabled ? 1 : 0.5))
                        .overlay {
                            if isEnabled && (isHovered || configuration.isPressed) {
                                RoundedRectangle(cornerRadius: AppPalette.cornerRadius, style: .continuous)
                                    .fill(AppPalette.text.opacity(configuration.isPressed ? 0.12 : 0.055))
                            }
                        }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: AppPalette.cornerRadius, style: .continuous)
                        .strokeBorder(isFocused ? AppPalette.accent : AppPalette.border,
                                      lineWidth: isFocused ? 2 : (contrast == .increased ? 1.5 : 1))
                        .opacity(kind == .toolbar && !isFocused && !isHovered ? 0 : 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: AppPalette.cornerRadius))
                .onHover { isHovered = $0 }
        }
    }
}

extension ButtonStyle where Self == AppButtonStyle {
    static var appPrimary: AppButtonStyle { .init(.primary) }
    static var appSecondary: AppButtonStyle { .init(.secondary) }
    static var appDestructive: AppButtonStyle { .init(.destructive) }
    static var appToolbar: AppButtonStyle { .init(.toolbar) }
}

struct AppTextFieldStyle: TextFieldStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorSchemeContrast) private var contrast

    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .foregroundStyle(AppPalette.text.opacity(isEnabled ? 1 : 0.45))
            .background(AppPalette.surface.opacity(isEnabled ? 1 : 0.5),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isFocused ? AppPalette.accent : AppPalette.border,
                                  lineWidth: isFocused ? 2 : (contrast == .increased ? 1.5 : 1))
                    .allowsHitTesting(false)
            }
    }
}

extension TextFieldStyle where Self == AppTextFieldStyle {
    static var appRoundedBorder: AppTextFieldStyle { .init() }
}

struct AppSegment<Value: Hashable> {
    let title: String
    let value: Value
    let systemImage: String?

    init(_ title: String, value: Value, systemImage: String? = nil) {
        self.title = title
        self.value = value
        self.systemImage = systemImage
    }
}

/// Real buttons preserve keyboard activation and VoiceOver while the app draws the chrome.
struct AppSegmentedPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [AppSegment<Value>]
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ title: String, selection: Binding<Value>, options: [AppSegment<Value>]) {
        self.title = title
        self._selection = selection
        self.options = options
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                Button { selection = option.value } label: {
                    Group {
                        if let image = option.systemImage {
                            // Toolbar label styles may otherwise hide text or vary icon spacing.
                            HStack(spacing: 7) {
                                Image(systemName: image).frame(width: 16)
                                Text(option.title).lineLimit(1)
                            }
                        } else {
                            Text(option.title)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, controlSize == .mini ? 4 : 7)
                }
                .buttonStyle(AppSegmentButtonStyle(selected: selection == option.value))
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(selection == option.value ? .isSelected : [])
            }
        }
        .padding(3)
        .background(AppPalette.background,
                    in: RoundedRectangle(cornerRadius: AppPalette.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AppPalette.cornerRadius, style: .continuous)
                .strokeBorder(AppPalette.border, lineWidth: contrast == .increased ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .onMoveCommand { direction in
            guard isEnabled, !options.isEmpty else { return }
            let step: Int
            switch direction {
            case .left, .up: step = -1
            case .right, .down: step = 1
            default: return
            }
            let current = options.firstIndex { $0.value == selection } ?? (step > 0 ? -1 : options.count)
            let next = min(max(current + step, 0), options.count - 1)
            selection = options[next].value
        }
    }
}

private struct AppSegmentButtonStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.controlSize) private var controlSize
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: controlSize == .mini ? 11 : 12, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? Color.white : AppPalette.text)
            .frame(minHeight: controlSize == .mini ? 20 : (controlSize == .small ? 23 : 26))
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(selected ? AppPalette.accent
                          : AppPalette.text.opacity(isEnabled && (isHovered || configuration.isPressed) ? 0.07 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(AppPalette.accent, lineWidth: isFocused ? 2 : 0)
                    .padding(-2)
            }
            .contentShape(RoundedRectangle(cornerRadius: 5))
            .onHover { isHovered = $0 }
    }
}
