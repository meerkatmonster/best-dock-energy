import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// The strip redraws only for a reading that looks different, and builds its texts only when asked.
@MainActor
struct DockWidgetsRedrawTests {
    /// Notes each request to redraw. AppKit keeps `needsDisplay` set in a window that is never shown.
    private final class RecordingView: DockWidgetsContentView {
        var requestsRedraw = false

        override var needsDisplay: Bool {
            get { super.needsDisplay }
            set {
                self.requestsRedraw = self.requestsRedraw || newValue
                super.needsDisplay = newValue
            }
        }
    }

    @MainActor
    private final class Strip {
        let view: RecordingView
        let window: NSWindow

        init(kinds: [DockWidgetKind]) {
            self.view = RecordingView(
                frame: CGRect(x: 0, y: 0, width: 400, height: 72),
                notifications: NotificationCenter(),
                workspaceNotifications: NotificationCenter(),
                temperatureUnit: { .celsius })
            self.window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 400, height: 72),
                styleMask: .borderless,
                backing: .buffered,
                defer: true)
            self.window.isReleasedWhenClosed = false
            self.window.contentView = self.view
            self.view.kinds = kinds
        }

        /// Whether `change` asks for a redraw.
        func redraws(_ change: (DockWidgetsContentView) -> Void) -> Bool {
            self.view.requestsRedraw = false
            change(self.view)
            return self.view.requestsRedraw
        }
    }

    private static func snapshot(cpu: Double = 40, uptime: TimeInterval = 100) -> SystemStatsSnapshot {
        SystemStatsSnapshot(
            cpuUsage: cpu,
            memoryUsedBytes: 12_000_000_000,
            memoryTotalBytes: 24_000_000_000,
            temperature: 60,
            networkDownRate: 2048,
            networkUpRate: 0,
            battery: SystemBatteryStatus(percent: 80, isCharging: false, isPluggedIn: false, minutesRemaining: 90),
            uptime: uptime)
    }

    @Test
    func `a reading that shows the same figures draws nothing`() {
        let strip = Strip(kinds: [.cpu, .memory, .temperature, .battery, .network])
        #expect(strip.redraws { $0.snapshot = Self.snapshot() })
        #expect(!strip.redraws { $0.snapshot = Self.snapshot(uptime: 102) })
        #expect(!strip.redraws { $0.snapshot = Self.snapshot(cpu: 40.3, uptime: 104) })
        // A reading no widget here shows.
        #expect(!strip.redraws { $0.snapshot.gpuUsage = 90 })
    }

    @Test
    func `every figure that changes is redrawn`() {
        let strip = Strip(kinds: [.cpu, .memory, .temperature, .battery, .network, .disk, .volume, .gpu])
        strip.view.snapshot = Self.snapshot()
        #expect(strip.redraws { $0.snapshot.cpuUsage = 41 })
        #expect(strip.redraws { $0.snapshot.memoryUsedBytes = 13_000_000_000 })
        #expect(strip.redraws { $0.snapshot.memoryPressure = .warning })
        #expect(strip.redraws { $0.snapshot.temperature = 61 })
        #expect(strip.redraws { $0.snapshot.thermalState = .serious })
        #expect(strip.redraws { $0.snapshot.battery?.minutesRemaining = 89 })
        #expect(strip.redraws { $0.snapshot.battery?.isPluggedIn = true })
        #expect(strip.redraws { $0.snapshot.battery = nil })
        #expect(strip.redraws { $0.snapshot.networkUpRate = 4096 })
        #expect(strip.redraws { $0.snapshot.networkDownRate = nil })
        #expect(strip.redraws { $0.snapshot.gpuUsage = 5 })
        #expect(strip.redraws { $0.snapshot.outputVolume = 0.5 })
        #expect(strip.redraws { $0.snapshot.isOutputMuted = true })
        #expect(strip.redraws {
            $0.snapshot.diskTotalBytes = 1000
            $0.snapshot.diskAvailableBytes = 500
        })
        #expect(strip.redraws { $0.temperatureUnit = .fahrenheit })
    }

    @Test
    func `the trend is redrawn only where a network widget shows it`() {
        var history = SystemStatsHistory()
        history.append(Self.snapshot())
        #expect(!Strip(kinds: [.cpu]).redraws { $0.history = history })
        #expect(Strip(kinds: [.network]).redraws { $0.history = history })
    }

    @Test
    func `the hover and VoiceOver texts are current without a redraw`() {
        let strip = Strip(kinds: [.cpu, .disk])
        strip.view.snapshot = SystemStatsSnapshot(
            cpuUsage: 40, diskTotalBytes: 1_000_000_000_000, diskAvailableBytes: 400_000_000_000)
        // 400 to 399 GB free: still 60% on the ring.
        #expect(!strip.redraws { $0.snapshot.diskAvailableBytes = 399_000_000_000 })
        #expect(strip.view.toolTip == "CPU: 40%\nDisk: 399 GB free")
        #expect((strip.view.accessibilityValue() as? String)?.contains("399 GB free") == true)
        #expect(strip.view.view(strip.view, stringForToolTip: 0, point: .zero, userData: nil) == strip.view.toolTip)
        #expect(strip.view.accessibilityLabel() == "Best Dock Energy widgets")
    }
}

struct CalendarFormatterReuseTests {
    @Test
    func `reused formatters keep each locale and time zone apart`() throws {
        let start = Date(timeIntervalSince1970: 1_750_000_000) // 15:06:40 UTC
        let event = DockCalendarEvent(title: "Fixture", start: start, end: start.addingTimeInterval(1800))
        let utc = try #require(TimeZone(identifier: "UTC"))
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let british = Locale(identifier: "en_GB")
        let american = Locale(identifier: "en_US")
        // Twice, so the second pass uses the kept ones.
        for _ in 0..<2 {
            func text(_ locale: Locale, _ zone: TimeZone, now: Date? = nil) -> String {
                DockCalendarFormatting.timeRange(for: event, now: now, locale: locale, timeZone: zone)
                    .replacingOccurrences(of: "\u{202F}", with: " ")
                    .replacingOccurrences(of: "\u{2009}", with: " ")
            }
            #expect(text(british, utc) == "15:06 – 15:36" || text(british, utc) == "15:06–15:36")
            #expect(text(american, utc) == "3:06 – 3:36 PM")
            #expect(text(british, tokyo).hasPrefix("00:06"))
            #expect(text(british, utc, now: start) == "Until 15:36")
            #expect(text(british, tokyo, now: start) == "Until 00:36")
            #expect(text(american, utc, now: start) == "Until 3:36 PM")
        }
    }
}
