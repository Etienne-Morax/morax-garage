import Foundation
import IOKit

/// Échantillonneur matériel natif GPU pour macOS via IOKit (`IOAccelerator` / `AGXAccelerator`).
///
/// Permet d'extraire le taux d'utilisation instantané du GPU sans dépendance externe,
/// fournissant une source de données matérielle fiable pour les processeurs Apple Silicon et Intel.
public enum NativeGpuSampler {

    /// Parse un dictionnaire `PerformanceStatistics` en ratio normalisé `0.0 ... 1.0`.
    ///
    /// Les clés explicitement exprimées en pourcentage (`Device Utilization %`,
    /// `Renderer Utilization %`, `Tiler Utilization %`) sont toujours divisées par 100
    /// afin d'éviter qu'un `1.0`% ne soit interprété à tort comme `100%`.
    public static func parseUtilization(from stats: [String: Any]) -> Double? {
        if let ratio = percentageRatio(for: "Device Utilization %", in: stats) {
            return ratio
        }
        if let ratio = ambiguousRatio(for: "GPU Activity", in: stats) {
            return ratio
        }
        if let ratio = ambiguousRatio(for: "GPU Core Utilization", in: stats) {
            return ratio
        }
        if let ratio = percentageRatio(for: "Renderer Utilization %", in: stats) {
            return ratio
        }
        if let ratio = percentageRatio(for: "Tiler Utilization %", in: stats) {
            return ratio
        }
        return nil
    }

    private static func percentageRatio(for key: String, in stats: [String: Any]) -> Double? {
        guard let raw = numericValue(for: key, in: stats) else { return nil }
        return min(1.0, max(0.0, raw / 100.0))
    }

    private static func ambiguousRatio(for key: String, in stats: [String: Any]) -> Double? {
        guard let rawValue = stats[key] else { return nil }
        if let intVal = rawValue as? Int {
            return min(1.0, max(0.0, Double(intVal) / 100.0))
        }
        if let doubleVal = rawValue as? Double {
            guard doubleVal.isFinite, doubleVal >= 0 else { return nil }
            let ratio = doubleVal > 1.0 ? doubleVal / 100.0 : doubleVal
            return min(1.0, max(0.0, ratio))
        }
        if let number = rawValue as? NSNumber {
            let doubleVal = number.doubleValue
            guard doubleVal.isFinite, doubleVal >= 0 else { return nil }
            let ratio = doubleVal > 1.0 ? doubleVal / 100.0 : doubleVal
            return min(1.0, max(0.0, ratio))
        }
        return nil
    }

    private static func numericValue(for key: String, in stats: [String: Any]) -> Double? {
        guard let rawValue = stats[key] else { return nil }
        let value: Double
        if let intVal = rawValue as? Int {
            value = Double(intVal)
        } else if let doubleVal = rawValue as? Double {
            value = doubleVal
        } else if let number = rawValue as? NSNumber {
            value = number.doubleValue
        } else {
            return nil
        }
        guard value.isFinite, value >= 0 else { return nil }
        return value
    }

    /// Échantillonne le taux d'utilisation GPU matériel instantané normalisé entre `0.0` et `1.0`.
    /// Retourne `nil` si aucun service `IOAccelerator` / `AGXAccelerator` n'est accessible.
    public static func sampleGpuUsage() -> Double? {
        if let usage = sampleGpuUsage(matching: "IOAccelerator") {
            return usage
        }
        return sampleGpuUsage(matching: "AGXAccelerator")
    }

    private static func sampleGpuUsage(matching serviceName: String) -> Double? {
        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching(serviceName)
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard result == kIOReturnSuccess, iterator != 0 else { return nil }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        var maxUsage: Double = 0.0
        var foundValidReading = false

        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }

            if let props = IORegistryEntryCreateCFProperty(
                service,
                "PerformanceStatistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any],
               let ratio = parseUtilization(from: props) {
                maxUsage = max(maxUsage, ratio)
                foundValidReading = true
            }
        }

        return foundValidReading ? min(1.0, max(0.0, maxUsage)) : nil
    }
}
