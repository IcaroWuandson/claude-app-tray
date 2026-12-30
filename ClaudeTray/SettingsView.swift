import SwiftUI

/// Janela de Ajustes (⌘,).
struct SettingsView: View {
    let store: NotchStore

    var body: some View {
        TabView {
            Tab("Metas", systemImage: "target") {
                GoalsSettings(store: store)
            }
            Tab("Limpeza automática", systemImage: "sparkles") {
                AutoCleanupSettings(store: store)
            }
        }
        .frame(width: 420)
        .environment(\.locale, Format.locale)
    }
}

struct GoalsSettings: View {
    @Bindable var store: NotchStore

    var body: some View {
        Form {
            Section {
                TextField("Meta diária", value: $store.dailyGoal, format: .currency(code: "USD").locale(Format.locale))
                TextField("Meta do mês", value: $store.monthlyGoal, format: .currency(code: "USD").locale(Format.locale))
            } footer: {
                Text("Valores a preço de API. Deixe em US$ 0,00 para desligar. O valor na barra de menus fica laranja a partir de 80% da meta diária e vermelho ao passar dela, e o macOS avisa uma vez em cada limite.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .multilineTextAlignment(.trailing)
    }
}

struct AutoCleanupSettings: View {
    @Bindable var store: NotchStore

    var body: some View {
        Form {
            Section {
                Toggle("Limpar automaticamente", isOn: $store.autoCleanEnabled)
                Picker("Frequência", selection: $store.autoCleanFrequency) {
                    ForEach(AutoCleanupFrequency.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!store.autoCleanEnabled)
                Picker("Arquivos com mais de", selection: $store.autoCleanAge) {
                    ForEach(AutoCleanup.allowedAges) { Text($0.longTitle).tag($0) }
                }
                .disabled(!store.autoCleanEnabled)
            } footer: {
                Text(store.autoCleanStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                ForEach(CleanupKind.allCases) { kind in
                    Toggle(isOn: Binding(
                        get: { store.autoCleanKinds.contains(kind) },
                        set: { isOn in
                            if isOn { store.autoCleanKinds.insert(kind) } else { store.autoCleanKinds.remove(kind) }
                        }
                    )) {
                        Text(kind.title)
                        Text(kind.detail)
                    }
                }
            } header: {
                Text("O que limpar")
            } footer: {
                Text("Worktrees nunca são removidos automaticamente. A primeira limpeza roda até 30 s depois de ligar; o macOS avisa quanto foi liberado.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!store.autoCleanEnabled)
        }
        .formStyle(.grouped)
    }
}

// Sem preview com o store real: o host de previews usa o mesmo bundle ID do app,
// então mexer nos ajustes ali alteraria os UserDefaults de verdade.
