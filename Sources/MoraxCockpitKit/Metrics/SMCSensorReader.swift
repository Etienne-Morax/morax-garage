import Foundation
import IOKit
import os

/// Temperatures and fan speed read from the System Management Controller of an Intel Mac.
public struct SMCSensorReadings: Sendable, Equatable {
    public let cpuTemperature: Double?
    public let gpuTemperature: Double?
    public let fanSpeedRPM: Int?

    public init(cpuTemperature: Double?, gpuTemperature: Double?, fanSpeedRPM: Int?) {
        self.cpuTemperature = cpuTemperature
        self.gpuTemperature = gpuTemperature
        self.fanSpeedRPM = fanSpeedRPM
    }

    public static let empty = SMCSensorReadings(cpuTemperature: nil, gpuTemperature: nil, fanSpeedRPM: nil)
}

/// Temperatures, fan speed, and total system power read from Apple Silicon's `AppleSMC`.
public struct AppleSiliconSMCReadings: Sendable, Equatable {
    public let cpuTemperature: Double?
    public let gpuTemperature: Double?
    public let fanSpeedRPM: Int?
    public let systemPowerWatts: Double?

    public init(
        cpuTemperature: Double?,
        gpuTemperature: Double?,
        fanSpeedRPM: Int?,
        systemPowerWatts: Double?
    ) {
        self.cpuTemperature = cpuTemperature
        self.gpuTemperature = gpuTemperature
        self.fanSpeedRPM = fanSpeedRPM
        self.systemPowerWatts = systemPowerWatts
    }

    public static let empty = AppleSiliconSMCReadings(
        cpuTemperature: nil,
        gpuTemperature: nil,
        fanSpeedRPM: nil,
        systemPowerWatts: nil
    )
}

/// Decodes raw SMC values. Pure, so it is unit tested without hardware.
public enum SMCValueDecoder {
    /// Readings outside this range are sensor noise (an unplugged probe reads 0 or 128 °C).
    public static let plausibleTemperatureRange: ClosedRange<Double> = 5...125
    /// Fans of Intel iMacs top out well below this.
    public static let plausibleFanRange: ClosedRange<Double> = 0...10_000
    /// System power range in Watts for Mac laptops and desktops.
    public static let plausiblePowerRange: ClosedRange<Double> = 0.5...400.0

    /// Converts an SMC payload of the given four-character type into a number.
    public static func decode(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "sp78":
            // Signed fixed point, 7 integer bits and 8 fraction bits, big endian.
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
            return Double(raw) / 256.0
        case "fpe2":
            // Unsigned fixed point, 14 integer bits and 2 fraction bits, big endian.
            guard bytes.count >= 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4.0
        case "flt ":
            // IEEE 754 single precision, host (little) endian.
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        case "ui8 ":
            guard let first = bytes.first else { return nil }
            return Double(first)
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            return Double(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        default:
            return nil
        }
    }

    public static func powerWatts(type: String, bytes: [UInt8]) -> Double? {
        guard let value = decode(type: type, bytes: bytes), plausiblePowerRange.contains(value) else {
            return nil
        }
        return value
    }

    public static func temperature(type: String, bytes: [UInt8]) -> Double? {
        guard let value = decode(type: type, bytes: bytes), plausibleTemperatureRange.contains(value) else {
            return nil
        }
        return value
    }

    public static func fanSpeed(type: String, bytes: [UInt8]) -> Int? {
        guard let value = decode(type: type, bytes: bytes), plausibleFanRange.contains(value) else {
            return nil
        }
        return Int(value.rounded())
    }

