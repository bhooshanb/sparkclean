import Foundation

/// Typed client over the real `mo` CLI.
/// Every destructive capability maps 1:1 to a Mole command; the app never
/// invents deletion logic of its own.
struct SparkCleanClient: Sendable {
    let runner: ProcessRunning
    var locator: SparkCleanLocator

    init(runner: ProcessRunning = FoundationProcessRunner(),
         locator: SparkCleanLocator = SparkCleanLocator()) {
        self.runner = runner
        self.locator = locator
    }

    /// Current locator reflecting the user's CLI path override from Settings.
    var effectiveLocator: SparkCleanLocator {
        var copy = locator
        let override = SparkCleanPreferences.shared.cliPathOverride
        copy.customPath = override.isEmpty ? nil : override
        return copy
    }

    enum SparkCleanClientError: Error, Equatable {
        case cliNotFound
        case invalidOutput(String)
        case unsupported(String)
    }

    // MARK: - Discovery

    func locate() throws -> SparkCleanLocatorResult {
        guard let found = effectiveLocator.locate() else { throw SparkCleanClientError.cliNotFound }
        return found
    }

    /// Fetch `mo --version` output, e.g. "Mole version 1.53.0".
    func version(of found: SparkCleanLocatorResult? = nil) async -> String? {
        let target = found ?? effectiveLocator.locate()
        guard let mo = target?.url.path else { return nil }
        guard let result = try? await runner.run(mo, arguments: ["--version"], timeout: 15) else {
            return nil
        }
        let trimmed = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Clean

    /// `mo clean --dry-run` — previews candidates and writes them to
    /// ~/.config/mole/clean-list.txt. Non-destructive.
    /// `includeSystem` asks for an administrator password first, so Mole also
    /// covers system caches and logs.
    func cleanDryRun(includeSystem: Bool = false) async throws -> CleanSummary {
        let (result, admin) = try await runClean(
            ["clean", "--dry-run"], includeSystem: includeSystem, timeout: 15 * 60)
        guard result.succeeded else {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        var parsed = CleanOutputParser.parse(result.stdout, dryRun: true)
        parsed.includesSystem = admin
        let listPath = NSString(string: "~/.config/mole/clean-list.txt").expandingTildeInPath
        if let list = try? String(contentsOfFile: listPath, encoding: .utf8) {
            parsed.sectionSizes = CleanOutputParser.previewSectionSizes(list)
        }
        // Enrich with the per-path preview list the CLI writes alongside.
        if parsed.paths.isEmpty, let paths = Self.readCleanPreviewList() {
            var summary = parsed
            summary.paths = paths
            return summary
        }
        return parsed
    }

    /// `mo clean` — real cleanup. The CLI validates, protects, whitelists, and
    /// logs every deletion itself; the app only presents the outcome.
    /// GPL-covered cleanup remains available without purchase or activation.
    func clean(includeSystem: Bool = false) async throws -> CleanSummary {
        let (result, admin) = try await runClean(
            ["clean"], includeSystem: includeSystem, timeout: 30 * 60)
        var summary = CleanOutputParser.parse(result.stdout, dryRun: false)
        summary.includesSystem = admin
        // An incomplete run exits non-zero after it has already removed files;
        // report what was done instead of discarding it.
        let partial = summary.cancelled && summary.totalBytes != nil
            && !result.timedOut && !result.wasCancelled
        guard result.succeeded || partial else {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        return summary
    }

    /// Runs `mo` with admin access when asked for and given, otherwise as usual.
    private func runClean(
        _ arguments: [String], includeSystem: Bool, timeout: TimeInterval
    ) async throws -> (ProcessResult, admin: Bool) {
        let mo = try locate().url.path
        if includeSystem {
            let session = AdminSession(runner: runner)
            if let result = try await session.run([mo] + arguments, timeout: timeout) {
                return (result, true)
            }
            try Task.checkCancellation()
        }
        return (try await runner.run(mo, arguments: arguments, timeout: timeout), false)
    }

    /// Mole's clean whitelist, with the installed Mole's defaults.
    func whitelist() -> MoleWhitelist {
        MoleWhitelist(defaults: effectiveLocator.locate().flatMap { MoleWhitelist.loadDefaults(mo: $0.url) })
    }

    // MARK: - Uninstall

    /// `mo uninstall --list` piped → JSON inventory.
    func appInventory() async throws -> [AppInventoryItem] {
        let mo = try locate().url.path
        let result = try await runner.run(mo, arguments: ["uninstall", "--list"], timeout: 5 * 60)
        guard result.succeeded else {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        guard let data = Self.firstJSONArray(in: result.stdout) else {
            if result.stdout.contains("No applications found") { return [] }
            throw SparkCleanClientError.invalidOutput("uninstall --list did not return JSON")
        }
        return try SparkCleanJSON.decode([AppInventoryItem].self, from: data)
    }

    /// `mo uninstall <names…> --dry-run` — the real file plan.
    /// The plan text is parsed from the CLI's own output; nothing is invented.
    func uninstallPlan(apps: [AppInventoryItem]) async throws -> UninstallPlan {
        let mo = try locate().url.path
        let result = try await runner.runWithStdin(
            mo,
            arguments: ["uninstall"] + apps.map(\.uninstallName) + ["--dry-run"],
            stdin: Data("y\n".utf8),
            timeout: 10 * 60)
        let plan = UninstallOutputParser.parse(result.stdout, dryRun: true)
        // Mole exits 1 when it refuses every app; that is an answer, not a failure.
        guard result.succeeded || !plan.refusals.isEmpty else {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        return plan
    }

    /// Shell script that runs `mo uninstall` in a real terminal. Mole refuses to
    /// remove anything unless a person confirms at its own prompt, so the app
    /// hands over to Terminal and never answers for them.
    static func uninstallScript(mo: String, names: [String]) -> String {
        func quoted(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let arguments = names.filter { !$0.hasPrefix("-") }.map(quoted).joined(separator: " ")
        return "#!/bin/sh\nrm -f \"$0\"\nclear\n\(quoted(mo)) uninstall \(arguments)\n"
    }

    func uninstallInTerminalScript(apps: [AppInventoryItem]) throws -> URL {
        let script = Self.uninstallScript(mo: try locate().url.path, names: apps.map(\.uninstallName))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SparkClean-uninstall-\(UUID().uuidString).command")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    // MARK: - Optimize

    /// `mo optimize --dry-run` — expand the task list without changes.
    ///
    /// Mole exits 1 when any task reports a `failed` outcome (see
    /// `optimize_outcomes_succeeded` in lib/optimize/outcomes.sh) — even for a
    /// dry run, which never modifies anything. A completed report with failed
    /// tasks is a valid result, so the failure threshold here only rejects
    /// runs that produced no parseable output at all.
    func optimizeDryRun() async throws -> OptimizeSummary {
        let mo = try locate().url.path
        let result = try await runner.run(mo, arguments: ["optimize", "--dry-run"], timeout: 15 * 60)
        guard !result.timedOut && !result.wasCancelled else {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        let summary = OptimizeOutputParser.parse(result.stdout, dryRun: true)
        // Exit 1 *with* task lines = completed pass with failed tasks (valid).
        // Exit 1 *without* any = the run itself broke (e.g. missing `bc`).
        if summary.tasks.isEmpty && result.exitCode != 0 {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        return summary
    }

    /// `mo optimize` — run maintenance. Sudo-needed tasks are skipped by the
    /// CLI itself when it cannot prompt; the app surfaces those skips.
    /// Like the dry run, Mole exits 1 if any task failed; the parsed summary
    /// carries those failures, so a full report is still returned.
    func optimize() async throws -> OptimizeSummary {
        let mo = try locate().url.path
        let result = try await runner.run(mo, arguments: ["optimize"], timeout: 30 * 60)
        guard !result.timedOut && !result.wasCancelled else {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        let summary = OptimizeOutputParser.parse(result.stdout, dryRun: false)
        if summary.tasks.isEmpty && result.exitCode != 0 {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        return summary
    }

    // MARK: - Analyze

    /// `mo analyze --json [path]` — the flag must precede the path.
    /// Tilde paths are expanded because Mole resolves paths literally.
    func analyze(path: String?) async throws -> AnalyzeReport {
        let mo = try locate().url.path
        var arguments = ["analyze", "--json"]
        if let path, !path.isEmpty {
            let expanded = (path as NSString).expandingTildeInPath
            arguments.append(expanded)
        }
        let result = try await runner.run(mo, arguments: arguments, timeout: 20 * 60)
        guard result.succeeded else {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        if let report = try? SparkCleanJSON.decode(AnalyzeReport.self, from: result.outputData) {
            return report
        }
        // Mole's analyze exits 0 even when the scan fails (e.g. missing path),
        // so a decode failure with stderr text means the scan itself failed.
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stderr.isEmpty {
            throw SparkCleanClientError.invalidOutput(stderr)
        }
        throw SparkCleanClientError.invalidOutput("analyze did not return valid JSON")
    }

    // MARK: - Status

    /// One-shot snapshot: `mo status --json`.
    func statusSnapshot() async throws -> MetricsSnapshot {
        let mo = try locate().url.path
        let result = try await runner.run(mo, arguments: ["status", "--json"], timeout: 60)
        guard result.succeeded else {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        guard let snapshot = try? SparkCleanJSON.decode(MetricsSnapshot.self, from: result.outputData) else {
            throw SparkCleanClientError.invalidOutput("status did not return valid JSON")
        }
        return snapshot.fillingGPUUsage(GPUUsageSampler.currentUsage())
    }

    /// NDJSON stream from the CLI's warm collector: `mo status --watch`.
    func statusWatch(interval: String = "2s") throws -> AsyncThrowingStream<MetricsSnapshot, Error> {
        let mo = try locate().url.path
        let stream = runner.streamLines(mo, arguments: ["status", "--watch", "--interval", interval])
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in stream {
                        if Task.isCancelled { break }
                        guard !line.isEmpty else { continue }
                        if let snapshot = try? SparkCleanJSON.decode(MetricsSnapshot.self, from: Data(line.utf8)) {
                            continuation.yield(snapshot.fillingGPUUsage(GPUUsageSampler.currentUsage()))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - History

    /// `mo history --json --limit N`.
    func history(limit: Int = 50) async throws -> HistoryReport {
        let mo = try locate().url.path
        let clampedLimit = max(1, min(limit, 200))
        let result = try await runner.run(
            mo, arguments: ["history", "--json", "--limit", "\(clampedLimit)"], timeout: 60)
        guard result.succeeded else {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        return try SparkCleanJSON.decode(HistoryReport.self, from: result.outputData)
    }

    // MARK: - Homebrew updates
    // Mole delegates cask updates to Homebrew; surface the same source of truth.

    /// Casks with available updates via `brew outdated --cask --json=v2`.
    /// HOMEBREW_NO_AUTO_UPDATE keeps brew from refreshing its whole catalog
    /// (the classic multi-minute hang inside GUI apps).
    func outdatedCasks() async throws -> [HomebrewCaskUpdate] {
        guard let brew = Self.findBrew() else { return [] }
        let result = try await runner.run(
            brew, arguments: ["outdated", "--cask", "--json=v2"],
            workingDirectory: nil, timeout: 120,
            environment: ["HOMEBREW_NO_AUTO_UPDATE": "1"])
        guard result.succeeded else {
            throw SparkCleanClientError.invalidOutput(stderrSummary(result))
        }
        guard let report = try? SparkCleanJSON.decode(HomebrewOutdatedReport.self, from: result.outputData) else {
            throw SparkCleanClientError.invalidOutput("brew outdated returned unparseable JSON")
        }
        return report.casks ?? []
    }

    /// All installed casks (name + version) for context in the Updates pane.
    func installedCasks() async throws -> [String] {
        guard let brew = Self.findBrew() else { return [] }
        let result = try await runner.run(
            brew, arguments: ["list", "--cask"],
            workingDirectory: nil, timeout: 60,
            environment: ["HOMEBREW_NO_AUTO_UPDATE": "1"])
        guard result.succeeded else { return [] }
        return result.stdout
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// `brew upgrade --cask <name>`; runs Homebrew itself, no reimplementation.
    /// HOMEBREW_NO_AUTO_UPDATE avoids the long catalog refresh that otherwise
    /// stalls GUI-invoked brew runs.
    func upgradeCask(named name: String) async throws -> ProcessResult {
        guard let brew = Self.findBrew() else {
            throw SparkCleanClientError.cliNotFound
        }
        return try await runner.run(
            brew, arguments: ["upgrade", "--cask", name],
            workingDirectory: nil, timeout: 30 * 60,
            environment: ["HOMEBREW_NO_AUTO_UPDATE": "1"])
    }

    /// Streaming variant: yields brew's stdout/stderr lines live while the
    /// upgrade runs, so the UI can show the real CLI output. Returns the exit
    /// status; environment mirrors upgradeCask.
    func upgradeCaskStream(named name: String) throws -> AsyncThrowingStream<String, Error> {
        guard let brew = Self.findBrew() else {
            throw SparkCleanClientError.cliNotFound
        }
        return runner.streamLines(
            brew, arguments: ["upgrade", "--cask", name],
            environment: ["HOMEBREW_NO_AUTO_UPDATE": "1"])
    }

    /// Locate the brew executable without shelling out to a login shell.
    static func findBrew() -> String? {
        let candidates = [
            "/opt/homebrew/bin/brew", // Apple Silicon
            "/usr/local/bin/brew", // Intel
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: - Startup (launch agents)

    /// User launch agents: parsed plists from ~/Library/LaunchAgents.
    static func userLaunchAgents() -> [LaunchAgentInfo] {
        let dir = NSString(string: "~/Library/LaunchAgents").expandingTildeInPath
        return launchAgents(inDirectory: dir)
    }

    /// Third-party system daemons (/Library/LaunchDaemons) are shown read-only
    /// with a note; they require administrator rights to modify.
    static func systemLaunchAgents() -> [LaunchAgentInfo] {
        return launchAgents(inDirectory: "/Library/LaunchAgents")
    }

    private static func launchAgents(inDirectory dir: String) -> [LaunchAgentInfo] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        return files
            .filter { $0.hasSuffix(".plist") }
            .sorted()
            .compactMap { file -> LaunchAgentInfo? in
                let path = dir + "/" + file
                guard let data = fm.contents(atPath: path),
                      let plist = try? PropertyListSerialization.propertyList(
                        from: data, options: [], format: nil) as? [String: Any]
                else {
                    return LaunchAgentInfo(path: path, label: (file as NSString).deletingPathExtension,
                                           program: nil, disabled: false)
                }
                let label = (plist["Label"] as? String) ?? (file as NSString).deletingPathExtension
                let program = (plist["Program"] as? String)
                    ?? ((plist["ProgramArguments"] as? [String])?.first)
                let disabled = (plist["Disabled"] as? Bool) ?? false
                return LaunchAgentInfo(path: path, label: label, program: program, disabled: disabled)
            }
    }

    // MARK: - Helpers

    private func stderrSummary(_ result: ProcessResult) -> String {
        let text = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return String(text.prefix(400)) }
        let out = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? "Command exited with code \(result.exitCode)" : String(out.prefix(400))
    }

    /// Extract the first JSON array or object from mixed output.
    static func firstJSONArray(in text: String) -> Data? {
        guard let start = text.firstIndex(where: { $0 == "[" || $0 == "{" }) else { return nil }
        return Data(String(text[start...]).utf8)
    }

    /// Read the dry-run preview list Mole writes to ~/.config/mole/clean-list.txt.
    /// Format: "path  # size" lines after the comment header.
    static func readCleanPreviewList() -> [String]? {
        let path = NSString(string: "~/.config/mole/clean-list.txt").expandingTildeInPath
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let paths = raw.split(separator: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
            return trimmed.components(separatedBy: "  # ").first.map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return paths
    }
}
