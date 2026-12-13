import SwiftUI

struct AppsView: View {
    @ObservedObject var viewModel: AppsViewModel
    @StateObject private var updatesModel: UpdatesStartupViewModel
    @State private var subTab: AppSubTab = .uninstall

    init(viewModel: AppsViewModel) {
        self.viewModel = viewModel
        _updatesModel = StateObject(wrappedValue: UpdatesStartupViewModel(client: viewModel.client))
    }

    var body: some View {
        VStack(spacing: 0) {
            SubTabBar(selection: $subTab)
            Divider().overlay(SparkCleanTheme.border)

            switch subTab {
            case .uninstall:
                UninstallPane(viewModel: viewModel)
            case .updates:
                UpdatesPane(viewModel: updatesModel)
            case .startup:
                StartupPane(viewModel: updatesModel)
            }
        }
        .background(SparkCleanTheme.background)
        .onAppear { viewModel.loadIfNeeded() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Apps")
    }
}

enum AppSubTab: String, CaseIterable, Identifiable {
    case uninstall = "Uninstall"
    case updates = "Updates"
    case startup = "Startup"
    var id: String { rawValue }
}

struct SubTabBar: View {
    @Binding var selection: AppSubTab

    var body: some View {
        HStack(spacing: 4) {
            ForEach(AppSubTab.allCases) { tab in
                Button {
                    selection = tab
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 12, weight: selection == tab ? .semibold : .regular))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            Group {
                                if selection == tab {
                                    Capsule().fill(SparkCleanTheme.fillSubtle)
                                }
                            }
                        )
                        .foregroundStyle(selection == tab ? SparkCleanTheme.textPrimary : SparkCleanTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == tab ? [.isSelected] : [])
            }
            Spacer()
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Apps sections")
    }
}

struct UninstallPane: View {
    @ObservedObject var viewModel: AppsViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search apps", text: $viewModel.searchText)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(SparkCleanTheme.fillSubtle))
                    .frame(maxWidth: 280)
                    .accessibilityLabel("Search installed applications")
                Spacer()
                Button {
                    viewModel.load()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Refresh app list")
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 12)

            switch viewModel.phase {
            case .idle, .loading:
                Spacer()
                ProgressView("Scanning installed applications…")
                    .controlSize(.large)
                Spacer()
            case .failed(let message):
                Spacer()
                ErrorStateView(error: viewModel.lastError ?? SparkCleanUserError(kind: .generic(message))) {
                    viewModel.load()
                }
                Spacer()
            case .loaded, .planning, .complete:
                if viewModel.filteredApps.isEmpty {
                    Spacer()
                    EmptyStateView(
                        icon: "shippingbox",
                        title: "No applications found",
                        message: "SparkClean did not find uninstallable apps on this Mac.")
                    Spacer()
                } else {
                    appList
                }
            }

            bottomBar
        }
        .sheet(isPresented: $viewModel.showConfirmation) {
            UninstallConfirmationSheet(viewModel: viewModel)
        }
        .alert(
            "Could not uninstall",
            isPresented: Binding(
                get: { viewModel.removalError != nil },
                set: { if !$0 { viewModel.removalError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.removalError ?? "")
        }
        .overlay {
            if case .complete(let message) = viewModel.phase {
                CompletionToast(message: message) {
                    viewModel.dismissError()
                }
            }
        }
    }

    private var appList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(viewModel.filteredApps, id: \.uninstallName) { app in
                    AppRow(
                        app: app,
                        isSelected: viewModel.selectedApps.contains(app.uninstallName),
                        isExpanded: viewModel.expandedApp == app.uninstallName,
                        onToggle: { viewModel.toggleSelection(app) },
                        onExpand: {
                            viewModel.expandedApp =
                                viewModel.expandedApp == app.uninstallName ? nil : app.uninstallName
                        })
                }
            }
            .padding(.horizontal, 36)
            .padding(.bottom, 16)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 14) {
            Text("\(viewModel.selectedCount) app\(viewModel.selectedCount == 1 ? "" : "s") selected")
                .font(.system(size: 13))
                .foregroundStyle(SparkCleanTheme.textSecondary)
            Spacer()
            if viewModel.phase == .planning {
                ProgressView()
                    .controlSize(.small)
                Text("Reading the uninstall plan…")
                    .font(.system(size: 12))
                    .foregroundStyle(SparkCleanTheme.textSecondary)
            }
            Button {
                viewModel.requestRemove()
            } label: {
                Text(viewModel.selectedCount > 0 ? "Remove \(viewModel.selectedCount)" : "Remove")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 8)
                    .background(
                        Capsule().fill(viewModel.selectedCount > 0 ? SparkCleanTheme.danger : SparkCleanTheme.fillSubtle))
                    .foregroundStyle(viewModel.selectedCount > 0 ? .white : SparkCleanTheme.textTertiary)
            }
            .buttonStyle(.plain)
            .disabled(viewModel.selectedCount == 0 || viewModel.phase == .planning)
            .keyboardShortcut(.return, modifiers: [])
            .accessibilityHint("Fetches the CLI uninstall plan, then asks for confirmation")
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 12)
        .background(SparkCleanTheme.panel)
    }
}

