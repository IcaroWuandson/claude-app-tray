import Foundation
import Synchronization

/// Preço por milhão de tokens (USD) de cada modelo, na tabela da API da Anthropic.
/// Cache write 5m = 1,25× input, cache write 1h = 2× input. Cache read tem valor próprio por modelo.
nonisolated struct ModelPrice: Sendable {
    let input: Double
    let output: Double
    let cacheRead: Double

    var cacheWrite5m: Double { input * 1.25 }
    var cacheWrite1h: Double { input * 2 }
}

nonisolated enum Pricing {
    /// Tabela de preços (API, dezembro/2026). Valores em US$ por 1M tokens.
    static let table: [String: ModelPrice] = [
        "claude-fable-5-2": ModelPrice(input: 8, output: 40, cacheRead: 0.20),
        "claude-mythos-5-2": ModelPrice(input: 8, output: 40, cacheRead: 0.20),
        "claude-fable-5-1": ModelPrice(input: 10, output: 50, cacheRead: 1.0),
        "claude-mythos-5-1": ModelPrice(input: 10, output: 50, cacheRead: 1.0),
        "claude-fable-5": ModelPrice(input: 10, output: 50, cacheRead: 1.0),
        "claude-opus-5-5": ModelPrice(input: 4, output: 20, cacheRead: 0.20),
        "claude-opus-5": ModelPrice(input: 5, output: 25, cacheRead: 0.50),
        "claude-opus-4-8": ModelPrice(input: 5, output: 25, cacheRead: 0.50),
        "claude-opus-4-7": ModelPrice(input: 5, output: 25, cacheRead: 0.50),
        "claude-opus-4-6": ModelPrice(input: 5, output: 25, cacheRead: 0.50),
        "claude-sonnet-5-5": ModelPrice(input: 2, output: 10, cacheRead: 0.10),
        "claude-sonnet-5": ModelPrice(input: 2, output: 10, cacheRead: 0.20),
        "claude-sonnet-4-6": ModelPrice(input: 3, output: 15, cacheRead: 0.30),
        "claude-haiku-5-5": ModelPrice(input: 0.10, output: 0.50, cacheRead: 0.01),
        "claude-haiku-4-5": ModelPrice(input: 1, output: 5, cacheRead: 0.10),
    ]

    /// Encontra o preço de um modelo. IDs desconhecidos (versões novas, sufixos de data)
    /// caem no modelo mais recente da mesma família.
    /// O snapshot consulta o preço e o nome de cada um dos ~37 mil registros a cada 30 s, mas
    /// só existem uns 20 modelos. Guardar o resultado evita milhões de strings temporárias.
    private static let cache = Mutex<(prices: [String: ModelPrice?], names: [String: String])>(([:], [:]))

    static func price(for model: String) -> ModelPrice? {
        if let cached = cache.withLock({ $0.prices[model] }) { return cached }
        let price = lookUpPrice(for: model)
        cache.withLock { $0.prices[model] = .some(price) }
        return price
    }

    private static func lookUpPrice(for model: String) -> ModelPrice? {
        let id = model.lowercased()
        if let exact = table[id] { return exact }
        // Remove sufixos como "[1m]" ou "-20260401" (mas não versões como "-6").
        var base = id
        if let bracket = base.firstIndex(of: "[") { base = String(base[..<bracket]) }
        base = base.replacing(/-\d{8}$/, with: "")
        if let exact = table[base] { return exact }
        if id.contains("fable") || id.contains("mythos") { return table["claude-fable-5-2"] }
        if id.contains("opus") { return table["claude-opus-5-5"] }
        if id.contains("sonnet") { return table["claude-sonnet-5-5"] }
        if id.contains("haiku") { return table["claude-haiku-5-5"] }
        return nil // "<synthetic>" e afins não custam nada
    }

    static func cost(_ r: UsageRecord) -> Double {
        guard var p = price(for: r.model) else { return 0 }
        // Haiku 5.5 cobra mais acima de 100K tokens de prompt.
        if r.model.hasPrefix("claude-haiku-5-5"), r.input + r.cacheRead + r.cacheWrite5m + r.cacheWrite1h > 100_000 {
            p = ModelPrice(input: 0.50, output: 2.50, cacheRead: 0.05)
        }
        let m = 1_000_000.0
        var total = Double(r.input) * p.input / m
            + Double(r.output) * p.output / m
            + Double(r.cacheRead) * p.cacheRead / m
            + Double(r.cacheWrite5m) * p.cacheWrite5m / m
            + Double(r.cacheWrite1h) * p.cacheWrite1h / m
        if r.fast { total *= 2 } // fast mode custa 2× o padrão
        return total
    }

    static func displayName(for model: String) -> String {
        if let cached = cache.withLock({ $0.names[model] }) { return cached }
        let name = makeDisplayName(for: model)
        cache.withLock { $0.names[model] = name }
        return name
    }

    private static func makeDisplayName(for model: String) -> String {
        var id = model.lowercased()
        if let bracket = id.firstIndex(of: "[") { id = String(id[..<bracket]) }
        guard id.hasPrefix("claude-") else { return model }
        // "claude-opus-5-5" -> "Opus 5.5"
        let parts = id.dropFirst("claude-".count).split(separator: "-")
        guard let family = parts.first else { return model }
        let version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) && $0.count <= 2 }.joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " \(version)")
    }
}
