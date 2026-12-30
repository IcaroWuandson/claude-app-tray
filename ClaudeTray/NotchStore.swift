import Foundation
import Observation
import ServiceManagement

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

    var reclaimableBytes: Int64 {
        categories.values.reduce(0) { $0 + $1.bytes } + worktrees.reduce(0) { $0 + $1.bytes }
    }

    private let ledger = UsageLedger()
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
        await ledger.refresh()
        snapshot = await ledger.snapshot()
        hasLoadedUsage = true
        isRefreshingUsage = false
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
        await ledger.refresh()
        let freed = await Task.detached(priority: .userInitiated) { CleanupScanner.delete(category) }.value
        busyItems.remove(kind.rawValue)
        lastMessage = "\(kind.title): \(Format.bytes(freed)) liberados"
        await scanCleanup()
    }

    /// Limpa todas as categorias, menos o histórico de sessões (que afeta o /resume).
    func cleanSafe() async {
        var total: Int64 = 0
        await ledger.refresh()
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
        await ledger.refresh()
        let freed = await Task.detached(priority: .userInitiated) { CleanupScanner.removeWorktree(worktree) }.value
        busyItems.remove(worktree.id)
        lastMessage = freed > 0
            ? "Worktree \(worktree.path.lastPathComponent) removido: \(Format.bytes(freed))"
            : "Não foi possível remover \(worktree.path.lastPathComponent)"
        await scanCleanup()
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
