// SPDX-License-Identifier: MIT

import Foundation

/// Signs a CLI back in: builds the provider's login command and runs it in a new Terminal window.
enum CLIReconnect {
    /// Quotes one word for a POSIX shell: `it's` → `'it'\''s'`.
    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escapes text for the inside of an AppleScript string literal.
    static func appleScriptEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// The shell line that opens the provider's sign-in for this account.
    /// `executable` is the resolved CLI, if found; the bare name is used otherwise,
    /// with the usual install folders added to PATH so Terminal still finds it.
    static func command(provider: Provider, sandboxDir: String?, executable: URL?, home: String) -> String {
        let folders: [String?] = [executable?.deletingLastPathComponent().path, "/opt/homebrew/bin", home + "/.local/bin", "/usr/local/bin"]
        var unique: [String] = []
        for case let folder? in folders where !unique.contains(folder) { unique.append(folder) }
        let path = "export PATH=" + unique.map(shellQuote).joined(separator: ":") + ":\"$PATH\""

        let binary: String
        let login: [String]
        let variable: String
        switch provider {
        case .claude: (binary, login, variable) = ("claude", ["auth", "login"], "CLAUDE_CONFIG_DIR")
        case .codex: (binary, login, variable) = ("codex", ["login"], "CODEX_HOME")
        case .antigravity: (binary, login, variable) = ("agy", [], "HOME")
        }
        let program = executable.map { shellQuote($0.path) } ?? binary
        // A prefix assignment applies to this command only, so PATH above still uses the real home.
        let account = sandboxDir.map { "\(variable)=\(shellQuote($0)) " } ?? ""
        return path + "; " + account + ([program] + login).joined(separator: " ")
    }

    /// AppleScript that opens a Terminal window and runs `command` in it right away.
    static func terminalScript(_ command: String) -> [String] {
        ["tell application \"Terminal\"", "activate", "do script \"\(appleScriptEscape(command))\"", "end tell"]
    }

    static func openTerminal(_ command: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = terminalScript(command).flatMap { ["-e", $0] }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    static func executable(for provider: Provider, home: String) -> URL? {
        switch provider {
        case .claude: return ClaudeReader.executable(home: home)
        case .codex: return CodexReader.executable(home: home)
        case .antigravity: return AntigravityReader.cliExecutable(home: home)
        }
    }
}
