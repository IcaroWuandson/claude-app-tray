import Charts
import SwiftUI

enum TrayTab: String, CaseIterable, Identifiable {
    case usage = "Uso"
    case cleanup = "Limpeza"
    var id: String { rawValue }
}

/// Conteúdo do popover da barra de menus.
struct TrayView: View {
    let store: NotchStore
    @State private var tab: TrayTab

    init(store: NotchStore, tab: TrayTab = .usage) {
        self.store = store
        _tab = State(initialValue: tab)
    }
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Seção", selection: $tab) {
                    ForEach(TrayTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                Spacer()

                Button {
                    Task {
                        await store.refreshUsage()
                        await store.scanCleanup()
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .symbolEffect(.rotate, isActive: store.isRefreshingUsage || store.isScanning)
                }
                .buttonStyle(.borderless)
                .help("Atualizar")
                .accessibilityLabel("Atualizar")

                Menu {
                    Toggle("Abrir ao iniciar sessão", isOn: Bindable(store).launchAtLogin)
                    Button("Ajustes…") {
                        // App de barra de menus: sem ativar, a janela abre atrás das outras.
                        NSApp.activate()
                        openSettings()
                    }
                    .keyboardShortcut(",")
                    Divider()
                    Button("Sair") { NSApp.terminate(nil) }
                        .keyboardShortcut("q")
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Mais opções")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            switch tab {
            case .usage: UsageView(store: store)
            case .cleanup: CleanupView(store: store)
            }
        }
        .frame(width: 440, height: 600)
        .environment(\.locale, Format.locale)
    }
}

// MARK: - Uso

struct UsageView: View {
    let store: NotchStore
    /// Período das listas de modelos e projetos.
    @State private var listPeriod: PeriodStat.Kind = .month
    /// Linha aberta no detalhe; nil mostra o resumo.
    @State private var selected: Breakdown?

    var body: some View {
        let snap = store.snapshot
        if let selected {
            BreakdownDetailView(store: store, item: selected, period: listPeriod) { self.selected = nil }
        } else if !store.hasLoadedUsage {
            ProgressView("Lendo os logs do Claude Code…")
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if store.hasGoals {
                        GroupBox("Metas") { GoalsView(store: store) }
                    }

                    GroupBox {
                        // Hoje e bloco atual em cima; 7 e 30 dias embaixo.
                        Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 14) {
                            GridRow {
                                if let today = snap.period(.today) { MetricView(period: today) }
                                BlockView(block: snap.block)
                            }
                            GridRow {
                                if let week = snap.period(.week) { MetricView(period: week) }
                                if let month = snap.period(.month) { MetricView(period: month) }
                            }
                        }
                        .padding(6)
                    }

                    GroupBox("Custo por dia") {
                        DailyCostChart(days: snap.daily)
                            .padding(.top, 4)
                    }

                    Picker("Período das listas", selection: $listPeriod) {
                        ForEach([PeriodStat.Kind.today, .week, .month], id: \.self) { Text($0.shortLabel).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    let lists = snap.breakdowns[listPeriod] ?? BreakdownSet()
                    let total = snap.period(listPeriod)?.totals.cost ?? 0

                    GroupBox("Modelos · \(listPeriod.shortLabel)") {
                        BreakdownList(items: lists.models, total: total) { selected = $0 }
                    }

                    GroupBox("Projetos · \(listPeriod.shortLabel)") {
                        BreakdownList(items: lists.projects, total: total) { selected = $0 }
                    }

                    Text("Desde o início: \(Format.cost(snap.allTime.cost)) em \(Format.tokens(snap.allTime.tokens)) tokens. Preço de API; no plano Pro/Max você não paga por token.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
            }
        }
    }
}

struct MetricView: View {
    let period: PeriodStat

