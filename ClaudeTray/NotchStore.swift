import Foundation
import Observation
import ServiceManagement
import UserNotifications

/// Estado compartilhado do app: uso/custo e itens de limpeza.
@Observable
final class NotchStore {
    var snapshot = UsageSnapshot()
    var hasLoadedUsage = false
    var isRefreshingUsage = false

    var categories: [CleanupKind: CleanupCategory] = [:]
    var worktrees: [WorktreeInfo] = []
    var claudeFolderBytes: Int64 = 0
    var isScanning = false
    var ageFilter: AgeFilter = .week {
        didSet { Task { await scanCleanup() } }
    }

    /// IDs de itens sendo apagados no momento (categoria ou worktree).
    var busyItems: Set<String> = []
    var lastMessage: String?

    var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet {
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                lastMessage = "Não foi possível alterar o login: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Metas

    /// Meta de gasto do dia, em US$; 0 = sem meta.
    var dailyGoal: Double = UserDefaults.standard.double(forKey: DefaultsKey.dailyGoal) {
        didSet { goalDidChange(dailyGoal, key: DefaultsKey.dailyGoal) }
    }

    /// Meta de gasto do mês do calendário, em US$; 0 = sem meta.
    var monthlyGoal: Double = UserDefaults.standard.double(forKey: DefaultsKey.monthlyGoal) {
        didSet { goalDidChange(monthlyGoal, key: DefaultsKey.monthlyGoal) }
    }

    // MARK: Limpeza automática

    var autoCleanEnabled: Bool = UserDefaults.standard.bool(forKey: DefaultsKey.autoCleanEnabled) {
        didSet {
            persist(autoCleanEnabled, forKey: DefaultsKey.autoCleanEnabled)
            if autoCleanEnabled, persistsSettings { requestNotificationPermission() }
        }
    }

    var autoCleanFrequency: AutoCleanupFrequency =
        AutoCleanupFrequency(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.autoCleanFrequency) ?? "") ?? .weekly {
        didSet { persist(autoCleanFrequency.rawValue, forKey: DefaultsKey.autoCleanFrequency) }
    }

    var autoCleanAge: AgeFilter =
        AgeFilter(rawValue: UserDefaults.standard.object(forKey: DefaultsKey.autoCleanAge) as? Int ?? -1) ?? AutoCleanup.defaultAge {
        didSet { persist(autoCleanAge.rawValue, forKey: DefaultsKey.autoCleanAge) }
    }

    var autoCleanKinds: Set<CleanupKind> = UserDefaults.standard.stringArray(forKey: DefaultsKey.autoCleanKinds)
        .map { Set($0.compactMap(CleanupKind.init(rawValue:))) } ?? AutoCleanup.defaultKinds {
        didSet { persist(autoCleanKinds.map(\.rawValue).sorted(), forKey: DefaultsKey.autoCleanKinds) }
    }

    var lastAutoClean: Date? = UserDefaults.standard.object(forKey: DefaultsKey.lastAutoClean) as? Date {
        didSet { persist(lastAutoClean, forKey: DefaultsKey.lastAutoClean) }
    }

    private(set) var isAutoCleaning = false

    /// "Automática: semanal · última há 3 dias".
    var autoCleanStatus: String {
        guard autoCleanEnabled else { return "Limpeza automática desligada." }
        let last = lastAutoClean.map { "última \($0.formatted(.relative(presentation: .named).locale(Format.locale)))" } ?? "ainda não rodou"
        return "Automática: \(autoCleanFrequency.title.lowercased()) · \(last)"
    }

    var hasGoals: Bool { dailyGoal > 0 || monthlyGoal > 0 }
    var dailyLevel: BudgetLevel { Budget.level(spent: snapshot.today.cost, goal: dailyGoal) }
    var monthlyLevel: BudgetLevel { Budget.level(spent: snapshot.monthToDate, goal: monthlyGoal) }
    var monthProjection: Double { Budget.monthProjection(spent: snapshot.monthToDate, now: .now) }

    var reclaimableBytes: Int64 {
        categories.values.reduce(0) { $0 + $1.bytes } + worktrees.reduce(0) { $0 + $1.bytes }
    }

    private let ledger: UsageLedger
    /// Falso nos stores de preview: o host de previews usa o mesmo bundle ID do app, então
    /// gravar ali alteraria os ajustes de verdade.
    private let persistsSettings: Bool

    init() {
        ledger = UsageLedger()
        persistsSettings = true
    }

