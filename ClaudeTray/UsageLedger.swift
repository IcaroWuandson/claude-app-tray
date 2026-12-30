import Foundation

/// Uma resposta do modelo, com os tokens cobrados.
nonisolated struct UsageRecord: Codable, Sendable {
    var date: Date
    var model: String
    var project: String
    var input: Int
    var output: Int
    var cacheRead: Int
    var cacheWrite5m: Int
    var cacheWrite1h: Int
    var fast: Bool
    /// ID da sessão do Claude Code. Nil em registros de logs apagados antes da versão 2 do ledger.
    var session: String? = nil

    var totalTokens: Int { input + output + cacheRead + cacheWrite5m + cacheWrite1h }

    // Chaves curtas: o ledger pode ter centenas de milhares de registros.
    enum CodingKeys: String, CodingKey {
        case date = "d", model = "m", project = "p", input = "i", output = "o"
        case cacheRead = "cr", cacheWrite5m = "c5", cacheWrite1h = "c1", fast = "f", session = "s"
    }
}

nonisolated struct UsageTotals: Sendable {
    var cost: Double = 0
    var tokens: Int = 0
    var outputTokens: Int = 0
    var messages: Int = 0

    mutating func add(_ r: UsageRecord, cost c: Double) {
        cost += c
        tokens += r.totalTokens
        outputTokens += r.output
        messages += 1
    }
}

/// Uma linha das listas de modelos ou projetos.
nonisolated struct Breakdown: Sendable, Identifiable, Hashable {
    enum Kind: String, Sendable, Hashable { case model, project }

    var id: String { kind.rawValue + ":" + key }
    let kind: Kind
    /// Nome de exibição do modelo ou identidade do grupo de projeto.
    let key: String
    let name: String
    let cost: Double
    let tokens: Int
    /// Pastas somadas na linha (só projetos), para o tooltip.
    var paths: [String] = []
}

nonisolated struct BreakdownSet: Sendable {
    var models: [Breakdown] = []
    var projects: [Breakdown] = []
}

/// Uma sessão do Claude Code dentro do detalhe de um projeto ou modelo.
nonisolated struct SessionSummary: Sendable, Identifiable {
    let id: String
    let start: Date
    let end: Date
    let cost: Double
    let messages: Int
    /// Pasta onde a sessão rodou (a mais usada nela).
    let project: String
}

/// Detalhe de um projeto ou modelo num período.
nonisolated struct BreakdownDetail: Sendable {
    var totals = UsageTotals()
    /// Custo por dia nos últimos 14 dias (independe do período escolhido).
    var daily: [DayCost] = []
    /// Modelos usados no projeto, ou projetos que usaram o modelo.
    var parts: [Breakdown] = []
    /// Sessões mais caras do período.
    var sessions: [SessionSummary] = []
    /// Custo de registros sem sessão conhecida (logs apagados antes do app guardar a sessão).
    var untrackedCost: Double = 0
}

nonisolated struct DayCost: Sendable, Identifiable {
    var id: Date { day }
    let day: Date
    let cost: Double
    let tokens: Int
}

/// Uma métrica da faixa do topo: o período, o anterior equivalente e a série do minigráfico.
nonisolated struct PeriodStat: Sendable, Identifiable {
    enum Kind: String, Sendable { case today, week, month }
    var id: Kind { kind }
    let kind: Kind
    var totals = UsageTotals()
    /// Custo do período anterior de mesmo tamanho (ontem até esta hora, 5 h antes…).
    var previousCost: Double = 0
    var series: [Double]

    var label: String {
        switch kind {
        case .today: "Hoje"
        case .week: "7 dias"
        case .month: "30 dias"
        }
    }

    var comparison: String {
        switch kind {
        case .today: "vs ontem até agora"
        case .week: "vs 7 dias antes"
        case .month: "vs 30 dias antes"
        }
    }

    var symbol: String {
        switch kind {
        case .today: "sun.max"
        case .week: "calendar"
        case .month: "chart.bar"
        }
    }
}

