import Foundation
import Testing
@testable import ClaudeTray

// MARK: - Auxiliares

/// Um registro que custa exatamente US$ 3 (1M tokens de entrada no Sonnet 4.6).
func record(_ date: Date, project: String = "/tmp/projeto", model: String = "claude-sonnet-4-6",
            session: String? = nil) -> UsageRecord {
    UsageRecord(date: date, model: model, project: project, input: 1_000_000, output: 0,
                cacheRead: 0, cacheWrite5m: 0, cacheWrite1h: 0, fast: false, session: session)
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

// MARK: - Bloco de 5 h

struct UsageBlockTests {
    /// Hoje (29/12) às `hour`:`minute`.
    func at(_ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(byAdding: .minute, value: hour * 60 + minute, to: Calendar.current.startOfDay(for: fixedNow))!
    }

    func entry(_ date: Date, cost: Double = 1) -> (date: Date, cost: Double, tokens: Int) { (date, cost, 100) }

    @Test func comecaNaHoraCheiaEDura5h() throws {
        let block = try #require(UsageBlocks.current([entry(at(10, 37)), entry(at(12, 5))], now: at(13)))
        #expect(block.start == at(10))
        #expect(block.end == at(15))
        #expect(block.cost == 2)
        #expect(block.messages == 2)
        #expect(block.remaining(at: at(13)) == 2 * 3600)
    }

    @Test func mensagemDepoisDoFimAbreBlocoNovo() throws {
        // 8:10 abre o bloco 8h–13h; 13:20 já está fora, abre o 13h–18h.
        let block = try #require(UsageBlocks.current([entry(at(8, 10)), entry(at(12, 59)), entry(at(13, 20), cost: 5)], now: at(14)))
        #expect(block.start == at(13))
        #expect(block.cost == 5)
    }

    @Test func blocoEncadeadoNaoUsaAPrimeiraMensagemDoDia() throws {
        // Uso contínuo: 6:30 → bloco 6h–11h; 11:15 → 11h–16h. Às 12h, o atual é 11h–16h.
        let entries = stride(from: 0, through: 330, by: 15).map { entry(at(6, 30 + $0)) }
        let block = try #require(UsageBlocks.current(entries, now: at(12, 1)))
        #expect(block.start == at(11))
    }

    @Test func blocoExpiradoNaoAparece() {
        #expect(UsageBlocks.current([entry(at(8))], now: at(13)) == nil)
        #expect(UsageBlocks.current([], now: at(13)) == nil)
    }

    @Test func ritmoEProjecao() throws {
        // US$ 4 em 1 h desde a primeira mensagem → US$ 4/h; faltam 4 h (bloco 10h–15h) → fim ≈ US$ 20.
        let block = try #require(UsageBlocks.current([entry(at(10), cost: 1), entry(at(10, 50), cost: 3)], now: at(11)))
        #expect(abs(block.burnRate(at: at(11)) - 4) < 1e-9)
        #expect(abs(block.projectedCost(at: at(11)) - 20) < 1e-9)
    }

    @Test func snapshotTrazOBlocoAtual() async {
        let snap = await UsageLedger(storeURL: URL(fileURLWithPath: "/dev/null"),
                                     records: [record(date(daysAgo: 0, hour: 14))],
                                     identityResolver: { $0 }).snapshot(now: fixedNow)
        #expect(snap.block?.start == date(daysAgo: 0, hour: 14))
        #expect(snap.block?.cost == 3)
    }

    @Test(arguments: [(45.0 * 60, "45 min"), (72.0 * 60, "1 h 12 min"), (2.0 * 3600, "2 h"), (30.0, "1 min")])
    func duracao(interval: TimeInterval, expected: String) {
        #expect(Format.duration(interval) == expected)
    }
}

// MARK: - Metas

struct BudgetTests {
    @Test(arguments: [
        (0.0, 20.0, BudgetLevel.ok),
        (15.99, 20.0, .ok),
        (16.0, 20.0, .warning),
        (19.99, 20.0, .warning),
        (20.0, 20.0, .over),
        (50.0, 20.0, .over),
        (999.0, 0.0, .ok),  // sem meta
    ])
    func nivel(spent: Double, goal: Double, expected: BudgetLevel) {
        #expect(Budget.level(spent: spent, goal: goal) == expected)
    }

    func december(_ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 12))!
    }

    @Test func projecaoDoMes() {
        // Dezembro tem 31 dias.
        #expect(Budget.monthProjection(spent: 10, now: december(1)) == 310)
        #expect(Budget.monthProjection(spent: 100, now: december(10)) == 310)
        #expect(Budget.monthProjection(spent: 310, now: december(31)) == 310)
    }

    @Test func chaveDoAvisoMudaPorPeriodoENivel() {
        #expect(Budget.alertKey(.day, level: .warning, now: december(29)) == "day:2026-12-29:warning")
        #expect(Budget.alertKey(.day, level: .over, now: december(29)) == "day:2026-12-29:over")
        #expect(Budget.alertKey(.day, level: .over, now: december(30)) == "day:2026-12-30:over")
        #expect(Budget.alertKey(.month, level: .over, now: december(1)) == Budget.alertKey(.month, level: .over, now: december(31)))
    }

    @Test func mesDoCalendarioNoSnapshot() async {
        // fixedNow = 29/12: conta só de 1/12 em diante (28 dias atrás ainda conta; 29 não).
        let snap = await UsageLedger(storeURL: URL(fileURLWithPath: "/dev/null"), records: [
            record(date(daysAgo: 0, hour: 9)),
            record(date(daysAgo: 28, hour: 9)),
            record(date(daysAgo: 29, hour: 9)),
        ], identityResolver: { $0 }).snapshot(now: fixedNow)
        #expect(snap.monthToDate == 6)
    }
}

