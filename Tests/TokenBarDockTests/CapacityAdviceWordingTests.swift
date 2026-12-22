import Foundation
import Testing
@testable import TokenBarDock

/// Every sentence of "Is this Mac enough?" in English, word for word.
struct CapacityAdviceWordingTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }()

    private static let gigabyte: UInt64 = 1_073_741_824
    private static let start = Date(timeIntervalSinceReferenceDate: 799_200_000)

    /// One bucket a day.
    private static func buckets(
        days: Int = 14,
        total: UInt64 = 24,
        used: UInt64 = 12,
        elevated: Int = 0,
        swapDays: Int = 0,
        disk: (total: UInt64, used: UInt64, growth: UInt64) = (500, 200, 0))
        -> [CapacityBucket]
    {
        (0..<days).map { day in
            CapacityBucket(
                hour: self.start.addingTimeInterval(Double(day) * 86400),
                sampleCount: 1000,
                memoryUsedSum: Double(used * self.gigabyte) * 1000,
                memoryUsedPeak: used * self.gigabyte,
                memoryTotal: total * self.gigabyte,
                pressureElevatedSamples: elevated,
                diskUsed: disk.used * 1_000_000_000 + disk.growth * 1_000_000 * UInt64(day),
                diskTotal: disk.total * 1_000_000_000,
                swapTrafficBytes: day < swapDays ? 3 * self.gigabyte : 0)
        }
    }

    private static func memory(_ buckets: [CapacityBucket]) -> [String] {
        let finding = CapacityAdvisor.memoryFinding(buckets, days: buckets.count, calendar: self.calendar)
        return [finding.headline] + finding.details
    }

    private static func disk(_ buckets: [CapacityBucket]) -> [String] {
        let now = (buckets.last?.hour ?? self.start).addingTimeInterval(60)
        let finding = CapacityAdvisor.diskFinding(buckets, now: now, calendar: self.calendar)
        return [finding.headline] + finding.details
    }

    @Test
    func `memory findings`() {
        #expect(Self.memory([]) == ["Collecting data"])
        #expect(Self.memory(Self.buckets()) == [
            "24 GB is comfortable for how you use this Mac",
            "Typical use: 12 GB of 24 GB.",
            "Busiest hours needed about 12 GB, counting swap.",
            "Memory pressure was elevated 0% of the time.",
            "Based on 14 days of use.",
        ])
        #expect(Self.memory(Self.buckets(elevated: 4, swapDays: 2)) == [
            "24 GB is enough, with occasional strain",
            "Typical use: 12 GB of 24 GB.",
            "Busiest hours needed about 12 GB, counting swap.",
            "Memory pressure was elevated under 1% of the time.",
            "Heavy swapping on 2 of 14 days.",
            "Based on 14 days of use.",
        ])
        #expect(Self.memory(Self.buckets(used: 22, elevated: 200)).first
            == "Consider 32 GB of memory (this Mac has 24 GB)")
        #expect(Self.memory(Self.buckets(total: 256, used: 250, elevated: 200)).first
            == "Consider 512 GB of memory (this Mac has 256 GB)")
        #expect(Self.memory(Self.buckets(total: 512, used: 500, elevated: 200)) == [
            "Short on memory, and 512 GB is already the largest size",
            "Typical use: 500 GB of 512 GB.",
            "Busiest hours needed about 500 GB, counting swap.",
            "Memory pressure was elevated 20% of the time.",
            "Based on 14 days of use.",
            "No larger memory size covers the busiest hours.",
        ])
        // Demand counts swap: 250 GB in use and more pushed out.
        let swapped = { (swap: UInt64) in
            Self.buckets(total: 256, used: 250, elevated: 200).map { bucket in
                var bucket = bucket
                bucket.swapUsedPeak = swap * Self.gigabyte
                return bucket
            }
        }
        #expect(Self.memory(swapped(200)).last == "512 GB is the largest size: it covers the busiest hours, with less "
            + "headroom than the 540 GB suggested.")
        #expect(Self.memory(swapped(300)).first == "Short on memory, beyond the largest size (512 GB)")
    }

    @Test
    func `disk findings`() {
        #expect(Self.disk(Self.buckets(days: 3)) == [
            "Collecting data",
            "3 of 7 days of disk readings recorded so far.",
        ])
        #expect(Self.disk(Self.buckets()) == [
            "500 GB of storage is plenty",
            "200 GB of 500 GB used (40%), not counting space macOS can free up.",
            "Usage has been steady.",
            "Based on 14 days of use.",
        ])
        #expect(Self.disk(Self.buckets(disk: (500, 387, 1200))) == [
            "Consider 1 TB of storage (this Mac has 500 GB)",
            "403 GB of 500 GB used (81%), not counting space macOS can free up.",
            "Growing by about 36 GB a month.",
            "At that rate it fills in about 3 months.",
            "Based on 14 days of use.",
        ])
        #expect(Self.disk(Self.buckets(disk: (500, 274, 2000))) == [
            "500 GB of storage is plenty",
            "300 GB of 500 GB used (60%), not counting space macOS can free up.",
            "Growing by about 60 GB a month.",
            "At that rate it fills in about 3 months.",
            "Based on 14 days of use.",
        ])
        #expect(Self.disk(Self.buckets(disk: (500, 235, 5000))).prefix(4) == [
            "Disk space is getting tight",
            "300 GB of 500 GB used (60%), not counting space macOS can free up.",
            "Growing by about 150 GB a month.",
            "At that rate it fills in about 40 days.",
        ])
        #expect(Self.disk(Self.buckets(disk: (4000, 3700, 0))) == [
            "Consider 8 TB of storage (this Mac has 4 TB)",
            "3.7 TB of 4 TB used (93%), not counting space macOS can free up.",
            "Usage has been steady.",
            "Based on 14 days of use.",
        ])
        #expect(Self.disk(Self.buckets(disk: (4000, 3900, 0))).first == "Consider 8 TB of storage (this Mac has 4 TB)")
        #expect(Self.disk(Self.buckets(disk: (6000, 5600, 0))).last
            == "8 TB is the largest size: it would be about 70% full.")
        let largest = Self.disk(Self.buckets(disk: (8000, 7600, 0)))
        #expect(largest.first == "Short on storage, and 8 TB is already the largest size")
        #expect(largest.last == "No larger built-in storage is available: free up space or add external storage.")
    }

    @Test
    func `waiting for data and recording off`() {
        let few = CapacityHistory(buckets: Self.buckets(days: 2))
        let now = Self.start.addingTimeInterval(2 * 86400)
        let waiting = CapacityAdvisor.advise(history: few, now: now, calendar: Self.calendar)
        #expect(waiting.memory.headline == "Collecting data")
        #expect(waiting.memory.details == ["2 of 7 days recorded so far."])
        #expect(waiting.summary == "Still learning how you use this Mac. Advice appears after about a week of use.")
        let off = CapacityAdvisor.advise(history: few, isRecording: false, now: now, calendar: Self.calendar)
        #expect(off.memory.headline == "Recording is off")
        #expect(off.summary == "Recording is off. Turn it on in Settings to get advice about this Mac.")
    }

    /// What the summary depends on, and the sentence it becomes.
    struct Summary: Sendable {
        var memory: CapacityVerdict
        var memorySize: Int?
        var disk: CapacityVerdict
        var diskSize: Int?
        var text: String
    }

    @Test(arguments: [
        Summary(memory: .upgrade, memorySize: 32, disk: .upgrade, diskSize: 1000, text: """
        This Mac is regularly short on both memory and disk space. A model with more of each would help.
        """),
        Summary(memory: .upgrade, disk: .upgrade, diskSize: 1000, text: """
        This Mac is regularly short on both memory and disk space, and the largest sizes available would not \
        cover all of it.
        """),
        Summary(memory: .upgrade, memorySize: 32, disk: .comfortable, text: """
        This Mac is regularly short on memory. A model with more memory would help.
        """),
        Summary(memory: .upgrade, disk: .tight, text: """
        This Mac is regularly short on memory, and no larger memory size would cover it.
        """),
        Summary(memory: .comfortable, disk: .upgrade, diskSize: 1000, text: """
        This Mac is running out of disk space. More storage would help.
        """),
        Summary(memory: .tight, disk: .upgrade, text: """
        This Mac is running out of disk space, and no larger built-in storage size is available.
        """),
        Summary(memory: .comfortable, disk: .collecting, text: """
        Still learning how you use this Mac. Advice appears after about a week of use.
        """),
        Summary(memory: .tight, disk: .comfortable, text: """
        This Mac is keeping up, with occasional strain. No upgrade needed yet.
        """),
        Summary(memory: .comfortable, disk: .comfortable, text: """
        This Mac has comfortable headroom for how you use it.
        """),
    ])
    func `summaries`(summary: Summary) {
        func advice(isRecording: Bool) -> CapacityAdvice {
            CapacityAdvice(
                memory: CapacityFinding(
                    verdict: summary.memory,
                    headline: "",
                    recommendedGigabytes: summary.memorySize),
                disk: CapacityFinding(verdict: summary.disk, headline: "", recommendedGigabytes: summary.diskSize),
                daysObserved: 14,
                hoursObserved: 100,
                isRecording: isRecording)
        }
        #expect(advice(isRecording: true).summary == summary.text)
        #expect(advice(isRecording: false).summary
            == "Recording is off, so this advice uses only history recorded earlier and is not being updated.")
    }
}
