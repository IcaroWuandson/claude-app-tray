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
        // Como host dos testes ou dos previews do Xcode, não cria o ícone nem lê os logs de verdade
        // (senão aparece um segundo ✦ na barra de menus).
        let environment = ProcessInfo.processInfo.environment
        guard environment["XCTestConfigurationFilePath"] == nil,
              environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return }
        tray = TrayController(store: store)
        store.start()
    }
}