// MARK: - Listas por período e detalhe

struct BreakdownDetailTests {
    let app = home + "/Projetos/app"
    let atalho = home + "/Projetos/atalho"
    let real = home + "/Projetos/real"

    func ledger(_ records: [UsageRecord]) -> UsageLedger {
        let atalho = atalho, real = real
        return UsageLedger(storeURL: URL(fileURLWithPath: "/dev/null"), records: records, identityResolver: { path in
            path == atalho || path == real ? "same" : "path:" + path
        })
    }

    @Test func listasPorPeriodo() async {
        let snap = await ledger([
            record(date(daysAgo: 0, hour: 9), project: app),
            record(date(daysAgo: 3, hour: 9), project: real, model: "claude-opus-5-5"),
            record(date(daysAgo: 20, hour: 9), project: real),
        ]).snapshot(now: fixedNow)

        #expect(snap.breakdowns[.today]?.projects.map(\.name) == ["app"])
        #expect(snap.breakdowns[.week]?.projects.map(\.name).sorted() == ["app", "real"])
        #expect(snap.breakdowns[.month]?.projects.first?.name == "real")
        // 1M tokens de entrada: Opus 5.5 custa US$ 4, Sonnet 4.6 US$ 3.
        #expect(snap.breakdowns[.week]?.models.map(\.name) == ["Opus 5.5", "Sonnet 4.6"])
        #expect(snap.breakdowns[.today]?.models.map(\.cost) == [3])
    }

