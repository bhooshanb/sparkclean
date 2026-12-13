import Foundation

/// Turns launch agents on and off for the current user with `launchctl`.
///
/// This records an override in launchd; no plist is edited or deleted, and it
/// needs no administrator access, also for agents in /Library/LaunchAgents.
/// It takes effect at the next login: an agent already running keeps running.
struct LaunchAgentControl {
    var runner: any ProcessRunning = FoundationProcessRunner()
    var uid = getuid()

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Lines look like `"label" => disabled`; older macOS prints true / false.
    static func parseOverrides(_ output: String) -> [String: Bool] {
        var disabled: [String: Bool] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.components(separatedBy: "\" => ")
            guard parts.count == 2, let start = parts[0].firstIndex(of: "\"") else { continue }
            let label = String(parts[0][parts[0].index(after: start)...])
            switch parts[1].trimmingCharacters(in: .whitespaces) {
            case "disabled", "true": disabled[label] = true
            case "enabled", "false": disabled[label] = false
            default: continue
            }
        }
        return disabled
    }

    /// An override wins over the plist's own `Disabled` key.
    static func applying(_ overrides: [String: Bool], to agents: [LaunchAgentInfo]) -> [LaunchAgentInfo] {
        agents.map { agent in
            var copy = agent
            copy.disabled = overrides[agent.label] ?? agent.disabled
            return copy
        }
    }

    func overrides() async throws -> [String: Bool] {
        let result = try await launchctl(["print-disabled", "gui/\(uid)"])
        return Self.parseOverrides(result.stdout)
    }

    func setDisabled(_ disabled: Bool, label: String) async throws {
        guard !label.isEmpty, !label.contains("/"), !label.hasPrefix("com.apple.") else {
            throw Failure(errorDescription: "SparkClean does not change “\(label)”.")
        }
        _ = try await launchctl([disabled ? "disable" : "enable", "gui/\(uid)/\(label)"])
    }

    private func launchctl(_ arguments: [String]) async throws -> ProcessResult {
        let result = try await runner.run("/bin/launchctl", arguments: arguments, timeout: 20)
        guard result.succeeded else {
            let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(errorDescription: message.isEmpty
                ? "launchctl exited with code \(result.exitCode)." : message)
        }
        return result
    }
}
