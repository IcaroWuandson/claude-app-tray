import Foundation

/// Um bloco de uso de 5 h, como o plano Pro/Max conta: começa na hora cheia da primeira
/// mensagem e dura 5 h; a primeira mensagem depois do fim abre um bloco novo.
nonisolated struct UsageBlock: Sendable, Equatable {
    static let duration: TimeInterval = 5 * 3600

    let start: Date
    var end: Date { start.addingTimeInterval(Self.duration) }
    var cost: Double = 0
    var tokens: Int = 0
    var messages: Int = 0
    var firstActivity: Date
    var lastActivity: Date

    /// Fração do bloco já decorrida (0…1).
    func progress(at now: Date) -> Double {
        min(max(now.timeIntervalSince(start) / Self.duration, 0), 1)
    }

    func remaining(at now: Date) -> TimeInterval {
        max(end.timeIntervalSince(now), 0)
    }

    /// Custo por hora desde a primeira mensagem do bloco. Usa no mínimo 10 min de base,
    /// para uma única resposta cara não virar um ritmo absurdo.
    func burnRate(at now: Date) -> Double {
        let elapsed = max(min(now, end).timeIntervalSince(firstActivity), 600)
        return cost / (elapsed / 3600)
    }

    /// Quanto o bloco deve custar no fim, mantido o ritmo atual.
    func projectedCost(at now: Date) -> Double {
        cost + burnRate(at: now) * remaining(at: now) / 3600
    }
}

nonisolated enum UsageBlocks {
    /// Bloco ativo em `now`, ou nil se a última mensagem já está fora de qualquer bloco.
    /// `entries` não precisa estar ordenado. Para achar o início certo, passe o histórico
    /// desde antes do bloco atual (o ledger usa as últimas 48 h).
    static func current(_ entries: [(date: Date, cost: Double, tokens: Int)], now: Date,
                        calendar: Calendar = .current) -> UsageBlock? {
        var block: UsageBlock?
        for entry in entries.sorted(by: { $0.date < $1.date }) where entry.date <= now {
            // Continua o bloco aberto ou, se ele já acabou, abre outro na hora cheia.
            var current = block.flatMap { entry.date < $0.end ? $0 : nil } ?? UsageBlock(
                start: calendar.dateInterval(of: .hour, for: entry.date)?.start ?? entry.date,
                firstActivity: entry.date,
                lastActivity: entry.date
            )
            current.cost += entry.cost
            current.tokens += entry.tokens
            current.messages += 1
            current.lastActivity = entry.date
            block = current
        }
        guard let block, now < block.end else { return nil }
        return block
    }
}
