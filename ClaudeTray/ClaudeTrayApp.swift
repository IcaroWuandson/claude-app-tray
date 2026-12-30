import AppKit
import SwiftUI

@main struct ClaudeTrayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // O app vive só na barra de menus; não há janela principal.
        Settings { EmptyView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = NotchStore()
    private var tray: TrayController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Como host dos testes, não cria o ícone nem lê os logs de verdade.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        tray = TrayController(store: store)
        store.start()
    }
}
