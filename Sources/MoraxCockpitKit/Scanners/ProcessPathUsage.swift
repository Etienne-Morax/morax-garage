import Darwin
import Foundation

/// Paths the user's running processes hold: working directories, executables and open
/// files. Read once per scan through libproc, without spawning anything.
///
/// Used to leave alone build output that a dev server, a build or an agent session is
/// working with: trashing it mid-run breaks that process, and the files vanish from under
/// the batch.
public struct ProcessPathUsage: Sendable {
    public let workingDirectories: Set<String>
    /// Executables and regular files held open, as `realpath(3)` reports them.
    public let openPaths: Set<String>

    /// Spelling-insensitive forms, computed once: a scan checks hundreds of artefacts
    /// against thousands of open files.
    private let comparableWorkingDirectories: [String]
    private let comparableOpenPaths: [String]

    public init(workingDirectories: Set<String>, openPaths: Set<String> = []) {
        self.workingDirectories = workingDirectories
        self.openPaths = openPaths
        self.comparableWorkingDirectories = workingDirectories.map(FilePaths.comparable)
        self.comparableOpenPaths = openPaths.map(FilePaths.comparable)
    }

    /// Nothing known to be in use.
    public static let nothingInUse = ProcessPathUsage(workingDirectories: [])

    /// The current state of this Mac, or `nil` when the process list cannot be read
    /// (callers must then treat everything as possibly in use).
    public static func current() -> ProcessPathUsage? {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(capacity) * 2)
        let listed = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard listed > 0 else { return nil }

        let ownPID = getpid()
        var directories = Set<String>()
        var open = Set<String>()
        for pid in pids.prefix(Int(listed)) where pid > 0 && pid != ownPID {
            if let directory = workingDirectory(of: pid) { directories.insert(directory) }
            if let executable = executable(of: pid) { open.insert(executable) }
            open.formUnion(openVnodePaths(of: pid))
        }
        return ProcessPathUsage(workingDirectories: directories, openPaths: open)
    }

    /// True when a process uses `artefact` itself or works in the project it belongs to.
    ///
    /// - `artefact`: the build folder (`node_modules`, `dist`, …).
    /// - `project`: the folder holding it.
    ///
    /// The project's scope widens to its git repository when it has one, so a session at
    /// the root of a monorepo protects `apps/web/node_modules` too. A process working
    /// above that scope (the home folder, a folder of many repositories) does not count.
    public func isInUse(artefact: URL, project: URL) -> Bool {
        let artefactPath = FilePaths.comparable(FilePaths.canonical(artefact))
        if comparableOpenPaths.contains(where: { FilePaths.isSameOrInside($0, artefactPath) }) {
            return true
        }
        let scope = Self.repositoryRoot(containing: project) ?? project
        let scopePath = FilePaths.comparable(FilePaths.canonical(scope))
        return comparableWorkingDirectories.contains { FilePaths.isSameOrInside($0, scopePath) }
    }

    /// Nearest folder at or above `folder` holding a `.git` entry (a worktree's `.git` is a
    /// file), stopping before the home folder and the volume root.
    static func repositoryRoot(containing folder: URL) -> URL? {
        let fileManager = FileManager.default
        let home = FilePaths.canonical(fileManager.homeDirectoryForCurrentUser)
        var current = URL(fileURLWithPath: FilePaths.canonical(folder))
        while current.path != "/" && current.path != home {
            if fileManager.fileExists(atPath: current.appendingPathComponent(".git").path) {
                return current
            }
            current = current.deletingLastPathComponent()
        }
        return nil
    }

    // MARK: - libproc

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

    /// Paths of the vnodes (files and folders) a process holds open.
    private static func openVnodePaths(of pid: pid_t) -> [String] {
        let bufferBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bufferBytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bufferBytes) / stride)
        let filled = descriptors.withUnsafeMutableBytes { buffer in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
        }
        guard filled > 0 else { return [] }

        var paths: [String] = []
        let infoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        for descriptor in descriptors.prefix(Int(filled) / stride)
        where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, infoSize) == infoSize else {
                continue
            }
            let path = withUnsafeBytes(of: &info.pvip.vip_path) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            if !path.isEmpty { paths.append(path) }
        }
        return paths
    }
}
