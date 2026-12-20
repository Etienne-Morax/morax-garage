import Foundation
import CoreFoundation
import IOKit
import Darwin
import os

/// Snapshot of native Apple Silicon telemetry read directly from `IOReport` (including
/// `AppleCLPC` on macOS 27+) without requiring `macmon` or elevated privileges.
public struct AppleSiliconTelemetrySample: Sendable, Equatable {
    public let gpuUsage: Double?
    public let gpuFreqMHz: Double?
    public let gpuPower: Double?
    public let cpuPower: Double?
    public let anePower: Double?
    public let ramPower: Double?
    public let chipPower: Double?
    public let systemPower: Double?

    public init(
        gpuUsage: Double? = nil,
        gpuFreqMHz: Double? = nil,
        gpuPower: Double? = nil,
        cpuPower: Double? = nil,
        anePower: Double? = nil,
        ramPower: Double? = nil,
        chipPower: Double? = nil,
        systemPower: Double? = nil
    ) {
        self.gpuUsage = gpuUsage
        self.gpuFreqMHz = gpuFreqMHz
        self.gpuPower = gpuPower
        self.cpuPower = cpuPower
        self.anePower = anePower
        self.ramPower = ramPower
        self.chipPower = chipPower
        self.systemPower = systemPower
    }

    public var hasPower: Bool {
        gpuPower != nil || cpuPower != nil || anePower != nil || ramPower != nil || chipPower != nil || systemPower != nil
    }
}

/// Pure, hardware-independent resolvers for Apple Silicon `IOReport` and `AppleCLPC` telemetry.
public enum AppleSiliconPowerResolver {

    public struct CLPCChannelDescriptor: Sendable, Equatable {
        public let id: UInt64
        public let name: String
        public let unit: String

        public init(id: UInt64, name: String, unit: String) {
            self.id = id
            self.name = name
            self.unit = unit
        }
    }

    private struct CLPCKeys: Sendable {
        let bundle: String
        let cpu: UInt32
        let gpu: UInt32
        let ane: UInt32
        let ram: UInt32
        let dcs: UInt32
        let chip: UInt32
    }

    private static let indices27 = (cpu: UInt32(16), gpu: UInt32(25), ane: UInt32(24), ram: UInt32(26), dcs: UInt32(27), chip: UInt32(9))