    @Test func detalheDoProjetoAgrupado() async throws {
        let ledger = ledger([
            record(date(daysAgo: 0, hour: 9), project: atalho, session: "s1"),
            record(date(daysAgo: 0, hour: 10), project: real, session: "s1"),
            record(date(daysAgo: 1, hour: 9), project: real, model: "claude-opus-5-5", session: "s2"),
            record(date(daysAgo: 2, hour: 9), project: real),                  // sem sessão
            record(date(daysAgo: 2, hour: 9), project: app, session: "s3"),    // outro projeto
            record(date(daysAgo: 40, hour: 9), project: real, session: "s4"),  // fora do período
        ])
        let snap = await ledger.snapshot(now: fixedNow)
        let item = try #require(snap.breakdowns[.month]?.projects.first { $0.name == "real" })
        #expect(Set(item.paths) == [atalho, real])

        let detail = await ledger.detail(for: item, period: .month, now: fixedNow)
        #expect(detail.totals.cost == 13)
        #expect(detail.untrackedCost == 3)
        #expect(detail.sessions.map(\.id) == ["s1", "s2"])
        #expect(detail.sessions.first?.cost == 6)
        #expect(detail.sessions.first?.messages == 2)
        #expect(detail.sessions.first?.end.timeIntervalSince(detail.sessions.first!.start) == 3600)
        #expect(detail.parts.map(\.name) == ["Sonnet 4.6", "Opus 5.5"])
        #expect(detail.daily.count == 14)
        #expect(detail.daily.last?.cost == 6)

        let week = await ledger.detail(for: item, period: .today, now: fixedNow)
        #expect(week.totals.cost == 6)
    }

    @Test func detalheDoModeloListaProjetos() async throws {
        let ledger = ledger([
            record(date(daysAgo: 0, hour: 9), project: app, model: "claude-opus-5-5"),
            record(date(daysAgo: 0, hour: 9), project: app + "/backend", model: "claude-opus-5-5"),
            record(date(daysAgo: 0, hour: 9), project: real, model: "claude-opus-5-5"),
            record(date(daysAgo: 0, hour: 9), project: real),
        ])
        let snap = await ledger.snapshot(now: fixedNow)
        let opus = try #require(snap.breakdowns[.today]?.models.first { $0.name == "Opus 5.5" })
        let detail = await ledger.detail(for: opus, period: .today, now: fixedNow)
        #expect(detail.totals.cost == 12)
        #expect(detail.parts.map(\.name) == ["app", "real"])
        #expect(detail.parts.map(\.cost) == [8, 4])
    }

    @Test func sessaoAntigaSemIdDecodifica() throws {
        // Registros gravados antes da versão 2 não têm a chave "s".
        let json = #"{"d":0,"m":"claude-opus-5-5","p":"/tmp","i":1,"o":2,"cr":0,"c5":0,"c1":0,"f":false}"#
        let decoded = try JSONDecoder().decode(UsageRecord.self, from: Data(json.utf8))
        #expect(decoded.session == nil)
        #expect(decoded.output == 2)
    }
}

// MARK: - Limpeza automática

struct AutoCleanupTests {
    let now = fixedNow

    @Test func nuncaRodouEstaNaHora() {
        #expect(AutoCleanup.isDue(lastRun: nil, frequency: .weekly, now: now))
    }

    @Test func respeitaOIntervalo() {
        let sixDaysAgo = now.addingTimeInterval(-6 * 86_400)
        let eightDaysAgo = now.addingTimeInterval(-8 * 86_400)
        #expect(!AutoCleanup.isDue(lastRun: sixDaysAgo, frequency: .weekly, now: now))
        #expect(AutoCleanup.isDue(lastRun: eightDaysAgo, frequency: .weekly, now: now))
        #expect(AutoCleanup.isDue(lastRun: now.addingTimeInterval(-86_400), frequency: .daily, now: now))
        #expect(!AutoCleanup.isDue(lastRun: now.addingTimeInterval(-3600), frequency: .daily, now: now))
    }

    @Test func padraoNaoTocaEmSessoesNemCheckpoints() {
        let plan = AutoCleanup.plan(kinds: AutoCleanup.defaultKinds, age: .week)
        #expect(plan.kinds == [.subagents, .toolResults, .caches])
        #expect(!plan.kinds.contains(.sessions))
        #expect(!plan.kinds.contains(.fileHistory))
    }

    @Test func sessoesSoEntramSeMarcadas() {
        #expect(AutoCleanup.plan(kinds: [.sessions], age: .month).kinds == [.sessions])
        #expect(AutoCleanup.plan(kinds: [], age: .month).kinds.isEmpty)
    }

