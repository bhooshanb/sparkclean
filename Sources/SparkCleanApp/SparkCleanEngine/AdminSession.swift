import Foundation

/// Runs a Mole command with an administrator sudo session.
///
/// Mole never gets the password and is never run as root. sudo asks for it
/// through a macOS dialog (`SUDO_ASKPASS`), and Mole's own `sudo -n` calls
/// reuse that sign-in. sudo ties a sign-in to a terminal, so `script` provides
/// a private one; the command itself has no terminal on stdin or stdout and
/// stays on its non-interactive path.
struct AdminSession {
    var runner: any ProcessRunning = FoundationProcessRunner()
    var sudo = "/usr/bin/sudo"

    private static let askpass = """
        #!/bin/sh
        exec /usr/bin/osascript -e 'tell me to activate' \\
          -e 'display dialog "SparkClean needs your administrator password to include system caches and logs." default answer "" with hidden answer with title "SparkClean" with icon caution buttons {"Skip System Items", "Allow"} default button "Allow" cancel button "Skip System Items"' \\
          -e 'text returned of result' 2>/dev/null
        """

    /// $1 sudo, $2 askpass, $3 stdout file, $4 stderr file, then the command.
    private static let session = """
        sudo="$1"; askpass="$2"; out="$3"; err="$4"; shift 4
        SUDO_ASKPASS="$askpass" "$sudo" -A -v >/dev/null 2>&1 || exit 1
        "$@" </dev/null >"$out" 2>"$err"
        status=$?
        "$sudo" -k >/dev/null 2>&1
        exit $status
        """

    /// Returns nil, without running the command, when access was not given.
    func run(_ command: [String], timeout: TimeInterval) async throws -> ProcessResult? {
        let files = FileManager.default
        let directory = files.temporaryDirectory
            .appendingPathComponent("sparkclean-admin-\(UUID().uuidString)")
        try files.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }

        let helper = directory.appendingPathComponent("askpass")
        let out = directory.appendingPathComponent("stdout")
        let err = directory.appendingPathComponent("stderr")
        try Self.askpass.write(to: helper, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

        var result = try await runner.run(
            "/usr/bin/script",
            arguments: ["-q", "/dev/null", "/bin/bash", "-c", Self.session, "admin-session",
                        sudo, helper.path, out.path, err.path] + command,
            timeout: timeout)
        guard files.fileExists(atPath: out.path) else { return nil }
        result.stdout = String(decoding: (try? Data(contentsOf: out)) ?? Data(), as: UTF8.self)
        result.stderr = String(decoding: (try? Data(contentsOf: err)) ?? Data(), as: UTF8.self)
        return result
    }
}
