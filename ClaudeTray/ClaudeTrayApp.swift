import AppKit
import SwiftUI
import UserNotifications

@main struct ClaudeTrayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // O app vive na barra de menus; a única janela é a de Ajustes.
        Settings { SettingsView(store: appDelegate.store) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let store = NotchStore()
    private var tray: TrayController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Como host dos testes ou dos previews do Xcode, não cria o ícone nem lê os logs de verdade
        // (senão aparece um segundo ✦ na barra de menus).
        let environment = ProcessInfo.processInfo.environment
        guard environment["XCTestConfigurationFilePath"] == nil,
              environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return }
        UNUserNotificationCenter.current().delegate = self
        tray = TrayController(store: store)
        store.start()
    }

    /// Mostra o aviso de meta mesmo com o popover aberto (app ativo).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
