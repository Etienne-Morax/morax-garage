import AppKit
import MoraxCockpitKit

/// Runs a command in a new Terminal window by opening a `.command` script. Opening a
/// document needs no Apple Events access, which a notarized build lacks.
@MainActor
enum TerminalLauncher {
    private static let terminalBundleID = "com.apple.Terminal"

    /// Opens Terminal on `executable arguments`. Returns false if nothing could be opened.
    @discardableResult
    static func run(scriptName: String, executable: String, arguments: [String]) -> Bool {
        guard let script = try? TerminalCommandScript.write(named: scriptName, executable: executable, arguments: arguments),
              let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminalBundleID) else {
            return false
        }
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    /// Puts `text` on the pasteboard, the fallback when Terminal cannot be opened.
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