    /// Única porta de gravação dos ajustes.
    fileprivate func persist(_ value: Any?, forKey key: String) {
        guard persistsSettings else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    /// Só para previews e imagens do README: um ledger em memória com dados de exemplo.
    /// Não lê os logs nem altera os ajustes (atribuições no init não disparam os didSet).
    init(previewRecords: [UsageRecord], dailyGoal: Double = 0, monthlyGoal: Double = 0,
         categories: [CleanupKind: CleanupCategory] = [:], claudeFolderBytes: Int64 = 0) {
        ledger = UsageLedger(storeURL: URL(fileURLWithPath: "/dev/null"), records: previewRecords,
                             identityResolver: { "path:" + $0 })
        persistsSettings = false
        self.dailyGoal = dailyGoal
        self.monthlyGoal = monthlyGoal
        self.categories = categories
        self.claudeFolderBytes = claudeFolderBytes
    }

    /// Monta o snapshot sem reler os logs (usado só pelos previews).
    func loadPreviewSnapshot() async {
        snapshot = await ledger.snapshot()
        hasLoadedUsage = true
    }
    private var refreshLoop: Task<Void, Never>?
    private var scanGeneration = 0
    private var lastScan = Date.distantPast

    func start() {
        guard refreshLoop == nil else { return }
        refreshLoop = Task { [weak self] in
            await self?.refreshUsage()
            await self?.scanCleanup()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                await self?.refreshUsage()
                await self?.runAutoCleanupIfDue()
            }
        }
    }

    /// Chamado quando o notch abre: reescaneia o disco se a última varredura for antiga.
    func didExpand() {
        Task { await refreshUsage() }
        if Date().timeIntervalSince(lastScan) > 120 { Task { await scanCleanup() } }
    }

    func refreshUsage() async {
        guard !isRefreshingUsage else { return }
        isRefreshingUsage = true
        await ledger.refresh(saveNow: false)
        snapshot = await ledger.snapshot()
        hasLoadedUsage = true
        checkBudgets()
        isRefreshingUsage = false
    }

    /// Roda a limpeza automática se estiver ligada e o intervalo já tiver passado.
    func runAutoCleanupIfDue(now: Date = .now) async {
        guard autoCleanEnabled, !isAutoCleaning,
              AutoCleanup.isDue(lastRun: lastAutoClean, frequency: autoCleanFrequency, now: now) else { return }
        isAutoCleaning = true
        defer { isAutoCleaning = false }

        let plan = AutoCleanup.plan(kinds: autoCleanKinds, age: autoCleanAge)
        let cutoff = plan.age.cutoff(from: now)
        // Contabiliza o custo dos logs antes de apagá-los, como na limpeza manual.
        await ledger.refresh(saveNow: true)
        let freed = await Task.detached(priority: .utility) {
            plan.kinds.reduce(Int64(0)) { $0 + CleanupScanner.delete(CleanupScanner.scan($1, olderThan: cutoff)) }
        }.value
        lastAutoClean = now
        if freed > 0 {
            lastMessage = "Limpeza automática: \(Format.bytes(freed)) liberados"
            Notifier.post(id: "autoclean-\(Int(now.timeIntervalSince1970))", title: "Limpeza automática",
                          body: "\(Format.bytes(freed)) liberados em ~/.claude.")
        }
        await scanCleanup()
    }

    /// Grava o ledger pendente; chamado ao encerrar o app.
    func flush() async {
        await ledger.flush()
    }

    func detail(for item: Breakdown, period: PeriodStat.Kind) async -> BreakdownDetail {
        await ledger.detail(for: item, period: period)
    }

    func scanCleanup() async {
        scanGeneration += 1
        let generation = scanGeneration
        isScanning = true
        let cutoff = ageFilter.cutoff()
        let directories = snapshot.workingDirectories

        let result = await Task.detached(priority: .utility) {
            var found: [CleanupKind: CleanupCategory] = [:]
            for kind in CleanupKind.allCases {
                found[kind] = CleanupScanner.scan(kind, olderThan: cutoff)
            }
            let worktrees = CleanupScanner.findWorktrees(workingDirectories: directories)
            let total = CleanupScanner.directorySize(CleanupScanner.claudeDir)
            return (found, worktrees, total)
        }.value

        // Ignora resultados de uma varredura antiga (ex.: usuário trocou o filtro no meio).
        guard generation == scanGeneration else { return }
        categories = result.0
        worktrees = result.1
        claudeFolderBytes = result.2
        isScanning = false
        lastScan = Date()
    }

    func clean(_ kind: CleanupKind) async {
        guard let category = categories[kind], !category.files.isEmpty else { return }
        busyItems.insert(kind.rawValue)
        // Contabiliza o custo dos logs antes de apagá-los, para o histórico não perder nada.
        await ledger.refresh(saveNow: true)
        let freed = await Task.detached(priority: .userInitiated) { CleanupScanner.delete(category) }.value
        busyItems.remove(kind.rawValue)
        lastMessage = "\(kind.title): \(Format.bytes(freed)) liberados"
        await scanCleanup()
    }

    /// Limpa todas as categorias, menos o histórico de sessões (que afeta o /resume).
    func cleanSafe() async {
        var total: Int64 = 0
        await ledger.refresh(saveNow: true)
        for kind in CleanupKind.allCases where kind != .sessions {
            guard let category = categories[kind], !category.files.isEmpty else { continue }
            busyItems.insert(kind.rawValue)
            total += await Task.detached(priority: .userInitiated) { CleanupScanner.delete(category) }.value
            busyItems.remove(kind.rawValue)
        }
        lastMessage = "\(Format.bytes(total)) liberados"
        await scanCleanup()
    }

