import Foundation
import Testing
@testable import ClaudeTray

// MARK: - Auxiliares

/// Um registro que custa exatamente US$ 3 (1M tokens de entrada no Sonnet 4.6).
func record(_ date: Date, project: String = "/tmp/projeto", model: String = "claude-sonnet-4-6") -> UsageRecord {
    UsageRecord(date: date, model: model, project: project, input: 1_000_000, output: 0,
                cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, fast: false)
}

func tokens(model: String, input: Int = 0, output: Int = 0, cacheRead: Int = 0,
            write5m: Int = 0, write1h: Int = 0, fast: Bool = false) -> UsageRecord {
    UsageRecord(date: Date(), model: model, project: "/tmp", input: input, output: output,
                cacheRead: cacheRead, cacheWrite5m: write5m, cacheWrite1h: write1h, fast: fast)
}

/// 29/12/2026 às 15h no fuso local: o ponto fixo de "agora" dos testes.
let fixedNow = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 15))!

func date(daysAgo: Int, hour: Int) -> Date {
    let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Calendar.current.startOfDay(for: fixedNow))!
    return Calendar.current.date(byAdding: .hour, value: hour, to: day)!
}

let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path

// MARK: - Preços

struct PricingTests {
    @Test func custoPorTipoDeToken() {
        let m = 1_000_000
        #expect(Pricing.cost(tokens(model: "claude-opus-5-5", input: m)) == 4)
        #expect(Pricing.cost(tokens(model: "claude-opus-5-5", output: m)) == 20)
        #expect(abs(Pricing.cost(tokens(model: "claude-opus-5-5", cacheRead: m)) - 0.20) < 1e-9)
        #expect(Pricing.cost(tokens(model: "claude-opus-5-5", write5m: m)) == 5)
        #expect(Pricing.cost(tokens(model: "claude-opus-5-5", write1h: m)) == 8)
    }

    @Test func modoFastCustaODobro() {
        #expect(Pricing.cost(tokens(model: "claude-opus-5-5", input: 1_000_000, fast: true)) == 8)
    }

    @Test func modelosDesconhecidosUsamAFamilia() {
        #expect(Pricing.cost(tokens(model: "claude-opus-5-5-20261201", input: 1_000_000)) == 4)
        #expect(Pricing.cost(tokens(model: "claude-opus-5-5[1m]", input: 1_000_000)) == 4)
        #expect(Pricing.cost(tokens(model: "claude-opus-9", input: 1_000_000)) == 4)
        #expect(Pricing.cost(tokens(model: "<synthetic>", input: 1_000_000)) == 0)
    }

    @Test func haiku55ComPromptLongoMudaDeFaixa() {
        let curto = Pricing.cost(tokens(model: "claude-haiku-5-5", input: 100_000))
        let longo = Pricing.cost(tokens(model: "claude-haiku-5-5", input: 100_001))
        #expect(abs(curto - 0.01) < 1e-9)
        #expect(abs(longo - 100_001 * 0.50 / 1_000_000) < 1e-9)
    }

    @Test(arguments: [
        ("claude-opus-5-5", "Opus 5.5"),
        ("claude-sonnet-4-6[1m]", "Sonnet 4.6"),
        ("claude-haiku-4-5-20251001", "Haiku 4.5"),
        ("claude-fable-5", "Fable 5"),
        ("gpt-x", "gpt-x"),
    ])
    func nomeDeExibicao(model: String, expected: String) {
        #expect(Pricing.displayName(for: model) == expected)
    }
}

// MARK: - Agrupamento de projetos

struct ProjectGroupingTests {
    @Test(arguments: [
        "git@github.com:User/Repo.git",
        "https://github.com/User/Repo",
        "https://github.com/user/repo.git/",
        "ssh://git@github.com/User/Repo.git",
    ])
    func remotesEquivalentes(url: String) {
        #expect(UsageLedger.normalizeRemote(url) == "github.com/user/repo")
    }

