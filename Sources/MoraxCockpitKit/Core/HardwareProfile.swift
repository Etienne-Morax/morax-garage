import Foundation

/// What the host Mac can report, and how hard the app should poll it.
///
/// Apple Silicon Macs stream rich telemetry through macmon (clusters, power, GPU frequency).
/// Intel Macs, such as older iMacs, cannot run macmon: the app reads their sensors through the
/// SMC instead and samples less often, so that monitoring stays cheap on an older CPU.
public struct HardwareProfile: Sendable, Equatable {
    public enum Architecture: String, Sendable, Equatable {
        case appleSilicon
        case intel
    }

    /// Sampling interval on Apple Silicon, where macmon streams cheaply.
    public static let appleSiliconTelemetryInterval: TimeInterval = 1.5
    /// Sampling interval on Intel: each native sample costs more on an older CPU.
    public static let intelTelemetryInterval: TimeInterval = 3.0

    public let architecture: Architecture
    /// Hardware model identifier, for example `iMac20,1` or `Mac17,6`.
    public let modelIdentifier: String
    /// CPU marketing name, for example `Intel(R) Core(TM) i7-10700K CPU @ 3.80GHz`.
    public let cpuBrand: String

    public init(architecture: Architecture, modelIdentifier: String, cpuBrand: String) {
        self.architecture = architecture
        self.modelIdentifier = modelIdentifier
        self.cpuBrand = cpuBrand
    }

    public var isIntel: Bool { architecture == .intel }

    /// macmon only works on Apple Silicon.
    public var usesMacmon: Bool { architecture == .appleSilicon }

    /// Intel Macs expose temperatures and fans through the SMC.
    public var usesSMCSensors: Bool { architecture == .intel }

    public var telemetryInterval: TimeInterval {
        switch architecture {
        case .appleSilicon: return Self.appleSiliconTelemetryInterval
        case .intel: return Self.intelTelemetryInterval
        }
    }

    /// Source label shown in the dashboard status badge.
    public var nativeTelemetrySource: String {
        isIntel ? "Intel SMC + Darwin" : "Darwin"
    }

    /// Short CPU label for gauge footers ("Apple M5 Max", "Core i7-10700K").
    public var shortCPUName: String {
        Self.shortCPUName(from: cpuBrand, architecture: architecture)
    }

    static func shortCPUName(from brand: String, architecture: Architecture) -> String {
        let trimmed = brand.trimmingCharacters(in: .whitespaces)
        guard architecture == .intel else {
            return trimmed.isEmpty ? "Apple Silicon" : trimmed
        }
        let cleaned = trimmed
            .replacingOccurrences(of: "(R)", with: "")
            .replacingOccurrences(of: "(TM)", with: "")
            .replacingOccurrences(of: "Intel ", with: "")
            .replacingOccurrences(of: " CPU", with: "")
        let withoutClock = cleaned.components(separatedBy: " @").first ?? cleaned
        let collapsed = withoutClock
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        return collapsed.isEmpty ? "Intel" : collapsed
    }

    /// Builds a profile from raw sysctl readings.
    ///
    /// - Parameter hasArm64: `hw.optional.arm64`, which stays true for a Rosetta-translated
    ///   process, so an x86_64 build running on Apple Silicon still uses macmon.
    public static func resolve(hasArm64: Bool, modelIdentifier: String?, cpuBrand: String?) -> HardwareProfile {
        HardwareProfile(
            architecture: hasArm64 ? .appleSilicon : .intel,
            modelIdentifier: modelIdentifier ?? "Mac",
            cpuBrand: cpuBrand ?? ""
        )
    }

    /// The profile of the running Mac, read once.
    public static let current: HardwareProfile = resolve(
        hasArm64: sysctlInt("hw.optional.arm64") == 1,
        modelIdentifier: sysctlString("hw.model"),
        cpuBrand: sysctlString("machdep.cpu.brand_string")
    )

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