    private static let clpcKeysTable: [CLPCKeys] = [
        CLPCKeys(bundle: "com.apple.driver.AppleT6000CLPCv3", cpu: 0x4747_9059, gpu: 0x4519_bf1e, ane: 0x9aaa_17f8, ram: 0xd6ca_0cfb, dcs: 0x05ca_c729, chip: 0x3c7a_f4b5),
        CLPCKeys(bundle: "com.apple.driver.AppleT6002CLPC",   cpu: 0xb501_816b, gpu: 0x9e2c_3e8b, ane: 0x14d5_a574, ram: 0x7670_4b08, dcs: 0x2d7b_7fb2, chip: 0xe16c_1380),
        CLPCKeys(bundle: "com.apple.driver.AppleT6020CLPC",   cpu: 0xe301_cd75, gpu: 0x8f34_cc7a, ane: 0x7415_fb0f, ram: 0x2624_4bb6, dcs: 0x5f31_a20f, chip: 0x9877_104c),
        CLPCKeys(bundle: "com.apple.driver.AppleT6022CLPC",   cpu: 0x76f5_fd21, gpu: 0x9062_4499, ane: 0x3c09_7307, ram: 0xe8f2_ddf9, dcs: 0xfa86_5a91, chip: 0xef56_ddf3),
        CLPCKeys(bundle: "com.apple.driver.AppleT6030CLPC",   cpu: 0xbe03_a01a, gpu: 0x472d_6c9c, ane: 0xb899_0c38, ram: 0x2380_9c0f, dcs: 0xb594_4c6a, chip: 0xd9ac_8450),
        CLPCKeys(bundle: "com.apple.driver.AppleT6031CLPC",   cpu: 0xd81e_0084, gpu: 0x1085_f98b, ane: 0x313a_3be1, ram: 0x65ff_699d, dcs: 0x10cb_1f6a, chip: 0xfc3f_ce99),
        CLPCKeys(bundle: "com.apple.driver.AppleT6032CLPC",   cpu: 0xf4a2_1308, gpu: 0x85e8_0513, ane: 0x63dc_8e25, ram: 0x63dc_aae5, dcs: 0x8cc1_3c13, chip: 0xfaa8_ecc3),
        CLPCKeys(bundle: "com.apple.driver.AppleT6041CLPC",   cpu: 0x263c_f1f0, gpu: 0x22e4_cf59, ane: 0x7849_fb5c, ram: 0xfe93_2624, dcs: 0x8fc8_575c, chip: 0xf708_48a3),
        CLPCKeys(bundle: "com.apple.driver.AppleT6050CLPC",   cpu: 0xd3ab_60bb, gpu: 0x27cd_4ce5, ane: 0x8c0f_1c59, ram: 0xf3c8_1737, dcs: 0x3d89_affa, chip: 0x958c_fda5),
        CLPCKeys(bundle: "com.apple.driver.AppleT6050dCLPC",  cpu: 0x18b3_010e, gpu: 0xedec_a11a, ane: 0x188b_d883, ram: 0xa331_96f9, dcs: 0x0b3c_717e, chip: 0x9ee7_9a95),
        CLPCKeys(bundle: "com.apple.driver.AppleT8103CLPCv3", cpu: 0x2cdd_31f2, gpu: 0x21be_cf42, ane: 0x0667_fb81, ram: 0xc0c2_0839, dcs: 0x31d3_e1e7, chip: 0xd685_8d06),
        CLPCKeys(bundle: "com.apple.driver.AppleT8112CLPC",   cpu: 0xb543_5137, gpu: 0x638d_9d52, ane: 0xea08_9c36, ram: 0x8b6e_0faa, dcs: 0x9a6e_145a, chip: 0x824b_cad4),
        CLPCKeys(bundle: "com.apple.driver.AppleT8122CLPC",   cpu: 0x54b5_1c99, gpu: 0xce2d_d9dc, ane: 0x960a_fe2f, ram: 0x0b96_41d3, dcs: 0x0d80_2b66, chip: 0x9709_cb31),
        CLPCKeys(bundle: "com.apple.driver.AppleT8132CLPC",   cpu: 0x4a85_4d94, gpu: 0x3b3e_3b79, ane: 0x1ff4_a9ec, ram: 0x9a44_d225, dcs: 0xe340_48d2, chip: 0x6ab9_90d0),
        CLPCKeys(bundle: "com.apple.driver.AppleT8140CLPC",   cpu: 0x9bf5_4436, gpu: 0xef70_589c, ane: 0x569d_941b, ram: 0x035f_5005, dcs: 0x5344_2391, chip: 0x7f14_616c),
        CLPCKeys(bundle: "com.apple.driver.AppleT8142CLPC",   cpu: 0x4370_8744, gpu: 0x6a01_0933, ane: 0xbc5e_fdf0, ram: 0xe136_33aa, dcs: 0x2b8d_7fec, chip: 0xa65a_b9a8),
        CLPCKeys(bundle: "com.apple.driver.AppleT8152CLPC",   cpu: 0x485d_4bfc, gpu: 0x1178_4654, ane: 0x9380_c6bb, ram: 0xe17c_13bf, dcs: 0x4e80_dc41, chip: 0xf6ed_063b)
    ]

    public static func reportID(index: UInt32, key: UInt32) -> UInt64 {
        (UInt64(index) << 32) | UInt64(key)
    }

    /// Returns the macOS 27 `AppleCLPC` energy report descriptors for the given driver bundle.
    public static func clpcChannels(
        forBundleIdentifier bundle: String,
        osMajorVersion: Int
    ) -> [CLPCChannelDescriptor]? {
        guard osMajorVersion == 27 else { return nil }
        guard let keys = clpcKeysTable.first(where: { $0.bundle == bundle }) else { return nil }
        return [
            CLPCChannelDescriptor(id: reportID(index: indices27.cpu, key: keys.cpu), name: "CPU Energy", unit: "nJ"),
            CLPCChannelDescriptor(id: reportID(index: indices27.gpu, key: keys.gpu), name: "GPU Energy", unit: "nJ"),
            CLPCChannelDescriptor(id: reportID(index: indices27.ane, key: keys.ane), name: "ANE", unit: "nJ"),
            CLPCChannelDescriptor(id: reportID(index: indices27.ram, key: keys.ram), name: "DRAM", unit: "nJ"),
            CLPCChannelDescriptor(id: reportID(index: indices27.dcs, key: keys.dcs), name: "DCS", unit: "nJ"),
            CLPCChannelDescriptor(id: reportID(index: indices27.chip, key: keys.chip), name: "Package Energy", unit: "nJ")
        ]
    }

