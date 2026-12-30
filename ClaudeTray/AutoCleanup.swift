import Foundation

nonisolated enum AutoCleanupFrequency: String, CaseIterable, Identifiable, Sendable {
    case daily, weekly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .daily: "Diária"
        case .weekly: "Semanal"
        }
    }

    var interval: TimeInterval {
        switch self {
        case .daily: 86_400
        case .weekly: 7 * 86_400
        }
    }
}

/// Regras da limpeza automática. Mais conservadora que a manual: só arquivos com mais de
/// 7 ou 30 dias, e worktrees nunca entram.
nonisolated enum AutoCleanup {
    static let allowedAges: [AgeFilter] = [.week, .month]
    static let defaultAge: AgeFilter = .week
    /// Histórico de sessões (some do /resume) e checkpoints (/rewind) ficam de fora por padrão.
    static let defaultKinds: Set<CleanupKind> = [.subagents, .toolResults, .caches]

    /// Se já passou o intervalo desde a última execução. Nunca rodou = está na hora.
    static func isDue(lastRun: Date?, frequency: AutoCleanupFrequency, now: Date) -> Bool {
        guard let lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= frequency.interval
    }

    /// Categorias a limpar, na ordem da interface. Idades fora das permitidas viram 7 dias.
    static func plan(kinds: Set<CleanupKind>, age: AgeFilter) -> (kinds: [CleanupKind], age: AgeFilter) {
        (CleanupKind.allCases.filter(kinds.contains), allowedAges.contains(age) ? age : defaultAge)
    }
}
