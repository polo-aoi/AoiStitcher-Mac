import SwiftUI

@main
struct AoiStitcherApp: App {
    @NSApplicationDelegateAdaptor(ProjectLibraryLifecycle.self) private var projectLifecycle
    @Environment(\.openWindow) private var openWindow
    @StateObject private var startup = LibraryStartup()
    private let projectRoot = AppPreferences.projectRootURL()

    var body: some Scene {
        Window("AoiStitcher", id: "main") {
            LibraryLaunchView(startup: startup) {
                ContentView(projectRoot: projectRoot)
                    .modifier(AssetConnectionNotice())
                    .task { await LibraryStorage.shared.enforceLimit() }
            }
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .defaultSize(width: 1280, height: 900)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 AoiStitcher") { openWindow(id: "about") }
            }
        }
        Settings {
            LibraryLaunchView(startup: startup) { AppSettingsView(activeProjectRoot: projectRoot) }
                .buttonStyle(.appSecondary)
                .textFieldStyle(.appRoundedBorder)
                .tint(AppPalette.accent)
        }
        Window("关于 AoiStitcher", id: "about") {
            AboutView().buttonStyle(.appSecondary).tint(AppPalette.accent)
        }
            .windowResizability(.contentSize)
    }
}
