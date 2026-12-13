import SwiftUI

/// Backs the Updates and Startup sub-tabs with real system data:
/// Homebrew casks for updates, launch agents + login items for startup.
@MainActor
final class UpdatesStartupViewModel: ObservableObject {
    // MARK: Updates

    @Published var updatesPhase: Phase = .idle
    @Published var outdatedCasks: [HomebrewCaskUpdate] = []
    @Published var installedCaskNames: [String] = []
    @Published var brewMissing = false
    @Published var upgradingCask: String?
    @Published var lastUpgradeResult: String?

    // MARK: Startup

    @Published var startupPhase: Phase = .idle
    @Published var userAgents: [LaunchAgentInfo] = []
    @Published var systemAgents: [LaunchAgentInfo] = []
    @Published var loginItems: [LoginItemInfo] = []
    @Published var loginItemsUnavailable = false
    @Published var loginItemsErrorCode = 0

    enum Phase: Equatable {
        case idle, loading, loaded, failed(String)
    }

    private let client: SparkCleanClient
    private var upgradeTasks: [String: Task<Void, Never>] = [:]

    init(client: SparkCleanClient) {
        self.client = client
    }

    // MARK: Loading

    func loadUpdatesIfNeeded() {
        guard updatesPhase == .idle else { return }
        loadUpdates()
    }

    func loadUpdates() {
        updatesPhase = .loading
        lastUpgradeResult = nil
        Task { [weak self] in
            guard let self else { return }
            guard SparkCleanClient.findBrew() != nil else {
                brewMissing = true
                outdatedCasks = []
                updatesPhase = .loaded
                return
            }
            brewMissing = false
            do {
                async let outdated = client.outdatedCasks()
                async let installed = client.installedCasks()
                let (outdatedList, installedList) = try await (outdated, installed)
                outdatedCasks = outdatedList
                installedCaskNames = installedList
                updatesPhase = .loaded
            } catch {
                outdatedCasks = []
                updatesPhase = .failed(String(describing: error))
            }
        }
    }

    /// `brew upgrade --cask <name>` with the CLI stream shown live in a
    /// popup sheet. The sheet binding is provided by the caller.
    func upgradeWithStream(_ cask: HomebrewCaskUpdate, showSheet: @escaping () -> Void) {
        guard upgradeTasks[cask.name] == nil else { return }
        upgradingCask = cask.name
        upgradeLog = []
        upgradeCaskName = cask.name
        upgradeFinished = false
        upgradeExitCode = nil
        showSheet()
        upgradeTasks[cask.name] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.upgradeTasks[cask.name] = nil
                self.upgradingCask = nil
            }
            do {
                let stream = try client.upgradeCaskStream(named: cask.name)
                for try await line in stream {
                    appendUpgradeLog(line)
                }
                // streamLines finishes with a nonZeroExit throw on failure;
                // reaching here means exit 0 (or clean termination).
                await MainActor.run {
                    self.upgradeExitCode = 0
                    self.upgradeFinished = true
                    SparkCleanPreferences.shared.cleanWatchOptimizeCount += 1
                    self.loadUpdates()
                }
            } catch ProcessError.nonZeroExit(let code, _) {
                await MainActor.run {
                    self.upgradeExitCode = Int(code)
                    self.upgradeFinished = true
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.upgradeExitCode = nil
                    self.upgradeFinished = true
                }
            } catch {
                appendUpgradeLog("✗ \(error.localizedDescription)")
                await MainActor.run {
                    self.upgradeExitCode = -1
                    self.upgradeFinished = true
                }
            }
        }
    }

    @Published var upgradeLog: [String] = []
    @Published var upgradeCaskName: String?
    @Published var upgradeFinished = false
    @Published var upgradeExitCode: Int?

    private func appendUpgradeLog(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.upgradeLog.append(trimmed)
            if self.upgradeLog.count > 500 {
                self.upgradeLog.removeFirst(self.upgradeLog.count - 500)
            }
        }
    }

    /// Cancel the running upgrade from the sheet.
    func cancelUpgrade() {
        if let name = upgradeCaskName {
            upgradeTasks[name]?.cancel()
        }
    }

    @Published var agentError: String?

    func loadStartupIfNeeded() {
        guard startupPhase == .idle else { return }
        loadStartup()
    }

    func loadStartup() {
        startupPhase = .loading
        Task { [weak self] in
            guard let self else { return }
            // Launch agents are parsed natively — fast and no TCC prompt.
            let overrides = (try? await LaunchAgentControl().overrides()) ?? [:]
            userAgents = LaunchAgentControl.applying(overrides, to: SparkCleanClient.userLaunchAgents())
            systemAgents = LaunchAgentControl.applying(overrides, to: SparkCleanClient.systemLaunchAgents())
            // Login items need AppleScript (System Events); may be denied.
            let login = await Self.readLoginItems()
            loginItems = login.items
            loginItemsUnavailable = login.errorCode != nil
            loginItemsErrorCode = login.errorCode ?? 0
            startupPhase = .loaded
        }
    }

    /// Turn a launch agent on or off, then show what launchd actually recorded.
    func setAgent(_ agent: LaunchAgentInfo, enabled: Bool) {
        Task { [weak self] in
            guard let self else { return }
            let control = LaunchAgentControl()
            do {
                try await control.setDisabled(!enabled, label: agent.label)
                let overrides = try await control.overrides()
                userAgents = LaunchAgentControl.applying(overrides, to: userAgents)
                systemAgents = LaunchAgentControl.applying(overrides, to: systemAgents)
            } catch {
                agentError = error.localizedDescription
            }
        }
    }

    /// Reads classic login items (name + app path) via System Events.
    /// Requires NSAppleEventsUsageDescription in Info.plist; without it macOS
    /// denies the Apple Event silently with error -1743.
    private static func readLoginItems() async -> (items: [LoginItemInfo], errorCode: Int?) {
        // One "name<tab>path" line per item: a list result has no string value.
        let source = """
        tell application "System Events"
            set out to ""
            repeat with anItem in login items
                set out to out & (name of anItem) & tab & (path of anItem) & linefeed
            end repeat
            return out
        end tell
        """
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var error: NSDictionary?
                guard let output = osascript(source, error: &error) else {
                    // -1743 = the user or system denied the Apple Event.
                    let code = (error?[NSAppleScript.errorNumber] as? Int) ?? 0
                    continuation.resume(returning: ([], code))
                    return
                }
                continuation.resume(returning: (parseLoginItems(output), nil))
            }
        }
    }

    nonisolated static func parseLoginItems(_ output: String) -> [LoginItemInfo] {
        output.split(whereSeparator: \.isNewline).map { line in
            let fields = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                .map(String.init)
            let path = fields.count > 1 && fields[1] != "missing value" ? fields[1] : ""
            return LoginItemInfo(name: fields[0], path: path)
        }
    }

    private nonisolated static func osascript(_ source: String, error: inout NSDictionary?) -> String? {
        let script = NSAppleScript(source: source)
        let result = script?.executeAndReturnError(&error)
        return result?.stringValue
    }
}