    /// Converts an `IOReport` energy delta into Watts over `durationSeconds`.
    public static func watts(energyValue: Double, unit: String, durationSeconds: Double) -> Double? {
        guard durationSeconds > 0, durationSeconds.isFinite else { return nil }
        guard energyValue.isFinite, energyValue >= 0 else { return nil }
        let perSecond = energyValue / durationSeconds
        let result: Double
        switch unit {
        case "nJ":
            result = perSecond / 1e9
        case "uJ":
            result = perSecond / 1e6
        case "mJ":
            result = perSecond / 1e3
        case "J":
            result = perSecond
        default:
            return nil
        }
        return result.isFinite && result >= 0 ? result : nil
    }

    private static let idleStateNames: Set<String> = ["OFF", "IDLE", "DOWN"]

    /// Computes active GPU residency (`0.0 ... 1.0`) from `GPUPH` state residencies.
    public static func gpuActiveResidency(from states: [(name: String, residency: Int64)]) -> Double? {
        var total: Double = 0
        var active: Double = 0
        for state in states {
            let value = max(0, state.residency)
            let d = Double(value)
            total += d
            if !idleStateNames.contains(state.name) {
                active += d
            }
        }
        guard total > 0 else { return nil }
        return min(1.0, max(0.0, active / total))
    }

    /// Computes active-weighted GPU frequency in MHz if `dvfsTableMHz` fits the active states.
    /// Returns `nil` safely when the table is empty or its length does not match.
    public static func gpuFrequencyMHz(
        from states: [(name: String, residency: Int64)],
        dvfsTableMHz: [Double]
    ) -> Double? {
        guard !dvfsTableMHz.isEmpty else { return nil }
        guard let firstActiveIndex = states.firstIndex(where: { !idleStateNames.contains($0.name) }) else {
            return nil
        }
        let activeStates = states[firstActiveIndex...]
        guard activeStates.count >= dvfsTableMHz.count else { return nil }

        let pairedCount = dvfsTableMHz.count
        var totalActive: Double = 0
        var weightedFreq: Double = 0
        for i in 0..<pairedCount {
            let res = Double(max(0, states[firstActiveIndex + i].residency))
            totalActive += res
            weightedFreq += res * dvfsTableMHz[i]
        }
        guard totalActive > 0 else { return nil }
        let avg = weightedFreq / totalActive
        return avg.isFinite && avg > 0 ? avg : nil
    }

    /// Chooses the best power reading across `AppleCLPC`, `PMP`, and `Energy Model`.
    /// On macOS 27+, `Energy Model` can freeze and later emit a catch-up spike above the
    /// SMC system total; `CLPC` and `PMP` are preferred and implausible spikes are rejected.
    public static func resolvePower(
        clpc: Double?,
        pmp: Double?,
        energyModel: Double?,
        energyModelMayFreeze: Bool,
        smcSystemPower: Double?
    ) -> Double? {
        if let clpc, clpc.isFinite, clpc >= 0 {
            return clpc
        }
        let isPlausible: (Double) -> Bool = { value in
            guard value.isFinite, value >= 0 else { return false }
            if let smc = smcSystemPower, smc > 0, value > smc {
                return false
            }
            return true
        }
        if energyModelMayFreeze {
            if let pmp, isPlausible(pmp) {
                return pmp
            }
            if let energyModel, isPlausible(energyModel) {
                return energyModel
            }
            return nil
        } else {
            if let energyModel, energyModel.isFinite, energyModel >= 0 {
                return energyModel
            }
            if let pmp, pmp.isFinite, pmp >= 0 {
                return pmp
            }
            return nil
        }
    }