    @Test func worktreeSomaNoRepositorio() {
        #expect(UsageLedger.repositoryPath(for: "/r/app/.claude/worktrees/abc") == "/r/app")
        #expect(UsageLedger.repositoryPath(for: "/r/app") == "/r/app")
    }

    @Test func subpastaEntraNoPai() {
        let app = home + "/Projetos/app"
        let merged = UsageLedger.mergingNestedProjects([
            app: (1, 10),
            app + "/backend": (2, 20),
            app + "/frontend/web": (3, 30),
        ])
        #expect(merged.count == 1)
        #expect(merged[app]?.0 == 6)
        #expect(merged[app]?.1 == 60)
    }

    @Test func homeEContainersNaoAbsorvem() {
        let projetos = home + "/Projetos"
        let merged = UsageLedger.mergingNestedProjects([
            home: (1, 1),
            projetos: (1, 1),
            projetos + "/a": (1, 1),
            projetos + "/b": (1, 1),
        ])
        #expect(merged.count == 4)
    }

    @Test func subpastaSemPaiFicaSeparada() {
        let merged = UsageLedger.mergingNestedProjects([
            home + "/Projetos/app/backend": (1, 1),
            home + "/Projetos/app/frontend": (1, 1),
        ])
        #expect(merged.count == 2)
    }
}

// MARK: - Snapshot

struct SnapshotTests {
    func ledger(_ records: [UsageRecord], identity: @escaping @Sendable (String) -> String = { "path:" + $0 }) -> UsageLedger {
        UsageLedger(storeURL: URL(fileURLWithPath: "/dev/null"), records: records, identityResolver: identity)
    }

    @Test func totaisPorPeriodo() async {
        let snap = await ledger([
            record(date(daysAgo: 0, hour: 9)),
            record(date(daysAgo: 0, hour: 14)),
            record(date(daysAgo: 1, hour: 10)),  // ontem, antes das 15h
            record(date(daysAgo: 1, hour: 20)),  // ontem, depois das 15h: fora da comparação
            record(date(daysAgo: 10, hour: 12)),
            record(date(daysAgo: 40, hour: 12)),
        ]).snapshot(now: fixedNow)

        func cost(_ kind: PeriodStat.Kind) -> Double? { snap.periods.first { $0.kind == kind }?.totals.cost }
        #expect(cost(.today) == 6)
        #expect(cost(.week) == 12)
        #expect(cost(.month) == 15)
        #expect(snap.allTime.cost == 18)
        #expect(snap.periods.first { $0.kind == .today }?.previousCost == 3)
        #expect(snap.today.messages == 2)
    }

    @Test func serieDiariaTem14DiasETerminaHoje() async {
        let snap = await ledger([
            record(date(daysAgo: 0, hour: 9)),
            record(date(daysAgo: 13, hour: 9)),
            record(date(daysAgo: 14, hour: 9)),  // fora do gráfico
        ]).snapshot(now: fixedNow)

        #expect(snap.daily.count == 14)
        #expect(snap.daily.last?.cost == 3)
        #expect(snap.daily.first?.cost == 3)
        #expect(snap.daily.reduce(0) { $0 + $1.cost } == 6)
    }

    @Test func projetosAgrupadosPorSubpastaEIdentidade() async {
        let app = home + "/Projetos/app"
        let atalho = home + "/Projetos/atalho"
        let real = home + "/Projetos/real"
        let snap = await ledger([
            record(date(daysAgo: 0, hour: 9), project: app),
            record(date(daysAgo: 0, hour: 9), project: app + "/backend"),
            record(date(daysAgo: 0, hour: 9), project: atalho),
            record(date(daysAgo: 0, hour: 9), project: real),
            record(date(daysAgo: 0, hour: 10), project: real),
        ], identity: { path in
            // "atalho" e "real" são a mesma pasta (symlink/clone).
            path == atalho || path == real ? "same" : "path:" + path
        }).snapshot(now: fixedNow)

        #expect(snap.projects.map(\.name) == ["real", "app"])
        #expect(snap.projects.map(\.cost) == [9, 6])
    }
}
