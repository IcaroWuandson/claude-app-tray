import AppKit
import SwiftUI

/// Ícone na barra de menus com um popover nativo (seta, material translúcido e
/// fechamento ao clicar fora, tudo pelo sistema).
final class TrayController: NSObject {
    private let store: NotchStore
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()

    init(store: NotchStore) {
        self.store = store
        super.init()

        popover.behavior = .transient
        popover.animates = true
        let host = NSHostingController(rootView: TrayView(store: store))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host

        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "Claude Tray")
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        statusItem.autosaveName = "ClaudeTrayStatusItem"
        observeTitle()
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            // App de barra de menus: precisa ativar para o popover receber teclado e foco.
            NSApp.activate()
            popover.contentViewController?.view.window?.makeKey()
            store.didExpand()
        }
    }

    /// Mantém o custo de hoje ao lado do ícone, reagindo ao `@Observable`.
    private func observeTitle() {
        let title = withObservationTracking {
            store.hasLoadedUsage ? " " + Format.cost(store.snapshot.today.cost) : ""
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeTitle() }
        }
        statusItem.button?.title = title
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        statusItem.button?.toolTip = "Claude: \(title.trimmingCharacters(in: .whitespaces)) hoje"
    }
}
