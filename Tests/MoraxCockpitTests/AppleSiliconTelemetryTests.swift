import XCTest
@testable import MoraxCockpitKit

final class AppleSiliconTelemetryTests: XCTestCase {

    // MARK: - Power Conversion

    func testWattsConversionAcrossUnits() {
        XCTAssertEqual(try XCTUnwrap(AppleSiliconPowerResolver.watts(energyValue: 2_500_000_000, unit: "nJ", durationSeconds: 1.0)), 2.5, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(AppleSiliconPowerResolver.watts(energyValue: 5_000_000, unit: "uJ", durationSeconds: 2.0)), 2.5, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(AppleSiliconPowerResolver.watts(energyValue: 1_500, unit: "mJ", durationSeconds: 0.5)), 3.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(AppleSiliconPowerResolver.watts(energyValue: 4.0, unit: "J", durationSeconds: 2.0)), 2.0, accuracy: 0.0001)
    }

    func testWattsRejectsInvalidInputs() {
        XCTAssertNil(AppleSiliconPowerResolver.watts(energyValue: 100, unit: "nJ", durationSeconds: 0))
        XCTAssertNil(AppleSiliconPowerResolver.watts(energyValue: 100, unit: "nJ", durationSeconds: -1.0))
        XCTAssertNil(AppleSiliconPowerResolver.watts(energyValue: -50, unit: "mJ", durationSeconds: 1.0))
        XCTAssertNil(AppleSiliconPowerResolver.watts(energyValue: .nan, unit: "mJ", durationSeconds: 1.0))
        XCTAssertNil(AppleSiliconPowerResolver.watts(energyValue: .infinity, unit: "mJ", durationSeconds: 1.0))
        XCTAssertNil(AppleSiliconPowerResolver.watts(energyValue: 100, unit: "events", durationSeconds: 1.0))
    }

    // MARK: - GPU Residency & Frequency

    func testGpuActiveResidencyComputesRatioFromStates() {
        let states: [(name: String, residency: Int64)] = [
            ("OFF", 600),
            ("P1", 100),
            ("P2", 300)
        ]
        XCTAssertEqual(try XCTUnwrap(AppleSiliconPowerResolver.gpuActiveResidency(from: states)), 0.4, accuracy: 0.0001)

        XCTAssertEqual(try XCTUnwrap(AppleSiliconPowerResolver.gpuActiveResidency(from: [("OFF", 1000), ("IDLE", 500)])), 0.0, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(AppleSiliconPowerResolver.gpuActiveResidency(from: [("P1", 500), ("P2", 500)])), 1.0, accuracy: 0.0001)
        XCTAssertNil(AppleSiliconPowerResolver.gpuActiveResidency(from: []))
        XCTAssertNil(AppleSiliconPowerResolver.gpuActiveResidency(from: [("OFF", 0)]))
    }

    func testGpuFrequencyHandlesValidEmptyAndMismatchedTables() {
        let states: [(name: String, residency: Int64)] = [
            ("OFF", 500),
            ("P1", 100),
            ("P2", 300)
        ]
        let freq = AppleSiliconPowerResolver.gpuFrequencyMHz(from: states, dvfsTableMHz: [400, 1000])
        XCTAssertEqual(try XCTUnwrap(freq), 850.0, accuracy: 0.01)

        XCTAssertNil(AppleSiliconPowerResolver.gpuFrequencyMHz(from: states, dvfsTableMHz: []))
        // Longer DVFS table than active states must return nil safely instead of trapping.
        XCTAssertNil(AppleSiliconPowerResolver.gpuFrequencyMHz(from: states, dvfsTableMHz: [400, 800, 1200]))
    }

    // MARK: - AppleCLPC M5 / M5 Pro / M5 Max / M1 Max

