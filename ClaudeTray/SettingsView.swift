import SwiftUI

/// Janela de Ajustes (⌘,).
struct SettingsView: View {
    let store: NotchStore

    var body: some View {
        TabView {
            Tab("Metas", systemImage: "target") {
                GoalsSettings(store: store)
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
