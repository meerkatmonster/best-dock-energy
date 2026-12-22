import Foundation
import Testing
@testable import TokenBarDock

/// A history file that could not be read whole is kept once, as it was, before the first save replaces it.
@MainActor
@Suite(.serialized)
struct HistoryKeepingTests {
    enum Recorder: String, CaseIterable {
        case capacity = "capacity-history"
        case temperature = "temperature-history"
        case agents = "agent-activity"

        var entries: String {
            self == .capacity ? "buckets" : "days"
        }
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static let sample = CapacitySample(memoryUsed: 6 << 30, memoryTotal: 24 << 30)

    private static func file(_ recorder: Recorder, _ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-keeping-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("\(recorder.rawValue).json")
        #expect(PrivateFileStore.write(Data(contents.utf8), to: url) == nil)
        return url
    }

    /// What one launch does: load the file, take readings, save. Returns whether trouble was reported and how to clear.
    private static func launch(
        _ recorder: Recorder,
        _ url: URL,
        save: Bool = true) -> (reported: Bool, clear: (() -> Bool)?)
    {
        var reported = false
        let now = Date()
        switch recorder {
        case .capacity:
            let recorder = CapacityRecorder(
                fileURL: url,
                trace: { reported = reported || $0.isFailure },
                makeSampler: { { nil } })
            guard save else { return (reported, recorder.clear) }
            recorder.start()
            recorder.record(self.sample)
            recorder.stop()
            return (reported, recorder.clear)
        case .temperature:
            let recorder = TemperatureRecorder(fileURL: url, calendar: self.calendar, now: now) {
                reported = reported || $0.isFailure
            }
            guard save else { return (reported, recorder.clear) }
            recorder.start()
            recorder.record(60, at: now, uptime: 1000)
            recorder.record(60, at: now.addingTimeInterval(2), uptime: 1002)
            recorder.stop()
            return (reported, recorder.clear)
        case .agents:
            let recorder = AgentActivityRecorder(fileURL: url, calendar: self.calendar, now: now) {
                reported = reported || $0.isFailure
            }
            guard save else { return (reported, nil) }
            recorder.record(activeCount: 2, at: now)
            recorder.stop()
            return (reported, nil)
        }
    }