    /// Packs a four-character SMC key such as `TC0P` into its 32-bit code.
    public static func code(for key: String) -> UInt32? {
        let scalars = Array(key.utf8)
        guard scalars.count == 4 else { return nil }
        return scalars.reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// Unpacks a 32-bit SMC type code into its four characters.
    public static func string(for code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> UInt32($0)) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Reads CPU/GPU temperatures and fan speed from the SMC of an Intel Mac.
///
/// The keys differ between models, so each sensor tries a list of candidates and keeps the
/// first one that answers. Key metadata is cached: a sample costs one SMC call per sensor.
public final class SMCSensorReader: @unchecked Sendable {
    public static let shared = SMCSensorReader()

    /// Candidate keys, most specific first. Die sensors beat proximity sensors.
    static let cpuTemperatureKeys = ["TC0D", "TC0E", "TC0F", "TC0P", "TCXC", "TC0H"]
    static let gpuTemperatureKeys = ["TGDD", "TG0D", "TG0P", "TG0H", "TGTD"]
    static let fanSpeedKeys = ["F0Ac"]

    private enum Selector {
        static let handleYPCEvent: UInt32 = 2
        static let readKey: UInt8 = 5
        static let getKeyFromIndex: UInt8 = 8
        static let getKeyInfo: UInt8 = 9
    }

    private struct KeyInfo {
        let size: UInt32
        let type: String
    }

    private let lock = NSLock()
    private var connection: io_connect_t = 0
    private var didAttemptOpen = false
    private var keyInfoCache: [String: KeyInfo] = [:]
    /// Keys the SMC answered for; `nil` until a sensor has been probed.
    private var resolvedKeys: [String: String] = [:]
    private var missingSensors: Set<String> = []
    private var didEnumerateAppleSiliconKeys = false
    private var appleSiliconCPUKeys: [String] = []
    private var appleSiliconGPUKeys: [String] = []
    private var appleSiliconFanKeys: [String] = []

    private static let logger = Logger(subsystem: "com.morax.garage", category: "smc")

    init() {}

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    public func read() -> SMCSensorReadings {
        lock.lock()
        defer { lock.unlock() }
        guard openIfNeeded() else { return .empty }
        return SMCSensorReadings(
            cpuTemperature: firstValue(sensor: "cpu", keys: Self.cpuTemperatureKeys, decode: SMCValueDecoder.temperature),
            gpuTemperature: firstValue(sensor: "gpu", keys: Self.gpuTemperatureKeys, decode: SMCValueDecoder.temperature),
            fanSpeedRPM: firstValue(sensor: "fan", keys: Self.fanSpeedKeys, decode: SMCValueDecoder.fanSpeed)
        )
    }

    /// Reads total system power (`PSTR`), averaged CPU/GPU die temperatures, and fan speed
    /// on Apple Silicon Macs. Keys are discovered once per process lifetime.
    public func readAppleSilicon() -> AppleSiliconSMCReadings {
        lock.lock()
        defer { lock.unlock() }
        guard openIfNeeded() else { return .empty }
        enumerateAppleSiliconKeysIfNeeded()

        let systemPower = readValue(key: "PSTR", decode: SMCValueDecoder.powerWatts)

        let cpuTemps = appleSiliconCPUKeys.compactMap { readValue(key: $0, decode: SMCValueDecoder.temperature) }
        let gpuTemps = appleSiliconGPUKeys.compactMap { readValue(key: $0, decode: SMCValueDecoder.temperature) }
        let fanSpeeds = appleSiliconFanKeys.compactMap { readValue(key: $0, decode: SMCValueDecoder.fanSpeed) }

        let avgCPU = cpuTemps.isEmpty ? nil : cpuTemps.reduce(0, +) / Double(cpuTemps.count)
        let avgGPU = gpuTemps.isEmpty ? nil : gpuTemps.reduce(0, +) / Double(gpuTemps.count)
        let maxFan = fanSpeeds.max()

        return AppleSiliconSMCReadings(
            cpuTemperature: avgCPU,
            gpuTemperature: avgGPU,
            fanSpeedRPM: maxFan,
            systemPowerWatts: systemPower
        )
    }

    private func enumerateAppleSiliconKeysIfNeeded() {
        guard !didEnumerateAppleSiliconKeys else { return }
        didEnumerateAppleSiliconKeys = true

        guard let rawCount = readValue(key: "#KEY", decode: { type, bytes in
            SMCValueDecoder.decode(type: type, bytes: bytes)
        }) else {
            return
        }
        let keyCount = min(Int(rawCount), 2048)
        guard keyCount > 0 else { return }

        var cpuKeys: [String] = []
        var gpuKeys: [String] = []
        var fanKeys: [String] = []

        for index in 0..<keyCount {
            var input = SMCParamStruct()
            input.data8 = Selector.getKeyFromIndex
            input.data32 = UInt32(index)
            guard let output = call(input), output.result == 0 else { continue }
            let name = SMCValueDecoder.string(for: output.key)
            guard name.count == 4 else { continue }

            if name.hasPrefix("F") && name.hasSuffix("Ac") {
                if readValue(key: name, decode: SMCValueDecoder.fanSpeed) != nil {
                    fanKeys.append(name)
                }
                continue
            }

            let isTS = name.hasPrefix("Ts") && !name.hasSuffix("P")
            let isCPU = name.hasPrefix("Tp") || name.hasPrefix("Te") || isTS
            let isGPU = name.hasPrefix("Tg")
            guard isCPU || isGPU else { continue }

            if readValue(key: name, decode: SMCValueDecoder.temperature) != nil {
                if isCPU {
                    cpuKeys.append(name)
                } else {
                    gpuKeys.append(name)
                }
            }
        }

        appleSiliconCPUKeys = cpuKeys.sorted()
        appleSiliconGPUKeys = gpuKeys.sorted()
        appleSiliconFanKeys = fanKeys.sorted()
    }

    private func openIfNeeded() -> Bool {
        if connection != 0 { return true }
        guard !didAttemptOpen else { return false }
        didAttemptOpen = true
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else {
            Self.logger.info("AppleSMC service not found; SMC sensors disabled")
            return false
        }
        defer { IOObjectRelease(service) }
        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard result == kIOReturnSuccess else {
            Self.logger.warning("Could not open AppleSMC (\(result, privacy: .public)); SMC sensors disabled")
            connection = 0
            return false
        }
        return true
    }

    private func firstValue<T>(sensor: String, keys: [String], decode: (String, [UInt8]) -> T?) -> T? {
        if missingSensors.contains(sensor) { return nil }
        if let key = resolvedKeys[sensor] {
            return readValue(key: key, decode: decode)
        }
        for key in keys {
            if let value = readValue(key: key, decode: decode) {
                resolvedKeys[sensor] = key
                return value
            }
        }
        missingSensors.insert(sensor)
        return nil
    }

    private func readValue<T>(key: String, decode: (String, [UInt8]) -> T?) -> T? {
        guard let info = keyInfo(for: key), let bytes = readBytes(key: key, info: info) else { return nil }
        return decode(info.type, bytes)
    }

    private func keyInfo(for key: String) -> KeyInfo? {
        if let cached = keyInfoCache[key] { return cached }
        guard let code = SMCValueDecoder.code(for: key) else { return nil }
        var input = SMCParamStruct()
        input.key = code
        input.data8 = Selector.getKeyInfo
        guard let output = call(input), output.result == 0, output.keyInfo.dataSize > 0 else { return nil }
        let info = KeyInfo(size: output.keyInfo.dataSize, type: SMCValueDecoder.string(for: output.keyInfo.dataType))
        keyInfoCache[key] = info
        return info
    }

    private func readBytes(key: String, info: KeyInfo) -> [UInt8]? {
        guard let code = SMCValueDecoder.code(for: key) else { return nil }
        var input = SMCParamStruct()
        input.key = code
        input.keyInfo.dataSize = info.size
        input.data8 = Selector.readKey
        guard let output = call(input), output.result == 0 else { return nil }
        let count = min(Int(info.size), SMCParamStruct.payloadCapacity)
        return withUnsafeBytes(of: output.bytes) { Array($0.prefix(count)) }
    }

    private func call(_ input: SMCParamStruct) -> SMCParamStruct? {
        var input = input
        var output = SMCParamStruct()
        var outputSize = MemoryLayout<SMCParamStruct>.stride
        let result = IOConnectCallStructMethod(
            connection,
            Selector.handleYPCEvent,
            &input,
            MemoryLayout<SMCParamStruct>.stride,
            &output,
            &outputSize
        )
        return result == kIOReturnSuccess ? output : nil
    }
}

/// Mirror of the kernel's `SMCParamStruct` (80 bytes). Field order and the explicit padding
/// reproduce the C layout: Swift packs `SMCKeyInfoData` into 9 bytes where C pads it to 12.
struct SMCParamStruct {
    struct Version {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    struct PLimitData {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    struct KeyInfoData {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    static let payloadCapacity = 32

    var key: UInt32 = 0
    var version = Version()
    var pLimitData = PLimitData()
    var keyInfo = KeyInfoData()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    ) = (
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    )
}
