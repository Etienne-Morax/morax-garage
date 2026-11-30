import Darwin
import Foundation

// MARK: - Working directories

/// Tells which folders running processes work in and which binaries they run, so a
/// worktree or a Claude Code version in use is left alone.
public protocol WorkingDirectoryProbing: Sendable {
    /// Working directories of the user's processes, or `nil` when they could not be read:
    /// callers must then treat every folder as possibly in use.
    func workingDirectories() async -> Set<String>?
    /// Executables the user's processes run, or `nil` when they could not be read.
    func executablePaths() async -> Set<String>?
}

/// Reads each process's current directory and executable through libproc, without
/// spawning anything. Only the user's own processes are visible, which is all a Claude
/// session runs as.
public struct ProcessWorkingDirectoryProbe: WorkingDirectoryProbing {
    public init() {}

    public func workingDirectories() async -> Set<String>? {
        await Blocking.run { Self.readProcessPaths()?.workingDirectories }
    }

    public func executablePaths() async -> Set<String>? {
        await Blocking.run { Self.readProcessPaths()?.executables }
    }

    static func readProcessPaths() -> (workingDirectories: Set<String>, executables: Set<String>)? {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(capacity) * 2)
        let listed = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard listed > 0 else { return nil }

        var directories = Set<String>()
        var executables = Set<String>()
        for pid in pids.prefix(Int(listed)) where pid > 0 {
            if let directory = workingDirectory(of: pid) { directories.insert(directory) }
            if let executable = executable(of: pid) { executables.insert(executable) }
        }
        return (directories, executables)
    }

    private static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    private static let executablePathCapacity = 4 * Int(MAXPATHLEN)

    private static func executable(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: executablePathCapacity)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return path.isEmpty ? nil : path
    }
}

enum WorkingDirectoryUse {
    /// True when a process works in `path` or anywhere below it. APFS is case-insensitive
    /// and paths may come in either Unicode form: a false match only means "left alone".
    static func isInUse(_ path: String, workingDirectories: Set<String>) -> Bool {
        let target = FilePaths.comparable(path)
        return workingDirectories.contains { FilePaths.isSameOrInside(FilePaths.comparable($0), target) }
    }
}

// MARK: - Simulators

public struct SimulatorDevice: Sendable, Equatable {
    public let udid: String
    public let name: String
    /// True unless simctl reports the device fully shut down (booting counts as booted).
    public let isBooted: Bool
    public let isAvailable: Bool
    public let dataSizeBytes: Int64

    public init(udid: String, name: String, isBooted: Bool, isAvailable: Bool, dataSizeBytes: Int64) {
        self.udid = udid
        self.name = name
        self.isBooted = isBooted
        self.isAvailable = isAvailable
        self.dataSizeBytes = dataSizeBytes
    }
}

public protocol SimulatorControlling: Sendable {
    func devices() async throws -> [SimulatorDevice]
    func erase(udid: String) async throws
    func deleteUnavailable() async throws
}

public enum SimctlError: Error, LocalizedError, Equatable {
    case unexpectedOutput
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unexpectedOutput: return String(localized: "Réponse inattendue de simctl.")
        case .commandFailed(let message): return message.isEmpty ? String(localized: "simctl a échoué.") : message
        }
    }
}

/// Simulators go through `xcrun simctl`: removing their folders behind CoreSimulator's
/// back would corrupt the device set, the same reason Ollama models go through `ollama rm`.
public struct SimctlSimulatorControl: SimulatorControlling {
    static let xcrun = URL(fileURLWithPath: "/usr/bin/xcrun")
    static let listTimeout: TimeInterval = 30
    static let actionTimeout: TimeInterval = 180

    public init() {}

    public func devices() async throws -> [SimulatorDevice] {
        let output = try await simctl(["list", "devices", "--json"], timeout: Self.listTimeout)
        return try Self.parseDevices(Data(output.utf8))
    }

    public func erase(udid: String) async throws {
        _ = try await simctl(["erase", udid], timeout: Self.actionTimeout)
    }

    public func deleteUnavailable() async throws {
        _ = try await simctl(["delete", "unavailable"], timeout: Self.actionTimeout)
    }