struct AppRow: View {
    let app: AppInventoryItem
    let isSelected: Bool
    let isExpanded: Bool
    let onToggle: () -> Void
    let onExpand: () -> Void

    @State private var appIcon: NSImage?

    var body: some View {
        SparkCleanCard(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Toggle(isOn: Binding(get: { isSelected }, set: { _ in onToggle() })) {
                        EmptyView()
                    }
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .accessibilityLabel("Select \(app.name) for removal")

                    if let appIcon {
                        Image(nsImage: appIcon)
                            .resizable()
                            .frame(width: 30, height: 30)
                            .cornerRadius(7)
                    } else {
                        Image(systemName: "app.dashed")
                            .frame(width: 30, height: 30)
                            .foregroundStyle(SparkCleanTheme.textTertiary)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(SparkCleanTheme.textPrimary)
                        Text(app.bundleID)
                            .font(SparkCleanTheme.mono)
                            .foregroundStyle(SparkCleanTheme.textTertiary)
                    }

                    Spacer()

                    if app.source == "Homebrew" {
                        Text("Homebrew")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(SparkCleanTheme.infoBlue.opacity(0.16)))
                            .foregroundStyle(SparkCleanTheme.infoBlue)
                    }

                    Text(app.size)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(SparkCleanTheme.textSecondary)
                        .frame(width: 80, alignment: .trailing)

                    Button {
                        onExpand()
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(SparkCleanTheme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Details for \(app.name)")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
                .onTapGesture { onExpand() }

                if isExpanded {
                    Divider().overlay(SparkCleanTheme.border)
                    VStack(alignment: .leading, spacing: 8) {
                        detailRow("Application", app.path)
                        detailRow("Bundle ID", app.bundleID)
                        detailRow("Uninstall name", app.uninstallName)
                        detailRow("Source", app.source)
                        detailRow("Reported size", app.size)
                        Text("Choose “Remove” to preview the exact file plan with mo uninstall --dry-run. The CLI keeps shared data when other installed apps still use it, and routes removal through the Trash unless told otherwise.")
                            .font(.system(size: 11))
                            .foregroundStyle(SparkCleanTheme.textTertiary)
                            .padding(.top, 4)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
            }
        }
        .onAppear { loadIcon() }
        .accessibilityElement(children: .contain)
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(SparkCleanTheme.textTertiary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(SparkCleanTheme.mono)
                .foregroundStyle(SparkCleanTheme.textSecondary)
                .textSelection(.enabled)
            Spacer()
        }
    }

    private func loadIcon() {
        guard appIcon == nil else { return }
        let path = app.path + "/Contents/Resources/AppIcon.icns"
        if let image = NSImage(contentsOfFile: path) {
            appIcon = image
            return
        }
        // Fall back to Workspace icon.
        DispatchQueue.global(qos: .utility).async {
            let icon = NSWorkspace.shared.icon(forFile: app.path)
            DispatchQueue.main.async {
                appIcon = icon
            }
        }
    }
}

struct UninstallConfirmationSheet: View {
    @ObservedObject var viewModel: AppsViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(SparkCleanTheme.caution)
                Text("Confirm Uninstall")
                    .font(.system(size: 17, weight: .bold))
            }

            if let plan = viewModel.plan {
                if !plan.files.isEmpty {
                    Text("Removing \(plan.appNames.map { "“\($0)”" }.joined(separator: ", ")). Terminal opens next, where Mole asks you to confirm. Files go to the Trash and can be recovered until it is emptied.")
                        .font(.system(size: 13))
                        .foregroundStyle(SparkCleanTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    SparkCleanCard {
                        VStack(alignment: .leading, spacing: 8) {
                            if let total = plan.totalSize {
                                summaryRow("Total size", total)
                            }
                            summaryRow("Files", "\(plan.files.count)")
                        }
                    }
                }

                ForEach(plan.refusals + plan.notes, id: \.self) { note in
                    Label(note, systemImage: "exclamationmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(SparkCleanTheme.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }

                SectionLabel(text: "Files to be removed")
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if plan.files.isEmpty {
                            Text("Nothing will be removed.")
                                .font(.system(size: 12))
                                .foregroundStyle(SparkCleanTheme.textTertiary)
                        }
                        ForEach(plan.files) { file in
                            HStack(alignment: .top) {
                                Image(systemName: "checkmark.circle")
                                    .font(.system(size: 10))
                                    .foregroundStyle(SparkCleanTheme.healthy)
                                    .padding(.top, 2)
                                Text(file.path)
                                    .font(SparkCleanTheme.mono)
                                    .textSelection(.enabled)
                                Spacer()
                                if let size = file.size {
                                    Text(size)
                                        .font(.system(size: 11, design: .rounded))
                                        .foregroundStyle(SparkCleanTheme.textTertiary)
                                }
                            }
                        }
                    }
                }
            } else {
                ProgressView("Loading the CLI uninstall plan…")
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Continue in Terminal", role: .destructive) {
                    dismiss()
                    viewModel.performUninstall()
                }
                .buttonStyle(.borderedProminent)
                .tint(SparkCleanTheme.danger)
                .disabled(viewModel.plan?.files.isEmpty != false)
            }
        }
        .padding(24)
        .frame(width: 560, height: 540)
        .background(SparkCleanTheme.panel)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Uninstall confirmation")
    }

    private func summaryRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.system(size: 13)).foregroundStyle(SparkCleanTheme.textSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(SparkCleanTheme.textPrimary)
        }
    }
}

