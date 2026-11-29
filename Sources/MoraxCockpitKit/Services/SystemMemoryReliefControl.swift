import Foundation
import AppKit
import Darwin

/// True inside `swift test` / Xcode tests. The real process, `colima` and notification layers
/// refuse to act there: CI runs on Etienne's own session, where a stray signal would hit live work.
public enum TestEnvironmentGuard {
    public static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }
}

/// Production layer for « Alléger la mémoire » and the memory panel: `ps`, `proc_pid_rusage`,
/// Claude transcripts, `colima` and `docker`, `kill`.
public struct SystemMemoryReliefControl: MemoryReliefSystemControlling {
    private static let psTimeout: TimeInterval = 10
    private static let colimaStatusTimeout: TimeInterval = 10
    private static let dockerTimeout: TimeInterval = 10
    private static let colimaStopTimeout: TimeInterval = 120
    static let colimaBinaryCandidates = ["/opt/homebrew/bin/colima", "/usr/local/bin/colima"]
    static let dockerBinaryCandidates = ["/opt/homebrew/bin/docker", "/usr/local/bin/docker"]

    private let claudeProjectsDirectory: URL

    public init(claudeProjectsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/projects", isDirectory: true)) {
        self.claudeProjectsDirectory = claudeProjectsDirectory
    }

    // MARK: Listing

    public func sampleProcesses() async -> [MemoryProcessSample] {
        // Full command lines run to several hundred KB here. ProcessRunner reads the pipe only
        // after exit, so a listing that size fills the pipe and times out; this reader drains it.
        let output = await Task.detached(priority: .utility) {
            ProcessMetricsService.runCapturingOutput(
                executableURL: URL(fileURLWithPath: "/bin/ps"),
                arguments: ["-axww", "-o", "pid,ppid,etime,command"],
                timeout: Self.psTimeout
            )
        }.value
        let entries = VibeCodingBoostService.parseProcessTable(output)
        let timebase = Self.timebase
        return entries.map { entry in
            let usage = Self.resourceUsage(pid: entry.pid)
            return MemoryProcessSample(
                pid: entry.pid,
                ppid: entry.ppid,
                etime: entry.etime,
                command: entry.command,
                footprintBytes: usage.map { Int64(clamping: $0.ri_phys_footprint) } ?? 0,
                cpuTimeNanos: usage.map { ($0.ri_user_time &+ $0.ri_system_time) &* UInt64(timebase.numer) / UInt64(max(1, timebase.denom)) },
                diskIOBytes: usage.map { $0.ri_diskio_bytesread &+ $0.ri_diskio_byteswritten },
                startTime: usage.map { $0.ri_proc_start_abstime },
                executablePath: Self.executablePath(of: entry.pid)
            )
        }
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    private static func resourceUsage(pid: Int32) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? info : nil
    }

    public func frontmostApplicationPid() async -> Int32? {
        await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    }

    // MARK: Session activity

    public func lastActivityDates(forSessionPids pids: [Int32]) async -> [Int32: Date] {
        var dates: [Int32: Date] = [:]
        for pid in pids {
            guard let directory = Self.workingDirectory(of: pid) else { continue }
            let transcripts = claudeProjectsDirectory.appendingPathComponent(Self.transcriptFolderName(for: directory), isDirectory: true)
            if let date = Self.newestModification(in: transcripts) { dates[pid] = date }
        }
        return dates
    }

    /// Claude Code stores a project's transcripts under its working directory with every
    /// character other than a letter, a digit or `-` replaced by `-`.
    static func transcriptFolderName(for workingDirectory: String) -> String {
        String(workingDirectory.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "-" })
    }

    /// Newest modification among the folder's entries and one level below (per-session folders).
    /// Several sessions sharing a folder share the newest date, which only makes them look younger.
    static func newestModification(in directory: URL) -> Date? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else {
            return nil
        }
        var newest: Date?
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: Set(keys))
            if let date = values?.contentModificationDate, date > (newest ?? .distantPast) { newest = date }
            guard values?.isDirectory == true,
                  let children = try? fileManager.contentsOfDirectory(at: entry, includingPropertiesForKeys: keys) else { continue }
            for child in children {
                if let date = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                   date > (newest ?? .distantPast) {
                    newest = date
                }
            }
        }
        return newest
    }

    private static let executablePathCapacity = 4 * Int(MAXPATHLEN)

    private static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: executablePathCapacity)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return path.isEmpty ? nil : path
    }

    private static func workingDirectory(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    // MARK: Colima

    public func runningColimaContainerCount() async -> Int? {
        guard let colima = Self.firstExecutable(Self.colimaBinaryCandidates),
              let docker = Self.firstExecutable(Self.dockerBinaryCandidates),
              let status = try? await ProcessRunner.shared.run(
                  executableURL: URL(fileURLWithPath: colima),
                  arguments: ["status", "--json"],
                  timeout: Self.colimaStatusTimeout
              ),
              status.isSuccess,
              let socket = Self.dockerSocket(fromColimaStatus: status.standardOutput),
              let listing = try? await ProcessRunner.shared.run(
                  executableURL: URL(fileURLWithPath: docker),
                  arguments: ["-H", socket, "ps", "-q"],
                  timeout: Self.dockerTimeout
              ),
              listing.isSuccess
        else { return nil }
        return listing.standardOutput.split(whereSeparator: \.isNewline).filter { !$0.isEmpty }.count
    }

    /// The Docker socket from `colima status --json`, only for the Docker runtime: with
    /// containerd or Incus `docker ps` would not see the containers.
    static func dockerSocket(fromColimaStatus json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["runtime"] as? String == "docker",
              let socket = object["docker_socket"] as? String, socket.hasPrefix("unix://")
        else { return nil }
        return socket
    }

    private static func firstExecutable(_ candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public func stopColima() async -> Bool {
        guard !TestEnvironmentGuard.isRunningTests, let colima = Self.firstExecutable(Self.colimaBinaryCandidates) else {
            return false
        }
        let result = try? await ProcessRunner.shared.run(
            executableURL: URL(fileURLWithPath: colima),
            arguments: ["stop"],
            timeout: Self.colimaStopTimeout
        )
        return result?.isSuccess == true
    }

    // MARK: Memory and signals

    public func memoryStatus() -> (swapUsedBytes: Int64, pressureFraction: Double?) {
        let metrics = SystemMemoryCalculator.sampleCurrent()
        return (metrics.swapUsedBytes, metrics.pressureFraction)
    }

    public func terminate(pid: Int32) -> Bool {
        guard !TestEnvironmentGuard.isRunningTests, pid > 1 else { return false }
        return kill(pid, SIGTERM) == 0
    }

    public func sleep(seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
