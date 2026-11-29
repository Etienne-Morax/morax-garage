import Foundation
@testable import MoraxCockpitKit

/// Fixtures for the AI and dev categories: temporary folders only, a fake command runner,
/// and real child processes for the "in use" cases.
enum AIDevFixtures {
    static let old = Date().addingTimeInterval(-30 * 24 * 60 * 60)

    static func makeRoot(_ prefix: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return URL(fileURLWithPath: FilePaths.canonical(root))
    }

    /// A folder holding one file of `bytes`.
    @discardableResult
    static func makeFolder(_ url: URL, bytes: Int = 2 * 1024 * 1024, file: String = "data.bin") throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url.appendingPathComponent(file))
        return url
    }

    /// Dates `url` and everything inside it to `date`.
    static func age(_ url: URL, to date: Date = old) throws {
        let fileManager = FileManager.default
        if let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: nil) {
            for case let item as URL in enumerator {
                try fileManager.setAttributes([.modificationDate: date], ofItemAtPath: item.path)
            }
        }
        try fileManager.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    /// Starts `/bin/sleep` working in `cwd`; callers wait until libproc reports it.
    static func spawnSleeper(in cwd: URL) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        process.currentDirectoryURL = cwd
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        process.waitUntilExit()
    }
}

/// Records every command; answers from a table. Never runs anything.
final class FakeSpaceCommandRunner: SpaceCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var installed: Set<String>
    private var responses: [String: SpaceCommandOutput]
    private var commandLines: [String]?
    private var recorded: [[String]] = []
    var onRun: ((String, [String]) -> Void)?

    init(installed: Set<String>, responses: [String: SpaceCommandOutput] = [:], commandLines: [String]? = []) {
        self.installed = installed
        self.responses = responses
        self.commandLines = commandLines
    }

    var commands: [[String]] { lock.withLock { recorded } }

    func setCommandLines(_ lines: [String]?) { lock.withLock { commandLines = lines } }

    func executable(named tool: String) -> URL? {
        lock.withLock { installed.contains(tool) } ? URL(fileURLWithPath: "/fake/bin/\(tool)") : nil
    }

    func run(_ executable: URL, arguments: [String], timeout: TimeInterval) -> SpaceCommandOutput? {
        let tool = executable.lastPathComponent
        let key = ([tool] + arguments).joined(separator: " ")
        let response = lock.withLock { () -> SpaceCommandOutput? in
            recorded.append([tool] + arguments)
            return responses[key]
        }
        onRun?(tool, arguments)
        return response ?? SpaceCommandOutput(status: 0, standardOutput: "")
    }

    func runningCommandLines() -> [String]? { lock.withLock { commandLines } }
}
