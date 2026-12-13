import Testing
import Foundation
@testable import SparkClean

@Suite
struct SparkCleanOutputParserTests {
    // Real dry-run output shape from CLI 1.53.
    @Test func cleanDryRunParsing() {
        let output = """
        Clean Your Mac

        Dry Run Mode, Preview only, no deletions

        \u{1B}[36m⚙\u{1B}[0m Apple Silicon | Free space: 34.48GB
        ➤ User essentials
          → User app cache · 20 items, 15.46GB dry
          → User app logs · 18 items, 15.4MB dry
          → Trash · would empty, 33 items

        ➤ App caches
          → Siri suggestions cache · 10 items, 123KB dry
          → Maps geo tile cache · 5 items, 57.7MB dry

        ➤ Browsers
          → Chrome cache · 1.10GB dry

        ➤ Cloud & Office
          ✓ Nothing to clean

        ======================================================================
        Dry run complete - no changes made
        Potential space: 16.72GB | Items: 86 | Categories: 7
        Free space: 34.48GB
        ======================================================================
        """
        let summary = CleanOutputParser.parse(output, dryRun: true)
        #expect(summary.dryRun)
        #expect(summary.sectionOrder == ["User essentials", "App caches", "Browsers", "Cloud & Office"])
        #expect(summary.items.contains { $0.name == "User app cache" && $0.itemCount == 20 })
        #expect(summary.items.contains { $0.name == "Chrome cache" })
        #expect(!summary.items.contains { $0.name == "Nothing to clean" })
        // The parser takes the largest size mention; the CLI's own summary
        // line "Potential space: 16.72GB" is the largest and most accurate.
        #expect(summary.totalBytes == 16_719_999_999)
        #expect(summary.items.allSatisfy { !$0.skipped })
    }

    @Test func cleanDryRunParsingCurrentMoleOutput() {
        let output = """
        Clean Your Mac
        Dry Run Mode, Preview only, no deletions
        ◎ System caches need sudo, run sudo -v && mo clean --dry-run for full preview
        ⚙ Apple Silicon | Free space: 258.61GB
        ⚙ Whitelist: 25 core patterns active
        ➤ User essentials
          ○ User app cache · 11 items, 109.5MB dry
          ○ User app logs · 17 items, 23.0MB dry
          ○ Trash · would empty, 21 items
        ➤ Browsers
          ○ Chrome Service Worker, would clean 851.3MB, 0 protected
          ○ Chrome Service Worker, would clean 257.6MB, 0 protected
        ➤ Large files
          ⊙ Gradle caches · 1.88GB
        ======================================================================
        Dry run complete - no changes made
        Potential space: 5.63GB · 378 items
        Detailed file list: /Users/example/.config/mole/clean-list.txt
        ======================================================================
        """

        let summary = CleanOutputParser.parse(output, dryRun: true)
        #expect(summary.items.count == 6)
        #expect(summary.items.first?.name == "User app cache")
        #expect(summary.items.contains { $0.name == "Chrome Service Worker, would clean" && $0.estimatedBytes != nil })
        #expect(summary.items.first(where: { $0.name == "Gradle caches" })?.skipped == true)
        #expect(summary.totalBytes == 5_630_000_000)
        #expect(summary.itemCount == 378)
    }

    @Test func cleanRealRunReportsRemovedTotal() {
        let output = """
        ➤ Developer tools
          ✓ npm cache directory · 3 items, 731.4MB
          ◎ Trash · skipped, grant Full Disk Access to your terminal
        ======================================================================
        Cleanup complete
        Removed: 1.20GB · 3 items
        Free space: 218.25GB (+1.20GB)
        ======================================================================
        """

        let summary = CleanOutputParser.parse(output, dryRun: false)
        #expect(summary.totalBytes == 1_200_000_000)
        #expect(summary.itemCount == 3)
        #expect(summary.items.last?.skipReason == "grant Full Disk Access to SparkClean")
    }

