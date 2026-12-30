import Foundation

/// Tipos de lixo que o Claude Code deixa no disco.
nonisolated enum CleanupKind: String, CaseIterable, Sendable, Identifiable {
    case subagents, toolResults, sessions, fileHistory, caches

    var id: String { rawValue }

    var title: String {
        switch self {
        case .subagents: "Transcrições de subagents"
        case .toolResults: "Resultados de ferramentas"
        case .sessions: "Histórico de sessões"
        case .fileHistory: "Checkpoints de arquivos"
        case .caches: "Caches e snapshots"
        }
    }

    var detail: String {
        switch self {
        case .subagents: "Logs de agentes e workflows. Normalmente o maior vilão."
        case .toolResults: "Saídas grandes de ferramentas salvas em disco."
        case .sessions: "Some do /resume. O custo continua no histórico do app."
        case .fileHistory: "Pontos de restauração do /rewind."
        case .caches: "cache, paste-cache, shell-snapshots, debug."
        }
    }

    var symbol: String {
        switch self {
        case .subagents: "person.2.wave.2"
        case .toolResults: "hammer"
        case .sessions: "text.bubble"
        case .fileHistory: "clock.arrow.circlepath"
        case .caches: "archivebox"
        }
    }
}

nonisolated enum AgeFilter: Int, CaseIterable, Sendable, Identifiable {
    case hour = 0, day = 1, week = 7, month = 30

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .hour: "> 1 h"
        case .day: "> 1 dia"
        case .week: "> 7 dias"
        case .month: "> 30 dias"
        }
    }

    /// Nunca mexe em nada modificado na última hora (sessões ativas).
    func cutoff(from now: Date = Date()) -> Date {
        self == .hour ? now.addingTimeInterval(-3600) : now.addingTimeInterval(-Double(rawValue) * 86_400)
    }
}

nonisolated struct CleanupCategory: Sendable, Identifiable {
    var id: CleanupKind { kind }
    let kind: CleanupKind
    let bytes: Int64
    let files: [URL]
}

nonisolated struct WorktreeInfo: Sendable, Identifiable {
    var id: String { path.path }
    let path: URL
    let repository: URL
    let bytes: Int64
    let modified: Date?
    let branch: String?
    /// Tem mudanças não commitadas.
    let isDirty: Bool
}

