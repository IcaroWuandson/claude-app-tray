#if DEBUG
import SwiftUI

/// Dados fictícios para os previews e as imagens do README: projetos e sessões inventados,
/// gerados de forma determinística para as imagens saírem iguais a cada renderização.
enum PreviewData {
    static let projects = [
        ("/Users/demo/Projetos/api-gateway", 1.0),
        ("/Users/demo/Projetos/web-dashboard", 0.75),
        ("/Users/demo/Projetos/mobile-app", 0.5),
        ("/Users/demo/Projetos/infra", 0.3),
        ("/Users/demo/Projetos/docs-site", 0.15),
    ]

    static func records(now: Date = .now) -> [UsageRecord] {
        var generator = SeededGenerator(seed: 42)
        var records: [UsageRecord] = []
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)

        for daysAgo in 0..<30 {
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: today) else { continue }
            // Fins de semana mais calmos; alguns dias de pico.
            let weekday = calendar.component(.weekday, from: day)
            let intensity = (weekday == 1 || weekday == 7 ? 0.3 : 1.0) * (daysAgo % 6 == 2 ? 1.8 : 1.0)
            for (index, project) in projects.enumerated() {
                let sessions = Int((Double.random(in: 0...3, using: &generator) * project.1 * intensity).rounded())
                for session in 0..<sessions {
                    let startHour = Double.random(in: 9...19, using: &generator)
                    let id = "demo-\(daysAgo)-\(index)-\(session)"
                    let messages = Int.random(in: 15...70, using: &generator)
                    for message in 0..<messages {
                        let date = day.addingTimeInterval((startHour + Double(message) * 0.04) * 3600)
                        guard date <= now else { continue }
                        let roll = Double.random(in: 0...1, using: &generator)
                        let model = roll < 0.7 ? "claude-opus-5-5" : roll < 0.95 ? "claude-sonnet-5-5" : "claude-haiku-5-5"
                        records.append(UsageRecord(
                            date: date, model: model, project: project.0,
                            input: Int.random(in: 200...4_000, using: &generator),
                            output: Int.random(in: 300...6_000, using: &generator),
                            cacheRead: Int.random(in: 40_000...160_000, using: &generator),
                            cacheWrite5m: Int.random(in: 0...12_000, using: &generator),
                            cacheWrite1h: 0, fast: false, session: id
                        ))
                    }
                }
            }
        }
        // Uma sessão em andamento, para o card do bloco de 5 h.
        for minute in stride(from: 70, through: 0, by: -2) {
            records.append(UsageRecord(
                date: now.addingTimeInterval(-Double(minute) * 60), model: "claude-opus-5-5",
                project: projects[0].0, input: 1_500, output: 3_000, cacheRead: 120_000,
                cacheWrite5m: 8_000, cacheWrite1h: 0, fast: false, session: "demo-live"
            ))
        }
        return records
    }

    static let categories: [CleanupKind: CleanupCategory] = [
        .subagents: CleanupCategory(kind: .subagents, bytes: 2_450_000_000, files: []),
        .toolResults: CleanupCategory(kind: .toolResults, bytes: 310_000_000, files: []),
        .sessions: CleanupCategory(kind: .sessions, bytes: 890_000_000, files: []),
        .fileHistory: CleanupCategory(kind: .fileHistory, bytes: 120_000_000, files: []),
        .caches: CleanupCategory(kind: .caches, bytes: 64_000_000, files: []),
    ]

    static func store() -> NotchStore {
        NotchStore(previewRecords: records(), dailyGoal: 40, monthlyGoal: 900,
                   categories: categories, claudeFolderBytes: 4_300_000_000)
    }
}

/// Gerador pseudoaleatório com semente fixa (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Carrega o snapshot fictício antes de mostrar a tela.
private struct DemoTray: View {
    let tab: TrayTab
    @State private var store = PreviewData.store()

    var body: some View {
        TrayView(store: store, tab: tab)
            .task { await store.loadPreviewSnapshot() }
    }
}

private struct DemoDetail: View {
    @State private var store = PreviewData.store()
    @State private var item: Breakdown?

    var body: some View {
        Group {
            if let item {
                BreakdownDetailView(store: store, item: item, period: .month) {}
            } else {
                ProgressView()
            }
        }
        .frame(width: 440, height: 600)
        .environment(\.locale, Format.locale)
        .task {
            await store.loadPreviewSnapshot()
            item = store.snapshot.projects.first
        }
    }
}

#Preview("README · Uso") { DemoTray(tab: .usage) }
#Preview("README · Detalhe") { DemoDetail() }
#Preview("README · Limpeza") { DemoTray(tab: .cleanup) }
#endif
