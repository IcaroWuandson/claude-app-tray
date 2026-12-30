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

    /// Mantém o custo de hoje ao lado do ícone, reagindo ao `@Observable`. Com meta diária,
    /// o valor fica laranja a partir de 80% e vermelho ao passar dela.
    private func observeTitle() {
        let (cost, goal, level) = withObservationTracking {
            (store.hasLoadedUsage ? store.snapshot.today.cost : nil, store.dailyGoal, store.dailyLevel)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeTitle() }
        }
        guard let button = statusItem.button else { return }
        let title = cost.map { " " + Format.cost($0) } ?? ""
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
        ]
        switch level {
        case .ok: break
        case .warning: attributes[.foregroundColor] = NSColor.systemOrange
        case .over: attributes[.foregroundColor] = NSColor.systemRed
        }
        button.attributedTitle = NSAttributedString(string: title, attributes: attributes)
        let spent = title.trimmingCharacters(in: .whitespaces)
        button.toolTip = goal > 0
            ? "Claude: \(spent) de \(Format.cost(goal)) hoje"
            : "Claude: \(spent) hoje"
    }
}
