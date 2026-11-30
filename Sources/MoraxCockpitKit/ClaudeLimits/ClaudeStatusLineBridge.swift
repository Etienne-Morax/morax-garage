import Foundation

/// Installs, detects and removes the small Claude Code status line command that hands
/// the subscription limits (`rate_limits`) to the app.
///
/// Strictly opt-in: nothing is written until the user agrees in Settings. Installing
/// edits `~/.claude/settings.json` (`statusLine`), keeps a copy of the file and of the
/// previous status line, and chains that previous command so the user's own status line
/// keeps showing. The script saves only the `rate_limits` object (via `plutil`), never
/// the rest of the session data, and the app never reads a Claude.ai token.
public struct ClaudeStatusLineBridge: Sendable {
    public enum BridgeError: Error, Equatable, CustomStringConvertible {
        case unreadableSettings
        case writeFailed(String)

        public var description: String {
            switch self {
            case .unreadableSettings:
                return String(localized: "~/.claude/settings.json n'est pas un JSON lisible : rien n'a été modifié.")
            case .writeFailed(let reason):
                return String(localized: "Écriture impossible : \(reason)")
            }
        }
    }

    public let settingsURL: URL
    public let supportDirectory: URL

    public var scriptURL: URL { supportDirectory.appendingPathComponent("statusline.sh") }
    public var stateURL: URL { supportDirectory.appendingPathComponent("rate-limits.json") }
    /// The `statusLine` value found before installing (absent file = there was none).
    var previousStatusLineURL: URL { supportDirectory.appendingPathComponent("previous-statusline.json") }
    /// Copy of `settings.json` as it was right before the first install.
    var settingsBackupURL: URL { supportDirectory.appendingPathComponent("settings.json.before-morax-garage") }

    public init(
        settingsURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json"),
        supportDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Morax Garage/claude-statusline", isDirectory: true)
    ) {
        self.settingsURL = settingsURL
        self.supportDirectory = supportDirectory
    }

    /// Claude Code keeps its user settings in `~/.claude`; without it there is nothing to hook.
    public var isClaudeCodePresent: Bool {
        FileManager.default.fileExists(atPath: settingsURL.deletingLastPathComponent().path)
    }

    /// True while `settings.json` points its status line at this app's script.
    public var isInstalled: Bool {
        guard let settings = try? readSettings(),
              let statusLine = settings["statusLine"] as? [String: Any],
              let command = statusLine["command"] as? String else { return false }
        return command == Self.commandInvoking(scriptURL)
    }

    /// Hooks the status line. Idempotent: a second call changes nothing.
    public func install() throws {
        var settings = try readSettings()
        let command = Self.commandInvoking(scriptURL)
        let previous = settings["statusLine"] as? [String: Any]
        if (previous?["command"] as? String) == command { return }

        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: supportDirectory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            if fileManager.fileExists(atPath: settingsURL.path), !fileManager.fileExists(atPath: settingsBackupURL.path) {
                try fileManager.copyItem(at: settingsURL.resolvingSymlinksInPath(), to: settingsBackupURL)
            }
            if let previous {
                let data = try JSONSerialization.data(withJSONObject: previous, options: [.sortedKeys])
                try data.write(to: previousStatusLineURL, options: .atomic)
            } else {
                try? fileManager.removeItem(at: previousStatusLineURL)
            }
            let previousCommand = (previous?["type"] as? String) == "command" ? previous?["command"] as? String : nil
            try Self.script(stateURL: stateURL, previousCommand: previousCommand)
                .write(to: scriptURL, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        } catch {
            throw BridgeError.writeFailed(error.localizedDescription)
        }

        var statusLine: [String: Any] = ["type": "command", "command": command]
        // Keep the user's layout choices for their own status line.
        for key in ["padding", "refreshInterval", "hideVimModeIndicator"] {
            if let value = previous?[key] { statusLine[key] = value }
        }
        settings["statusLine"] = statusLine
        try writeSettings(settings)
    }

    /// Puts back the status line found before installing (or none) and removes the
    /// script and the saved limits. Does nothing to a status line the user changed since.
    public func uninstall() throws {
        if isInstalled {
            var settings = try readSettings()
            if let data = try? Data(contentsOf: previousStatusLineURL),
               let previous = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                settings["statusLine"] = previous
            } else {
                settings.removeValue(forKey: "statusLine")
            }
            try writeSettings(settings)
        }
        for url in [scriptURL, stateURL, previousStatusLineURL] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Settings file

    private func readSettings() throws -> [String: Any] {
        let url = settingsURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url) else { throw BridgeError.unreadableSettings }
        if data.isEmpty { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BridgeError.unreadableSettings
        }
        return object
    }

    private func writeSettings(_ settings: [String: Any]) throws {
        let url = settingsURL.resolvingSymlinksInPath()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = try JSONSerialization.data(withJSONObject: settings,
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            data.append(0x0A)
            try data.write(to: url, options: .atomic)
        } catch {
            throw BridgeError.writeFailed(error.localizedDescription)
        }
    }

    // MARK: - Script (pure, tested)

    static func commandInvoking(_ scriptURL: URL) -> String {
        shellQuoted(scriptURL.path)
    }

    /// The status line command: saves `rate_limits` for the app, then runs the
    /// previous status line with the same input so its output still shows.
    static func script(stateURL: URL, previousCommand: String?) -> String {
        let previous = previousCommand.map(shellQuoted) ?? "''"
        return """
        #!/bin/sh
        # Written by Morax Garage (Settings > Comptes > Abonnement Claude).
        # Saves only Claude Code's rate_limits for the app, then runs the status line
        # configured before, if any. Turn it off in Morax Garage to restore that one.
        umask 077
        state=\(shellQuoted(stateURL.path))
        previous=\(previous)
        input=$(cat)
        tmp="$state.tmp.$$"
        if printf '%s' "$input" | /usr/bin/plutil -extract rate_limits json -o "$tmp" - 2>/dev/null; then
            mv -f "$tmp" "$state"
        else
            rm -f "$tmp"
        fi
        if [ -n "$previous" ]; then
            printf '%s' "$input" | /bin/sh -c "$previous"
        fi

        """
    }

    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
