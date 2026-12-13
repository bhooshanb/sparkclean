import Foundation

// MARK: - Clean

/// One cleanup row as reported by `mo clean` / `mo clean --dry-run`.
struct CleanCategoryItem: Equatable, Identifiable, Sendable {
    // Mole repeats row names ("Chrome Service Worker"), so the name alone is not unique.
    var id: String { "\(section)|\(ordinal)|\(name)" }
    var name: String
    var section: String
    var detail: String
    var estimatedBytes: Int64?
    var itemCount: Int?
    var skipped: Bool
    var skipReason: String?
    var ordinal: Int = 0
}

struct CleanSummary: Equatable, Sendable {
    var dryRun: Bool
    var sectionOrder: [String]
    var items: [CleanCategoryItem]
    var totalBytes: Int64?
    var itemCount: Int
    var categoryCount: Int
    var cancelled: Bool
    var paths: [String] = []
    var freeSpace: String?
    var headLine: String?
    /// Caveats Mole prints outside the category list (admin access, open apps).
    var notices: [String] = []
    /// The run had administrator access, so system caches and logs are in it.
    var includesSystem = false
    /// Section totals from Mole's preview list, for rows that carry no size.
    var sectionSizes: [String: Int64] = [:]

    var selectedBytes: Int64? { totalBytes }

    /// True when the CLI reports the size/count summary separately from row details.
    var hasAuthoritativeTotal: Bool { totalBytes != nil }
}