    /// Decodes little-endian `(freqHz: UInt32, voltage: UInt32)` 8-byte pairs from PMGR
    /// `voltage-states9-sram` / `voltage-states9` into sorted MHz frequencies (`> 0`).
    public static func parseDVFSFrequenciesMHz(from data: Data) -> [Double] {
        guard data.count >= 8, data.count % 8 == 0 else { return [] }
        var freqs: [Double] = []
        freqs.reserveCapacity(data.count / 8)
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset + 8 <= raw.count {
                let freqHz = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
                if freqHz > 0 {
                    freqs.append(Double(freqHz) / 1_000_000.0)
                }
                offset += 8
            }
        }
        return freqs
    }
}

/// Dynamically loaded `libIOReport.dylib` function pointers.
private final class IOReportSymbols: @unchecked Sendable {
    typealias CopyAllChannelsFn = @convention(c) (UInt64, UInt64) -> Unmanaged<CFDictionary>?
    typealias CreateSubscriptionFn = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    typealias CreateSamplesFn = @convention(c) (UnsafeRawPointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias CreateSamplesDeltaFn = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias ChannelGetStringFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias ChannelGetIDFn = @convention(c) (CFDictionary) -> UInt64
    typealias SimpleGetIntegerValueFn = @convention(c) (CFDictionary, Int32) -> Int64
    typealias StateGetCountFn = @convention(c) (CFDictionary) -> Int32
    typealias StateGetNameForIndexFn = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    typealias StateGetResidencyFn = @convention(c) (CFDictionary, Int32) -> Int64

    let handle: UnsafeMutableRawPointer
    let copyAllChannels: CopyAllChannelsFn
    let createSubscription: CreateSubscriptionFn
    let createSamples: CreateSamplesFn
    let createSamplesDelta: CreateSamplesDeltaFn
    let channelGetGroup: ChannelGetStringFn
    let channelGetSubGroup: ChannelGetStringFn
    let channelGetChannelName: ChannelGetStringFn
    let channelGetChannelID: ChannelGetIDFn
    let channelGetDriverID: ChannelGetIDFn
    let channelGetUnitLabel: ChannelGetStringFn
    let simpleGetIntegerValue: SimpleGetIntegerValueFn
    let stateGetCount: StateGetCountFn
    let stateGetNameForIndex: StateGetNameForIndexFn
    let stateGetResidency: StateGetResidencyFn

    init?() {
        guard let h = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else {
            return nil
        }
        func load<T>(_ name: String, as type: T.Type) -> T? {
            guard let sym = dlsym(h, name) else { return nil }
            return unsafeBitCast(sym, to: T.self)
        }
        guard
            let copyAllChannels = load("IOReportCopyAllChannels", as: CopyAllChannelsFn.self),
            let createSubscription = load("IOReportCreateSubscription", as: CreateSubscriptionFn.self),
            let createSamples = load("IOReportCreateSamples", as: CreateSamplesFn.self),
            let createSamplesDelta = load("IOReportCreateSamplesDelta", as: CreateSamplesDeltaFn.self),
            let channelGetGroup = load("IOReportChannelGetGroup", as: ChannelGetStringFn.self),
            let channelGetSubGroup = load("IOReportChannelGetSubGroup", as: ChannelGetStringFn.self),
            let channelGetChannelName = load("IOReportChannelGetChannelName", as: ChannelGetStringFn.self),
            let channelGetChannelID = load("IOReportChannelGetChannelID", as: ChannelGetIDFn.self),
            let channelGetDriverID = load("IOReportChannelGetDriverID", as: ChannelGetIDFn.self),
            let channelGetUnitLabel = load("IOReportChannelGetUnitLabel", as: ChannelGetStringFn.self),
            let simpleGetIntegerValue = load("IOReportSimpleGetIntegerValue", as: SimpleGetIntegerValueFn.self),
            let stateGetCount = load("IOReportStateGetCount", as: StateGetCountFn.self),
            let stateGetNameForIndex = load("IOReportStateGetNameForIndex", as: StateGetNameForIndexFn.self),
            let stateGetResidency = load("IOReportStateGetResidency", as: StateGetResidencyFn.self)
        else {
            dlclose(h)
            return nil
        }

        self.handle = h
        self.copyAllChannels = copyAllChannels
        self.createSubscription = createSubscription
        self.createSamples = createSamples
        self.createSamplesDelta = createSamplesDelta
        self.channelGetGroup = channelGetGroup
        self.channelGetSubGroup = channelGetSubGroup
        self.channelGetChannelName = channelGetChannelName
        self.channelGetChannelID = channelGetChannelID
        self.channelGetDriverID = channelGetDriverID
        self.channelGetUnitLabel = channelGetUnitLabel
        self.simpleGetIntegerValue = simpleGetIntegerValue
        self.stateGetCount = stateGetCount
        self.stateGetNameForIndex = stateGetNameForIndex
        self.stateGetResidency = stateGetResidency
    }
}

/// Non-blocking, sudoless Apple Silicon telemetry reader backed by `IOReport` and `AppleCLPC`.
///
/// The first `sample()` call records a baseline and returns `nil`; every subsequent call
/// computes deltas without sleeping. Thread-safe via `NSLock`.
public final class AppleSiliconTelemetryReader: @unchecked Sendable {
    public static let shared = AppleSiliconTelemetryReader()

