import XCTest
@testable import MoraxCockpitKit

final class HardwareProfileTests: XCTestCase {

    func testArm64HostUsesMacmonAndFastSampling() {
        let profile = HardwareProfile.resolve(hasArm64: true, modelIdentifier: "Mac17,6", cpuBrand: "Apple M5 Max")

        XCTAssertEqual(profile.architecture, .appleSilicon)
        XCTAssertTrue(profile.usesMacmon)
        XCTAssertFalse(profile.usesSMCSensors)
        XCTAssertEqual(profile.telemetryInterval, HardwareProfile.appleSiliconTelemetryInterval)
        XCTAssertEqual(profile.shortCPUName, "Apple M5 Max")
    }

    func testIntelHostSkipsMacmonReadsSMCAndSamplesLessOften() {
        let profile = HardwareProfile.resolve(
            hasArm64: false,
            modelIdentifier: "iMac20,1",
            cpuBrand: "Intel(R) Core(TM) i7-10700K CPU @ 3.80GHz"
        )

        XCTAssertTrue(profile.isIntel)
        XCTAssertFalse(profile.usesMacmon)
        XCTAssertTrue(profile.usesSMCSensors)
        XCTAssertGreaterThan(profile.telemetryInterval, HardwareProfile.appleSiliconTelemetryInterval)
        XCTAssertEqual(profile.nativeTelemetrySource, "Intel SMC + Darwin")
        XCTAssertEqual(profile.shortCPUName, "Core i7-10700K")
    }

    func testMissingSysctlValuesFallBackToGenericLabels() {
        let profile = HardwareProfile.resolve(hasArm64: false, modelIdentifier: nil, cpuBrand: nil)

        XCTAssertEqual(profile.modelIdentifier, "Mac")
        XCTAssertEqual(profile.shortCPUName, "Intel")
    }

    @MainActor
    func testIntelProfileSlowsSamplingAndWidensStallThreshold() {
        let intel = HardwareProfile.resolve(hasArm64: false, modelIdentifier: "iMac19,1", cpuBrand: nil)
        let service = SystemMetricsService(hardwareProfile: intel)

        XCTAssertEqual(service.updateIntervalSeconds, HardwareProfile.intelTelemetryInterval)
        XCTAssertGreaterThan(service.staleSnapshotThreshold, service.updateIntervalSeconds)
    }

    @MainActor
    func testAppleSiliconKeepsHistoricStallThreshold() {
        let arm = HardwareProfile.resolve(hasArm64: true, modelIdentifier: "Mac17,6", cpuBrand: nil)
        let service = SystemMetricsService(hardwareProfile: arm)

        XCTAssertEqual(service.staleSnapshotThreshold, SystemMetricsService.minimumStaleSnapshotThreshold)
    }

    func testIntelHostIsNotOfferedMacmon() {
        let tools = ["brew", "macmon", "mole"].map {
            ToolInfo(id: $0, displayName: $0, roleDescription: "", isInstalled: false,
                     resolvedPath: nil, version: nil, installCommand: "")
        }
        let intel = HardwareProfile.resolve(hasArm64: false, modelIdentifier: nil, cpuBrand: nil)
        let arm = HardwareProfile.resolve(hasArm64: true, modelIdentifier: nil, cpuBrand: nil)

        XCTAssertEqual(ToolRegistry.applicableTools(tools, for: intel).map(\.id), ["brew", "mole"])
        XCTAssertEqual(ToolRegistry.applicableTools(tools, for: arm).map(\.id), ["brew", "macmon", "mole"])
    }
}

final class SMCValueDecoderTests: XCTestCase {

    func testParamStructMatchesKernelLayout() {
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.stride, 80)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \SMCParamStruct.keyInfo), 28)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \SMCParamStruct.result), 40)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \SMCParamStruct.data8), 42)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \SMCParamStruct.data32), 44)
        XCTAssertEqual(MemoryLayout<SMCParamStruct>.offset(of: \SMCParamStruct.bytes), 48)
    }

    func testDecodesSignedFixedPointTemperature() {
        // 0x2D80 = 45.5 °C in sp78.
        XCTAssertEqual(SMCValueDecoder.temperature(type: "sp78", bytes: [0x2D, 0x80]), 45.5)
    }

    func testRejectsImplausibleTemperatures() {
        XCTAssertNil(SMCValueDecoder.temperature(type: "sp78", bytes: [0x00, 0x00]))
        XCTAssertNil(SMCValueDecoder.temperature(type: "sp78", bytes: [0x80, 0x00]))
    }

    func testDecodesFanSpeedInBothEncodings() {
        // fpe2: 0x1194 / 4 = 1125 RPM.
        XCTAssertEqual(SMCValueDecoder.fanSpeed(type: "fpe2", bytes: [0x11, 0x94]), 1125)
        // flt: 1200.0 as little-endian Float32.
        let bits = Float(1200).bitPattern
        let bytes = (0..<4).map { UInt8(truncatingIfNeeded: bits >> (8 * $0)) }
        XCTAssertEqual(SMCValueDecoder.fanSpeed(type: "flt ", bytes: bytes), 1200)
    }

    func testUnknownTypeOrShortPayloadDecodesToNil() {
        XCTAssertNil(SMCValueDecoder.decode(type: "ch8*", bytes: [1, 2]))
        XCTAssertNil(SMCValueDecoder.decode(type: "sp78", bytes: [1]))
    }

    func testKeyCodesRoundTrip() throws {
        let code = try XCTUnwrap(SMCValueDecoder.code(for: "TC0P"))
        XCTAssertEqual(code, 0x5443_3050)
        XCTAssertEqual(SMCValueDecoder.string(for: code), "TC0P")
        XCTAssertNil(SMCValueDecoder.code(for: "TOOLONG"))
    }
}