enum CleanOutputParser {
    /// Parse `mo clean` / `mo clean --dry-run` output.
    /// Shape (verified against CLI 1.53):
    ///   ⚙ Apple Silicon | Free space: 34.48GB
    /// ➤ User essentials
    ///   ○ User app cache · 20 items, 15.46GB dry        (dry-run)
    ///   ○ Trash · would empty, 33 items
    ///   ✓ User app cache · 18 items, 2.4GB              (real run)
    ///   ◎ pnpm cache · skipped (pnpm busy)              (skipped)
    ///   ✓ Nothing to clean
    /// ======================================================================
    /// Cleanup complete / Dry run complete - no changes made
    /// Potential space: 12.5GB · 97 items (newer CLI format)
    static func parse(_ output: String, dryRun: Bool) -> CleanSummary {
        var sectionOrder: [String] = []
        var items: [CleanCategoryItem] = []
        var currentSection = "General"
        var totalBytes: Int64?
        var itemCount = 0
        var cancelled = false
        var freeSpace: String?
        var headLine: String?
        var notices: [String] = []

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let plain = stripANSI(line).trimmingCharacters(in: .whitespaces)

            if plain.isEmpty { continue }

            if plain.contains("Free space:") {
                freeSpace = plain.components(separatedBy: "Free space:").last?
                    .trimmingCharacters(in: .whitespaces)
                continue
            }

            if plain.hasPrefix("⚙") || plain.hasPrefix("◎ Whitelist") || plain.hasPrefix("✓ Whitelist") {
                continue
            }

            if plain.hasPrefix("➤") {
                currentSection = plain.dropFirst(1).trimmingCharacters(in: .whitespaces)
                if !sectionOrder.contains(currentSection) { sectionOrder.append(currentSection) }
                continue
            }

            // Status lines about the sudo session, not cleanup rows.
            if plain.contains("Admin access") || plain.contains("System-level cleanup enabled") {
                continue
            }

            if plain.contains("System-level cleanup skipped") {
                if !dryRun {
                    notices.append("System caches and logs were not cleaned: no administrator access.")
                }
                continue
            }

            if plain.contains("System caches need sudo") {
                notices.append("System caches need administrator access and are not included.")
                continue
            }

            if plain.hasPrefix("Skipped in this preview") {
                let apps = plain.components(separatedBy: "·").dropFirst()
                    .joined(separator: "·").trimmingCharacters(in: .whitespaces)
                notices.append("Skipped while in use: \(apps). If closed before cleaning, their caches are removed too.")
                continue
            }

            // Summary block markers.
            if plain.contains("Cleanup complete") || plain.contains("Dry run complete")
                || plain.contains("cleanup cancelled") || plain.contains("Cleanup cancelled")
                || plain.contains("cleanup incomplete") || plain.contains("Cleanup incomplete")
                || plain.contains("Dry run cancelled") || plain.contains("Dry run interrupted")
                || plain.contains("interrupted") {
                if plain.contains("cancelled") || plain.contains("interrupted") || plain.contains("incomplete") {
                    cancelled = true
                }
                continue
            }

            if plain.contains("Potential space:") || plain.contains("Tracked cleanup:")
                || plain.hasPrefix("Removed:") {
                totalBytes = parseSizeBytes(from: plain)
                let itemsToken = plain.components(separatedBy: "Items:").dropFirst().first
                    ?? plain.components(separatedBy: "·").dropFirst().first
                if let itemsToken {
                    itemCount = Int(itemsToken.trimmingCharacters(in: .whitespaces)
                        .prefix { $0.isNumber }) ?? 0
                }
                continue
            }

            if plain.contains("Free space:") || plain.hasPrefix("=") || plain.hasPrefix("#") {
                continue
            }

            // Detail rows.
            guard plain.hasPrefix("→") || plain.hasPrefix("✓") || plain.hasPrefix("◎")
                || plain.hasPrefix("○") || plain.hasPrefix("⊙")
                || plain.hasPrefix("⚠") || plain.hasPrefix("✗") || plain.hasPrefix("●")
                || plain.hasPrefix("✱") || plain.hasPrefix("☻") || plain.hasPrefix("-") else {
                // Unrecognized content line inside a section — keep it as detail context.
                continue
            }

            if plain.contains("Nothing to clean") { continue }

            let skipped = plain.hasPrefix("◎") || plain.hasPrefix("⊙")
                || plain.hasPrefix("⚠") || plain.hasPrefix("✗") || plain.hasPrefix("☻")
            let body = String(plain.dropFirst(1)).trimmingCharacters(in: .whitespaces)

            var skipReason: String?
            if skipped, let open = body.firstIndex(of: "("), body.hasSuffix(")") {
                skipReason = String(body[body.index(after: open)..<body.index(before: body.endIndex)])
            }

            let (name, detail) = splitCleanRow(body)
            if skipped, skipReason == nil {
                if detail.hasPrefix("skipped, ") {
                    skipReason = detail.dropFirst("skipped, ".count)
                        .replacingOccurrences(of: "your terminal", with: "SparkClean")
                } else if plain.hasPrefix("⊙") {
                    skipReason = "manual review, not removed"
                }
            }
            // Skipped rows are never removed, so they carry no reclaimable size.
            let bytes = skipped ? nil : parseSizeBytes(from: detail)
            let count = parseItemCount(from: detail)

            itemCount += skipped ? 0 : (count ?? 0)
            items.append(CleanCategoryItem(
                name: name, section: currentSection,
                detail: detail.replacingOccurrences(of: "your terminal", with: "SparkClean"),
                estimatedBytes: bytes, itemCount: count,
                skipped: skipped, skipReason: skipReason, ordinal: items.count))
        }

        if headLine == nil { headLine = nil }