nonisolated enum CleanupScanner {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let claudeDir = home.appendingPathComponent(".claude")

    private static let sizeKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey,
    ]

    // MARK: - Varredura

    static func scan(_ kind: CleanupKind, olderThan cutoff: Date) -> CleanupCategory {
        var files: [URL] = []
        var bytes: Int64 = 0

        func consider(_ url: URL) {
            guard let values = try? url.resourceValues(forKeys: sizeKeys), values.isRegularFile == true else { return }
            if let modified = values.contentModificationDate, modified > cutoff { return }
            files.append(url)
            bytes += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }

        switch kind {
        case .subagents, .toolResults, .sessions:
            for root in UsageLedger.projectRoots {
                let rootDepth = root.pathComponents.count
                walk(root) { url in
                    let relative = url.pathComponents.dropFirst(rootDepth)
                    switch kind {
                    case .subagents:
                        if relative.contains("subagents") { consider(url) }
                    case .toolResults:
                        if !relative.contains("subagents"), relative.contains("tool-results") || relative.contains("workflows") {
                            consider(url)
                        }
                    default:
                        // projects/<projeto>/<sessão>.jsonl
                        if relative.count == 2, url.pathExtension == "jsonl" { consider(url) }
                    }
                }
            }
        case .fileHistory:
            walk(claudeDir.appendingPathComponent("file-history"), consider)
        case .caches:
            for url in cacheRoots { walk(url, consider) }
        }
        return CleanupCategory(kind: kind, bytes: bytes, files: files)
    }

    static var cacheRoots: [URL] {
        ["cache", "paste-cache", "shell-snapshots", "debug"].map { claudeDir.appendingPathComponent($0) }
            + [home.appendingPathComponent("Library/Caches/claude-cli-nodejs")]
    }

    private static func walk(_ root: URL, _ visit: (URL) -> Void) {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(sizeKeys)) else { return }
        for case let url as URL in walker { visit(url) }
    }

    static func directorySize(_ url: URL) -> Int64 {
        var total: Int64 = 0
        walk(url) { file in
            guard let values = try? file.resourceValues(forKeys: sizeKeys), values.isRegularFile == true else { return }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    // MARK: - Exclusão

    /// Apaga de vez (não vai para o Lixo, senão o espaço não volta). Retorna os bytes liberados.
    static func delete(_ category: CleanupCategory) -> Int64 {
        let fm = FileManager.default
        var freed: Int64 = 0
        for url in category.files {
            let size = (try? url.resourceValues(forKeys: sizeKeys)).flatMap { $0.totalFileAllocatedSize ?? $0.fileSize } ?? 0
            if (try? fm.removeItem(at: url)) != nil { freed += Int64(size) }
        }
        let roots = category.kind == .fileHistory ? [claudeDir.appendingPathComponent("file-history")]
            : category.kind == .caches ? cacheRoots : UsageLedger.projectRoots
        roots.forEach(pruneEmptyDirectories)
        return freed
    }

    /// Remove pastas que ficaram vazias, sem apagar a raiz nem as pastas de projeto.
    private static func pruneEmptyDirectories(under root: URL) {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        let rootDepth = root.pathComponents.count
        var directories: [URL] = []
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            if url.pathComponents.count > rootDepth + 1 { directories.append(url) }
        }
        // Mais fundo primeiro, para esvaziar a árvore de baixo para cima.
        for dir in directories.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            if let contents = try? fm.contentsOfDirectory(atPath: dir.path), contents.isEmpty {
                try? fm.removeItem(at: dir)
            }
        }
    }

    // MARK: - Worktrees

    /// Procura `<repo>/.claude/worktrees/*` a partir dos diretórios onde o Claude já trabalhou.
    static func findWorktrees(workingDirectories: [String]) -> [WorktreeInfo] {
        let fm = FileManager.default
        var repositories = Set<String>()
        for directory in workingDirectories {
            var current = URL(fileURLWithPath: UsageLedger.repositoryPath(for: directory))
            // Sobe até a home: o cwd pode ser uma subpasta do repositório.
            while current.path.hasPrefix(home.path), current.path != home.path {
                if fm.fileExists(atPath: current.appendingPathComponent(".claude/worktrees").path) {
                    repositories.insert(current.path)
                }
                current.deleteLastPathComponent()
            }
        }

        var result: [WorktreeInfo] = []
        for repoPath in repositories {
            let repo = URL(fileURLWithPath: repoPath)
            let container = repo.appendingPathComponent(".claude/worktrees")
            let entries = (try? fm.contentsOfDirectory(at: container, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey])) ?? []
            for entry in entries where (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let branch = git(["-C", entry.path, "rev-parse", "--abbrev-ref", "HEAD"])
                let status = git(["-C", entry.path, "status", "--porcelain"])
                result.append(WorktreeInfo(
                    path: entry,
                    repository: repo,
                    bytes: directorySize(entry),
                    modified: (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                    branch: branch.status == 0 ? branch.output : nil,
                    isDirty: status.status == 0 && !status.output.isEmpty
                ))
            }
        }
        return result.sorted { $0.bytes > $1.bytes }
    }

    /// Remove o worktree pelo git (para não deixar registro órfão) e garante que a pasta sumiu.
    static func removeWorktree(_ worktree: WorktreeInfo) -> Int64 {
        _ = git(["-C", worktree.repository.path, "worktree", "remove", "--force", worktree.path.path])
        if FileManager.default.fileExists(atPath: worktree.path.path) {
            try? FileManager.default.removeItem(at: worktree.path)
        }
        _ = git(["-C", worktree.repository.path, "worktree", "prune"])
        return FileManager.default.fileExists(atPath: worktree.path.path) ? 0 : worktree.bytes
    }

    private static func git(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do { try process.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, output)
    }
}