    private static func clean(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private static func mode(_ url: URL) -> mode_t {
        var status = stat()
        return stat(url.path, &status) == 0 ? status.st_mode & 0o777 : 0
    }

    private static func check(_ recorder: Recorder, _ contents: String) throws {
        let url = try self.file(recorder, contents)
        defer { self.clean(url) }
        let copy = PrivateFileStore.keptCopyURL(for: url)
        #expect(copy.lastPathComponent == "\(recorder.rawValue).unreadable.json")

        #expect(self.launch(recorder, url, save: false).reported)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(try Data(contentsOf: url) == Data(contents.utf8))

        let (reported, clear) = self.launch(recorder, url)
        #expect(reported)
        #expect(try Data(contentsOf: copy) == Data(contents.utf8))
        #expect(try Data(contentsOf: url) != Data(contents.utf8))
        #expect(self.mode(copy) == 0o600)
        #expect(self.mode(url) == 0o600)
        // Nothing else is left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path).count == 2)

        // The file is whole now, so another launch leaves the copy alone.
        #expect(!self.launch(recorder, url).reported)
        #expect(try Data(contentsOf: copy) == Data(contents.utf8))

        guard let clear else { return }
        #expect(clear())
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test(arguments: Recorder.allCases)
    func `a corrupt file survives the first save`(recorder: Recorder) throws {
        try Self.check(recorder, "not json")
    }

    @Test(arguments: Recorder.allCases)
    func `a file from a newer version survives the first save`(recorder: Recorder) throws {
        try Self.check(recorder, #"{"version": 2, "\#(recorder.entries)": []}"#)
        try Self.check(recorder, #"{"version": "next", "\#(recorder.entries)": []}"#)
    }

    @Test(arguments: Recorder.allCases)
    func `a file with a record of another shape survives the first save`(recorder: Recorder) throws {
        try Self.check(recorder, #"{"version": 1, "\#(recorder.entries)": [{"other": 1}]}"#)
    }

    @Test(arguments: Recorder.allCases)
    func `a file nobody may read survives the first save`(recorder: Recorder) throws {
        let contents = #"{"version": 1, "\#(recorder.entries)": []}"#
        let url = try Self.file(recorder, contents)
        defer { Self.clean(url) }
        #expect(chmod(url.path, 0) == 0)
        #expect(Self.launch(recorder, url).reported)
        #expect(try Data(contentsOf: PrivateFileStore.keptCopyURL(for: url)) == Data(contents.utf8))
    }

    @Test(arguments: Recorder.allCases)
    func `history dated after a clock set back survives the first save`(recorder: Recorder) throws {
        let later = Date().addingTimeInterval(30 * 86400)
        let day = AgentActivityRecorder.dayKey(for: later, calendar: Self.calendar)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = switch recorder {
        case .capacity:
            try encoder.encode({
                var history = CapacityHistory()
                history.record(Self.sample, at: later)
                return history
            }())
        case .temperature:
            try encoder.encode(TemperatureHistory(days: [TemperatureDay(day: day, peak: 80, at: later)]))
        case .agents:
            try encoder.encode(AgentActivityHistory(days: [AgentActivityDay(day: day, peak: 3, at: later)]))
        }
        try Self.check(recorder, #require(String(bytes: data, encoding: .utf8)))
    }

    @Test(arguments: Recorder.allCases)
    func `a whole file, and one with only expired records, leaves no copy`(recorder: Recorder) throws {
        let old = Date().addingTimeInterval(-200 * 86400)
        let day = AgentActivityRecorder.dayKey(for: old, calendar: Self.calendar)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = switch recorder {
        case .capacity:
            try encoder.encode({
                var history = CapacityHistory()
                history.record(Self.sample, at: old)
                return history
            }())
        case .temperature:
            try encoder.encode(TemperatureHistory(days: [TemperatureDay(day: day, peak: 80, at: old)]))
        case .agents:
            try encoder.encode(AgentActivityHistory(days: [AgentActivityDay(day: day, peak: 3, at: old)]))
        }
        var text = try #require(String(bytes: data, encoding: .utf8))
        if recorder == .capacity {
            // Without a version, as every build before this one wrote it.
            text = text.replacingOccurrences(of: "\"version\":1,", with: "")
                .replacingOccurrences(of: ",\"version\":1", with: "")
        }
        #expect(text.contains("version") == (recorder != .capacity))
        let url = try Self.file(recorder, text)
        defer { Self.clean(url) }
        #expect(!Self.launch(recorder, url).reported)
        #expect(!FileManager.default.fileExists(atPath: PrivateFileStore.keptCopyURL(for: url).path))
    }

    @Test
    func `the capacity file carries its version`() throws {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CapacityHistory())) as? [String: Any]
        #expect(object?["version"] as? Int == 1)
    }

    @Test
    func `without a copy the file is not replaced, and the save is retried`() throws {
        let url = try Self.file(.capacity, "not json")
        defer { Self.clean(url) }
        // A folder in the copy's place cannot be replaced by a file.
        let copy = PrivateFileStore.keptCopyURL(for: url)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
        var events: [CapacityRecorderEvent] = []
        let recorder = CapacityRecorder(fileURL: url, trace: { events.append($0) }, makeSampler: { { nil } })
        recorder.start()
        recorder.record(Self.sample)
        recorder.stop()
        #expect(events.last == .saveFailed(CapacitySaveFailure(step: .keepCopy, errno: EISDIR)))
        #expect(try Data(contentsOf: url) == Data("not json".utf8))

        try FileManager.default.removeItem(at: copy)
        recorder.stop()
        #expect(events.last == .saveRecovered)
        #expect(try Data(contentsOf: copy) == Data("not json".utf8))
        #expect(CapacityRecorder.load(from: url)?.buckets.count == 1)
    }

    @Test
    func `a termination write keeps the copy too`() throws {
        let url = try Self.file(.capacity, "not json")
        defer { Self.clean(url) }
        let recorder = CapacityRecorder(fileURL: url, makeSampler: { { nil } })
        recorder.start()
        // Holds the periodic save back, so the termination write is the first.
        let release = DispatchSemaphore(value: 0)
        recorder.queue.async { release.wait() }
        recorder.record(Self.sample)
        release.signal()
        #expect(CapacityRecorder.savePendingForTermination(url: url).isEmpty)
        #expect(try Data(contentsOf: PrivateFileStore.keptCopyURL(for: url)) == Data("not json".utf8))
        recorder.stop()
    }
}
