import AppKit
import Combine
import SwiftUI

/// Send events only to a transparent test window. Rendering a control is not
/// sufficient to check that a custom visual layer still passes through clicks.
@MainActor enum AppValueControlsRegressionTests {
    private final class Values: ObservableObject {
        @Published var number = 5.0
        @Published var continuous = 0.5
        @Published var flag = false
        var editing: [Bool] = []
    }

    private struct Controls: View {
        @ObservedObject var values: Values

        var body: some View {
            VStack(spacing: 0) {
                AppSlider(value: $values.number, in: 0...10, step: 1) { values.editing.append($0) }
                    .frame(width: 200, height: 40)
                AppSlider(value: $values.continuous, in: 0...1)
                    .controlSize(.small).frame(width: 200, height: 40)
                Toggle("通用", isOn: $values.flag).toggleStyle(.appSwitch).frame(height: 40)
                Toggle("留白", isOn: $values.flag).toggleStyle(.appSwitch)
                    .controlSize(.small).frame(height: 40)
                AppSlider(value: $values.number, in: 0...10).disabled(true).frame(width: 200, height: 40)
                Toggle("禁用", isOn: $values.flag).toggleStyle(.appSwitch).disabled(true).frame(height: 40)
            }
            .frame(width: 240, height: 240)
        }
    }

    static func run() async throws -> Int {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else {
                throw NSError(domain: "AppValueControlsRegressionTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
            checks += 1
        }
        _ = NSApplication.shared
        let values = Values()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: Controls(values: values))
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(120))

        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) async throws {
            let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(35))
        }
        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            try await send(.leftMouseDown, x, y)
            try await send(.leftMouseUp, x, y)
        }

        try await send(.leftMouseDown, 120, 220)
        try await send(.leftMouseDragged, 158, 220)
        try check(values.number == 7 && values.editing == [true], "Dragging follows the slider step")
        try await send(.leftMouseDragged, 225, 220)
        try await send(.leftMouseUp, 225, 220)
        try check(values.number == 10, "A drag beyond the track respects the upper bound")
        try check(values.editing == [true, false], "A continuous edit starts and ends once for undo")
        try await click(73, 180)
        try check((0.2...0.3).contains(values.continuous), "A compact continuous slider accepts fractional input")
        try await click(120, 140)
        try check(values.flag, "A settings switch turns on")
        try await click(120, 100)
        try check(!values.flag, "A compact editor switch turns off")
        try await click(60, 60)
        try await click(120, 20)
        try check(!values.flag && values.number == 10, "Disabled switches and sliders ignore input")
        return checks
    }
}