nonisolated struct UsageSnapshot: Sendable {
    var periods: [PeriodStat] = []
    var allTime = UsageTotals()
    /// Custo do mês do calendário até agora (para a meta mensal).
    var monthToDate: Double = 0
    /// Bloco de 5 h do plano em andamento, se houver.
    var block: UsageBlock?

    func period(_ kind: PeriodStat.Kind) -> PeriodStat? { periods.first { $0.kind == kind } }
    var today: UsageTotals { period(.today)?.totals ?? UsageTotals() }
    var daily: [DayCost] = []
    /// Listas de modelos e projetos para hoje, 7 dias e 30 dias.
    var breakdowns: [PeriodStat.Kind: BreakdownSet] = [:]
    var models: [Breakdown] { breakdowns[.month]?.models ?? [] }
    var projects: [Breakdown] { breakdowns[.month]?.projects ?? [] }
    /// Todos os diretórios de trabalho já usados (para achar worktrees).
    var workingDirectories: [String] = []
    var lastActivity: Date?
}

/// Lê os logs .jsonl do Claude Code de forma incremental e guarda um "livro-razão" próprio,
/// para que o histórico de custo sobreviva mesmo depois que a limpeza apaga os logs.
actor UsageLedger {
    private struct FileCursor: Codable { var offset: UInt64 }

    private struct State: Codable {
        /// 2: registros passaram a guardar a sessão.
        var version = 2
        var records: [String: UsageRecord] = [:]
        var cursors: [String: FileCursor] = [:]
    }

    private var state = State()
    private var dirty = false
    private var lastSave = Date.distantPast
    private var legacyJSONURL: URL?
    private var internedStrings: [String: String] = [:]
    /// Gravar o ledger inteiro é caro; com sessões ativas os logs crescem o tempo todo.
    static let saveInterval: TimeInterval = 300
    /// Caminho do projeto -> identidade (pasta real ou remote git). Evita rodar git a cada snapshot.
    private var projectIdentities: [String: String] = [:]
    /// Pasta de cada registro -> (pasta raiz depois de worktree/subpasta, identidade do grupo).
    /// Recalculado a cada snapshot e usado pelo detalhe.
    private var projectGroups: [String: (root: String, group: String)] = [:]
    private var projectGroupsRecordCount = -1
    /// Resolve a identidade de um projeto (pasta real ou remote git). Injetável nos testes.
    private let identityResolver: @Sendable (String) -> String
    private let storeURL: URL
    private let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let isoPlain = ISO8601DateFormatter()

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClaudeNotch", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        self.init(storeURL: support.appendingPathComponent("ledger.plist"),
                  legacyJSONURL: support.appendingPathComponent("ledger.json"))
    }

    /// `records` e `identityResolver` existem para os testes montarem um ledger sem ler o disco.
    /// `legacyJSONURL`: ledger.json das versões antigas, lido uma vez e apagado após a primeira gravação.
    init(
        storeURL: URL,
        legacyJSONURL: URL? = nil,
        records: [UsageRecord]? = nil,
        identityResolver: @escaping @Sendable (String) -> String = UsageLedger.readProjectIdentity
    ) {
        self.storeURL = storeURL
        self.identityResolver = identityResolver
        if let records {
            for (index, record) in records.enumerated() { state.records["test-\(index)"] = record }
            return
        }
        var loaded: State?
        if let data = try? Data(contentsOf: storeURL) {
            loaded = try? PropertyListDecoder().decode(State.self, from: data)
        } else if let legacyJSONURL, let data = try? Data(contentsOf: legacyJSONURL) {
            loaded = try? JSONDecoder().decode(State.self, from: data)
            self.legacyJSONURL = legacyJSONURL
            dirty = true  // grava logo no formato novo
        }
        guard var loaded else { return }
        if loaded.version < 2 {
            // Relê os logs que ainda existem para preencher a sessão dos registros antigos.
            loaded.cursors = [:]
            loaded.version = 2
        }
        // Registros iguais repetem o mesmo projeto/modelo/sessão milhares de vezes: compartilha.
        // Tabela local: no init do ator ainda não dá para chamar métodos isolados como `intern`.
        var table: [String: String] = [:]
        func shared(_ value: String) -> String {
            if let existing = table[value] { return existing }
            table[value] = value
            return value
        }
        var records: [String: UsageRecord] = [:]
        records.reserveCapacity(loaded.records.count)
        for (key, var record) in loaded.records {
            record.model = shared(record.model)
            record.project = shared(record.project)
            record.session = record.session.map(shared)
            records[key] = record
        }
        loaded.records = records
        state = loaded
        internedStrings = table
    }

    /// Devolve uma instância única de cada texto repetido. Strings do Swift são copiadas por
    /// referência, então 37 mil registros com o mesmo caminho passam a ocupar um só buffer.
    private func intern(_ value: String) -> String {
        if let existing = internedStrings[value] { return existing }
        internedStrings[value] = value
        return value
    }

    /// Pastas onde o Claude Code grava as transcrições.
    static var projectRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var roots = [home.appendingPathComponent(".claude/projects"),
                     home.appendingPathComponent(".config/claude/projects")]
        if let custom = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] {
            roots.append(URL(fileURLWithPath: custom).appendingPathComponent("projects"))
        }
        // A pasta do Xcode fica de fora mesmo se vier em CLAUDE_CONFIG_DIR (ex.: app aberto pelo
        // assistente do Xcode): estas raízes também são usadas pela limpeza.
        let xcode = xcodeAssistantRoot.standardizedFileURL.path
        return roots.filter {
            FileManager.default.fileExists(atPath: $0.path) && $0.standardizedFileURL.path != xcode
        }
    }

    /// Onde o assistente de código do Xcode guarda as conversas com o Claude. Entra só no
    /// cálculo de custo: a limpeza não mexe aqui, para não apagar o histórico do Xcode.
    static var xcodeAssistantRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig/projects")
    }

    /// Pastas lidas para o custo: as do Claude Code mais a do Xcode, sem repetir.
    static var usageRoots: [URL] {
        var roots = projectRoots
        let xcode = xcodeAssistantRoot.standardizedFileURL
        if FileManager.default.fileExists(atPath: xcode.path),
           !roots.contains(where: { $0.standardizedFileURL.path == xcode.path }) {
            roots.append(xcode)
        }
        return roots
    }

    /// Lê o que há de novo nos logs. Retorna true se algo mudou.
    @discardableResult
    /// `saveNow`: grava mesmo antes do intervalo (usado antes de apagar logs).
    func refresh(saveNow: Bool = false) -> Bool {
        var changed = false
        var seen = Set<String>()
        let fm = FileManager.default
        for root in Self.usageRoots {
            guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { continue }
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                // Libera na hora os objetos temporários do FileManager e da leitura.
                autoreleasepool {
                    seen.insert(url.path)
                    if ingest(url) { changed = true }
                }
            }
        }
        // Esquece cursores de arquivos apagados (os registros ficam).
        let before = state.cursors.count
        state.cursors = state.cursors.filter { seen.contains($0.key) }
        if state.cursors.count != before { dirty = true }
        if dirty, saveNow || Date().timeIntervalSince(lastSave) >= Self.saveInterval { save() }
        return changed
    }

    /// Grava o que estiver pendente (ao sair do app).
    func flush() {
        if dirty { save() }
    }

    private func ingest(_ url: URL) -> Bool {
        let path = url.path
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(UInt64.init) else { return false }
        var offset = state.cursors[path]?.offset ?? 0
        if size < offset { offset = 0 } // arquivo reescrito
        guard size > offset, let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: offset) } catch { return false }

        // Projeto de reserva, caso a linha não tenha "cwd".
        let fallbackProject = url.pathComponents.first { $0.hasPrefix("-") } ?? "?"
        let marker = Array("\"output_tokens\"".utf8)
        var pending = Data()
        var consumed = offset
        var changed = false

        while let chunk = try? handle.read(upToCount: 8 << 20), !chunk.isEmpty {
            pending.append(chunk)
            var candidates: [Data] = []
            // memchr/memmem: varrer GBs de log com iteração de Collection seria lento demais.
            let used: Int = pending.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return 0 }
                var start = 0
                while start < raw.count {
                    guard let nl = memchr(base + start, 0x0A, raw.count - start) else { break }
                    let end = base.distance(to: UnsafeRawPointer(nl))
                    let len = end - start
                    if len > 0, memmem(base + start, len, marker, marker.count) != nil {
                        candidates.append(Data(bytes: base + start, count: len))
                    }
                    start = end + 1
                }
                return start
            }
            for line in candidates {
                if let (key, record) = parse(line, fallbackProject: fallbackProject) {
                    // Uma mesma mensagem aparece em várias linhas (uma por bloco); fica a mais completa.
                    if let existing = state.records[key], existing.output >= record.output {
                        if existing.session == nil, let session = record.session {
                            state.records[key]?.session = session
                            changed = true
                        }
                        continue
                    }
                    state.records[key] = record
                    changed = true
                }
            }
            consumed += UInt64(used)
            pending = used < pending.count ? pending.subdata(in: used..<pending.count) : Data()
        }
        state.cursors[path] = FileCursor(offset: consumed)
        dirty = true
        return changed
    }

    private func parse(_ line: Data, fallbackProject: String) -> (String, UsageRecord)? {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              obj["type"] as? String == "assistant",
              let message = obj["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any] else { return nil }

        func int(_ dict: [String: Any]?, _ key: String) -> Int { (dict?[key] as? NSNumber)?.intValue ?? 0 }

        let model = message["model"] as? String ?? "unknown"
        if model == "<synthetic>" { return nil }
        let messageID = message["id"] as? String ?? obj["uuid"] as? String ?? UUID().uuidString
        let key = messageID + ":" + (obj["requestId"] as? String ?? "")

        let timestamp = obj["timestamp"] as? String ?? ""
        let date = isoFractional.date(from: timestamp) ?? isoPlain.date(from: timestamp) ?? Date()

        let creation = usage["cache_creation"] as? [String: Any]
        var write5m = int(creation, "ephemeral_5m_input_tokens")
        let write1h = int(creation, "ephemeral_1h_input_tokens")
        if creation == nil { write5m = int(usage, "cache_creation_input_tokens") }

        let record = UsageRecord(
            date: date,
            model: intern(model),
            project: intern(obj["cwd"] as? String ?? fallbackProject),
            input: int(usage, "input_tokens"),
            output: int(usage, "output_tokens"),
            cacheRead: int(usage, "cache_read_input_tokens"),
            cacheWrite5m: write5m,
            cacheWrite1h: write1h,
            fast: usage["speed"] as? String == "fast",
            session: (obj["sessionId"] as? String).map(intern)
        )
        return (key, record)
    }

    private func save() {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(state), (try? data.write(to: storeURL, options: .atomic)) != nil else { return }
        dirty = false
        lastSave = Date()
        if let legacyJSONURL {
            try? FileManager.default.removeItem(at: legacyJSONURL)
            self.legacyJSONURL = nil
        }
    }

    /// Agrega os registros para a interface.
    func snapshot(now: Date = Date()) -> UsageSnapshot {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        func daysBack(_ n: Int) -> Date { calendar.date(byAdding: .day, value: -n, to: startOfToday) ?? startOfToday }
        let weekStart = daysBack(6)
        let monthStart = daysBack(29)
        let chartStart = daysBack(13)
        let blockWindowStart = now.addingTimeInterval(-48 * 3600)
        let calendarMonthStart = calendar.dateInterval(of: .month, for: now)?.start ?? startOfToday
        let currentHour = calendar.component(.hour, from: now)

        var today = PeriodStat(kind: .today, series: Array(repeating: 0, count: currentHour + 1))
        var week = PeriodStat(kind: .week, series: Array(repeating: 0, count: 7))
        var month = PeriodStat(kind: .month, series: Array(repeating: 0, count: 30))

        var snap = UsageSnapshot()
        var daily: [Date: (Double, Int)] = [:]
        var lists: [PeriodStat.Kind: BreakdownAccumulator] = [:]
        var directories = Set<String>()
        refreshProjectGroups()
        let listStarts = [PeriodStat.Kind.today, .week, .month].map { ($0, Self.periodStart($0, now: now)) }
        var recentEntries: [(date: Date, cost: Double, tokens: Int)] = []

        for record in state.records.values {
            let cost = Pricing.cost(record)
            let date = record.date
            directories.insert(record.project)
            snap.allTime.add(record, cost: cost)
            if snap.lastActivity.map({ date > $0 }) ?? true { snap.lastActivity = date }

            // Períodos anteriores, para o rodapé de variação.
            if date >= daysBack(1), date < now.addingTimeInterval(-86_400) { today.previousCost += cost }
            if date >= daysBack(13), date < weekStart { week.previousCost += cost }
            if date >= daysBack(59), date < monthStart { month.previousCost += cost }

            if date >= startOfToday {
                today.totals.add(record, cost: cost)
                today.series[min(calendar.component(.hour, from: date), currentHour)] += cost
            }
            if date >= blockWindowStart { recentEntries.append((date, cost, record.totalTokens)) }
            if date >= calendarMonthStart, date <= now { snap.monthToDate += cost }
            guard date >= monthStart else { continue }
            let dayIndex = calendar.dateComponents([.day], from: monthStart, to: calendar.startOfDay(for: date)).day ?? 0
            month.totals.add(record, cost: cost)
            month.series[min(max(dayIndex, 0), 29)] += cost
            if date >= weekStart {
                week.totals.add(record, cost: cost)
                week.series[min(max(dayIndex - 23, 0), 6)] += cost
            }

            for (kind, start) in listStarts where date >= start {
                lists[kind, default: BreakdownAccumulator()].add(record, cost: cost, group: projectGroups[record.project])
            }

            if record.date >= chartStart {
                let day = calendar.startOfDay(for: record.date)
                daily[day, default: (0, 0)].0 += cost
                daily[day, default: (0, 0)].1 += record.totalTokens
            }
        }

        snap.periods = [today, week, month]
        snap.block = UsageBlocks.current(recentEntries, now: now)
        snap.daily = (0..<14).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: chartStart) else { return nil }
            let value = daily[day] ?? (0, 0)
            return DayCost(day: day, cost: value.0, tokens: value.1)
        }
        for kind in [PeriodStat.Kind.today, .week, .month] {
            let list = lists[kind] ?? BreakdownAccumulator()
            snap.breakdowns[kind] = BreakdownSet(models: list.modelList(), projects: list.projectList())
        }
        snap.workingDirectories = directories.sorted()
        return snap
    }

    /// Início de cada período das listas: hoje, últimos 7 dias ou últimos 30 dias (contando hoje).
    static func periodStart(_ kind: PeriodStat.Kind, now: Date, calendar: Calendar = .current) -> Date {
        let startOfToday = calendar.startOfDay(for: now)
        let days = switch kind {
        case .today: 0
        case .week: 6
        case .month: 29
        }
        return calendar.date(byAdding: .day, value: -days, to: startOfToday) ?? startOfToday
    }

    /// Agrupa as pastas de todos os registros: worktree -> repositório, subpasta -> projeto pai
    /// e, por fim, symlinks e clones do mesmo repositório numa só identidade.
    private func refreshProjectGroups() {
        // Só recalcula quando entram registros novos.
        guard state.records.count != projectGroupsRecordCount else { return }
        projectGroupsRecordCount = state.records.count

        var directories = Set<String>()
        var sessionDirectories: [String: Set<String>] = [:]
        for record in state.records.values {
            directories.insert(record.project)
            if let session = record.session { sessionDirectories[session, default: []].insert(record.project) }
        }
        let aliases = Self.untitledAliases(sessionDirectories: sessionDirectories)
        func resolved(_ directory: String) -> String {
            let path = Self.repositoryPath(for: directory)
            guard let untitled = Self.untitledProjectRoot(of: path), let target = aliases[untitled] else { return path }
            return target
        }
        let repositories = Set(directories.map(resolved))
        var groups: [String: (root: String, group: String)] = [:]
        for directory in directories {
            let root = Self.nestedRoot(of: resolved(directory), among: repositories)
            groups[directory] = (root, projectIdentity(for: root))
        }
        projectGroups = groups
    }

    /// "~/Library/Developer/Xcode/UntitledProjects/Untitled Project 2/MyApp" -> ".../Untitled Project 2".
    /// O Xcode cria essas pastas para projetos ainda sem nome e as remove ao salvar o projeto em outro lugar.
    static func untitledProjectRoot(of path: String) -> String? {
        let marker = "/Library/Developer/Xcode/UntitledProjects/"
        guard let range = path.range(of: marker) else { return nil }
        let name = path[range.upperBound...].split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        return name.isEmpty ? nil : String(path[..<range.upperBound]) + name
    }

    /// Projetos "Untitled" do Xcode que viraram um projeto de verdade: quando uma mesma sessão
    /// rodou dentro da pasta Untitled e depois numa pasta real, a Untitled passa a contar nela.
    static func untitledAliases(sessionDirectories: [String: Set<String>]) -> [String: String] {
        var votes: [String: [String: Int]] = [:]
        for directories in sessionDirectories.values {
            let untitled = Set(directories.compactMap(untitledProjectRoot(of:)))
            let real = directories.filter { untitledProjectRoot(of: $0) == nil }.map(repositoryPath(for:))
            guard !untitled.isEmpty else { continue }
            for root in untitled {
                for path in real { votes[root, default: [:]][path, default: 0] += 1 }
            }
        }
        // Mais de uma pasta real: fica a que apareceu em mais sessões (empate: a de nome menor, estável).
        return votes.compactMapValues { candidates in
            candidates.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
        }
    }

    /// Detalhe de uma linha (projeto ou modelo) no período escolhido.
    func detail(for item: Breakdown, period: PeriodStat.Kind, now: Date = Date()) -> BreakdownDetail {
        refreshProjectGroups()
        let calendar = Calendar.current
        let start = Self.periodStart(period, now: now)
        let chartStart = calendar.date(byAdding: .day, value: -13, to: calendar.startOfDay(for: now)) ?? now

        var detail = BreakdownDetail()
        var parts = BreakdownAccumulator()
        var daily: [Date: (Double, Int)] = [:]
        var sessions: [String: (start: Date, end: Date, cost: Double, messages: Int, projects: [String: Int])] = [:]

        for record in state.records.values {
            let group = projectGroups[record.project]
            switch item.kind {
            case .project: guard group?.group == item.key else { continue }
            case .model: guard Pricing.displayName(for: record.model) == item.key else { continue }
            }
            let cost = Pricing.cost(record)
            if record.date >= chartStart {
                let day = calendar.startOfDay(for: record.date)
                daily[day, default: (0, 0)].0 += cost
                daily[day, default: (0, 0)].1 += record.totalTokens
            }
            guard record.date >= start else { continue }
            detail.totals.add(record, cost: cost)
            parts.add(record, cost: cost, group: group)

            guard let id = record.session else {
                detail.untrackedCost += cost
                continue
            }
            var session = sessions[id] ?? (record.date, record.date, 0, 0, [:])
            session.start = min(session.start, record.date)
            session.end = max(session.end, record.date)
            session.cost += cost
            session.messages += 1
            session.projects[record.project, default: 0] += 1
            sessions[id] = session
        }

        detail.daily = (0..<14).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: chartStart) else { return nil }
            let value = daily[day] ?? (0, 0)
            return DayCost(day: day, cost: value.0, tokens: value.1)
        }
        detail.parts = item.kind == .project ? parts.modelList() : parts.projectList()
        detail.sessions = sessions.map { id, s in
            SessionSummary(id: id, start: s.start, end: s.end, cost: s.cost, messages: s.messages,
                           project: s.projects.max { $0.value < $1.value }?.key ?? "")
        }
        .sorted { $0.cost > $1.cost }
        .prefix(10)
        .map { $0 }
        return detail
    }

    private func projectIdentity(for path: String) -> String {
        if let cached = projectIdentities[path] { return cached }
        let identity = identityResolver(path)
        projectIdentities[path] = identity
        return identity
    }

    static func readProjectIdentity(_ path: String) -> String {
        let realPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: realPath) else { return "path:" + realPath }
        // Só usa o remote se a pasta for a raiz do repo; subpastas soltas de um monorepo
        // continuam separadas (as aninhadas já foram tratadas por mergingNestedProjects).
        let top = CleanupScanner.git(["-C", realPath, "rev-parse", "--show-toplevel"])
        guard top.status == 0,
              URL(fileURLWithPath: top.output).resolvingSymlinksInPath().standardizedFileURL.path == realPath
        else { return "path:" + realPath }

        let remote = CleanupScanner.git(["-C", realPath, "config", "--get", "remote.origin.url"])
        guard remote.status == 0, !remote.output.isEmpty else { return "path:" + realPath }
        return "remote:" + normalizeRemote(remote.output)
    }

    /// "git@github.com:User/repo.git" e "https://github.com/User/repo" -> "github.com/user/repo".
    static func normalizeRemote(_ url: String) -> String {
        var s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: "://") { s = String(s[range.upperBound...]) }
        if let at = s.firstIndex(of: "@"), !s[..<at].contains("/") { s = String(s[s.index(after: at)...]) }
        if let colon = s.firstIndex(of: ":"), !s[..<colon].contains("/") {
            s.replaceSubrange(colon...colon, with: "/")
        }
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix(".git") { s.removeLast(4) }
        return s.lowercased()
    }

    /// Soma subpastas ao projeto pai quando o pai também aparece como projeto
    /// (ex.: "/app/backend" e "/app/frontend" entram em "/app").
    static func mergingNestedProjects(_ projects: [String: (Double, Int)]) -> [String: (Double, Int)] {
        let paths = Set(projects.keys)
        var merged: [String: (Double, Int)] = [:]
        for (path, value) in projects {
            let root = nestedRoot(of: path, among: paths)
            merged[root, default: (0, 0)].0 += value.0
            merged[root, default: (0, 0)].1 += value.1
        }
        return merged
    }

    /// Ancestral mais alto de `path` que também está em `paths`; senão, o próprio caminho.
    static func nestedRoot(of path: String, among paths: Set<String>) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        // A home e as pastas logo abaixo dela (~/Projetos, ~/Desktop...) são contêineres,
        // não projetos: uma sessão aberta ali não deve absorver tudo o que está dentro.
        func canAbsorb(_ candidate: String) -> Bool {
            guard candidate.hasPrefix(home + "/") else { return false }
            return candidate.dropFirst(home.count + 1).contains("/")
        }
        var root = path
        var current = URL(fileURLWithPath: path).deletingLastPathComponent().path
        while current != "/" && !current.isEmpty {
            if paths.contains(current) && canAbsorb(current) { root = current }
            current = URL(fileURLWithPath: current).deletingLastPathComponent().path
        }
        return root
    }

    /// "/repo/.claude/worktrees/abc" -> "/repo", para somar worktrees ao projeto de origem.
    static func repositoryPath(for directory: String) -> String {
        if let range = directory.range(of: "/.claude/worktrees/") {
            return String(directory[..<range.lowerBound])
        }
        return directory
    }
}