    @Test func cleanDryRunNoticesAndReviewRowsAreNotReclaimable() {
        let output = """
        ◎ System caches need sudo, run sudo -v && mo clean --dry-run for full preview
        ➤ Large files
          ⊙ Docker storage · Images 2.062GB, 104.8MB reclaimable · Volumes 2.261GB
          ○ Chrome Service Worker, would clean 1MB, 0 protected
          ○ Chrome Service Worker, would clean 1MB, 0 protected
        Skipped in this preview · Chrome, Claude
        """

        let summary = CleanOutputParser.parse(output, dryRun: true)
        #expect(summary.items.count == 3)
        #expect(summary.items.first?.estimatedBytes == nil)
        #expect(Set(summary.items.map(\.id)).count == 3)
        #expect(summary.notices.count == 2)
    }

    @Test func cleanRealRunParsingWithSkips() {
        let output = """
        ➤ Developer tools
          ✓ npm cache · cleaned
          ◎ pnpm cache · skipped (pnpm busy)
          ✓ Xcode runtime volumes · removed 2, 3 in use

        ======================================================================
        Cleanup complete
        Tracked cleanup: 4.5GB | Items cleaned: 97 | Categories: 4
        ======================================================================
        """
        let summary = CleanOutputParser.parse(output, dryRun: false)
        #expect(!summary.dryRun)
        let skipped = summary.items.filter(\.skipped)
        #expect(skipped.count == 1)
        #expect(skipped.first?.skipReason == "pnpm busy")
        #expect(summary.totalBytes == 4_500_000_000)
    }

    @Test func cleanSizeParsing() {
        #expect(CleanOutputParser.parseSizeBytes(from: "15.46GB dry") == 15_460_000_000)
        #expect(CleanOutputParser.parseSizeBytes(from: "123KB dry") == 123_000)
        #expect(CleanOutputParser.parseSizeBytes(from: "12.8MB") == 12_800_000)
        #expect(CleanOutputParser.parseSizeBytes(from: "no size here") == nil)
    }

    @Test func itemCountParsing() {
        #expect(CleanOutputParser.parseItemCount(from: "20 items, 15.46GB") == 20)
        #expect(CleanOutputParser.parseItemCount(from: "1 item") == 1)
        #expect(CleanOutputParser.parseItemCount(from: "cleaned") == nil)
    }

    // Real uninstall dry-run output from CLI 1.53.
    @Test func uninstallPlanFromMole177() {
        let output = """
        \u{1B}[2J\u{1B}[H◎ Matched 1 app(s):
        1. RQuickShare       12.2MB  |  Last: 2m ago

        Files to be removed:
        ◎ RQuickShare · 12.2MB
          ◎ Leftovers kept (scan timed out)
          ✓ /Applications/RQuickShare.app · 12.2MB

        Dry run complete; the list above is the plan and no apps were removed.
        """
        let plan = UninstallOutputParser.parse(output, dryRun: true)
        #expect(plan.appNames == ["RQuickShare"])
        #expect(plan.files == [UninstallPlanFile(path: "/Applications/RQuickShare.app", size: "12.2MB")])
        #expect(plan.totalSize == "12.2MB")
        #expect(plan.notes == ["Leftovers kept (scan timed out)"])
        #expect(plan.refusals.isEmpty)
    }

