import Foundation

/// Situação do gasto em relação a uma meta.
nonisolated enum BudgetLevel: Int, Comparable, Sendable {
    case ok, warning, over

    /// A partir de 80% da meta já é aviso.
    static let warningFraction = 0.8

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

nonisolated enum BudgetPeriod: String, Sendable {
    case day, month

    var title: String {
        switch self {
        case .day: "Hoje"
        case .month: "Este mês"
        }
    }
}

nonisolated enum Budget {
    /// Meta 0 (ou negativa) significa "sem meta".
    static func level(spent: Double, goal: Double) -> BudgetLevel {
        guard goal > 0 else { return .ok }
        if spent >= goal { return .over }
        if spent >= goal * BudgetLevel.warningFraction { return .warning }
        return .ok
    }

    /// Gasto previsto para o mês inteiro, supondo o mesmo ritmo diário até agora.
    static func monthProjection(spent: Double, now: Date, calendar: Calendar = .current) -> Double {
        let day = calendar.component(.day, from: now)
        let daysInMonth = calendar.range(of: .day, in: .month, for: now)?.count ?? 30
        return spent / Double(max(day, 1)) * Double(daysInMonth)
    }

    /// Chave única de um aviso (ex.: "day:2026-12-29:warning"), para notificar só uma vez
    /// por período e por nível.
    static func alertKey(_ period: BudgetPeriod, level: BudgetLevel, now: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        let date = period == .day
            ? String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            : String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
        return "\(period.rawValue):\(date):\(level == .over ? "over" : "warning")"
    }
}