// MARK: - Updates pane (real Homebrew data)

struct UpdatesPane: View {
    @ObservedObject var viewModel: UpdatesStartupViewModel
    @State private var showUpgradeSheet = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("App updates via Homebrew")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SparkCleanTheme.textPrimary)
                    Text("Cask updates use Homebrew, so this list reflects `brew outdated --cask` exactly.")
                        .font(.system(size: 11))
                        .foregroundStyle(SparkCleanTheme.textTertiary)
                }
                Spacer()
                Button {
                    viewModel.loadUpdates()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Refresh updates")
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 12)

            switch viewModel.updatesPhase {
            case .idle, .loading:
                Spacer()
                ProgressView("Checking Homebrew for outdated casks…")
                    .controlSize(.large)
                Spacer()
            case .failed(let message):
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 32))
                        .foregroundStyle(SparkCleanTheme.caution)
                    Text("Could not read Homebrew data")
                        .font(.system(size: 15, weight: .semibold))
                    Text(message)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(SparkCleanTheme.textTertiary)
                        .lineLimit(3)
                    Button("Retry") { viewModel.loadUpdates() }
                        .buttonStyle(.bordered)
                }
                Spacer()
            case .loaded:
                if viewModel.brewMissing {
                    Spacer()
                    EmptyStateView(
                        icon: "arrow.triangle.2.circlepath",
                        title: "Homebrew not installed",
                        message: "Install Homebrew to see and run cask updates here. Apps installed outside Homebrew update through their own mechanisms.")
                    Spacer()
                } else if viewModel.outdatedCasks.isEmpty {
                    Spacer()
                    EmptyStateView(
                        icon: "checkmark.circle.fill",
                        title: "Everything is up to date",
                        message: "No outdated Homebrew casks found.")
                    Spacer()
                } else {
                    updatesList
                }
            }

            if let result = viewModel.lastUpgradeResult {
                Divider().overlay(SparkCleanTheme.border)
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(SparkCleanTheme.infoBlue)
                    Text(result)
                        .font(.system(size: 12))
                        .foregroundStyle(SparkCleanTheme.textSecondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 10)
                .background(SparkCleanTheme.panel)
            }
        }
        .onAppear { viewModel.loadUpdatesIfNeeded() }
        .sheet(isPresented: $showUpgradeSheet) {
            CaskUpgradeSheet(viewModel: viewModel)
        }
    }

    private var updatesList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(viewModel.outdatedCasks) { cask in
                    UpdateRow(cask: cask, viewModel: viewModel) {
                        showUpgradeSheet = true
                    }
                }
            }
            .padding(.horizontal, 36)
            .padding(.bottom, 16)
        }
    }
}

