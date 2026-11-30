import Foundation

/// A cache folder the purge may delete for good: its owner refills it on demand.
public struct CacheCandidate: Sendable, Equatable {
    public let category: ClaudePurgeCategory
    public let url: URL
    /// Folder the deletion must stay inside.
    public let root: URL
    public let label: String
    public let ownerApp: ClaudePurgeOwnerApp?
}

/// Finds the caches the « Libérer l'espace » purge offers beyond Claude leftovers: Xcode
/// device symbols, package-manager downloads, app caches and photo-app previews.
///
/// It only lists what exists; whether a candidate may go (owner app closed, nothing runs
/// from it, untouched long enough) is decided by the purge, at planning and again right
/// before deletion. Deliberately left out: the pnpm store and `~/.npm/_npx` (tools and MCP
/// servers run from them), Hugging Face and Ollama models, Lightroom smart previews and
/// catalogs, Capture One sessions' adjustments.
public struct CacheTargetLocator: Sendable {
    struct FixedTarget: Sendable {
        let relativePath: String
        let label: String
        let category: ClaudePurgeCategory
        var ownerApp: ClaudePurgeOwnerApp?
    }

    static let xcode = ClaudePurgeOwnerApp(name: "Xcode", bundleIdentifiers: ["com.apple.dt.Xcode"])
    static let adobeRawEditors = ClaudePurgeOwnerApp(
        name: String(localized: "Photoshop, Lightroom ou Bridge"),
        bundleIdentifiers: ["com.adobe.Photoshop", "com.adobe.LightroomClassicCC7", "com.adobe.lightroomCC", "com.adobe.bridge"]
    )
    static let lightroomClassic = ClaudePurgeOwnerApp(name: "Lightroom Classic", bundleIdentifiers: ["com.adobe.LightroomClassicCC7"])
    static let captureOne = ClaudePurgeOwnerApp(name: "Capture One", bundleIdentifiers: ["com.captureone", "com.phaseone"])

    static let deviceSupportFolders = [
        "iOS DeviceSupport", "iPadOS DeviceSupport", "watchOS DeviceSupport", "tvOS DeviceSupport", "visionOS DeviceSupport"
    ].map { "Library/Developer/Xcode/\($0)" }

    static let toolCaches: [FixedTarget] = [
        FixedTarget(relativePath: ".npm/_cacache", label: String(localized: "Cache npm"), category: .toolCaches),
        FixedTarget(relativePath: ".cache/uv", label: String(localized: "Cache uv"), category: .toolCaches),
        FixedTarget(relativePath: "Library/Caches/pip", label: String(localized: "Cache pip"), category: .toolCaches),
        FixedTarget(relativePath: "Library/Caches/Yarn", label: String(localized: "Cache Yarn"), category: .toolCaches),
        FixedTarget(relativePath: "Library/Caches/go-build", label: String(localized: "Cache Go"), category: .toolCaches),
        FixedTarget(relativePath: "Library/Caches/CocoaPods", label: String(localized: "Cache CocoaPods"), category: .toolCaches),
        FixedTarget(relativePath: "Library/Caches/Homebrew", label: String(localized: "Téléchargements Homebrew"), category: .toolCaches),
        FixedTarget(relativePath: "Library/Caches/org.swift.swiftpm", label: String(localized: "Cache SwiftPM"), category: .toolCaches, ownerApp: xcode)
    ]

    static let appCaches: [FixedTarget] = [
        FixedTarget(relativePath: "Library/Caches/aftershoot", label: "Aftershoot", category: .appCaches,
                    ownerApp: ClaudePurgeOwnerApp(name: "Aftershoot", bundleIdentifiers: ["com.aftershoot"])),
        FixedTarget(relativePath: "Library/Caches/aftershoot-backend", label: String(localized: "Aftershoot (moteur)"), category: .appCaches,
                    ownerApp: ClaudePurgeOwnerApp(name: "Aftershoot", bundleIdentifiers: ["com.aftershoot"])),
        FixedTarget(relativePath: "Library/Caches/aftershoot-updater", label: String(localized: "Aftershoot (mises à jour)"), category: .appCaches,
                    ownerApp: ClaudePurgeOwnerApp(name: "Aftershoot", bundleIdentifiers: ["com.aftershoot"])),
        FixedTarget(relativePath: "Library/Caches/com.google.antigravity", label: "Antigravity", category: .appCaches,
                    ownerApp: ClaudePurgeOwnerApp(name: "Antigravity", bundleIdentifiers: ["com.google.antigravity"])),
        FixedTarget(relativePath: "Library/Caches/com.google.antigravity.ShipIt", label: String(localized: "Antigravity (mises à jour)"), category: .appCaches,
                    ownerApp: ClaudePurgeOwnerApp(name: "Antigravity", bundleIdentifiers: ["com.google.antigravity"])),
        FixedTarget(relativePath: "Movies/CapCut/User Data/CEF/Cache", label: String(localized: "CapCut (navigateur intégré)"), category: .appCaches,
                    ownerApp: ClaudePurgeOwnerApp(name: "CapCut", bundleIdentifiers: ["com.lemon.lvoverseas", "com.lemon.lvpro"])),
        FixedTarget(relativePath: "Library/Application Support/Google/GoogleUpdater/crx_cache", label: String(localized: "Mises à jour Google téléchargées"), category: .appCaches),
        FixedTarget(relativePath: "Library/Caches/Adobe Camera Raw 2", label: "Camera Raw", category: .appCaches, ownerApp: adobeRawEditors),
        FixedTarget(relativePath: "Library/Application Support/Adobe/CameraRaw/Cache", label: String(localized: "Camera Raw (aperçus)"), category: .appCaches, ownerApp: adobeRawEditors)
    ]