    private static let logger = Logger(subsystem: "com.morax.garage", category: "apple-silicon-telemetry")

    private let lock = NSLock()
    private var didInitialize = false
    private var symbols: IOReportSymbols?
    private var subscription: CFTypeRef?
    private var subscribedChannels: CFMutableDictionary?
    private var previousSample: CFDictionary?
    private var previousTimestamp: TimeInterval?
    private var gpuDVFSMHz: [Double] = []
    private let osMajorVersion: Int

    public init(osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) {
        self.osMajorVersion = osMajorVersion
    }

    /// Clears the baseline so the next sample starts a fresh measurement window.
    public func resetBaseline() {
        lock.lock()
        defer { lock.unlock() }
        previousSample = nil
        previousTimestamp = nil
    }

    /// Samples Apple Silicon GPU residency, frequency, and power deltas.
    /// Returns `nil` on Intel, unsupported environments, or on the initial baseline call.
    public func sample(smcSystemPower: Double? = nil) -> AppleSiliconTelemetrySample? {
        lock.lock()
        defer { lock.unlock() }

        guard HardwareProfile.current.architecture == .appleSilicon else { return nil }
        guard initializeIfNeeded(),
              let symbols,
              let subscription,
              let subscribedChannels else {
            return nil
        }

        let subPtr = Unmanaged.passUnretained(subscription).toOpaque()
        guard let currentSample = symbols.createSamples(subPtr, subscribedChannels, nil)?.takeRetainedValue() else {
            return nil
        }
        let now = ProcessInfo.processInfo.systemUptime

        guard let prev = previousSample, let prevTime = previousTimestamp else {
            previousSample = currentSample
            previousTimestamp = now
            return nil
        }

        let dt = now - prevTime
        // Reset baseline after long pauses (e.g. sleep) or clock anomalies.
        if dt < 0.05 || dt > 60.0 {
            previousSample = currentSample
            previousTimestamp = now
            return nil
        }

        let delta = symbols.createSamplesDelta(prev, currentSample, nil)?.takeRetainedValue()
        previousSample = currentSample
        previousTimestamp = now

        guard let delta else { return nil }

        return parseDelta(
            delta,
            symbols: symbols,
            durationSeconds: dt,
            smcSystemPower: smcSystemPower
        )
    }

    // MARK: - Initialization

    private func initializeIfNeeded() -> Bool {
        if subscription != nil { return true }
        guard !didInitialize else { return false }
        didInitialize = true

        guard let symbols = IOReportSymbols() else {
            Self.logger.info("libIOReport.dylib unavailable; Apple Silicon native telemetry disabled")
            return false
        }
        self.symbols = symbols
        self.gpuDVFSMHz = readGPUDVFSTable()

        guard let allChannels = symbols.copyAllChannels(0, 0)?.takeRetainedValue() else {
            Self.logger.warning("IOReportCopyAllChannels returned nil")
            return false
        }

        guard let rawDict = allChannels as? [String: Any],
              let channelList = rawDict["IOReportChannels"] as? [CFDictionary] else {
            return false
        }

        guard let mutableCopy = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, CFDictionaryGetCount(allChannels), allChannels) else {
            return false
        }

        var selected: [CFTypeRef] = []
        for item in channelList {
            let group = stringValue(symbols.channelGetGroup(item))
            let subgroup = stringValue(symbols.channelGetSubGroup(item))
            let channel = stringValue(symbols.channelGetChannelName(item))
            let unit = stringValue(symbols.channelGetUnitLabel(item)).trimmingCharacters(in: .whitespacesAndNewlines)

            if shouldSubscribe(group: group, subgroup: subgroup, channel: channel, unit: unit) {
                selected.append(item)
            }
        }

