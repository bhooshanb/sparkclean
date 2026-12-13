import SwiftUI

@MainActor
final class AppsViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case planning
        case complete(String)
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var apps: [AppInventoryItem] = []
    @Published var selectedApps: Set<String> = [] // by uninstall_name
    @Published var searchText = ""
    @Published var plan: UninstallPlan?
    /// Apps the current plan was built for.
    @Published var planApps: [AppInventoryItem] = []
    @Published var removalError: String?
    @Published var showConfirmation = false
    @Published var lastError: SparkCleanUserError?
    @Published var expandedApp: String?

    let client: SparkCleanClient
    private var loadTask: Task<Void, Never>?

    init(client: SparkCleanClient) {
        self.client = client
    }

    var filteredApps: [AppInventoryItem] {
        guard !searchText.isEmpty else { return apps }
        return apps.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
                || $0.bundleID.localizedCaseInsensitiveContains(searchText)
        }
    }

    var selectedItems: [AppInventoryItem] {
        apps.filter { selectedApps.contains($0.uninstallName) }
    }

    var selectedCount: Int { selectedItems.count }

    func loadIfNeeded() {
        guard phase == .idle, apps.isEmpty else { return }
        load()
    }

    func load() {
        loadTask?.cancel()
        phase = .loading
        lastError = nil
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let inventory = try await client.appInventory()
                guard !Task.isCancelled else { return }
                apps = inventory
                phase = inventory.isEmpty ? .loaded : .loaded
            } catch SparkCleanClient.SparkCleanClientError.cliNotFound {
                lastError = SparkCleanUserError(kind: .cliMissing)
                phase = .failed("Command-line tool not found")
            } catch {
                lastError = SparkCleanUserError(kind: .scanFailed(String(describing: error)))
                phase = .failed(String(describing: error))
            }
        }
    }

    func toggleSelection(_ app: AppInventoryItem) {
        if selectedApps.contains(app.uninstallName) {
            selectedApps.remove(app.uninstallName)
        } else {
            selectedApps.insert(app.uninstallName)
        }
    }

    /// Load the real dry-run plan for every selected app, then confirm (unless
    /// disabled in Settings).
    func requestRemove() {
        let items = selectedItems
        guard !items.isEmpty, phase != .planning else { return }
        planApps = items
        plan = nil
        removalError = nil
        phase = .planning
        Task { [weak self] in
            guard let self else { return }
            do {
                let fetched = try await client.uninstallPlan(apps: items)
                plan = fetched
                phase = .loaded
                if fetched.files.isEmpty && fetched.refusals.isEmpty {
                    removalError = "Mole did not report anything it can remove."
                } else if SparkCleanPreferences.shared.confirmBeforeUninstall
                            || !fetched.refusals.isEmpty {
                    showConfirmation = true
                } else {
                    performUninstall()
                }
            } catch {
                phase = .loaded
                removalError = String(describing: error)
            }
        }
    }

    /// Continue in Terminal, where Mole asks for the final confirmation.
    func performUninstall() {
        showConfirmation = false
        guard !planApps.isEmpty, plan?.files.isEmpty == false else { return }
        do {
            let script = try client.uninstallInTerminalScript(apps: planApps)
            guard NSWorkspace.shared.open(script) else {
                removalError = "Terminal could not be opened."
                return
            }
            selectedApps.removeAll()
            planApps = []
            phase = .complete("Confirm the uninstall in Terminal, then refresh this list.")
        } catch {
            removalError = String(describing: error)
        }
    }

    func dismissError() {
        phase = apps.isEmpty ? .idle : .loaded
    }
}
