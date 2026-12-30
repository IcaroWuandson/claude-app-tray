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

    var totalTokens: Int { input + output + cacheRead + cacheWrite5m + cacheWrite1h }

    // Chaves curtas: o ledger pode ter centenas de milhares de registros.
    enum CodingKeys: String, CodingKey {
        case date = "d", model = "m", project = "p", input = "i", output = "o"
        case cacheRead = "cr", cacheWrite5m = "c5", cacheWrite1h = "c1", fast = "f"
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

nonisolated struct Breakdown: Sendable, Identifiable {
    let id: String
    let name: String
    let cost: Double
    let tokens: Int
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
    var models: [Breakdown] = []
    var projects: [Breakdown] = []
    /// Todos os diretórios de trabalho já usados (para achar worktrees).
    var workingDirectories: [String] = []
    var lastActivity: Date?
}

/// Lê os logs .jsonl do Claude Code de forma incremental e guarda um "livro-razão" próprio,
/// para que o histórico de custo sobreviva mesmo depois que a limpeza apaga os logs.
actor UsageLedger {
    private struct FileCursor: Codable { var offset: UInt64 }

    private struct State: Codable {
        var version = 1
        var records: [String: UsageRecord] = [:]
        var cursors: [String: FileCursor] = [:]
    }

    private var state = State()
    private var dirty = false
    /// Caminho do projeto -> identidade (pasta real ou remote git). Evita rodar git a cada snapshot.
    private var projectIdentities: [String: String] = [:]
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
        self.init(storeURL: support.appendingPathComponent("ledger.json"))
    }

    /// `records` e `identityResolver` existem para os testes montarem um ledger sem ler o disco.
    init(
        storeURL: URL,
        records: [UsageRecord]? = nil,
        identityResolver: @escaping @Sendable (String) -> String = UsageLedger.readProjectIdentity
    ) {
        self.storeURL = storeURL
        self.identityResolver = identityResolver
        if let records {
            for (index, record) in records.enumerated() { state.records["test-\(index)"] = record }
        } else if let data = try? Data(contentsOf: storeURL),
                  let loaded = try? JSONDecoder().decode(State.self, from: data) {
            state = loaded
        }
    }

    /// Pastas onde o Claude Code grava as transcrições.
    static var projectRoots: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var roots = [home.appendingPathComponent(".claude/projects"),
                     home.appendingPathComponent(".config/claude/projects")]
        if let custom = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] {
            roots.append(URL(fileURLWithPath: custom).appendingPathComponent("projects"))
        }
        return roots.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Lê o que há de novo nos logs. Retorna true se algo mudou.
    @discardableResult
    func refresh() -> Bool {
        var changed = false
        var seen = Set<String>()
        let fm = FileManager.default
        for root in Self.projectRoots {
            guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { continue }
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                seen.insert(url.path)
                if ingest(url) { changed = true }
            }
        }
        // Esquece cursores de arquivos apagados (os registros ficam).
        let before = state.cursors.count
        state.cursors = state.cursors.filter { seen.contains($0.key) }
        if state.cursors.count != before { dirty = true }
        if dirty { save() }
        return changed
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
                    if let existing = state.records[key], existing.output >= record.output { continue }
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
            model: model,
            project: obj["cwd"] as? String ?? fallbackProject,
            input: int(usage, "input_tokens"),
            output: int(usage, "output_tokens"),
            cacheRead: int(usage, "cache_read_input_tokens"),
            cacheWrite5m: write5m,
            cacheWrite1h: write1h,
            fast: usage["speed"] as? String == "fast"
        )
        return (key, record)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: storeURL, options: .atomic)
        dirty = false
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
        var models: [String: (Double, Int)] = [:]
        var projects: [String: (Double, Int)] = [:]
        var directories = Set<String>()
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

            let modelName = Pricing.displayName(for: record.model)
            models[modelName, default: (0, 0)].0 += cost
            models[modelName, default: (0, 0)].1 += record.totalTokens

            let project = Self.repositoryPath(for: record.project)
            projects[project, default: (0, 0)].0 += cost
            projects[project, default: (0, 0)].1 += record.totalTokens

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
        snap.models = models.map { Breakdown(id: $0.key, name: $0.key, cost: $0.value.0, tokens: $0.value.1) }
            .sorted { $0.cost > $1.cost }
        snap.projects = groupingByRepository(Self.mergingNestedProjects(projects))
        snap.workingDirectories = directories.sorted()
        return snap
    }

    /// Junta pastas que são o mesmo projeto: symlinks para a mesma pasta
    /// (ex.: ~/Projetos/atalho -> projeto) e clones do mesmo repositório (mesmo origin).
    private func groupingByRepository(_ projects: [String: (Double, Int)]) -> [Breakdown] {
        var groups: [String: [(path: String, cost: Double, tokens: Int)]] = [:]
        for (path, value) in projects {
            groups[projectIdentity(for: path), default: []].append((path, value.0, value.1))
        }
        return groups.map { _, members in
            let sorted = members.sorted { $0.cost > $1.cost }
            // Nome da pasta real (symlink resolvido) da que mais gastou.
            let name = URL(fileURLWithPath: sorted[0].path).resolvingSymlinksInPath().lastPathComponent
            return Breakdown(
                id: sorted.map(\.path).joined(separator: "\n"),
                name: name,
                cost: sorted.reduce(0) { $0 + $1.cost },
                tokens: sorted.reduce(0) { $0 + $1.tokens }
            )
        }.sorted { $0.cost > $1.cost }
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
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        // A home e as pastas logo abaixo dela (~/Projetos, ~/Desktop...) são contêineres,
        // não projetos: uma sessão aberta ali não deve absorver tudo o que está dentro.
        func canAbsorb(_ candidate: String) -> Bool {
            guard candidate.hasPrefix(home + "/") else { return false }
            return candidate.dropFirst(home.count + 1).contains("/")
        }
        var merged: [String: (Double, Int)] = [:]
        for (path, value) in projects {
            // Ancestral mais alto que também é um projeto; senão, o próprio caminho.
            var root = path
            var current = URL(fileURLWithPath: path).deletingLastPathComponent().path
            while current != "/" && !current.isEmpty {
                if paths.contains(current) && canAbsorb(current) { root = current }
                current = URL(fileURLWithPath: current).deletingLastPathComponent().path
            }
            merged[root, default: (0, 0)].0 += value.0
            merged[root, default: (0, 0)].1 += value.1
        }
        return merged
    }

    /// "/repo/.claude/worktrees/abc" -> "/repo", para somar worktrees ao projeto de origem.
    static func repositoryPath(for directory: String) -> String {
        if let range = directory.range(of: "/.claude/worktrees/") {
            return String(directory[..<range.lowerBound])
        }
        return directory
    }
}