        // On macOS 27+, synthesize AppleCLPC energy channels because Energy Model can freeze
        // without Apple's private entitlement.
        let clpcChannels = makeCLPCChannels(existing: selected, symbols: symbols)
        selected.append(contentsOf: clpcChannels)

        guard !selected.isEmpty else {
            Self.logger.info("No matching IOReport channels found")
            return false
        }

        let cfArray = selected as CFArray
        let key = "IOReportChannels" as CFString
        CFDictionarySetValue(
            mutableCopy,
            Unmanaged.passUnretained(key).toOpaque(),
            Unmanaged.passUnretained(cfArray).toOpaque()
        )

        var subscribedOut: Unmanaged<CFMutableDictionary>?
        guard let sub = symbols.createSubscription(nil, mutableCopy, &subscribedOut, 0, nil)?.takeRetainedValue(),
              let subscribedDict = subscribedOut?.takeRetainedValue() else {
            Self.logger.warning("IOReportCreateSubscription failed")
            return false
        }

        self.subscription = sub
        self.subscribedChannels = subscribedDict
        Self.logger.info("Apple Silicon IOReport initialized with \(selected.count) candidate channels (osMajor=\(self.osMajorVersion))")
        return true
    }

    private func shouldSubscribe(group: String, subgroup: String, channel: String, unit: String) -> Bool {
        if group == "PMP" && subgroup == "Energy Counters" {
            let isTarget = channel.hasPrefix("ANE") || channel.hasPrefix("DRAM") || channel.hasPrefix("DCS")
            let isEnergy = unit == "mJ" || unit == "uJ" || unit == "nJ"
            if isTarget && isEnergy { return true }
        }
        if group == "Energy Model" {
            return channel == "GPU Energy"
                || channel.hasSuffix("CPU Energy")
                || channel.hasPrefix("ANE")
                || channel.hasPrefix("DRAM")
                || channel.hasPrefix("DCS")
                || channel.hasPrefix("GPU SRAM")
        }
        if group == "GPU Stats" && subgroup == "GPU Performance States" {
            return true
        }
        return false
    }

