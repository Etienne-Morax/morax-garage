import Foundation

/// A `.command` file that Terminal runs when the app opens it. Opening a document
/// needs no Apple Events permission, unlike scripting Terminal, which a notarized
/// build with the hardened runtime cannot do without an extra entitlement.
public enum TerminalCommandScript {
    /// Script text running `executable` with `arguments`, each single-quoted for zsh.
    public static func contents(executable: String, arguments: [String]) -> String {
        let command = ([executable] + arguments).map(shellQuoted).joined(separator: " ")
        return "#!/bin/zsh\n\(command)\n"
    }

    /// Writes the script under `directory` as `<name>.command`, executable by its owner.
    public static func write(
        named name: String,
        executable: String,
        arguments: [String],
        in directory: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        let url = directory.appendingPathComponent("\(name).command")
        try contents(executable: executable, arguments: arguments).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