    @Test func uninstallPlanForSeveralApps() {
        let output = """
        Wacom Center cannot be removed safely by Mole from this location
        Move it to Trash in Finder; Mole left protected containers and app data untouched
        Files to be removed:
        ◎ One [Brew] · 10.0MB
          ✓ /Applications/One.app · 10.0MB
          ◎ System: /Library/LaunchDaemons/one.plist
          ◎ Review only: /Library/Extensions/one.kext
        ◎ Two · 5.0MB
          ✓ /Applications/Two.app · 5.0MB

        Personal data kept:
          ⊙ ~/Documents/Two
        """
        let plan = UninstallOutputParser.parse(output, dryRun: true)
        #expect(plan.appNames == ["One", "Two"])
        #expect(plan.files.map(\.path) == [
            "/Applications/One.app", "/Library/LaunchDaemons/one.plist", "/Applications/Two.app",
        ])
        #expect(plan.totalSize == bytesText(15_000_000))
        #expect(plan.refusals.count == 1)
        #expect(plan.refusals.first?.contains("Move it to Trash in Finder") == true)
        #expect(plan.notes.contains("Review only: /Library/Extensions/one.kext"))
        #expect(plan.notes.contains("Personal data kept: 1 item"))
    }

    @Test func uninstallScriptQuotesNamesAndDropsFlags() {
        let script = SparkCleanClient.uninstallScript(
            mo: "/opt/homebrew/bin/mo", names: ["Tom's App", "--permanent", "$(rm -rf x)"])
        #expect(script.hasSuffix(
            "'/opt/homebrew/bin/mo' uninstall 'Tom'\\''s App' '$(rm -rf x)'\n"))
        #expect(!script.contains("--permanent"))
    }

    // Real optimize output shape from CLI 1.53.
    @Test func optimizeParsing() {
        let output = """
        Optimize

        ⚙ System  18/32 GB RAM | 616/926 GB Disk | Uptime 6d

        ➤ DNS & Spotlight Check
          → DNS cache flushed
          → Spotlight index verified

        ➤ Finder Cache Refresh
          → QuickLook thumbnails refreshed
          → Icon services cache rebuilt

        ➤ Database Optimization
          ◎ Close these apps before database optimization: Safari

        ➤ Disk Health
          → Disk verify skipped (set MOLE_ENABLE_DISK_VERIFY=1 to enable)

        ======================================================================
        Optimization Complete
        Applied 3 optimizations
        14 unchanged | 3 skipped | 1 unavailable
        ======================================================================
        """
        let summary = OptimizeOutputParser.parse(output, dryRun: false)
        #expect(!summary.dryRun)
        #expect(summary.systemLine == "System  18/32 GB RAM | 616/926 GB Disk | Uptime 6d")
        #expect(summary.tasks.contains { $0.detail?.contains("DNS cache flushed") == true && $0.outcome == .applied })
        #expect(summary.tasks.contains { task in
            if case .unavailable(let reason) = task.outcome {
                return reason?.contains("MOLE_ENABLE_DISK_VERIFY") == true
            }
            return false
        })
        // 3 applied in "DNS & Spotlight" + "Finder Cache Refresh" and the
        // Disk Health row parses as unavailable rather than applied.
        #expect(summary.appliedCount >= 3)
    }

    @Test func optimizeDryRunParsing() {
        let output = """
        ⚙ System  8/16 GB RAM | 200/500 GB Disk | Uptime 2d
        ➤ Network Cache Refresh
          → mDNSResponder restart skipped in dry-run
        ======================================================================
        Dry Run Complete, No Changes Made
        Would apply 5 optimizations
        ======================================================================
        """
        let summary = OptimizeOutputParser.parse(output, dryRun: true)
        #expect(summary.dryRun)
    }

    /// Regression: Mole exits 1 when any task fails, even in dry-run, while
    /// still printing a complete report. The app must parse that as a valid
    /// summary (with the failed outcome) rather than surfacing it as an error.
    @Test func optimizeDryRunWithFailedTaskStillParses() {
        let output = """
        ⚙ System  8/16 GB RAM | 200/500 GB Disk | Uptime 2d
        ➤ Network Cache Refresh
          → DNS cache flushed                       (applied)
        ➤ Spotlight Rebuild
          ☻ mdfind check failed                     (failed: command not available)
        ======================================================================
        Dry Run Complete, No Changes Made
        Would apply 3 optimizations | 1 failed
        ======================================================================
        """
        let summary = OptimizeOutputParser.parse(output, dryRun: true)
        #expect(summary.dryRun)
        #expect(!summary.tasks.isEmpty)
        #expect(summary.failedCount >= 1)
    }

    /// A broken run (no task lines at all, e.g. missing `bc` dependency) must
    /// NOT parse as an empty success — callers detect this via tasks.isEmpty
    /// plus exit code and surface a real error.
    @Test func optimizeBrokenRunYieldsNoTasks() {
        let output = """
        ⚙ Header only
        Missing dependency: bc
        """
        let summary = OptimizeOutputParser.parse(output, dryRun: true)
        #expect(summary.tasks.isEmpty)
    }

    @Test func ansiStripping() {
        let colored = "\u{1B}[32m✓\u{1B}[0m done"
        #expect(!CleanOutputParser.stripANSI(colored).contains("\u{1B}"))
    }

    @Test func optimizeDryRunFromMole177() {
        let output = """
        Performance diagnosis
          ✓ No sustained high-CPU bottleneck detected
        ➤ Finder Cache Refresh
          ○ QuickLook thumbnails refreshed
          ○ Icon services cache rebuilt
        ➤ App State Cleanup
          ○ App saved states optimized
        ➤ Network Cache Refresh
          ○ DNS cache refresh skipped, active VPN detected
        ➤ Periodic Maintenance
          ○ Periodic maintenance skipped (not available on this macOS version)
        ➤ Shared File Lists
          - Shared file lists not readable (check directory permissions and Full Disk Access)
        ➤ Login Items
          ◎ Broken login item: Raycast (app not found)
          ◎ Broken login item: Amphetamine (app not found)
          ◎ Broken login item: Keybase (app not found)
        ======================================================================
        Dry Run Complete, No Changes Made
        Would apply 1 optimizations
        11 unchanged | 4 skipped | 2 unavailable | 1 need attention
        Run without --dry-run to apply these changes
        ======================================================================
        """
        let summary = OptimizeOutputParser.parse(output, dryRun: true)
        #expect(summary.tasks.map(\.name) == [
            "Performance diagnosis", "Finder Cache Refresh", "App State Cleanup",
            "Network Cache Refresh", "Periodic Maintenance", "Shared File Lists", "Login Items",
        ])
        #expect(Set(summary.tasks.map(\.id)).count == summary.tasks.count)
        #expect(summary.tasks.filter { $0.outcome == .applied }.map(\.name) == ["Finder Cache Refresh"])
        #expect(summary.tasks.last?.detail?.contains("Keybase") == true)
        #expect(summary.appliedCount == 1)
        #expect(summary.unchangedCount == 11)
        #expect(summary.skippedCount == 4)
        #expect(summary.unavailableCount == 2)
        #expect(summary.attentionCount == 1)
    }

    @Test func whitelistKeepsMoleDefaultsAndComments() throws {
        let source = """
        readonly DS_STORE_SENTINEL="DS_STORE"
        readonly WHITELIST_CLEAN_FORMAT_VERSION=2
        readonly WHITELIST_CLEAN_FORMAT_PREFIX="# mole_whitelist_format="
        declare -a DEFAULT_WHITELIST_PATTERNS=(
            # a comment
            "$HOME/.ollama/models/*"
            "$DS_STORE_SENTINEL"
        )
        """
        let defaults = try #require(MoleWhitelist.parseDefaults(source))
        #expect(defaults.patterns == ["~/.ollama/models/*", "DS_STORE"])
        #expect(defaults.formatLine == "# mole_whitelist_format=2")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MoleWhitelist(fileURL: folder.appendingPathComponent("whitelist"), defaults: defaults)

        var rules = try store.rules()
        #expect(rules == defaults.patterns)
        rules.append("~/Library/Caches/mine")
        try store.save(rules)
        #expect(try store.rules() == ["~/.ollama/models/*", "DS_STORE", "~/Library/Caches/mine"])
        try store.save(["~/Library/Caches/mine"])
        let written = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(written.contains("# mole_whitelist_format=2\n"))
        #expect(try store.rules() == ["~/Library/Caches/mine"])
    }

    @Test func whitelistIsNotCreatedWithoutDefaults() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = MoleWhitelist(fileURL: url, defaults: nil)
        #expect(throws: MoleWhitelist.WhitelistError.self) { try store.save(["x"]) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func statusDecodesMemorySizeAndDiskRates() throws {
        let json = """
        {"collected_at": "2026-12-13T20:00:00Z", "hardware": {"total_ram": "16.0 GB"}, "disk_io": {"read_rate": 1.5, "write_rate": 2.5}}
        """
        let snapshot = try SparkCleanJSON.decode(MetricsSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.hardware?.totalRam == "16.0 GB")
        #expect(snapshot.diskIo?.readRate == 1.5)
        #expect(snapshot.diskIo?.writeRate == 2.5)
    }

    @MainActor @Test func loginItemParsing() {
        let items = UpdatesStartupViewModel.parseLoginItems(
            "Stats\t/Applications/Stats.app\nGone, Inc\tmissing value\n")
        #expect(items.map(\.name) == ["Stats", "Gone, Inc"])
        #expect(items.map(\.path) == ["/Applications/Stats.app", ""])
    }

    @Test func cancelledProcessThrowsCancellationError() async {
        let task = Task {
            try await FoundationProcessRunner().run("/bin/sleep", arguments: ["20"], timeout: 30)
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func gpuUsageFillsOnlyWhereMoleHadNone() throws {
        func snapshot(_ usage: Int) throws -> MetricsSnapshot {
            let json = """
            {"collected_at": "2026-12-13T20:00:00Z", "gpu": [{"name": "Apple M5", "usage": \(usage)}]}
            """
            return try SparkCleanJSON.decode(MetricsSnapshot.self, from: Data(json.utf8))
        }
        #expect(try snapshot(-1).fillingGPUUsage(8).gpu?.first?.usage == 8)
        #expect(try snapshot(40).fillingGPUUsage(8).gpu?.first?.usage == 40)
        #expect(try snapshot(-1).fillingGPUUsage(nil).gpu?.first?.usage == -1)
    }

    @Test func adminStatusLinesAreNotCleanupRows() {
        // Wording taken from Mole 1.77's clean.sh.
        let output = """
        ✓ Admin access available, system preview included

        ➤ System
          → System caches, 1.20GB dry
        """
        let summary = CleanOutputParser.parse(output, dryRun: true)
        #expect(summary.items.count == 1)
        #expect(summary.notices.isEmpty)
    }

    @Test func realCleanReportsSkippedSystemCleanup() {
        let output = "  ☉ System-level cleanup skipped, requires sudo"
        #expect(CleanOutputParser.parse(output, dryRun: false).notices.count == 1)
        #expect(CleanOutputParser.parse(output, dryRun: true).notices.isEmpty)
    }

    @Test func adminSessionRunsNothingWithoutAccess() async throws {
        let denied = AdminSession(sudo: "/usr/bin/false")
        #expect(try await denied.run(["/bin/echo", "ran"], timeout: 30) == nil)
    }

    @Test func adminSessionRunsCommandWithoutATerminal() async throws {
        let granted = AdminSession(sudo: "/usr/bin/true")
        let script = "[ -t 0 ] || [ -t 1 ] && echo tty; echo ran; echo warn >&2; exit 3"
        let result = try #require(try await granted.run(["/bin/sh", "-c", script], timeout: 30))
        #expect(result.stdout == "ran\n")
        #expect(result.stderr == "warn\n")
        #expect(result.exitCode == 3)
    }

    @Test func launchctlOverridesWinOverThePlist() {
        let output = """
        \tdisabled services = {
        \t\t"com.example.off" => disabled
        \t\t"com.example.on" => enabled
        \t\t"com.example.old" => true
        \t}
        """
        let overrides = LaunchAgentControl.parseOverrides(output)
        #expect(overrides == ["com.example.off": true, "com.example.on": false, "com.example.old": true])
        let agents = [
            LaunchAgentInfo(path: "/a", label: "com.example.off", program: nil, disabled: false),
            LaunchAgentInfo(path: "/b", label: "com.example.on", program: nil, disabled: true),
            LaunchAgentInfo(path: "/c", label: "com.example.unlisted", program: nil, disabled: true),
        ]
        #expect(LaunchAgentControl.applying(overrides, to: agents).map(\.disabled) == [true, false, true])
    }

    @Test func launchAgentControlRefusesUnsafeLabels() async {
        let control = LaunchAgentControl()
        for label in ["", "com.apple.Finder", "a/b"] {
            await #expect(throws: LaunchAgentControl.Failure.self) {
                try await control.setDisabled(true, label: label)
            }
        }
    }

    @Test func previewListGivesSectionSizes() {
        let list = """
        # Mole Cleanup Preview
        #   /Users/*/Library/Caches/com.example.app  # 9GB

        === System ===
        /private/var/log/asl/a.asl  # 1.2MB
        /private/var/log/with  # hash/b.log  # 800KB

        === User essentials ===
        /Users/me/Library/Caches/x  # 2KB, 3 items
        """
        #expect(CleanOutputParser.previewSectionSizes(list)
            == ["System": 2_000_000, "User essentials": 2_000])
    }

    private func dodo(
        _ status: Int, _ body: String, products: Set<String> = [],
        requests: RequestLog = RequestLog()
    ) -> DodoLicenseClient {
        DodoLicenseClient(productIDs: products) { request in
            await requests.add(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }
    }

    @MainActor @Test func storeLinkAndActivationUseTheSameProduct() {
        #expect(DodoLicenseClient().productIDs == [DodoLicenseClient.sparkCleanProductID])
        #expect(SparkCleanLicenseManager.purchaseURL.absoluteString
            == "https://checkout.dodopayments.com/buy/pdt_0Nprlffo5loQH8LXIUrpw?quantity=1")
    }

    @Test func dodoActivationSendsDocumentedFields() async throws {
        let log = RequestLog()
        let id = try await dodo(201, #"{"id":"lki_1","product":{"product_id":"pdt_a"}}"#, requests: log)
            .activate(licenseKey: "KEY", deviceName: "Mac")
        #expect(id == "lki_1")
        let request = try #require(await log.all.first)
        #expect(request.url?.absoluteString == "https://live.dodopayments.com/licenses/activate")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: String]
        #expect(body == ["license_key": "KEY", "name": "Mac"])
    }

    @Test func dodoActivationRefusesBadKeysAndOtherProducts() async throws {
        for status in [403, 404, 422] {
            await #expect(throws: SparkCleanLicenseError.self) {
                try await dodo(status, "{}").activate(licenseKey: "KEY", deviceName: "Mac")
            }
        }
        let log = RequestLog()
        await #expect(throws: SparkCleanLicenseError.self) {
            try await dodo(201, #"{"id":"lki_1","product":{"product_id":"pdt_other"}}"#,
                           products: ["pdt_a"], requests: log)
                .activate(licenseKey: "KEY", deviceName: "Mac")
        }
        #expect(await log.all.map(\.url?.path) == ["/licenses/activate", "/licenses/deactivate"])
    }

    @Test func dodoValidationReadsValidFlagAndReportsServerErrors() async throws {
        #expect(try await dodo(200, #"{"valid":true}"#).validate(licenseKey: "K", instanceID: "I"))
        #expect(try await dodo(200, #"{"valid":false}"#).validate(licenseKey: "K", instanceID: "I") == false)
        // An outage must throw, not read as "invalid" and erase the stored key.
        await #expect(throws: SparkCleanLicenseError.self) {
            try await dodo(500, "").validate(licenseKey: "K", instanceID: "I")
        }
    }
}

actor RequestLog {
    private(set) var all: [URLRequest] = []
    func add(_ request: URLRequest) { all.append(request) }
}