    private func makeCLPCChannels(existing: [CFTypeRef], symbols: IOReportSymbols) -> [CFDictionary] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleCLPC"), &iterator) == kIOReturnSuccess,
              iterator != 0 else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var created: [CFDictionary] = []
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iterator)
            }

            var driverID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(entry, &driverID) == KERN_SUCCESS else { continue }

            var propsCF: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(entry, &propsCF, kCFAllocatorDefault, 0) == kIOReturnSuccess,
                  let props = propsCF?.takeRetainedValue() as? [String: Any],
                  let bundleID = props["CFBundleIdentifier"] as? String,
                  let descriptors = AppleSiliconPowerResolver.clpcChannels(
                    forBundleIdentifier: bundleID,
                    osMajorVersion: osMajorVersion
                  ) else {
                continue
            }

            for desc in descriptors {
                let alreadyExists = existing.contains { ref in
                    let dict = ref as! CFDictionary
                    return symbols.channelGetDriverID(dict) == driverID
                        && UInt32(truncatingIfNeeded: symbols.channelGetChannelID(dict)) == UInt32(truncatingIfNeeded: desc.id)
                }
                if !alreadyExists {
                    created.append(buildCLPCChannelDictionary(driverID: driverID, descriptor: desc))
                }
            }
        }
        return created
    }

    private func buildCLPCChannelDictionary(
        driverID: UInt64,
        descriptor: AppleSiliconPowerResolver.CLPCChannelDescriptor
    ) -> CFMutableDictionary {
        // IOReportTypes.h: simple integer, power category, one element; energy in nJ or mJ.
        let channelType: Int64 = 1 | (2 << 16) | (1 << 32)
        let unitCode: Int64 = (3 << 56) | ((descriptor.unit == "mJ" ? Int64(124) : Int64(118)) << 32)
        let legend: [Any] = [
            NSNumber(value: Int64(bitPattern: descriptor.id)),
            NSNumber(value: channelType),
            descriptor.name
        ]
        let channelInfo: [String: Any] = [
            "IOReportChannelUnit": NSNumber(value: unitCode)
        ]
        let base: NSDictionary = [
            "DriverID": NSNumber(value: Int64(bitPattern: driverID)),
            "DriverName": "AppleCLPC",
            "IOReportGroupName": "CLPC",
            "IOReportSubGroupName": "Energy Counters",
            "IOReportChannelInfo": channelInfo,
            "LegendChannel": legend
        ]
        return CFDictionaryCreateMutableCopy(kCFAllocatorDefault, base.count, base)
    }

    private func readGPUDVFSTable() -> [Double] {
        let pmgr = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("ApplePMGR"))
        if pmgr != 0 {
            defer { IOObjectRelease(pmgr) }
            if let freqs = readDVFSProperty(from: pmgr), !freqs.isEmpty {
                return freqs
            }
        }
        // Fallback: search IODeviceTree:/arm-io/pmgr
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/pmgr")
        if entry != 0 {
            defer { IOObjectRelease(entry) }
            if let freqs = readDVFSProperty(from: entry), !freqs.isEmpty {
                return freqs
            }
        }
        return []
    }

    private func readDVFSProperty(from entry: io_registry_entry_t) -> [Double]? {
        for key in ["voltage-states9-sram", "voltage-states9"] {
            if let val = IORegistryEntryCreateCFProperty(
                entry,
                key as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? Data {
                let parsed = AppleSiliconPowerResolver.parseDVFSFrequenciesMHz(from: val)
                if !parsed.isEmpty {
                    return parsed
                }
            }
        }
        return nil
    }

    // MARK: - Delta Parsing

    private func parseDelta(
        _ delta: CFDictionary,
        symbols: IOReportSymbols,
        durationSeconds: Double,
        smcSystemPower: Double?
    ) -> AppleSiliconTelemetrySample {
        guard let dict = delta as? [String: Any],
              let items = dict["IOReportChannels"] as? [CFDictionary] else {
            return AppleSiliconTelemetrySample()
        }

        let energyModelMayFreeze = osMajorVersion >= 27

        var gpuUsage: Double?
        var gpuFreqMHz: Double?

        var clpcCPU: Double?
        var clpcGPU: Double?
        var clpcANE: Double?
        var clpcRAM: Double?
        var clpcDCS: Double?
        var clpcChip: Double?

        var emCPU: Double?
        var emGPU: Double?
        var emANE: Double?
        var emRAM: Double?
        var emDCS: Double?

        var pmpANE: Double?
        var pmpRAM: Double?
        var pmpDCS: Double?

        func add(_ target: inout Double?, _ value: Double?) {
            guard let value, value.isFinite, value >= 0 else { return }
            target = (target ?? 0) + value
        }

        for item in items {
            let group = stringValue(symbols.channelGetGroup(item))
            let subgroup = stringValue(symbols.channelGetSubGroup(item))
            let channel = stringValue(symbols.channelGetChannelName(item))
            let unit = stringValue(symbols.channelGetUnitLabel(item)).trimmingCharacters(in: .whitespacesAndNewlines)

            if group == "GPU Stats" && subgroup == "GPU Performance States" && channel == "GPUPH" {
                let stateCount = Int(symbols.stateGetCount(item))
                if stateCount > 0 {
                    var states: [(name: String, residency: Int64)] = []
                    states.reserveCapacity(stateCount)
                    for i in 0..<stateCount {
                        let name = stringValue(symbols.stateGetNameForIndex(item, Int32(i)))
                        let res = symbols.stateGetResidency(item, Int32(i))
                        states.append((name: name, residency: res))
                    }
                    gpuUsage = AppleSiliconPowerResolver.gpuActiveResidency(from: states)
                    gpuFreqMHz = AppleSiliconPowerResolver.gpuFrequencyMHz(
                        from: states,
                        dvfsTableMHz: gpuDVFSMHz
                    )
                }
                continue
            }

            if group == "CLPC" && subgroup == "Energy Counters" {
                let rawEnergy = Double(symbols.simpleGetIntegerValue(item, 0))
                let w = AppleSiliconPowerResolver.watts(energyValue: rawEnergy, unit: unit, durationSeconds: durationSeconds)
                switch channel {
                case "CPU Energy": add(&clpcCPU, w)
                case "GPU Energy": add(&clpcGPU, w)
                case "ANE": add(&clpcANE, w)
                case "DRAM": add(&clpcRAM, w)
                case "DCS": add(&clpcDCS, w)
                case "Package Energy": add(&clpcChip, w)
                default: break
                }
                continue
            }

            if group == "Energy Model" {
                let rawEnergy = Double(symbols.simpleGetIntegerValue(item, 0))
                let w = AppleSiliconPowerResolver.watts(energyValue: rawEnergy, unit: unit, durationSeconds: durationSeconds)
                if channel == "GPU Energy" {
                    add(&emGPU, w)
                } else if channel.hasSuffix("CPU Energy") {
                    add(&emCPU, w)
                } else if channel.hasPrefix("ANE") {
                    add(&emANE, w)
                } else if channel.hasPrefix("DRAM") {
                    add(&emRAM, w)
                } else if channel.hasPrefix("DCS") {
                    add(&emDCS, w)
                }
                continue
            }

            if group == "PMP" && subgroup == "Energy Counters" {
                let rawEnergy = Double(symbols.simpleGetIntegerValue(item, 0))
                let w = AppleSiliconPowerResolver.watts(energyValue: rawEnergy, unit: unit, durationSeconds: durationSeconds)
                if channel.hasPrefix("ANE") {
                    add(&pmpANE, w)
                } else if channel.hasPrefix("DCS") {
                    add(&pmpDCS, w)
                } else if channel.hasPrefix("DRAM") {
                    add(&pmpRAM, w)
                }
            }
        }

        let resolvedCPU = AppleSiliconPowerResolver.resolvePower(
            clpc: clpcCPU, pmp: nil, energyModel: emCPU,
            energyModelMayFreeze: energyModelMayFreeze, smcSystemPower: smcSystemPower
        )
        let resolvedGPU = AppleSiliconPowerResolver.resolvePower(
            clpc: clpcGPU, pmp: nil, energyModel: emGPU,
            energyModelMayFreeze: energyModelMayFreeze, smcSystemPower: smcSystemPower
        )
        let resolvedANE = AppleSiliconPowerResolver.resolvePower(
            clpc: clpcANE, pmp: pmpANE, energyModel: emANE,
            energyModelMayFreeze: energyModelMayFreeze, smcSystemPower: smcSystemPower
        )
        let resolvedRAM = AppleSiliconPowerResolver.resolvePower(
            clpc: clpcRAM, pmp: pmpRAM, energyModel: emRAM,
            energyModelMayFreeze: energyModelMayFreeze, smcSystemPower: smcSystemPower
        )
        let resolvedDCS = AppleSiliconPowerResolver.resolvePower(
            clpc: clpcDCS, pmp: pmpDCS, energyModel: emDCS,
            energyModelMayFreeze: energyModelMayFreeze, smcSystemPower: smcSystemPower
        )

        let partsSum = (resolvedCPU ?? 0) + (resolvedGPU ?? 0) + (resolvedANE ?? 0) + (resolvedRAM ?? 0) + (resolvedDCS ?? 0)
        let hasAnyParts = resolvedCPU != nil || resolvedGPU != nil || resolvedANE != nil || resolvedRAM != nil || resolvedDCS != nil
        let resolvedChip: Double? = {
            if let clpcChip, clpcChip.isFinite, clpcChip >= 0 {
                return max(clpcChip, partsSum)
            }
            return hasAnyParts ? partsSum : nil
        }()
        let resolvedSystem: Double? = {
            if let smc = smcSystemPower, smc.isFinite, smc > 0 {
                return max(smc, resolvedChip ?? 0)
            }
            return resolvedChip
        }()

        return AppleSiliconTelemetrySample(
            gpuUsage: gpuUsage,
            gpuFreqMHz: gpuFreqMHz,
            gpuPower: resolvedGPU,
            cpuPower: resolvedCPU,
            anePower: resolvedANE,
            ramPower: resolvedRAM,
            chipPower: resolvedChip,
            systemPower: resolvedSystem
        )
    }

    private func stringValue(_ unmanaged: Unmanaged<CFString>?) -> String {
        guard let unmanaged else { return "" }
        return unmanaged.takeUnretainedValue() as String
    }
}