/// Popup window showing the live `brew upgrade --cask` CLI output.
struct CaskUpgradeSheet: View {
    @ObservedObject var viewModel: UpdatesStartupViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if viewModel.upgradeFinished {
                    Image(systemName: viewModel.upgradeExitCode == 0
                          ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(viewModel.upgradeExitCode == 0
                                         ? SparkCleanTheme.healthy : SparkCleanTheme.danger)
                } else {
                    ProgressView().controlSize(.small)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle)
                        .font(.system(size: 15, weight: .bold))
                    Text("brew upgrade --cask \(viewModel.upgradeCaskName ?? "")")
                        .font(SparkCleanTheme.mono)
                        .foregroundStyle(SparkCleanTheme.textTertiary)
                }
                Spacer()
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(viewModel.upgradeLog.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(SparkCleanTheme.textSecondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(10)
                }
                .frame(minHeight: 180, maxHeight: 260)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.25)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SparkCleanTheme.border))
                .defaultScrollAnchor(.bottom)
                .onChange(of: viewModel.upgradeLog.count) { _, _ in
                    if let last = viewModel.upgradeLog.last {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
                .accessibilityLabel("Upgrade output log")
            }

            HStack {
                if viewModel.upgradeFinished {
                    Text(resultMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(viewModel.upgradeExitCode == 0
                                         ? SparkCleanTheme.healthy : SparkCleanTheme.caution)
                }
                Spacer()
                if !viewModel.upgradeFinished {
                    Button("Cancel", role: .cancel) {
                        viewModel.cancelUpgrade()
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                } else {
                    Button("Done") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .tint(SparkCleanTheme.accent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 520, height: 400)
        .background(SparkCleanTheme.panel)
        .interactiveDismissDisabled(!viewModel.upgradeFinished)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cask upgrade progress")
    }

    private var headerTitle: String {
        if viewModel.upgradeFinished {
            switch viewModel.upgradeExitCode {
            case 0: return "Update complete"
            case nil: return "Update cancelled"
            default: return "Update failed"
            }
        }
        return "Updating \(viewModel.upgradeCaskName ?? "")…"
    }

    private var resultMessage: String {
        switch viewModel.upgradeExitCode {
        case 0: return "\(viewModel.upgradeCaskName ?? "Cask") updated successfully."
        case nil: return "The upgrade was cancelled."
        default: return "brew exited with code \(viewModel.upgradeExitCode ?? -1) — see output above."
        }
    }
}

struct UpdateRow: View {
    let cask: HomebrewCaskUpdate
    @ObservedObject var viewModel: UpdatesStartupViewModel
    var onShowSheet: () -> Void = {}

    var body: some View {
        SparkCleanCard(padding: 0) {
            HStack(spacing: 12) {
                Image(systemName: "app.badge.arrow.down")
                    .font(.system(size: 15))
                    .foregroundStyle(SparkCleanTheme.accent)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(cask.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SparkCleanTheme.textPrimary)
                    HStack(spacing: 4) {
                        Text(cask.installedVersions?.last ?? "?")
                            .strikethrough()
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9))
                        Text(cask.currentVersion ?? "latest")
                            .foregroundStyle(SparkCleanTheme.healthy)
                    }
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(SparkCleanTheme.textTertiary)
                }
                Spacer()
                if cask.pinned == true {
                    Text("pinned")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(SparkCleanTheme.caution.opacity(0.16)))
                        .foregroundStyle(SparkCleanTheme.caution)
                }
                if viewModel.upgradingCask == cask.name {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Update") {
                        viewModel.upgradeWithStream(cask) { onShowSheet() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(SparkCleanTheme.accent)
                    .disabled(viewModel.upgradingCask != nil)
                    .accessibilityLabel("Update \(cask.name) to \(cask.currentVersion ?? "latest")")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}

// MARK: - Startup pane (real launch agents + login items)

struct StartupPane: View {
    @ObservedObject var viewModel: UpdatesStartupViewModel
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Login-time agents")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SparkCleanTheme.textPrimary)
                    Text("Switch an agent off to stop it starting at your next login. One that is running now keeps running.")
                        .font(.system(size: 11))
                        .foregroundStyle(SparkCleanTheme.textTertiary)
                }
                Spacer()
                Button {
                    viewModel.loadStartup()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Refresh login-time agents")
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 12)

            switch viewModel.startupPhase {
            case .idle, .loading:
                Spacer()
                ProgressView("Reading login-time agents…")
                    .controlSize(.large)
                Spacer()
            case .failed(let message):
                Spacer()
                Text(message)
                    .foregroundStyle(SparkCleanTheme.textSecondary)
                Spacer()
            case .loaded:
                launchAgentsList
            }
        }
        .onAppear { viewModel.loadStartupIfNeeded() }
        .alert("Could not change this agent", isPresented: Binding(
            get: { viewModel.agentError != nil },
            set: { if !$0 { viewModel.agentError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.agentError ?? "")
        }
    }

    private var launchAgentsList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "Your launch agents (~/Library/LaunchAgents)")
                if viewModel.userAgents.isEmpty { emptyNote("None.") }
                ForEach(viewModel.userAgents, id: \.path) { agent in
                    LaunchAgentRow(agent: agent) { viewModel.setAgent(agent, enabled: $0) }
                }

                SectionLabel(text: "All users (/Library/LaunchAgents) · switches apply to your account only")
                    .padding(.top, 10)
                if viewModel.systemAgents.isEmpty { emptyNote("None.") }
                ForEach(viewModel.systemAgents, id: \.path) { agent in
                    LaunchAgentRow(agent: agent) { viewModel.setAgent(agent, enabled: $0) }
                }

                HStack {
                    SectionLabel(text: "Login items")
                    Spacer()
                    Button("Manage in System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.top, 10)
                loginItemsList
            }
            .padding(.horizontal, 36)
            .padding(.bottom, 16)
        }
    }

    @ViewBuilder
    private var loginItemsList: some View {
        if viewModel.loginItemsUnavailable {
            emptyNote(viewModel.loginItemsErrorCode == -1743
                ? "macOS denied automation access to System Events. Allow SparkClean under Privacy & Security → Automation, then refresh."
                : "Could not read login items (error \(viewModel.loginItemsErrorCode)). Check Privacy & Security → Automation, then refresh.")
            Button("Open Automation Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.bordered)
        } else if viewModel.loginItems.isEmpty {
            emptyNote("No classic login items are registered for your account.")
        } else {
            ForEach(viewModel.loginItems) { item in
                LoginItemRow(item: item)
            }
        }
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(SparkCleanTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct LoginItemRow: View {
    let item: LoginItemInfo
    @State private var icon: NSImage?

    var body: some View {
        SparkCleanCard(padding: 0) {
            HStack(spacing: 12) {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 28, height: 28)
                        .cornerRadius(6)
                } else {
                    Image(systemName: "person.crop.circle")
                        .foregroundStyle(SparkCleanTheme.accent)
                        .frame(width: 28)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SparkCleanTheme.textPrimary)
                    if !item.path.isEmpty {
                        Text(item.path)
                            .font(SparkCleanTheme.mono)
                            .font(.system(size: 10))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(SparkCleanTheme.textTertiary)
                    }
                }
                Spacer()
                Text("Login item")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(SparkCleanTheme.infoBlue.opacity(0.16)))
                    .foregroundStyle(SparkCleanTheme.infoBlue)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .onAppear {
            guard icon == nil, !item.path.isEmpty else { return }
            DispatchQueue.global(qos: .utility).async {
                let img = NSWorkspace.shared.icon(forFile: item.path)
                DispatchQueue.main.async { icon = img }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Login item \(item.name)")
    }
}

struct LaunchAgentRow: View {
    let agent: LaunchAgentInfo
    let setEnabled: (Bool) -> Void

    var body: some View {
        SparkCleanCard(padding: 0) {
            HStack(spacing: 12) {
                Image(systemName: agent.disabled ? "pause.circle" : "play.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(agent.disabled ? SparkCleanTheme.textTertiary : SparkCleanTheme.healthy)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.label)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(SparkCleanTheme.textPrimary)
                    Text(agent.program ?? agent.path)
                        .font(SparkCleanTheme.mono)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(SparkCleanTheme.textTertiary)
                }
                Spacer()
                if agent.disabled {
                    Text("disabled")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(SparkCleanTheme.caution.opacity(0.16)))
                        .foregroundStyle(SparkCleanTheme.caution)
                }
                Toggle("Start \(agent.label) at login", isOn: Binding(
                    get: { !agent.disabled }, set: setEnabled))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Launch agent \(agent.label)\(agent.disabled ? ", disabled" : "")")
    }
}

// MARK: - Shared small views

struct PlaceholderPane: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 40))
                .foregroundStyle(SparkCleanTheme.textTertiary)
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(SparkCleanTheme.textPrimary)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(SparkCleanTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            SparkleMark(color: SparkCleanTheme.textTertiary.opacity(0.5))
                .frame(width: 90, height: 60)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(SparkCleanTheme.textPrimary)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(SparkCleanTheme.textSecondary)
        }
    }
}

struct ErrorStateView: View {
    let error: SparkCleanUserError
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.octagon")
                .font(.system(size: 38))
                .foregroundStyle(SparkCleanTheme.danger)
            Text(error.title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(SparkCleanTheme.textPrimary)
            Text(error.message)
                .font(.system(size: 12))
                .foregroundStyle(SparkCleanTheme.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            Text(error.recoverySuggestion)
                .font(.system(size: 12))
                .foregroundStyle(SparkCleanTheme.textTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
            if let retry {
                Button("Retry", action: retry)
                    .buttonStyle(.borderedProminent)
                    .tint(SparkCleanTheme.accent)
            }
        }
    }
}

struct CompletionToast: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(SparkCleanTheme.healthy)
                Text(message)
                    .font(.system(size: 13))
                Spacer()
                Button("Done") { onDismiss() }
                    .buttonStyle(.borderless)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(SparkCleanTheme.card))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(SparkCleanTheme.border))
            .padding(24)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityLabel("Completed: \(message)")
    }
}

struct ErrorBanner: View {
    let error: SparkCleanUserError
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(SparkCleanTheme.caution)
            VStack(alignment: .leading, spacing: 2) {
                Text(error.title).font(.system(size: 13, weight: .semibold))
                Text(error.recoverySuggestion).font(.system(size: 11))
                    .foregroundStyle(SparkCleanTheme.textSecondary)
            }
            Spacer()
            Button("Dismiss") { onDismiss() }
                .buttonStyle(.borderless)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(SparkCleanTheme.panel))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(SparkCleanTheme.borderStrong))
        .shadow(color: .black.opacity(0.4), radius: 12)
        .padding(.horizontal, 60)
        .accessibilityLabel("Error: \(error.title). \(error.message)")
    }
}