    func testClpcChannelsForM5FamilyAndMacOSVersion() {
        let m5 = AppleSiliconPowerResolver.clpcChannels(forBundleIdentifier: "com.apple.driver.AppleT8142CLPC", osMajorVersion: 27)
        XCTAssertEqual(m5?.count, 6)
        XCTAssertEqual(m5?.first(where: { $0.name == "GPU Energy" })?.id, 0x0000_0019_6a01_0933)
        XCTAssertEqual(m5?.first(where: { $0.name == "CPU Energy" })?.id, 0x0000_0010_4370_8744)

        let m5Pro = AppleSiliconPowerResolver.clpcChannels(forBundleIdentifier: "com.apple.driver.AppleT6050CLPC", osMajorVersion: 27)
        XCTAssertEqual(m5Pro?.first(where: { $0.name == "GPU Energy" })?.id, 0x0000_0019_27cd_4ce5)

        let m5Max = AppleSiliconPowerResolver.clpcChannels(forBundleIdentifier: "com.apple.driver.AppleT6050dCLPC", osMajorVersion: 27)
        XCTAssertEqual(m5Max?.first(where: { $0.name == "GPU Energy" })?.id, 0x0000_0019_edec_a11a)

        let m1Max = AppleSiliconPowerResolver.clpcChannels(forBundleIdentifier: "com.apple.driver.AppleT6000CLPCv3", osMajorVersion: 27)
        XCTAssertEqual(m1Max?.first(where: { $0.name == "GPU Energy" })?.id, 0x0000_0019_4519_bf1e)

        XCTAssertNil(AppleSiliconPowerResolver.clpcChannels(forBundleIdentifier: "com.apple.driver.AppleT8142CLPC", osMajorVersion: 26))
        XCTAssertNil(AppleSiliconPowerResolver.clpcChannels(forBundleIdentifier: "com.apple.driver.UnknownCLPC", osMajorVersion: 27))
    }

    // MARK: - Power Source Priority & Spike Rejection

    func testResolvePowerPriorityAndMacOS27SpikeRejection() {
        // CLPC always wins when present.
        XCTAssertEqual(
            AppleSiliconPowerResolver.resolvePower(clpc: 3.2, pmp: 2.0, energyModel: 1.5, energyModelMayFreeze: true, smcSystemPower: 15.0),
            3.2
        )
        // On macOS 27+, PMP beats Energy Model.
        XCTAssertEqual(
            AppleSiliconPowerResolver.resolvePower(clpc: nil, pmp: 1.8, energyModel: 5.0, energyModelMayFreeze: true, smcSystemPower: 15.0),
            1.8
        )
        // On macOS 27+, Energy Model catch-up spike above SMC system total is rejected.
        XCTAssertNil(
            AppleSiliconPowerResolver.resolvePower(clpc: nil, pmp: nil, energyModel: 95.0, energyModelMayFreeze: true, smcSystemPower: 12.0)
        )
        // On macOS < 27, Energy Model beats PMP.
        XCTAssertEqual(
            AppleSiliconPowerResolver.resolvePower(clpc: nil, pmp: 1.8, energyModel: 2.4, energyModelMayFreeze: false, smcSystemPower: 15.0),
            2.4
        )
    }

    // MARK: - DVFS Table Parsing

