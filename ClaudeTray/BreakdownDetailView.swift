import AppKit
import SwiftUI

extension PeriodStat.Kind {
    /// Rótulo curto do seletor de período das listas.
    var shortLabel: String {
        switch self {
        case .today: "Hoje"
        case .week: "7 dias"
        case .month: "30 dias"
        }
    }
}

/// Detalhe de um projeto ou modelo: gráfico só dele, divisão e sessões mais caras.
struct BreakdownDetailView: View {
    let store: NotchStore
    let item: Breakdown
    let period: PeriodStat.Kind
    let onBack: () -> Void

    @State private var detail: BreakdownDetail?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Label("Voltar", systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)

                Spacer()

                Text(item.kind == .project ? "Projeto" : "Modelo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header

                    if let detail {
                        content(detail)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    }
                }
                .padding(14)
            }
        }
        // Recarrega quando o período muda ou quando chegam dados novos dos logs.
        .task(id: "\(item.id)|\(period)|\(store.snapshot.lastActivity?.timeIntervalSince1970 ?? 0)") {
            detail = await store.detail(for: item, period: period)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name)
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            if let detail {
                Text("\(Format.cost(detail.totals.cost)) · \(Format.tokens(detail.totals.tokens)) tokens · \(Format.integer(detail.totals.messages)) resp. · \(period.shortLabel)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ForEach(item.paths, id: \.self) { path in
                Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    @ViewBuilder
    private func content(_ detail: BreakdownDetail) -> some View {
        GroupBox("Custo por dia") {
            DailyCostChart(days: detail.daily)
                .padding(.top, 4)
        }

        GroupBox(item.kind == .project ? "Modelos · \(period.shortLabel)" : "Projetos · \(period.shortLabel)") {
            BreakdownList(items: detail.parts, total: detail.totals.cost)
        }

        GroupBox("Sessões mais caras · \(period.shortLabel)") {
            VStack(alignment: .leading, spacing: 10) {
                if detail.sessions.isEmpty {
                    Text("Nenhuma sessão registrada no período")
                        .foregroundStyle(.secondary)
                }
                ForEach(detail.sessions) { session in
                    SessionRow(session: session, showProject: item.kind == .model)
                }
                if detail.untrackedCost >= 0.01 {
                    Text("\(Format.cost(detail.untrackedCost)) em sessões antigas, de logs apagados antes do app guardar a sessão.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SessionRow: View {
    let session: SessionSummary
    let showProject: Bool

    private var title: String {
        let time = session.start.formatted(date: .omitted, time: .shortened)
        return "\(Format.weekdayDayMonth(session.start)) · \(time)"
    }

    private var subtitle: String {
        var parts = ["\(Format.duration(session.end.timeIntervalSince(session.start))) · \(Format.integer(session.messages)) resp."]
        if showProject, !session.project.isEmpty { parts.append(URL(fileURLWithPath: session.project).lastPathComponent) }
        return parts.joined(separator: " · ")
    }

    /// Retomar a sessão exige estar na mesma pasta em que ela rodou.
    private var resumeCommand: String {
        let quoted = "'" + session.project.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return session.project.isEmpty
            ? "claude --resume \(session.id)"
            : "cd \(quoted) && claude --resume \(session.id)"
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(Format.cost(session.cost))
                .monospacedDigit()

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(resumeCommand, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copiar comando para retomar a sessão no Terminal")
            .accessibilityLabel("Copiar comando para retomar a sessão")

            Button {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.project)
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .disabled(session.project.isEmpty || !FileManager.default.fileExists(atPath: session.project))
            .help("Mostrar a pasta no Finder")
            .accessibilityLabel("Mostrar a pasta no Finder")
        }
    }
}
