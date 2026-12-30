import SwiftUI

/// Keep SwiftUI's native tracking, keyboard, accessibility and edit lifecycle.
/// Only replace the visual layer so the same track and thumb appear on each OS.
struct AppSlider<Value: BinaryFloatingPoint>: View where Value.Stride: BinaryFloatingPoint {
    @Binding var value: Value
    let bounds: ClosedRange<Value>
    let step: Value.Stride?
    let onEditingChanged: (Bool) -> Void
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focused: Bool
    @State private var editing = false

    init(value: Binding<Value>, in bounds: ClosedRange<Value>, step: Value.Stride? = nil,
         onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self._value = value
        self.bounds = bounds
        self.step = step
        self.onEditingChanged = onEditingChanged
    }

    private func changed(_ active: Bool) {
        editing = active
        onEditingChanged(active)
    }

    @ViewBuilder private var control: some View {
        if let step {
            Slider(value: $value, in: bounds, step: step, onEditingChanged: changed)
        } else {
            Slider(value: $value, in: bounds, onEditingChanged: changed)
        }
    }

    private var progress: CGFloat {
        guard bounds.upperBound > bounds.lowerBound, value.isFinite else { return 0 }
        return min(1, max(0, CGFloat((value - bounds.lowerBound) / (bounds.upperBound - bounds.lowerBound))))
    }

    var body: some View {
        let compact = controlSize == .small || controlSize == .mini
        let diameter: CGFloat = compact ? 12 : 14
        control
            .focused($focused)
            .frame(height: compact ? 18 : 20)
            .mask(Color.clear)
            .overlay {
                GeometryReader { proxy in
                    let travel = max(0, proxy.size.width - diameter)
                    let offset = travel * progress
                    ZStack(alignment: .leading) {
                        Capsule().fill(AppPalette.border).frame(height: 4)
                        Capsule().fill(AppPalette.accent).frame(width: offset + diameter / 2, height: 4)
                        Circle()
                            .fill(.white)
                            .overlay {
                                Circle().strokeBorder(focused || editing ? AppPalette.accent : AppPalette.secondaryText,
                                                      lineWidth: focused || editing || contrast == .increased ? 2 : 1)
                            }
                            .frame(width: diameter, height: diameter)
                            .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                            .offset(x: offset)
                    }
                    .frame(maxHeight: .infinity)
                }
                .opacity(isEnabled ? 1 : 0.45)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

/// Compact switch for rows that already display their label. A real button
/// handles pointer and keyboard activation, with Toggle semantics for VoiceOver.
struct AppSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focused: Bool
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let compact = controlSize == .small || controlSize == .mini
        let width: CGFloat = compact ? 28 : 34
        let height: CGFloat = compact ? 16 : 20
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? AppPalette.accent : AppPalette.secondaryText.opacity(0.55))
                .overlay {
                    if contrast == .increased || (hovered && isEnabled) {
                        Capsule().strokeBorder(AppPalette.text.opacity(contrast == .increased ? 1 : 0.45))
                    }
                }
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white)
                        .overlay {
                            if differentiate && configuration.isOn {
                                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(AppPalette.accent)
                            }
                        }
                        .frame(width: height - 4, height: height - 4)
                        .shadow(color: .black.opacity(0.14), radius: 1, y: 1)
                        .padding(2)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isOn)
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .onKeyPress(.space, phases: .down) { key in
            guard isEnabled, key.modifiers.isEmpty else { return .ignored }
            configuration.isOn.toggle()
            return .handled
        }
        .onHover { hovered = $0 }
        .overlay {
            if focused {
                Capsule().strokeBorder(AppPalette.accent, lineWidth: 2)
                    .padding(-3).allowsHitTesting(false)
            }
        }
        .accessibilityRepresentation {
            Toggle(configuration).toggleStyle(.switch)
        }
    }
}

extension ToggleStyle where Self == AppSwitchStyle {
    static var appSwitch: AppSwitchStyle { .init() }
}