    static let playwrightPath = "Library/Caches/ms-playwright"
    static let picturesPath = "Pictures"
    /// Levels below `~/Pictures` searched for Lightroom catalogs and Capture One sessions.
    static let previewSearchDepth = 5
    static let lightroomPreviewsSuffix = " Previews.lrdata"
    static let lightroomSmartPreviewsSuffix = " Smart Previews.lrdata"

    let home: URL

    public init(home: URL) {
        self.home = home
    }

    public func candidates() -> [CacheCandidate] {
        deviceSupportCandidates()
            + fixedCandidates(Self.toolCaches)
            + playwrightCandidates()
            + fixedCandidates(Self.appCaches)
            + photoPreviewCandidates()
    }

    /// One entry per device and OS build Xcode copied symbols from.
    private func deviceSupportCandidates() -> [CacheCandidate] {
        Self.deviceSupportFolders.flatMap { relativePath -> [CacheCandidate] in
            let folder = home.appendingPathComponent(relativePath)
            return Self.childDirectories(of: folder).map { entry in
                CacheCandidate(category: .deviceSupport, url: entry, root: folder,
                               label: "\(folder.lastPathComponent) · \(entry.lastPathComponent)", ownerApp: nil)
            }
        }
    }

    private func fixedCandidates(_ targets: [FixedTarget]) -> [CacheCandidate] {
        targets.compactMap { target in
            let url = home.appendingPathComponent(target.relativePath)
            guard FilePaths.isDirectory(url) else { return nil }
            return CacheCandidate(category: target.category, url: url, root: url.deletingLastPathComponent(),
                                  label: target.label, ownerApp: target.ownerApp)
        }
    }

    /// Older builds of each Playwright browser; the newest build of every browser stays.
    private func playwrightCandidates() -> [CacheCandidate] {
        let root = home.appendingPathComponent(Self.playwrightPath)
        let children = Self.childDirectories(of: root)
        let superseded = Set(RecurringCacheScanner.supersededPlaywrightBuilds(children.map(\.lastPathComponent)))
        return children.filter { superseded.contains($0.lastPathComponent) }.map { url in
            CacheCandidate(category: .toolCaches, url: url, root: root, label: "Playwright · \(url.lastPathComponent)", ownerApp: nil)
        }
    }

    /// Lightroom Classic standard previews next to their catalog, and Capture One session
    /// caches (`CaptureOne/Cache`). Smart previews are never offered: they are the only
    /// editable copy while the originals are offline.
    private func photoPreviewCandidates() -> [CacheCandidate] {
        var found: [CacheCandidate] = []
        var pending: [(url: URL, depth: Int)] = [(home.appendingPathComponent(Self.picturesPath), 0)]
        while let (folder, depth) = pending.popLast() {
            for child in Self.childDirectories(of: folder) {
                let name = child.lastPathComponent
                if let candidate = previewCandidate(child, named: name, in: folder) {
                    found.append(candidate)
                } else if depth + 1 < Self.previewSearchDepth, !Self.isPackageLike(child) {
                    pending.append((child, depth + 1))
                }
            }
        }
        return found.sorted { $0.url.path < $1.url.path }
    }

    private func previewCandidate(_ child: URL, named name: String, in folder: URL) -> CacheCandidate? {
        if name.hasSuffix(Self.lightroomPreviewsSuffix), !name.hasSuffix(Self.lightroomSmartPreviewsSuffix) {
            let catalog = String(name.dropLast(Self.lightroomPreviewsSuffix.count)) + ".lrcat"
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(catalog).path) else { return nil }
            return CacheCandidate(category: .photoPreviews, url: child, root: folder,
                                  label: "Lightroom · \(name)", ownerApp: Self.lightroomClassic)
        }
        if name == "CaptureOne" {
            let cache = child.appendingPathComponent("Cache")
            guard FilePaths.isDirectory(cache) else { return nil }
            return CacheCandidate(category: .photoPreviews, url: cache, root: child,
                                  label: "Capture One · \(folder.lastPathComponent)", ownerApp: Self.captureOne)
        }
        return nil
    }

    /// Library and catalog bundles are never searched, registered as packages or not.
    static let opaqueFolderExtensions: Set<String> = [
        "photoslibrary", "photolibrary", "aplibrary", "lrdata", "lrcat-data", "cocatalog", "cosessiondb", "fcpbundle", "app"
    ]

    private static func isPackageLike(_ url: URL) -> Bool {
        if opaqueFolderExtensions.contains(url.pathExtension.lowercased()) { return true }
        return (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }

    /// Real sub-folders, hidden ones and links excluded.
    static func childDirectories(of folder: URL) -> [URL] {
        let children = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return children.filter { child in
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