    /// Custo é métrica em que "menos é melhor": alta em vermelho, queda em verde.
    private var change: (text: String, symbol: String, style: Color)? {
        let current = period.totals.cost
        if current < 0.005, period.previousCost < 0.005 { return nil }
        guard let change = Format.change(current, from: period.previousCost) else {
            return ("sem base de comparação", "minus", .secondary)
        }
        if change == 0 { return ("estável \(period.comparison)", "minus", .secondary) }
        return ("\(abs(change))% \(period.comparison)",
                change > 0 ? "arrow.up.right" : "arrow.down.right",
                change > 0 ? .red : .green)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(period.label, systemImage: period.symbol)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(Format.cost(period.totals.cost))
                .font(.title2.weight(.semibold))
                .monospacedDigit()
            Text("\(Format.tokens(period.totals.tokens)) tokens · \(Format.integer(period.totals.messages)) resp.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let change {
                Label(change.text, systemImage: change.symbol)
                    .font(.caption)
                    .foregroundStyle(change.style)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Progresso das metas de gasto (só as que estão definidas).
struct GoalsView: View {
    let store: NotchStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.dailyGoal > 0 {
                GoalGauge(title: BudgetPeriod.day.title, spent: store.snapshot.today.cost,
                          goal: store.dailyGoal, level: store.dailyLevel)
            }
            if store.monthlyGoal > 0 {
                GoalGauge(title: BudgetPeriod.month.title, spent: store.snapshot.monthToDate,
                          goal: store.monthlyGoal, level: store.monthlyLevel)
                Text("No ritmo atual: \(Format.cost(store.monthProjection)) no fim do mês")
                    .font(.caption)
                    .foregroundStyle(store.monthProjection > store.monthlyGoal ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .monospacedDigit()
            }
        }
        .padding(6)
    }
}

struct GoalGauge: View {
    let title: String
    let spent: Double
    let goal: Double
    let level: BudgetLevel

    private var tint: Color {
        switch level {
        case .ok: .accentColor
        case .warning: .orange
        case .over: .red
        }
    }

    var body: some View {
        Gauge(value: min(spent, goal), in: 0...goal) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Format.cost(spent)) de \(Format.cost(goal))")
                    .foregroundStyle(level == .ok ? .secondary : tint)
                    .monospacedDigit()
            }
            .font(.subheadline)
        }
        .tint(tint)
        .accessibilityValue("\(Int((spent / goal * 100).rounded())) por cento da meta")
    }
}

/// Bloco de 5 h do plano: custo, quando renova e o ritmo de gasto.
struct BlockView: View {
    let block: UsageBlock?