/// Soma custo e tokens por modelo e por grupo de projeto, lembrando as pastas de cada grupo.
nonisolated struct BreakdownAccumulator {
    private var models: [String: (cost: Double, tokens: Int)] = [:]
    private var projects: [String: (cost: Double, tokens: Int, roots: [String: Double])] = [:]

    mutating func add(_ record: UsageRecord, cost: Double, group: (root: String, group: String)?) {
        let model = Pricing.displayName(for: record.model)
        models[model, default: (0, 0)].cost += cost
        models[model, default: (0, 0)].tokens += record.totalTokens

        let root = group?.root ?? record.project
        let key = group?.group ?? "path:" + root
        projects[key, default: (0, 0, [:])].cost += cost
        projects[key, default: (0, 0, [:])].tokens += record.totalTokens
        projects[key, default: (0, 0, [:])].roots[root, default: 0] += cost
    }

    func modelList() -> [Breakdown] {
        models.map { Breakdown(kind: .model, key: $0.key, name: $0.key, cost: $0.value.cost, tokens: $0.value.tokens) }
            .sorted { $0.cost > $1.cost }
    }

    func projectList() -> [Breakdown] {
        projects.map { key, value in
            let roots = value.roots.sorted { $0.value > $1.value }.map(\.key)
            // Nome da pasta real (symlink resolvido) da que mais gastou.
            let name = roots.first.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().lastPathComponent } ?? key
            return Breakdown(kind: .project, key: key, name: name, cost: value.cost, tokens: value.tokens, paths: roots)
        }
        .sorted { $0.cost > $1.cost }
    }
}
