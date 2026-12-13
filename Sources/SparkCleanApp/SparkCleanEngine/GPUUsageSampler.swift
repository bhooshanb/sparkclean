import Foundation
import IOKit

/// GPU utilization as macOS's graphics driver publishes it in the I/O registry.
/// Mole reports -1 on Apple silicon (its source needs administrator rights);
/// this reading needs none.
enum GPUUsageSampler {
    static func currentUsage() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        var highest: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let statistics = IORegistryEntryCreateCFProperty(
                service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            if let value = (statistics?["Device Utilization %"] as? NSNumber)?.doubleValue {
                highest = max(highest ?? 0, value)
            }
        }
        return highest
    }
}

extension MetricsSnapshot {
    /// Fill in GPU usage where Mole had none. A value Mole did report is kept.
    func fillingGPUUsage(_ usage: Double?) -> MetricsSnapshot {
        guard let usage, var cards = gpu, let first = cards.first, (first.usage ?? -1) < 0 else {
            return self
        }
        cards[0].usage = usage
        var copy = self
        copy.gpu = cards
        return copy
    }
}
