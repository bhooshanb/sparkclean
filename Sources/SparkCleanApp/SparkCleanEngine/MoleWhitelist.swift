import Foundation

/// Reads and writes `~/.config/mole/whitelist` the way Mole itself does.
///
/// A saved file replaces Mole's optional default protections, so the first
/// save has to carry those defaults over. They are read from the installed
/// Mole, and nothing is written when they cannot be determined.
struct MoleWhitelist {
    enum WhitelistError: LocalizedError, Equatable {
        case defaultsUnavailable

        var errorDescription: String? {
            "SparkClean could not read Mole's default protections, so it did not create a whitelist. "
                + "Run `mo clean --whitelist` once in Terminal, then try again."
        }
    }

    struct Defaults: Equatable {
        var patterns: [String]
        var formatLine: String
    }

    var fileURL: URL
    var defaults: Defaults?

    init(fileURL: URL = MoleWhitelist.standardFileURL, defaults: Defaults?) {
        self.fileURL = fileURL
        self.defaults = defaults
    }

    static var standardFileURL: URL {
        URL(fileURLWithPath: NSString(string: "~/.config/mole/whitelist").expandingTildeInPath)
    }

    var fileExists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    /// The rules Mole currently applies: the file's, or the defaults without one.
    func rules() throws -> [String] {
        guard fileExists else {
            guard let defaults else { throw WhitelistError.defaultsUnavailable }
            return defaults.patterns
        }
        return try lines()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// Replace the rule set, keeping the file's comment lines (one of them is
    /// Mole's format marker).
    func save(_ rules: [String]) throws {
        let header: [String]
        if fileExists {
            header = try lines().filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        } else {
            guard let defaults else { throw WhitelistError.defaultsUnavailable }
            header = [
                "# Mole Whitelist - Protected paths won't be deleted",
                defaults.formatLine,
                "# Saved selections replace optional defaults; built-in safety protections still apply.",
            ]
        }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let content = (header + rules).joined(separator: "\n") + "\n"
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    private func lines() throws -> [String] {
        try String(contentsOf: fileURL, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
    }

    // MARK: - Mole's defaults

    /// `lib/core/base.sh` next to the real `mo` script.
    static func loadDefaults(mo: URL) -> Defaults? {
        let script = mo.resolvingSymlinksInPath()
        let base = script.deletingLastPathComponent().appendingPathComponent("lib/core/base.sh")
        guard let source = try? String(contentsOf: base, encoding: .utf8) else { return nil }
        return parseDefaults(source)
    }

    /// Extract `DEFAULT_WHITELIST_PATTERNS` and the format marker. Returns nil
    /// if any entry is something this parser does not understand.
    static func parseDefaults(_ source: String) -> Defaults? {
        var constants: [String: String] = [:]
        var patterns: [String] = []
        var inArray = false
        var closed = false

        for raw in source.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("readonly ") {
                let parts = line.dropFirst("readonly ".count)
                    .split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2 {
                    constants[parts[0]] = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                }
            }
            if line == "declare -a DEFAULT_WHITELIST_PATTERNS=(" {
                inArray = true
                continue
            }
            guard inArray else { continue }
            if line == ")" {
                inArray = false
                closed = true
                continue
            }
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard line.count > 2, line.hasPrefix("\""), line.hasSuffix("\"") else { return nil }
            var value = String(line.dropFirst().dropLast())
            if value.hasPrefix("$HOME/") {
                value = "~" + value.dropFirst("$HOME".count)
            } else if value.hasPrefix("$") {
                guard let resolved = constants[String(value.dropFirst())] else { return nil }
                value = resolved
            }
            patterns.append(value)
        }

        guard closed, !patterns.isEmpty,
              let prefix = constants["WHITELIST_CLEAN_FORMAT_PREFIX"],
              let version = constants["WHITELIST_CLEAN_FORMAT_VERSION"]
        else { return nil }
        return Defaults(patterns: patterns, formatLine: prefix + version)
    }
}