    var body: some View {
        // Atualiza a contagem regressiva a cada minuto, sem esperar o refresh dos logs.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 2) {
                Label("Bloco atual", systemImage: "clock")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let block, now < block.end {
                    Text(Format.cost(block.cost))
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                    Text("renova às \(block.end.formatted(date: .omitted, time: .shortened)) · faltam \(Format.duration(block.remaining(at: now)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    ProgressView(value: block.progress(at: now))
                        .controlSize(.mini)
                        .padding(.vertical, 2)
                    Text("\(Format.cost(block.burnRate(at: now)))/h · fim ≈ \(Format.cost(block.projectedCost(at: now)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    Text("Nenhum bloco ativo")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text("O próximo começa na sua próxima mensagem.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Custo diário dos últimos 14 dias; passar o mouse destaca o dia e mostra o valor.
struct DailyCostChart: View {
    let days: [DayCost]
    @State private var hoveredDay: Date?

    private var hovered: DayCost? {
        guard let hoveredDay else { return nil }
        return days.first { Calendar.current.isDate($0.day, inSameDayAs: hoveredDay) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(hovered.map { "\(Format.weekdayDayMonth($0.day)): \(Format.cost($0.cost)) · \(Format.tokens($0.tokens)) tokens" }
                 ?? "Últimos 14 dias")
                .font(.caption)
                .foregroundStyle(hovered == nil ? .secondary : .primary)
                .monospacedDigit()

            Chart(days) { day in
                BarMark(
                    x: .value("Dia", day.day, unit: .day),
                    y: .value("Custo", day.cost)
                )
                .foregroundStyle(.tint)
                .opacity(hovered == nil || hovered?.id == day.id ? 1 : 0.4)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 3)) { value in
                    AxisValueLabel {
                        if let date = value.as(Date.self) { Text(Format.dayMonth(date)) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let cost = value.as(Double.self) { Text(Format.cost(cost)) }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                let originX = proxy.plotFrame.map { geometry[$0].minX } ?? 0
                                hoveredDay = proxy.value(atX: location.x - originX, as: Date.self)
                            case .ended:
                                hoveredDay = nil
                            }
                        }
                }
            }
            .frame(height: 130)
            .accessibilityLabel("Gráfico de custo diário dos últimos 14 dias")
        }
    }
}

/// Lista com participação no total e barra de progresso nativa.
struct BreakdownList: View {
    let items: [Breakdown]
    let total: Double
    /// Com ação, cada linha vira um botão que abre o detalhe.
    var onSelect: ((Breakdown) -> Void)? = nil

    var body: some View {
        let shown = Array(items.prefix(5))
        let maxCost = shown.map(\.cost).max() ?? 0
        VStack(alignment: .leading, spacing: 8) {
            if shown.isEmpty {
                Text("Sem uso no período")
                    .foregroundStyle(.secondary)
            }
            ForEach(shown) { item in
                if let onSelect {
                    Button { onSelect(item) } label: { row(item, maxCost: maxCost, showsChevron: true) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Abre o detalhe")
                } else {
                    row(item, maxCost: maxCost, showsChevron: false)
                }
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ item: Breakdown, maxCost: Double, showsChevron: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if total > 0 {
                    Text("\(Int((item.cost / total * 100).rounded()))%")
                        .foregroundStyle(.secondary)
                }
                Text(Format.cost(item.cost))
                    .frame(minWidth: 64, alignment: .trailing)
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .monospacedDigit()
            ProgressView(value: item.cost, total: max(maxCost, 0.0001))
                .progressViewStyle(.linear)
                .controlSize(.small)
        }
        .contentShape(Rectangle())
        .help(item.paths.isEmpty ? item.name : item.paths.joined(separator: "\n"))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Limpeza

/// O que está esperando confirmação no diálogo do sistema.
enum PendingCleanup {
    case category(CleanupKind)
    case worktree(WorktreeInfo)
    case all
}

struct CleanupView: View {
    let store: NotchStore
    @State private var pending: PendingCleanup?

    var body: some View {
        Form {
            Section {
                LabeledContent("Pasta ~/.claude", value: Format.bytes(store.claudeFolderBytes))
                Picker("Apagar arquivos com mais de", selection: Bindable(store).ageFilter) {
                    ForEach(AgeFilter.allCases) { Text($0.longTitle).tag($0) }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.isScanning ? "Escaneando…" : "Dá para liberar \(Format.bytes(store.reclaimableBytes)) com esse filtro.")
                    if store.autoCleanEnabled {
                        Label(store.autoCleanStatus, systemImage: "sparkles")
                    }
                }
                .foregroundStyle(.secondary)
            }

            Section("Arquivos do Claude Code") {
                ForEach(CleanupKind.allCases) { kind in
                    CleanupRow(
                        title: kind.title,
                        detail: kind.detail,
                        symbol: kind.symbol,
                        bytes: store.categories[kind]?.bytes ?? 0,
                        isBusy: store.busyItems.contains(kind.rawValue),
                        warning: nil
                    ) { pending = .category(kind) }
                }
            }

            Section("Worktrees") {
                if store.worktrees.isEmpty {
                    Text(store.isScanning ? "Procurando…" : "Nenhum worktree do Claude nos seus projetos.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.worktrees) { worktree in
                    CleanupRow(
                        title: "\(worktree.repository.lastPathComponent) / \(worktree.path.lastPathComponent)",
                        detail: [worktree.branch, worktree.modified.map { "alterado \($0.formatted(.relative(presentation: .named)))" }]
                            .compactMap { $0 }.joined(separator: " · "),
                        symbol: "arrow.triangle.branch",
                        bytes: worktree.bytes,
                        isBusy: store.busyItems.contains(worktree.id),
                        warning: worktree.isDirty ? "Alterações não commitadas" : nil
                    ) { pending = .worktree(worktree) }
                }
            }

            Section {
                Button("Limpar tudo, menos sessões…", role: .destructive) { pending = .all }
                    .disabled(store.isScanning || store.reclaimableBytes == 0)
            } footer: {
                Text(store.lastMessage ?? "O custo dos logs é guardado antes de apagar: o histórico não se perde.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(dialogTitle, isPresented: isConfirming, titleVisibility: .visible, presenting: pending) { action in
            Button("Apagar", role: .destructive) { perform(action) }
            Button("Cancelar", role: .cancel) {}
        } message: { action in
            Text(dialogMessage(for: action))
        }
    }

    private var isConfirming: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    private var dialogTitle: String {
        switch pending {
        case .category(let kind): "Apagar \(kind.title.lowercased())?"
        case .worktree(let worktree): "Remover o worktree \(worktree.path.lastPathComponent)?"
        case .all: "Limpar tudo, menos sessões?"
        case nil: ""
        }
    }

    private func dialogMessage(for action: PendingCleanup) -> String {
        switch action {
        case .category(let kind):
            "\(Format.bytes(store.categories[kind]?.bytes ?? 0)) serão apagados de vez, sem passar pelo Lixo."
        case .worktree(let worktree):
            worktree.isDirty
                ? "Ele tem alterações não commitadas, que serão perdidas. \(Format.bytes(worktree.bytes)) serão liberados."
                : "\(Format.bytes(worktree.bytes)) serão liberados. O branch continua no repositório."
        case .all:
            "Apaga subagents, resultados de ferramentas, checkpoints e caches, sem passar pelo Lixo. As sessões ficam."
        }
    }

    private func perform(_ action: PendingCleanup) {
        Task {
            switch action {
            case .category(let kind): await store.clean(kind)
            case .worktree(let worktree): await store.remove(worktree)
            case .all: await store.cleanSafe()
            }
        }
    }
}

struct CleanupRow: View {
    let title: String
    let detail: String
    let symbol: String
    let bytes: Int64
    let isBusy: Bool
    let warning: String?
    let onClean: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            } icon: {
                Image(systemName: symbol)
            }
            Spacer()
            Text(Format.bytes(bytes))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                Button("Limpar", action: onClean)
                    .controlSize(.small)
                    .disabled(bytes == 0)
            }
        }
    }
}

extension AgeFilter {
    var longTitle: String {
        switch self {
        case .hour: "1 hora"
        case .day: "1 dia"
        case .week: "7 dias"
        case .month: "30 dias"
        }
    }
}

#Preview("Bloco atual") {
    let start = Calendar.current.dateInterval(of: .hour, for: .now)?.start.addingTimeInterval(-3600) ?? .now
    HStack(alignment: .top, spacing: 16) {
        BlockView(block: UsageBlock(start: start, cost: 18.4, tokens: 21_000_000, messages: 230,
                                    firstActivity: start.addingTimeInterval(600), lastActivity: .now))
        BlockView(block: nil)
    }
    .padding()
    .frame(width: 440)
}

#Preview("Metas") {
    GroupBox("Metas") {
        VStack(alignment: .leading, spacing: 10) {
            GoalGauge(title: "Hoje", spent: 12.3, goal: 20, level: .ok)
            GoalGauge(title: "Hoje", spent: 17.1, goal: 20, level: .warning)
            GoalGauge(title: "Este mês", spent: 612, goal: 500, level: .over)
        }
        .padding(6)
    }
    .padding()
    .frame(width: 440)
}