    func testParseDVFSFrequenciesMHz() {
        var bytes = Data()
        func appendPair(freqHz: UInt32, voltage: UInt32) {
            var f = freqHz.littleEndian
            var v = voltage.littleEndian
            withUnsafeBytes(of: &f) { bytes.append(contentsOf: $0) }
            withUnsafeBytes(of: &v) { bytes.append(contentsOf: $0) }
        }
        appendPair(freqHz: 0, voltage: 0)
        appendPair(freqHz: 389_000_000, voltage: 600)
        appendPair(freqHz: 1_296_000_000, voltage: 900)

        let parsed = AppleSiliconPowerResolver.parseDVFSFrequenciesMHz(from: bytes)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0], 389.0, accuracy: 0.01)
        XCTAssertEqual(parsed[1], 1296.0, accuracy: 0.01)

        // Short or misaligned buffers return empty without trapping.
        XCTAssertEqual(AppleSiliconPowerResolver.parseDVFSFrequenciesMHz(from: Data()), [])
        XCTAssertEqual(AppleSiliconPowerResolver.parseDVFSFrequenciesMHz(from: Data([1, 2, 3, 4, 5])), [])
    }

    // MARK: - NativeGpuSampler Parsing

    func testNativeGpuSamplerPercentageKeyDoesNotTreatOnePercentAsHundred() {
        XCTAssertEqual(try XCTUnwrap(NativeGpuSampler.parseUtilization(from: ["Device Utilization %": 1])), 0.01, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(NativeGpuSampler.parseUtilization(from: ["Device Utilization %": 1.0])), 0.01, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(NativeGpuSampler.parseUtilization(from: ["Device Utilization %": NSNumber(value: 1.0)])), 0.01, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(NativeGpuSampler.parseUtilization(from: ["Device Utilization %": 42.0])), 0.42, accuracy: 0.0001)
    }

    func testNativeGpuSamplerFallbacks() {
        XCTAssertEqual(try XCTUnwrap(NativeGpuSampler.parseUtilization(from: ["GPU Activity": 35])), 0.35, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(NativeGpuSampler.parseUtilization(from: ["GPU Core Utilization": 0.62])), 0.62, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(NativeGpuSampler.parseUtilization(from: ["Renderer Utilization %": 28])), 0.28, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(NativeGpuSampler.parseUtilization(from: ["Tiler Utilization %": 14])), 0.14, accuracy: 0.0001)
        XCTAssertNil(NativeGpuSampler.parseUtilization(from: [:]))
    }

    // MARK: - Macmon 0.10–0.12+ M5 Schema Compatibility

    @MainActor
    func testMacmonM5SchemaWithCpuTiersAndChipPower() throws {
        let json = """
        {
            "chip_power": 18.4,
            "gpu_power": 6.7,
            "cpu_power": 8.2,
            "cpu_scaled_ratio": 0.31,
            "gpu_frequency_mhz": 1520,
            "gpu_active_ratio": 0.48,
            "cpu_tiers": [
                {
                    "label": "E",
                    "freq_mhz": 1200,
                    "active_ratio": 0.40,
                    "cores": [
                        {"active_ratio": 0.50, "core_id": 0, "freq_mhz": 1200},
                        {"active_ratio": 0.30, "core_id": 1, "freq_mhz": 1200}
                    ]
                },
                {
                    "label": "P",
                    "freq_mhz": 2400,
                    "active_ratio": 0.20,
                    "cores": [
                        {"active_ratio": 0.20, "core_id": 0, "freq_mhz": 2400}
                    ]
                },
                {
                    "label": "S",
                    "freq_mhz": 3800,
                    "active_ratio": 0.60,
                    "cores": [
                        {"active_ratio": 0.60, "core_id": 0, "freq_mhz": 3800}
                    ]
                }
            ]
        }
        """
        let sample = try JSONDecoder().decode(MacmonSample.self, from: Data(json.utf8))
        let service = SystemMetricsService()
        let snapshot = service.createSnapshot(from: sample)

        XCTAssertEqual(snapshot.systemPower, 18.4, accuracy: 0.001)
        XCTAssertEqual(snapshot.gpuPower, 6.7, accuracy: 0.001)
        XCTAssertEqual(snapshot.cpuUsage, 0.31, accuracy: 0.001)
        XCTAssertEqual(snapshot.gpuUsage, 0.48, accuracy: 0.001)
        XCTAssertEqual(snapshot.gpuFreqMHz, 1520.0)
        XCTAssertEqual(snapshot.eCoreCount, 3)
        XCTAssertEqual(snapshot.pCoreCount, 1)
        XCTAssertEqual(snapshot.eCpuUsage, (0.50 + 0.30 + 0.20) / 3.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.pCpuUsage, 0.60, accuracy: 0.001)
        XCTAssertTrue(snapshot.hasGpuUsage)
        XCTAssertTrue(snapshot.hasPowerMetrics)
    }

    @MainActor
    func testMacmonMissingGpuUsageUsesNativeFallbackWhenProvided() {
        let sample = MacmonSample(gpu_power: 4.5)
        let service = SystemMetricsService()
        let snapshot = service.createSnapshot(from: sample, nativeGpuFallback: 0.27)
        XCTAssertEqual(snapshot.gpuUsage, 0.27, accuracy: 0.0001)
        XCTAssertEqual(snapshot.gpuPower, 4.5, accuracy: 0.001)
    }

    // MARK: - Live Apple Silicon Integration Check

    func testLiveAppleSiliconIOReportAndSMCSampling() throws {
        guard HardwareProfile.current.architecture == .appleSilicon else {
            throw XCTSkip("Apple Silicon only")
        }

        let smc = SMCSensorReader.shared.readAppleSilicon()
        if let power = smc.systemPowerWatts {
            XCTAssertGreaterThan(power, 0.0)
            XCTAssertLessThan(power, 400.0)
        }

        let reader = AppleSiliconTelemetryReader()
        // First call establishes baseline and returns nil.
        XCTAssertNil(reader.sample(smcSystemPower: smc.systemPowerWatts))

        Thread.sleep(forTimeInterval: 0.25)

        let second = try XCTUnwrap(
            reader.sample(smcSystemPower: smc.systemPowerWatts),
            "Expected live IOReport sample on Apple Silicon after baseline interval"
        )
        if let gpuUsage = second.gpuUsage {
            XCTAssertGreaterThanOrEqual(gpuUsage, 0.0)
            XCTAssertLessThanOrEqual(gpuUsage, 1.0)
        }
        if let gpuPower = second.gpuPower {
            XCTAssertGreaterThanOrEqual(gpuPower, 0.0)
            XCTAssertTrue(gpuPower.isFinite)
        }
        XCTAssertTrue(
            second.gpuUsage != nil || second.hasPower || NativeGpuSampler.sampleGpuUsage() != nil,
            "At least one live GPU/power metric must be reported on Apple Silicon"
        )
    }
}