    func remove(_ worktree: WorktreeInfo) async {
        busyItems.insert(worktree.id)
        await ledger.refresh(saveNow: true)
        let freed = await Task.detached(priority: .userInitiated) { CleanupScanner.removeWorktree(worktree) }.value
        busyItems.remove(worktree.id)
        lastMessage = freed > 0
            ? "Worktree \(worktree.path.lastPathComponent) removido: \(Format.bytes(freed))"
            : "Não foi possível remover \(worktree.path.lastPathComponent)"
        await scanCleanup()
    }
}

private enum DefaultsKey {
    static let dailyGoal = "dailyGoal"
    static let monthlyGoal = "monthlyGoal"
    static let sentAlerts = "sentBudgetAlerts"
    static let autoCleanEnabled = "autoCleanEnabled"
    static let autoCleanFrequency = "autoCleanFrequency"
    static let autoCleanAge = "autoCleanAge"
    static let autoCleanKinds = "autoCleanKinds"
    static let lastAutoClean = "lastAutoClean"
}

extension NotchStore {
    fileprivate func goalDidChange(_ value: Double, key: String) {
        persist(max(value, 0), forKey: key)
        // Pede permissão de notificação só quando a pessoa passa a usar metas.
        if value > 0, persistsSettings { requestNotificationPermission() }
    }

    fileprivate func requestNotificationPermission() {
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    /// Notifica ao chegar em 80% e em 100% de cada meta, uma vez por período e nível.
    fileprivate func checkBudgets(now: Date = .now) {
        let defaults = UserDefaults.standard
        var sent = defaults.stringArray(forKey: DefaultsKey.sentAlerts) ?? []
        let checks: [(BudgetPeriod, spent: Double, goal: Double)] = [
            (.day, snapshot.today.cost, dailyGoal),
            (.month, snapshot.monthToDate, monthlyGoal),
        ]
        for (period, spent, goal) in checks {
            let level = Budget.level(spent: spent, goal: goal)
            guard level != .ok else { continue }
            let key = Budget.alertKey(period, level: level, now: now)
            guard !sent.contains(key) else { continue }
            sent.append(key)
            // Quem já passou da meta não precisa do aviso de 80% depois.
            if level == .over { sent.append(Budget.alertKey(period, level: .warning, now: now)) }
            Notifier.post(id: key, title: Self.alertTitle(period, level), body: alertBody(period, spent: spent, goal: goal))
        }
        persist(Array(sent.suffix(60)), forKey: DefaultsKey.sentAlerts)
    }

    private static func alertTitle(_ period: BudgetPeriod, _ level: BudgetLevel) -> String {
        switch (period, level) {
        case (.day, .over): "Meta diária atingida"
        case (.day, _): "80% da meta diária"
        case (.month, .over): "Meta do mês atingida"
        case (.month, _): "80% da meta do mês"
        }
    }

    private func alertBody(_ period: BudgetPeriod, spent: Double, goal: Double) -> String {
        switch period {
        case .day:
            "\(Format.cost(spent)) de \(Format.cost(goal)) hoje."
        case .month:
            "\(Format.cost(spent)) de \(Format.cost(goal)) este mês. No ritmo atual: \(Format.cost(monthProjection)) no fim do mês."
        }
    }
}

/// Envia notificações locais do macOS.
nonisolated enum Notifier {
    static func post(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}

/// Formatação compacta para o espaço apertado do notch.
nonisolated enum Format {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static let locale = Locale(identifier: "pt_BR")

    /// "US$ 147,32"; a partir de US$ 100 sem centavos ("US$ 4.723").
    static func cost(_ value: Double) -> String {
        let digits = value >= 100 ? 0 : 2
        return value.formatted(.currency(code: "USD").locale(locale).precision(.fractionLength(digits)))
    }

    /// "175 mi", "6,6 bi".
    static func tokens(_ value: Int) -> String {
        value.formatted(.number.notation(.compactName).locale(locale).precision(.significantDigits(1...3)))
    }

    private static func dateFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = format
        return formatter
    }

    private static let dayMonthFormatter = dateFormatter("d MMM")
    private static let weekdayFormatter = dateFormatter("EEE, d MMM")

    /// "16 dez" (sem o ponto da abreviação).
    static func dayMonth(_ date: Date) -> String {
        dayMonthFormatter.string(from: date).replacingOccurrences(of: ".", with: "")
    }

    /// "ter, 22 dez".
    static func weekdayDayMonth(_ date: Date) -> String {
        weekdayFormatter.string(from: date).replacingOccurrences(of: ".", with: "")
    }

    /// "1 h 12 min", "45 min".
    static func duration(_ interval: TimeInterval) -> String {
        let minutes = Int((interval / 60).rounded(.up))
        let hours = minutes / 60
        if hours == 0 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(minutes % 60) min"
    }

    static func integer(_ value: Int) -> String {
        value.formatted(.number.locale(locale))
    }

    /// Variação percentual inteira; nil quando não há base (período anterior zerado).
    static func change(_ current: Double, from previous: Double) -> Int? {
        guard previous > 0.005 else { return nil }
        return Int(((current - previous) / previous * 100).rounded())
    }
}