    private func simctl(_ arguments: [String], timeout: TimeInterval) async throws -> String {
        let result = try await PipedCommand.run(Self.xcrun, arguments: ["simctl"] + arguments, timeout: timeout)
        guard result.status == 0 else {
            throw SimctlError.commandFailed(result.standardError.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result.standardOutput
    }

    /// Parses `simctl list devices --json`. Entries without an identifier or a name are skipped.
    static func parseDevices(_ data: Data) throws -> [SimulatorDevice] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let runtimes = root["devices"] as? [String: Any] else {
            throw SimctlError.unexpectedOutput
        }
        var devices: [SimulatorDevice] = []
        for runtime in runtimes.keys.sorted() {
            guard let entries = runtimes[runtime] as? [[String: Any]] else { continue }
            devices += entries.compactMap(device(from:))
        }
        return devices
    }

    private static func device(from entry: [String: Any]) -> SimulatorDevice? {
        guard let udid = entry["udid"] as? String, let name = entry["name"] as? String else { return nil }
        let state = entry["state"] as? String ?? ""
        return SimulatorDevice(
            udid: udid,
            name: name,
            isBooted: state != "Shutdown",
            isAvailable: entry["isAvailable"] as? Bool ?? false,
            dataSizeBytes: (entry["dataPathSize"] as? NSNumber)?.int64Value ?? 0
        )
    }
}

// MARK: - Disk usage

/// Bytes a deletion would actually give back, hidden content included (pnpm keeps
/// everything under `node_modules/.pnpm`). APFS clones and hard-linked files are left
/// out: their blocks stay in use elsewhere (pnpm imports packages from its store as
/// clones), so counting them would announce space that never comes back. Symbolic links
/// are not followed.
public struct DiskUsageMeter: Sendable {
    static let maximumConcurrentWalks = 4

    public init() {}

    public func allocatedBytes(of urls: [URL]) async -> [URL: Int64] {
        await withTaskGroup(of: (URL, Int64).self) { group in
            var sizes: [URL: Int64] = [:]
            var pending = urls[...]
            for _ in 0..<Self.maximumConcurrentWalks {
                guard let url = pending.popFirst() else { break }
                group.addTask { await Self.measure(url) }
            }
            while let (url, size) = await group.next() {
                sizes[url] = size
                if let next = pending.popFirst() {
                    group.addTask { await Self.measure(next) }
                }
            }
            return sizes
        }
    }

    private static func measure(_ url: URL) async -> (URL, Int64) {
        let size = await Blocking.run { allocatedBytes(of: url) }
        return (url, size)
    }

    static let measuredKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .mayShareFileContentKey, .linkCountKey
    ]

    static func allocatedBytes(of url: URL) -> Int64 {
        guard FilePaths.isDirectory(url) else { return freeableBytes(of: url) }
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(measuredKeys), options: []) else {
            return 0
        }
        var total: Int64 = 0
        for case let item as URL in enumerator {
            total += freeableBytes(of: item)
        }
        return total
    }

    /// What deleting this one file frees: nothing for a clone or a file linked elsewhere.
    private static func freeableBytes(of file: URL) -> Int64 {
        guard let values = try? file.resourceValues(forKeys: measuredKeys),
              values.isRegularFile == true,
              values.mayShareFileContent != true,
              (values.linkCount ?? 1) <= 1 else { return 0 }
        return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
    }
}

// MARK: - Commands

/// Runs a command while draining its output and error streams, so output larger than a
/// pipe buffer never stalls it (`ProcessRunner.run` only reads its pipes after exit).
enum PipedCommand {
    struct Output: Sendable {
        let status: Int32
        let standardOutput: String
        let standardError: String
    }

    enum Failure: Error, LocalizedError {
        case launchFailed(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .launchFailed(let reason): return String(localized: "Lancement impossible : \(reason)")
            case .timedOut: return String(localized: "Délai dépassé.")
            }
        }
    }

    static func run(_ executable: URL, arguments: [String], environment: [String: String]? = nil, timeout: TimeInterval) async throws -> Output {
        try await Blocking.runThrowing {
            try runBlocking(executable, arguments: arguments, environment: environment, timeout: timeout)
        }
    }

    /// Synchronous form, for callers already off the main thread (scanners).
    static func runBlocking(_ executable: URL, arguments: [String], environment: [String: String]?, timeout: TimeInterval) throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw Failure.launchFailed(error.localizedDescription)
        }

        let timedOut = LockedFlag()
        let watchdog = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut.set()
            process.terminate()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)

        // stderr drains on a thread of its own. A second item on the GCD pool this call
        // already holds would deadlock once 64 commands run at once: every pool thread
        // would wait for a reader that no thread is left to run.
        let errorData = LockedData()
        let errorsDrained = DispatchSemaphore(value: 0)
        Thread {
            errorData.store(errors.fileHandleForReading.readDataToEndOfFile())
            errorsDrained.signal()
        }.start()
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        errorsDrained.wait()
        process.waitUntilExit()
        watchdog.cancel()

        if timedOut.isSet { throw Failure.timedOut }
        return Output(
            status: process.terminationStatus,
            standardOutput: String(decoding: outputData, as: UTF8.self),
            standardError: String(decoding: errorData.value, as: UTF8.self)
        )
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set() {
        lock.withLock { flag = true }
    }

    var isSet: Bool {
        lock.withLock { flag }
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func store(_ newData: Data) {
        lock.withLock { data = newData }
    }

    var value: Data {
        lock.withLock { data }
    }
}

// MARK: - Blocking work

/// Runs blocking file-system work on a utility queue, off Swift's cooperative pool, so a
/// long walk or deletion never starves other tasks.
enum Blocking {
    static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: work())
            }
        }
    }

    static func runThrowing<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}