        let categories = Set(items.map(\.name)).count
        return CleanSummary(
            dryRun: dryRun, sectionOrder: sectionOrder, items: items,
            totalBytes: totalBytes, itemCount: itemCount, categoryCount: categories,
            cancelled: cancelled, freeSpace: freeSpace, headLine: headLine,
            notices: notices)
    }

    /// Sum the "path  # 3.1MB" lines under each "=== Section ===" heading of
    /// ~/.config/mole/clean-list.txt.
    static func previewSectionSizes(_ list: String) -> [String: Int64] {
        var sizes: [String: Int64] = [:]
        var section: String?
        for line in list.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("=== "), line.hasSuffix(" ===") {
                section = String(line.dropFirst(4).dropLast(4))
            } else if let section, !line.hasPrefix("#"),
                      let comment = line.range(of: "  # ", options: .backwards),
                      let bytes = parseSizeBytes(from: String(line[comment.upperBound...])) {
                sizes[section, default: 0] += bytes
            }
        }
        return sizes
    }

    /// "User app cache · 20 items, 15.46GB dry" → ("User app cache", "20 items, 15.46GB dry")
    /// Comma-style rows such as "Chrome Service Worker, would clean 851.3MB, 0 protected"
    /// are kept intact as a category label and their size remains parseable.
    static func splitCleanRow(_ body: String) -> (String, String) {
        guard let separator = body.range(of: " · ") else {
            if parseSizeBytes(from: body) != nil,
               let sizeMatch = body.range(of: #"[0-9]+(?:\.[0-9]+)?\s*(?:KB|MB|GB|TB|B)"#, options: [.regularExpression, .caseInsensitive]) {
                let prefix = String(body[..<sizeMatch.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (prefix.isEmpty ? body : prefix, body)
            }
            return (body, "")
        }
        let name = String(body[..<separator.lowerBound]).trimmingCharacters(in: .whitespaces)
        let detail = String(body[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
        return (name, detail)
    }

    /// Pull the largest byte figure from strings like "20 items, 15.46GB dry".
    /// Mole prints decimal units (1GB = 1,000,000,000 bytes), matching Finder.
    static func parseSizeBytes(from text: String) -> Int64? {
        let pattern = "([0-9]+(?:\\.[0-9]+)?)\\s*(KB|MB|GB|TB|B)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        var best: (value: Double, multiplier: Int64)?
        for match in regex.matches(in: text, range: range) {
            guard let valueRange = Range(match.range(at: 1), in: text),
                  let unitRange = Range(match.range(at: 2), in: text),
                  let value = Double(text[valueRange]) else { continue }
            let unit = text[unitRange].uppercased()
            let multiplier: Int64
            switch unit {
            case "B": multiplier = 1
            case "KB": multiplier = 1_000
            case "MB": multiplier = 1_000_000
            case "GB": multiplier = 1_000_000_000
            case "TB": multiplier = 1_000_000_000_000
            default: multiplier = 1
            }
            let candidate = value * Double(multiplier)
            if best == nil || candidate > best!.value {
                best = (candidate, multiplier)
            }
        }
        guard let best else { return nil }
        return Int64(best.value)
    }

    static func parseItemCount(from text: String) -> Int? {
        let pattern = "([0-9]+)\\s+items?"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Int(text[range])
    }

    static func stripANSI(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\u{1B}\\[[0-9;]*[A-Za-z]") else {
            return text
        }
        return regex.stringByReplacingMatches(
            in: text, options: [], range: NSRange(text.startIndex..., in: text),
            withTemplate: "")
    }
}

// MARK: - Uninstall

struct UninstallPlanFile: Equatable, Identifiable, Sendable {
    var id: String { path }
    var path: String
    var size: String?
}

struct UninstallPlan: Equatable, Sendable {
    var appNames: [String]
    var dryRun: Bool
    var files: [UninstallPlanFile]
    var totalSize: String?
    /// Warnings Mole printed for the planned apps (kept leftovers and so on).
    var notes: [String]
    /// Selected apps Mole will not remove, in Mole's words.
    var refusals: [String]
    var summaryLine: String?
}

enum UninstallOutputParser {
    /// Parse `mo uninstall <apps…> --dry-run` output. Mole 1.77 shape:
    ///   Files to be removed:
    ///   ◎ RQuickShare · 12.2MB
    ///     ◎ Leftovers kept (scan timed out)
    ///     ✓ /Applications/RQuickShare.app · 12.2MB
    ///   Dry run complete; the list above is the plan and no apps were removed.
    /// App headings start at column 0 and everything under them is indented.
    static func parse(_ output: String, dryRun: Bool) -> UninstallPlan {
        var plan = UninstallPlan(
            appNames: [], dryRun: dryRun, files: [], totalSize: nil,
            notes: [], refusals: [], summaryLine: nil)
        var headingSizes: [String] = []
        var insideList = false
        var keptSection = false
        var keptCount = 0

        for rawLine in CleanOutputParser.stripANSI(output).split(separator: "\n") {
            let raw = String(rawLine)
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("=") { continue }

            if line.contains("cannot be removed safely") || line.contains("requires the official") {
                plan.refusals.append(stripMarker(line))
                continue
            }
            if line.hasPrefix("Move it to Trash in Finder"), let last = plan.refusals.indices.last {
                plan.refusals[last] += ". " + line
                continue
            }
            if line.hasPrefix("Files to be removed") || line.hasPrefix("Personal data to remove") {
                insideList = true
                keptSection = false
                continue
            }
            if line.hasPrefix("Personal data kept") {
                keptSection = true
                continue
            }
            if line.hasPrefix("Would remove") || line.hasPrefix("Removed") {
                plan.summaryLine = line
                insideList = false
                continue
            }
            if line.hasPrefix("Dry run complete") || line.hasPrefix("Uninstall dry run complete")
                || line.hasPrefix("➤") {
                insideList = false
                continue
            }
            guard insideList else { continue }
            if keptSection {
                if line.hasPrefix("⊙") { keptCount += 1 }
                continue
            }

            let indented = raw.first?.isWhitespace == true
            if !indented, line.hasPrefix("◎") {
                let (name, size) = splitSize(stripMarker(line))
                plan.appNames.append(name.replacingOccurrences(of: " [Brew]", with: ""))
                if let size { headingSizes.append(size) }
                continue
            }
            if line.hasPrefix("✓") {
                let (path, size) = splitSize(stripMarker(line))
                plan.files.append(UninstallPlanFile(path: path, size: size))
                continue
            }
            if line.hasPrefix("◎") {
                let body = stripMarker(line)
                if body.hasPrefix("System: ") {
                    let (path, size) = splitSize(String(body.dropFirst("System: ".count)))
                    plan.files.append(UninstallPlanFile(path: path, size: size))
                } else {
                    plan.notes.append(body)
                }
            }
        }

        if keptCount > 0 {
            plan.notes.append("Personal data kept: \(keptCount) item\(keptCount == 1 ? "" : "s")")
        }
        if headingSizes.count == 1 {
            plan.totalSize = headingSizes[0]
        } else if !headingSizes.isEmpty {
            let total = headingSizes.compactMap(CleanOutputParser.parseSizeBytes).reduce(0, +)
            if total > 0 { plan.totalSize = bytesText(total) }
        }
        return plan
    }

    private static func stripMarker(_ line: String) -> String {
        var body = Substring(line)
        while let first = body.first, "◎✓☻⊙".contains(first) || first.isWhitespace {
            body = body.dropFirst()
        }
        return String(body)
    }

    /// "path · 12.2MB" → ("path", "12.2MB"); a trailing part that is not a
    /// size stays part of the name.
    private static func splitSize(_ text: String) -> (String, String?) {
        guard let separator = text.range(of: " · ", options: .backwards) else { return (text, nil) }
        let size = String(text[separator.upperBound...])
        guard size.first?.isNumber == true, size.hasSuffix("B") else { return (text, nil) }
        return (String(text[..<separator.lowerBound]), size)
    }
}

// MARK: - Optimize

struct OptimizeTask: Equatable, Identifiable, Sendable {
    /// Position in the report: task names are not guaranteed to be unique.
    var id: Int
    var name: String
    var detail: String?
    var outcome: OptimizeOutcome
}

enum OptimizeOutcome: Equatable, Sendable {
    case applied
    case unchanged
    case skipped(reason: String?)
    case unavailable(reason: String?)
    case attention(message: String?)
    case failed(reason: String?)
    case pending
}

struct OptimizeSummary: Equatable, Sendable {
    var dryRun: Bool
    var tasks: [OptimizeTask]
    var appliedCount: Int
    var unchangedCount: Int
    var skippedCount: Int
    var unavailableCount: Int
    var attentionCount: Int
    var failedCount: Int
    var cancelled: Bool
    var systemLine: String?
}

enum OptimizeOutputParser {
    /// Parse `mo optimize` output. Mole 1.77 shape:
    ///   ⚙ System  9/16 GB RAM | 229/460 GB Disk | Uptime 6d
    ///   ➤ Finder Cache Refresh
    ///     ○ QuickLook thumbnails refreshed
    ///   ======================================================================
    ///   Dry Run Complete, No Changes Made
    ///   Would apply 1 optimizations
    ///   11 unchanged | 4 skipped | 2 unavailable | 1 need attention
    ///
    /// A dry run marks every row ○ and a real run ✓, whatever happened, so a
    /// row's outcome comes from its wording. The counts come only from the
    /// summary lines, which Mole computes itself.
    static func parse(_ output: String, dryRun: Bool) -> OptimizeSummary {
        var summary = OptimizeSummary(
            dryRun: dryRun, tasks: [], appliedCount: 0, unchangedCount: 0,
            skippedCount: 0, unavailableCount: 0, attentionCount: 0,
            failedCount: 0, cancelled: false, systemLine: nil)
        var section: String?
        var rows: [(text: String, outcome: OptimizeOutcome?)] = []
        var inSummary = false

        func finishSection() {
            defer { rows = [] }
            guard let section, !rows.isEmpty else { return }
            let outcome = rows.compactMap(\.outcome).max { rank($0) < rank($1) } ?? .unchanged
            summary.tasks.append(OptimizeTask(
                id: summary.tasks.count, name: section,
                detail: rows.map(\.text).joined(separator: "\n"), outcome: outcome))
        }

        for rawLine in CleanOutputParser.stripANSI(output).split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("=") { continue }

            if line.hasPrefix("⚙") {
                summary.systemLine = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                continue
            }
            if line.hasPrefix("Optimization Complete") || line.hasPrefix("Dry Run Complete") {
                finishSection()
                section = nil
                inSummary = true
                continue
            }
            if line.contains("cancelled") || line.contains("interrupted") {
                summary.cancelled = true
                continue
            }
            if inSummary {
                readCounts(line, into: &summary)
                continue
            }
            if line.hasPrefix("➤") || line == "Performance diagnosis" {
                finishSection()
                section = line.hasPrefix("➤")
                    ? String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                    : line
                continue
            }

            guard let symbol = line.first, "→○✓-◎⊙⚠✗!☻".contains(symbol) else { continue }
            let body = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
            rows.append((body, classify(symbol, body)))
        }
        finishSection()
        return summary
    }

    private static func classify(_ symbol: Character, _ body: String) -> OptimizeOutcome? {
        let text = body.lowercased()
        var reason: String?
        if let open = body.firstIndex(of: "("), body.hasSuffix(")") {
            reason = String(body[body.index(after: open)..<body.index(before: body.endIndex)])
        }
        func mentions(_ words: [String]) -> Bool { words.contains { text.contains($0) } }

        if symbol == "⊙" { return nil }
        if symbol == "☻" || symbol == "!" { return .failed(reason: reason ?? body) }
        if mentions(["failed", "incomplete", "timed out"]) { return .failed(reason: reason ?? body) }
        if mentions(["not available", "unavailable", "set mole_", "no databases found"]) {
            return .unavailable(reason: reason)
        }
        if mentions(["skipped", "not readable", "close these apps"]) { return .skipped(reason: reason) }
        if symbol == "◎" || symbol == "⚠" { return .attention(message: body) }
        if symbol == "✗" { return .skipped(reason: reason) }
        if mentions([
            "already", "healthy", "preference files valid", "no legacy", "no broken",
            "no sustained", "no databases compacted", "saved states optimized", "index verified",
        ]) {
            return .unchanged
        }
        return .applied
    }

    private static func rank(_ outcome: OptimizeOutcome) -> Int {
        switch outcome {
        case .failed: return 6
        case .attention: return 5
        case .applied: return 4
        case .skipped: return 3
        case .unavailable: return 2
        case .unchanged: return 1
        case .pending: return 0
        }
    }

    /// "Would apply 1 optimizations" and "11 unchanged | 4 skipped | …".
    private static func readCounts(_ line: String, into summary: inout OptimizeSummary) {
        for segment in line.split(separator: "|") {
            let part = segment.trimmingCharacters(in: .whitespaces).lowercased()
            guard let number = part.split(separator: " ").compactMap({ Int($0) }).first else { continue }
            if part.hasPrefix("would apply") || part.hasPrefix("applied") {
                summary.appliedCount = number
            } else if part.hasSuffix("unchanged") {
                summary.unchangedCount = number
            } else if part.hasSuffix("skipped") {
                summary.skippedCount = number
            } else if part.hasSuffix("unavailable") {
                summary.unavailableCount = number
            } else if part.hasSuffix("attention") {
                summary.attentionCount = number
            } else if part.hasSuffix("failed") {
                summary.failedCount = number
            }
        }
    }
}