    @Test func idadesCurtasViram7Dias() {
        #expect(AutoCleanup.plan(kinds: [], age: .hour).age == .week)
        #expect(AutoCleanup.plan(kinds: [], age: .day).age == .week)
        #expect(AutoCleanup.plan(kinds: [], age: .month).age == .month)
    }
}

// MARK: - Projetos "Untitled" do Xcode

struct UntitledProjectTests {
    let untitled = home + "/Library/Developer/Xcode/UntitledProjects/Untitled Project 2"
    let real = home + "/Projetos/meu-app"

    @Test func raizDoUntitled() {
        #expect(UsageLedger.untitledProjectRoot(of: untitled + "/MyApp/Assets") == untitled)
        #expect(UsageLedger.untitledProjectRoot(of: untitled) == untitled)
        #expect(UsageLedger.untitledProjectRoot(of: real) == nil)
    }

    @Test func sessaoQueMudouDePastaLigaOsDois() {
        let aliases = UsageLedger.untitledAliases(sessionDirectories: [
            "s1": [untitled, untitled + "/MyApp", real],
            "s2": [home + "/Library/Developer/Xcode/UntitledProjects/Untitled Project"],  // nunca saiu do Untitled
        ])
        #expect(aliases == [untitled: real])
    }

    @Test func untitledEntraNoProjetoReal() async {
        let ledger = UsageLedger(storeURL: URL(fileURLWithPath: "/dev/null"), records: [
            record(date(daysAgo: 0, hour: 9), project: untitled, session: "s1"),
            record(date(daysAgo: 0, hour: 10), project: untitled + "/MyApp", session: "s1"),
            record(date(daysAgo: 0, hour: 11), project: real, session: "s1"),
            record(date(daysAgo: 0, hour: 12), project: real, session: "s2"),
            record(date(daysAgo: 0, hour: 12), project: untitled + "/MyApp"),  // sem sessão: segue a pasta
        ], identityResolver: { "path:" + $0 })
        let snap = await ledger.snapshot(now: fixedNow)
        #expect(snap.breakdowns[.today]?.projects.map(\.name) == ["meu-app"])
        #expect(snap.breakdowns[.today]?.projects.first?.cost == 15)
    }

    @Test func limpezaNuncaUsaAPastaDoXcode() {
        let xcode = UsageLedger.xcodeAssistantRoot.standardizedFileURL.path
        #expect(!UsageLedger.projectRoots.contains { $0.standardizedFileURL.path == xcode })
    }
}

// MARK: - Armazenamento do ledger

struct LedgerStorageTests {
    @Test func migraJSONAntigoParaPlistBinario() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let json = dir.appendingPathComponent("ledger.json")
        let plist = dir.appendingPathComponent("ledger.plist")

        // Formato das versões antigas: datas em segundos desde 2001, chaves curtas.
        let when = date(daysAgo: 0, hour: 9).timeIntervalSinceReferenceDate
        let legacy = """
        {"version":2,"cursors":{},"records":{
          "a":{"d":\(when),"m":"claude-sonnet-4-6","p":"/tmp/x","i":1000000,"o":0,"cr":0,"c5":0,"c1":0,"f":false,"s":"s1"},
          "b":{"d":\(when),"m":"claude-sonnet-4-6","p":"/tmp/x","i":1000000,"o":0,"cr":0,"c5":0,"c1":0,"f":false}
        }}
        """
        try Data(legacy.utf8).write(to: json)

        let first = UsageLedger(storeURL: plist, legacyJSONURL: json, identityResolver: { $0 })
        #expect(await first.snapshot(now: fixedNow).today.cost == 6)
        await first.flush()
        #expect(FileManager.default.fileExists(atPath: plist.path))
        #expect(!FileManager.default.fileExists(atPath: json.path))

        // Recarrega só do plist binário.
        let header = try Data(contentsOf: plist).prefix(6)
        #expect(header == Data("bplist".utf8))
        let second = UsageLedger(storeURL: plist, legacyJSONURL: json, identityResolver: { $0 })
        let snap = await second.snapshot(now: fixedNow)
        #expect(snap.today.cost == 6)
        #expect(snap.today.messages == 2)
    }
}
