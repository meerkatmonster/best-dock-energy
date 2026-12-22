import AppKit

/// Draws the widget strip: a row of small system readouts, in the user's priority order.
@MainActor
class DockWidgetsContentView: DockPanelContentView {
    /// The widgets that currently fit, in display order.
    var kinds: [DockWidgetKind] = [] {
        didSet {
            guard self.kinds != oldValue else { return }
            self.refreshDescription()
            self.updateMinuteTimer()
        }
    }

    var snapshot = SystemStatsSnapshot() {
        didSet { self.redrawIfReadingsChanged() }
    }

    /// Drawn by the network widget only.
    var history = SystemStatsHistory() {
        didSet {
            guard self.kinds.contains(.network), self.history.networkDown != oldValue.networkDown
                || self.history.networkUp != oldValue.networkUp
            else { return }
            self.needsDisplay = true
        }
    }

    var calendar = DockCalendarSnapshot() {
        didSet { if self.calendar != oldValue { self.refreshDescription() } }
    }

    var temperatureOverview: TemperatureOverview? {
        didSet { if self.temperatureOverview != oldValue { self.redrawIfReadingsChanged() } }
    }

    /// Follows the system's setting; see
    /// ``init(frame:notifications:workspaceNotifications:temperatureUnit:defaults:)``.
    var temperatureUnit = SystemTemperatureUnit.celsius {
        didSet { if self.temperatureUnit != oldValue { self.refreshDescription() } }
    }

    /// The zone the world clock widget follows.
    var worldClockTimeZone = DockWorldClock.timeZone(for: DockWorldClock.defaultTimeZoneIdentifier) {
        didSet { if self.worldClockTimeZone != oldValue { self.refreshDescription() } }
    }

    /// Injectable so tests and previews can pin the clock.
    var now: () -> Date = Date.init

    /// Date and time formatters for the local zone and locale, rebuilt when either changes.
    private(set) var formatters = DockWidgetFormatters()
    /// Redraws the time-based widgets as each minute turns; the sensor sampler may not be running at all.
    private(set) var minuteTimer: Timer?
    /// Written only in init; removing observers is thread-safe.
    private nonisolated(unsafe) var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private let temperatureUnitSource: () -> SystemTemperatureUnit
    private var temperatureUnitObserver: TemperatureUnitObserver?
    /// What the last redraw for a new reading was asked for.
    private var drawnReadings: DrawnReadings?
    /// The area with a hover text; nil while the strip has none to give.
    private var toolTipBounds: CGRect?

    /// - Parameter notifications: Where time zone, clock and locale changes are posted; injectable for tests, like
    ///   the rest.
    /// - Parameter temperatureUnit: The system's unit, asked again whenever it may have changed.
    /// - Parameter defaults: Where the system keeps the unit the user chose.
    init(
        frame: NSRect,
        notifications: NotificationCenter = .default,
        workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
        temperatureUnit: @escaping () -> SystemTemperatureUnit = { .current() },
        defaults: UserDefaults = .standard)
    {
        self.temperatureUnitSource = temperatureUnit
        super.init(frame: frame)
        self.temperatureUnit = temperatureUnit()
        self.observeSystemSettings(notifications: notifications, workspaceNotifications: workspaceNotifications)
        self.temperatureUnitObserver = TemperatureUnitObserver(defaults: defaults) { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.temperatureUnit = self.temperatureUnitSource()
                }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        for observer in self.observers {
            observer.center.removeObserver(observer.token)
        }
    }

    override var accessibilityTitle: String {
        DockWidgetText.string("dock_widget_strip_name")
    }

    /// One line per widget on screen, in screen order, read by VoiceOver.
    override var contentDescription: String {
        let now = self.now()
        return (self.kinds.map { self.spokenDescription(of: $0, now: now) } + self.heatLines).joined(separator: "\n")
    }

    /// The tooltip: a short line per widget on screen. The accessibility help stays a hint, so VoiceOver does
    /// not read the readings twice.
    var shortDescription: String {
        let now = self.now()
        return (self.kinds.compactMap { self.shortDescription(of: $0, now: now) } + self.heatLines)
            .joined(separator: "\n")
    }

    /// A last line while heat is limiting the Mac. Only beside a widget that is sampled: without one the last reading
    /// may be old.
    private var heatLines: [String] {
        guard let limit = self.snapshot.heatLimit,
              self.kinds.contains(where: { !SystemStatsSources(for: $0).isEmpty })
        else { return [] }
        return [DockWidgetText.string(
            limit == .critical ? "dock_widget_strip_heat_critical" : "dock_widget_strip_heat_high")]
    }

    // The hover text and the accessibility texts are built when someone asks for them, not on every reading.

    override func refreshDescription() {
        self.updateToolTipArea()
        self.needsDisplay = true
    }

    override var toolTip: String? {
        get {
            let summary = self.withAccessibilityNotice(self.shortDescription)
            return summary.isEmpty ? nil : summary
        }
        set { super.toolTip = newValue }
    }

    override func accessibilityLabel() -> String? {
        self.accessibilityTitle
    }

    override func accessibilityValue() -> Any? {
        self.withAccessibilityNotice(self.contentDescription)
    }

    override func accessibilityHelp() -> String? {
        DockWidgetText.string("dock_widget_strip_click_for_details")
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        self.updateToolTipArea()
    }

    /// Asks AppKit to come back for the hover text (``view(_:stringForToolTip:point:userData:)``) anywhere on the
    /// strip. A strip with only a clock has none.
    private func updateToolTipArea() {
        let hasText = self.needsAccessibility || self.kinds.contains { $0 != .clock }
        let area = hasText && !self.bounds.isEmpty ? self.bounds : nil
        guard area != self.toolTipBounds else { return }
        self.removeAllToolTips()
        self.toolTipBounds = area
        if let area {
            self.addToolTip(area, owner: self, userData: nil)
        }
    }

    /// Everything the strip draws from a system reading, as precisely as it shows. Clocks and the calendar redraw on
    /// their own.
    private struct DrawnReadings: Equatable {
        var gauges: [GaugeReading] = []
        var battery: SystemBatteryStatus?
        /// In words, so an estimate or a language that changes counts too.
        var batteryStatus: String?
        var networkRates: [String] = []
    }

    private func currentReadings() -> DrawnReadings {
        var readings = DrawnReadings()
        for kind in self.kinds {
            switch kind {
            case .battery:
                readings.battery = self.snapshot.battery
                readings.batteryStatus = self.snapshot.battery.map {
                    SystemStatsFormatting.batteryStatus($0, style: .compact)
                }
            case .network:
                readings.networkRates = [self.snapshot.networkDownRate, self.snapshot.networkUpRate].map {
                    $0.map(SystemStatsFormatting.rate) ?? ""
                }
            default:
                guard var reading = self.gaugeReading(kind) else { continue }
                // The ring moves in whole percents, like its figure.
                reading.fraction = reading.fraction.map { ($0 * 100).rounded() }
                readings.gauges.append(reading)
            }
        }
        return readings
    }

    /// A reading arrives every two seconds and often shows the same figures; then nothing is redrawn.
    private func redrawIfReadingsChanged() {
        let readings = self.currentReadings()
        guard readings != self.drawnReadings else { return }
        self.drawnReadings = readings
        self.needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.needsDisplay = true
    }

    /// Offers "Allow Accessibility…" while it is missing, like the notice glyph.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let actions = self.accessibilityNoticeActions
        return actions.isEmpty ? super.accessibilityCustomActions() : actions
    }

    /// Series colours for the network trend, validated together for dark surfaces. Identity is also
    /// carried by the arrows, never by colour alone.
    static let downloadColor = NSColor(srgbRed: 0x33 / 255, green: 0x8C / 255, blue: 0xED / 255, alpha: 1)
    /// Violet, not orange: orange is a warning colour on this strip. It stays apart from the blue in lightness too.
    static let uploadColor = NSColor(srgbRed: 0xB5 / 255, green: 0x87 / 255, blue: 0xF5 / 255, alpha: 1)
    /// One hue for every gauge; orange and red are reserved for readings that need attention.
    static let gaugeColor = downloadColor

    typealias GaugeFigure = (text: NSAttributedString, font: NSFont)

    struct WidgetLayout {
        let kind: DockWidgetKind
        let rect: CGRect
        let reading: GaugeReading?
        var figure: GaugeFigure?
    }

    override func drawContent(in content: CGRect) {
        for widget in self.layoutWidgets(in: content) {
            if let reading = widget.reading, let figure = widget.figure {
                self.drawGauge(reading, number: figure, in: widget.rect)
            } else {
                self.drawTextWidget(widget.kind, in: widget.rect)
            }
        }
    }

    /// Keep fitted figures only for this draw. A later ring can shrink the shared size, in which case
    /// only earlier, larger figures need fitting again. Missing readings never constrain the size.
    func layoutWidgets(in content: CGRect) -> [WidgetLayout] {
        let spacing = DockWidgetLayout.spacing(metrics: self.metrics)
        var widgets: [WidgetLayout] = []
        widgets.reserveCapacity(self.kinds.count)
        var offset: CGFloat = 0
        var size = 13.5 * self.metrics.scale
        for kind in self.kinds {
            let length = DockWidgetLayout.length(of: kind, metrics: self.metrics, edge: self.edge)
            let rect = self.edge.isHorizontal
                ? CGRect(x: content.minX + offset, y: content.minY, width: length, height: content.height)
                // Side Docks stack the widgets from the top.
                : CGRect(x: content.minX, y: content.maxY - offset - length, width: content.width, height: length)
            let reading = self.gaugeReading(kind)
            var widget = WidgetLayout(kind: kind, rect: rect, reading: reading)
            if let reading, reading.value != nil {
                let figure = self.gaugeFigure(reading, size: size, in: rect)
                widget.figure = figure
                size = min(size, figure.font.pointSize)
            }
            widgets.append(widget)
            offset += length + spacing
        }
        for index in widgets.indices {
            let widget = widgets[index]
            if let reading = widget.reading, widget.figure?.font.pointSize != size {
                widgets[index].figure = self.gaugeFigure(reading, size: size, in: widget.rect)
            }
        }
        return widgets
    }

    private func drawTextWidget(_ kind: DockWidgetKind, in rect: CGRect) {
        switch kind {
        case .network:
            self.drawNetwork(in: rect)
        case .battery:
            self.drawBattery(in: rect)
        case .calendar:
            self.drawCalendar(in: rect)
        case .clock:
            self.drawClock(in: rect)
        case .worldClock:
            self.drawWorldClock(in: rect)
        case .cpu, .memory, .gpu, .disk, .volume, .temperature:
            break
        }
    }

    // MARK: - Text widgets' shared lines

    /// Where the text widgets (battery, calendar, clocks) put their main value's baseline, so the values line up
    /// along the strip whatever else each widget stacks above or below.
    func primaryBaseline(in rect: CGRect) -> CGFloat {
        rect.midY - 2 * self.metrics.scale
    }

    /// Where their caption line (battery status, event time, date, place) sits.
    func captionBaseline(in rect: CGRect) -> CGFloat {
        rect.midY - 14 * self.metrics.scale
    }

    // MARK: - Gauge

    /// What one ring shows.
    struct GaugeReading: Equatable {
        var value: String?
        var unit: String
        var fraction: Double?
        var level: DockUsageLevel
        var caption: String
        /// The caption in the level's colour: it names the reason for the ring's colour.
        var captionShowsLevel = false
        /// An SF Symbol drawn in place of the figure, for a state rather than a number (muted).
        var symbol: String?
        /// A tick on the ring, such as today's highest temperature.
        var marker: Double?
    }

    /// The ring for a gauge widget; nil for the others.
    func gaugeReading(_ kind: DockWidgetKind) -> GaugeReading? {
        let snapshot = self.snapshot
        func percent(_ value: Double?, level: DockUsageLevel, caption: String) -> GaugeReading {
            GaugeReading(
                value: value.map { "\(Int($0.rounded()))" },
                unit: "%",
                fraction: value.map { $0 / 100 },
                level: level,
                caption: caption)
        }
        switch kind {
        case .cpu:
            return percent(snapshot.cpuUsage, level: snapshot.cpuLevel, caption: "CPU")
        case .gpu:
            return percent(snapshot.gpuUsage, level: .normal, caption: "GPU")
        case .disk:
            return percent(
                snapshot.diskUsage,
                level: snapshot.diskLevel,
                caption: DockWidgetText.string("dock_widget_strip_disk"))
        case .memory:
            var reading = percent(
                snapshot.memoryUsage,
                level: snapshot.memoryLevel,
                caption: DockWidgetText.string("dock_widget_strip_mem"))
            // Memory pressure, not the share in use, can be what colours the ring: then the caption says so.
            if snapshot.memoryUsage != nil, snapshot.memoryPressure != .normal {
                reading.caption = DockWidgetText.string("dock_widget_strip_pressure")
                reading.captionShowsLevel = true
            }
            return reading
        case .volume:
            guard snapshot.isOutputMuted, snapshot.outputVolume != nil else {
                return percent(
                    snapshot.outputVolume.map { $0 * 100 },
                    level: .normal,
                    caption: DockWidgetText.string("dock_widget_strip_vol"))
            }
            return GaugeReading(
                value: nil,
                unit: "%",
                fraction: 0,
                level: .normal,
                caption: DockWidgetText.string("dock_widget_strip_muted"),
                symbol: "speaker.slash.fill")
        case .temperature:
            return GaugeReading(
                value: snapshot.temperature.map { "\(Int(self.temperatureUnit.value(fromCelsius: $0).rounded()))" },
                // °F and °C read so differently that the unit always goes with the number.
                unit: self.temperatureUnit.symbol,
                fraction: snapshot.temperature.map(SystemStatsSnapshot.temperatureFraction),
                level: snapshot.temperatureLevel,
                caption: DockWidgetText.string("dock_widget_strip_temp"),
                marker: TemperatureGaugeMarker.fraction(
                    overview: self.temperatureOverview,
                    now: self.now(),
                    calendar: Self.temperatureCalendar,
                    scale: self.metrics.scale))
        case .network, .battery, .calendar, .clock, .worldClock:
            return nil
        }
    }

    /// The ring's line width and the width a figure may take inside it.
    func gaugeMetrics(in rect: CGRect) -> (lineWidth: CGFloat, diameter: CGFloat, innerWidth: CGFloat) {
        let scale = self.metrics.scale
        let lineWidth = max(2.5, (4 * scale).rounded())
        let diameter = min(rect.width, rect.height) - lineWidth
        return (lineWidth, diameter, diameter - lineWidth - 5 * scale)
    }

    private func gaugeFigure(_ reading: GaugeReading, size: CGFloat, in rect: CGRect) -> GaugeFigure {
        self.valueText(
            reading.value,
            unit: reading.unit,
            color: Self.statusColor(for: reading.level, normal: .labelColor),
            preferredSize: size,
            fitting: self.gaugeMetrics(in: rect).innerWidth)
    }

    /// A ring that fills clockwise from the top, with the reading and its caption inside.
    private func drawGauge(_ reading: GaugeReading, number: GaugeFigure, in rect: CGRect) {
        let scale = self.metrics.scale
        let (lineWidth, diameter, innerWidth) = self.gaugeMetrics(in: rect)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = diameter / 2

        let track = NSBezierPath(ovalIn: CGRect(
            x: center.x - radius, y: center.y - radius, width: diameter, height: diameter))
        track.lineWidth = lineWidth
        self.trackColor.setStroke()
        track.stroke()
        if let trackOutlineColor {
            trackOutlineColor.setStroke()
            for edge in [radius - lineWidth / 2, radius + lineWidth / 2] {
                let outline = NSBezierPath(ovalIn: CGRect(
                    x: center.x - edge, y: center.y - edge, width: edge * 2, height: edge * 2))
                outline.lineWidth = 0.5
                outline.stroke()
            }
        }

        if let fraction = reading.fraction, fraction > 0 {
            let arc = NSBezierPath()
            let sweep = 360 * CGFloat(min(1, fraction))
            arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - sweep, clockwise: true)
            arc.lineWidth = lineWidth
            arc.lineCapStyle = .round
            self.meterFillColor(Self.statusColor(for: reading.level, normal: Self.gaugeColor)).setStroke()
            arc.stroke()
        }

        if let marker = reading.marker {
            self.drawMarker(at: marker, center: center, radius: radius, lineWidth: lineWidth)
        }

        let caption = self.gaugeCaption(
            reading.caption,
            color: reading.captionShowsLevel
                ? Self.statusColor(for: reading.level, normal: self.secondaryTextColor)
                : self.secondaryTextColor,
            fitting: innerWidth - 2 * scale)
        let numberSize = number.text.size()
        let captionSize = caption.size()
        // The figure sits on the strip's shared baseline, level with the text widgets' values, and the caption under
        // it; the ring stays centred.
        let numberHeight = number.font.capHeight
        let gap = 2.5 * scale
        let numberBaseline = self.primaryBaseline(in: rect)
        if let symbol = reading.symbol {
            self.drawSymbol(
                symbol,
                pointSize: 11 * scale,
                color: self.secondaryTextColor,
                weight: .regular,
                centeredIn: CGRect(
                    x: center.x - innerWidth / 2,
                    y: numberBaseline,
                    width: innerWidth,
                    height: numberHeight))
        } else {
            number.text.draw(at: CGPoint(x: center.x - numberSize.width / 2, y: numberBaseline + number.font.descender))
        }
        caption.draw(at: CGPoint(
            x: center.x - captionSize.width / 2,
            y: numberBaseline - gap - captionSize.height * 0.9))
    }

    /// A ring's caption, shrunk a little when a longer word ("PRESSURE", or another language's) needs it.
    private func gaugeCaption(_ text: String, color: NSColor, fitting width: CGFloat) -> NSAttributedString {
        let scale = self.metrics.scale
        var size = 6.5 * scale
        while true {
            let caption = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: .semibold),
                .foregroundColor: color,
                .kern: 0.3 * scale * size / (6.5 * scale),
            ])
            if caption.size().width <= width || size <= 5 * scale {
                return caption
            }
            size -= 0.25
        }
    }

    /// A short radial tick across the ring at `fraction` of the way round. It takes the text colour, never the
    /// attention colours: a peak already reached needs nothing from the user.
    private func drawMarker(at fraction: Double, center: CGPoint, radius: CGFloat, lineWidth: CGFloat) {
        let angle = (90 - 360 * CGFloat(min(1, max(0, fraction)))) * .pi / 180
        let reach = lineWidth / 2 + 0.5
        func point(_ distance: CGFloat) -> CGPoint {
            CGPoint(x: center.x + distance * cos(angle), y: center.y + distance * sin(angle))
        }
        let tick = NSBezierPath()
        tick.move(to: point(radius - reach))
        tick.line(to: point(radius + reach))
        tick.lineWidth = max(1.25, 1.5 * self.metrics.scale)
        tick.lineCapStyle = .round
        NSColor.labelColor.withAlphaComponent(0.85).setStroke()
        tick.stroke()
    }

    // MARK: - Network

    /// Download over upload: an arrow, the current speed, and a small trend line for each.
    private func drawNetwork(in rect: CGRect) {
        let scale = self.metrics.scale
        let rowGap = 4 * scale
        let rowHeight = (rect.height - rowGap) / 2
        // Both trends share one scale so their heights can be compared. The floor keeps idle
        // chatter from being stretched into dramatic spikes.
        let peak = max(64 * 1024, (self.history.networkDown + self.history.networkUp).max() ?? 0)
        let rows: [(arrow: String, rate: Double?, series: [Double], color: NSColor)] = [
            ("↓", self.snapshot.networkDownRate, self.history.networkDown, Self.downloadColor),
            ("↑", self.snapshot.networkUpRate, self.history.networkUp, Self.uploadColor),
        ]
        for (index, row) in rows.enumerated() {
            let rowRect = CGRect(
                x: rect.minX,
                y: rect.maxY - CGFloat(index + 1) * rowHeight - CGFloat(index) * rowGap,
                width: rect.width,
                height: rowHeight)
            let trendHeight = max(5, (rowHeight * 0.36).rounded())
            let textArea = CGRect(
                x: rowRect.minX,
                y: rowRect.minY + trendHeight + 1 * scale,
                width: rowRect.width,
                height: rowRect.height - trendHeight - 1 * scale)

            let arrow = NSAttributedString(string: row.arrow, attributes: [
                .font: NSFont.systemFont(ofSize: 10.5 * scale, weight: .heavy),
                .foregroundColor: row.color,
            ])
            let arrowSize = arrow.size()
            arrow.draw(at: CGPoint(x: textArea.minX, y: textArea.midY - arrowSize.height / 2))

            let parts = row.rate.map(SystemStatsFormatting.rateParts)
            let unit = NSAttributedString(string: parts?.unit ?? "", attributes: [
                .font: NSFont.systemFont(ofSize: 6.5 * scale, weight: .semibold),
                .foregroundColor: self.secondaryTextColor,
            ])
            let unitSize = unit.size()
            let number = self.valueText(
                parts?.value,
                unit: "",
                color: .labelColor,
                preferredSize: 12.5 * scale,
                fitting: textArea.width - arrowSize.width - unitSize.width - 5 * scale)
            let baseline = textArea.midY - number.font.capHeight / 2
            unit.draw(at: CGPoint(x: textArea.maxX - unitSize.width, y: baseline - 1 * scale))
            number.text.draw(at: CGPoint(
                x: textArea.maxX - unitSize.width - 2 * scale - number.text.size().width,
                y: baseline + number.font.descender))

            self.drawTrend(
                row.series,
                peak: peak,
                color: row.color,
                in: CGRect(x: rowRect.minX, y: rowRect.minY, width: rowRect.width, height: trendHeight))
        }
    }

    private func drawTrend(_ series: [Double], peak: Double, color: NSColor, in rect: CGRect) {
        // A faint baseline keeps the row anchored before any data has arrived.
        self.dividerColor.setFill()
        CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: self.hairline).fill()
        guard series.count > 1, peak > 0 else { return }

        let step = rect.width / CGFloat(SystemStatsHistory.capacity - 1)
        // Newest reading sits at the right edge; older ones trail off to the left.
        let startX = rect.maxX - CGFloat(series.count - 1) * step
        let path = NSBezierPath()
        for (index, value) in series.enumerated() {
            let point = CGPoint(
                x: startX + CGFloat(index) * step,
                y: rect.minY + 1 + (rect.height - 2) * CGFloat(min(1, value / peak)))
            if index == 0 {
                path.move(to: point)
            } else {
                path.line(to: point)
            }
        }
        path.lineWidth = max(1, 1.5 * self.metrics.scale)
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    // MARK: - Battery

    private func drawBattery(in rect: CGRect) {
        guard let battery = self.snapshot.battery else { return }
        let scale = self.metrics.scale
        let level = battery.level
        let statusColor = Self.statusColor(for: level, normal: .systemGreen)

        let number = self.valueText(
            "\(Int(battery.percent.rounded()))",
            unit: "%",
            color: Self.statusColor(for: level, normal: .labelColor),
            preferredSize: 15 * scale,
            fitting: rect.width)
        let status = NSAttributedString(
            string: SystemStatsFormatting.batteryStatus(battery, style: .compact),
            attributes: [
                .font: NSFont.systemFont(ofSize: 7 * scale, weight: .medium),
                .foregroundColor: self.secondaryTextColor,
            ])
        let numberSize = number.text.size()
        let statusSize = status.size()
        let bodySize = CGSize(width: 26 * scale, height: 11 * scale)
        let baseline = self.primaryBaseline(in: rect)

        // Battery glyph above the figure: an outlined body, a terminal nub, and a fill for the charge.
        let body = CGRect(
            x: rect.midX - bodySize.width / 2 - 1 * scale,
            y: baseline + number.font.capHeight + 3 * scale,
            width: bodySize.width,
            height: bodySize.height)
        let outline = NSBezierPath(roundedRect: body.insetBy(dx: 0.5, dy: 0.5), xRadius: 3 * scale, yRadius: 3 * scale)
        outline.lineWidth = 1
        NSColor.labelColor.withAlphaComponent(0.55).setStroke()
        outline.stroke()
        NSColor.labelColor.withAlphaComponent(0.55).setFill()
        NSBezierPath(
            roundedRect: CGRect(x: body.maxX + 1, y: body.midY - 2 * scale, width: 2 * scale, height: 4 * scale),
            xRadius: 1,
            yRadius: 1).fill()
        let inner = body.insetBy(dx: 2, dy: 2)
        var fill = inner
        fill.size.width = max(2, inner.width * CGFloat(battery.percent / 100))
        if self.increasesContrast {
            self.trackColor.setFill()
            NSBezierPath(roundedRect: inner, xRadius: 1.5 * scale, yRadius: 1.5 * scale).fill()
        }
        self.meterFillColor(statusColor).setFill()
        NSBezierPath(roundedRect: fill, xRadius: 1.5 * scale, yRadius: 1.5 * scale).fill()
        if battery.isCharging {
            self.drawSymbol("bolt.fill", pointSize: 8 * scale, color: .labelColor, centeredIn: body)
        }

        number.text.draw(at: CGPoint(x: rect.midX - numberSize.width / 2, y: baseline + number.font.descender))
        self.drawCaptionLine(status, centeredIn: rect, width: statusSize.width)
    }

    /// Draws a widget's caption line centred on the shared caption baseline, cut short if it is wider than `rect`.
    func drawCaptionLine(_ text: NSAttributedString, centeredIn rect: CGRect, width: CGFloat) {
        guard let font = text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return }
        let shown = min(rect.width, ceil(width))
        let height = ceil(text.size().height)
        let truncating = NSMutableAttributedString(attributedString: text)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        truncating.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        truncating.draw(
            with: CGRect(
                x: rect.midX - shown / 2,
                y: self.captionBaseline(in: rect) - height + font.ascender,
                width: shown,
                height: height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func drawSymbol(
        _ name: String,
        pointSize: CGFloat,
        color: NSColor,
        weight: NSFont.Weight = .bold,
        centeredIn rect: CGRect)
    {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        else { return }
        image.draw(in: CGRect(
            x: rect.midX - image.size.width / 2,
            y: rect.midY - image.size.height / 2,
            width: image.size.width,
            height: image.size.height))
    }

    // MARK: - Descriptions

    /// A drawn caption such as "UP NEXT" as spoken: "Up next". Turkish pairs İ with i and I with ı, so it needs the
    /// app's own locale.
    nonisolated static func spokenCaption(_ caption: String, locale: Locale) -> String {
        caption.prefix(1) + caption.dropFirst().lowercased(with: locale)
    }

    private func spokenDescription(of kind: DockWidgetKind, now: Date) -> String {
        let snapshot = self.snapshot
        func text(_ key: String) -> String {
            DockWidgetText.string(key)
        }
        func percent(_ value: Double?) -> String {
            value.map { "\(Int($0.rounded()))%" } ?? text("dock_widget_strip_measuring")
        }
        let unavailable = text("dock_widget_strip_unavailable")
        switch kind {
        case .cpu:
            return DockWidgetText.format("dock_widget_strip_cpu_line", percent(snapshot.cpuUsage))
        case .memory:
            guard let usage = snapshot.memoryUsage else {
                return DockWidgetText.format("dock_widget_strip_memory_line", unavailable)
            }
            let pressure = switch snapshot.memoryPressure {
            case .normal: text("dock_widget_strip_pressure_normal")
            case .warning: text("dock_widget_strip_pressure_elevated")
            case .critical: text("dock_widget_strip_pressure_critical")
            }
            return DockWidgetText.format("dock_widget_strip_memory_spoken", "\(Int(usage.rounded()))%", pressure)
        case .gpu:
            return DockWidgetText.format("dock_widget_strip_gpu_line", percent(snapshot.gpuUsage))
        case .temperature:
            let reading = snapshot.temperature.map {
                DockWidgetText.format(
                    "dock_widget_strip_hottest",
                    SystemStatsFormatting.temperature($0, unit: self.temperatureUnit))
            }
            return self.temperatureDescription(reading, now: now)
        case .network:
            return DockWidgetText.format(
                "dock_widget_strip_network_line",
                SystemStatsFormatting.networkDescription(snapshot) ?? text("dock_widget_strip_measuring"))
        case .battery:
            guard let battery = snapshot.battery else {
                return DockWidgetText.format("dock_widget_strip_battery_line", unavailable)
            }
            return DockWidgetText.format(
                "dock_widget_strip_battery_spoken",
                "\(Int(battery.percent.rounded()))%",
                SystemStatsFormatting.batteryStatus(battery))
        case .calendar:
            let lines = self.calendarLines(now: now)
            let caption = Self.spokenCaption(lines.caption, locale: DockAgentsText.currentLocale)
            let more = lines.others > 0
                ? ", " + DockWidgetText.format("dock_widget_strip_more_today", lines.others)
                : ""
            let date = self.formatters.date.string(from: now)
            return DockWidgetText.format(
                "dock_widget_strip_calendar_spoken",
                date,
                caption,
                lines.title,
                lines.detail) + more
        case .clock:
            return DockWidgetText.format(
                "dock_widget_strip_time_spoken",
                self.formatters.time.string(from: now),
                self.formatters.date.string(from: now))
        case .disk:
            guard let usage = snapshot.diskUsage, let total = snapshot.diskTotalBytes,
                  let available = snapshot.diskAvailableBytes
            else { return DockWidgetText.format("dock_widget_strip_disk_line", unavailable) }
            return DockWidgetText.format(
                "dock_widget_strip_disk_spoken",
                "\(Int(usage.rounded()))%",
                SystemStatsFormatting.diskSize(available),
                SystemStatsFormatting.diskSize(total))
        case .volume:
            guard let volume = snapshot.outputVolume else {
                return DockWidgetText.format("dock_widget_strip_volume_line", unavailable)
            }
            return snapshot.isOutputMuted
                ? text("dock_widget_strip_volume_muted")
                : DockWidgetText.format("dock_widget_strip_volume_line", "\(Int((volume * 100).rounded()))%")
        case .worldClock:
            return self.worldClockDescription(now: now)
        }
    }

    /// The tooltip line for a widget; nil for a clock, whose face already says everything.
    private func shortDescription(of kind: DockWidgetKind, now: Date) -> String? {
        let snapshot = self.snapshot
        let unavailable = DockWidgetText.string("dock_widget_strip_unavailable")
        switch kind {
        case .cpu, .gpu, .volume, .battery, .network, .worldClock:
            return self.spokenDescription(of: kind, now: now)
        case .memory:
            return DockWidgetText.format(
                "dock_widget_strip_memory_line",
                snapshot.memoryUsage.map { "\(Int($0.rounded()))%" } ?? unavailable)
        case .temperature:
            let reading = snapshot.temperature.map {
                SystemStatsFormatting.temperature($0, unit: self.temperatureUnit)
            }
            return self.temperatureDescription(reading, now: now)
        case .disk:
            return snapshot.diskAvailableBytes.map {
                DockWidgetText.format("dock_widget_strip_disk_free", SystemStatsFormatting.diskSize($0))
            } ?? DockWidgetText.format("dock_widget_strip_disk_line", unavailable)
        case .calendar:
            let lines = self.calendarLines(now: now)
            return "\(lines.title), \(lines.detail)"
        case .clock:
            return nil
        }
    }

    /// The recorder's calendar: it follows a time zone change even when no clock widget is rebuilding formatters.
    private static var temperatureCalendar: Calendar {
        .autoupdatingCurrent
    }

    /// "Temperature: 64°C, peak today 98°C at 2:05 PM", without the peak while there is none to report.
    private func temperatureDescription(_ reading: String?, now: Date) -> String {
        let formatting = TemperatureFormatting(unit: self.temperatureUnit, calendar: Self.temperatureCalendar)
        let peak = formatting.hoverPeak(self.temperatureOverview, now: now)
        let line = DockWidgetText.format(
            "dock_widget_strip_temperature_line",
            reading ?? DockWidgetText.string("dock_widget_strip_unavailable"))
        return ([line] + [peak].compactMap(\.self)).joined(separator: ", ")
    }

    // MARK: - Time

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A tooltip area belongs to the window it was added in.
        self.removeAllToolTips()
        self.toolTipBounds = nil
        self.updateToolTipArea()
        self.updateMinuteTimer()
    }

    private var showsTime: Bool {
        self.kinds.contains { [.calendar, .clock, .worldClock].contains($0) }
    }

    /// Runs while a clock or the calendar is on the strip and the view is in a window.
    private func updateMinuteTimer() {
        let needsTimer = self.showsTime && self.window != nil
        guard needsTimer != (self.minuteTimer != nil) else { return }
        self.minuteTimer?.invalidate()
        self.minuteTimer = nil
        guard needsTimer else { return }
        self.scheduleMinuteTimer()
    }

    /// Watched whatever the strip shows: the temperature's unit follows the locale too.
    private func observeSystemSettings(notifications: NotificationCenter, workspaceNotifications: NotificationCenter) {
        func observe(
            _ center: NotificationCenter,
            _ name: Notification.Name,
            _ handle: @escaping @MainActor () -> Void)
        {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handle() }
            }
            self.observers.append((center, token))
        }
        for name in [
            .NSSystemTimeZoneDidChange, .NSSystemClockDidChange, NSLocale.currentLocaleDidChangeNotification,
        ] as [Notification.Name] {
            observe(notifications, name) { [weak self] in self?.timeSettingsDidChange(name) }
        }
        // Timers do not count time asleep, so after a sleep the minute timer fires anywhere in the minute.
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observe(workspaceNotifications, name) { [weak self] in self?.realignClock() }
        }
    }

    private func realignClock() {
        guard self.minuteTimer != nil else { return }
        self.scheduleMinuteTimer()
        self.refreshDescription()
    }

    private func scheduleMinuteTimer() {
        self.minuteTimer?.invalidate()
        let now = Date()
        let nextMinute = (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60
        let timer = Timer(
            fire: Date(timeIntervalSinceReferenceDate: nextMinute + 0.05),
            interval: 60,
            repeats: true)
        { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDescription()
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.minuteTimer = timer
    }

    private func timeSettingsDidChange(_ name: Notification.Name) {
        if name == .NSSystemTimeZoneDidChange {
            NSTimeZone.resetSystemTimeZone()
        }
        self.formatters = DockWidgetFormatters()
        self.temperatureUnit = self.temperatureUnitSource()
        // A clock set forwards or back moves the next minute boundary.
        if self.minuteTimer != nil {
            self.scheduleMinuteTimer()
        }
        self.refreshDescription()
    }
}

extension DockWidgetsContentView: NSViewToolTipOwner {
    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?) -> String
    {
        self.toolTip ?? ""
    }
}

/// Watches the °C/°F choice in System Settings → Language & Region. Setting it does not always post a locale change,
/// but the defaults system reports the changed key, also when another process wrote it.
private final class TemperatureUnitObserver: NSObject {
    private let defaults: UserDefaults
    private let onChange: @Sendable () -> Void

    init(defaults: UserDefaults, onChange: @escaping @Sendable () -> Void) {
        self.defaults = defaults
        self.onChange = onChange
        super.init()
        defaults.addObserver(self, forKeyPath: SystemTemperatureUnit.defaultsKey, options: [], context: nil)
    }

    deinit {
        self.defaults.removeObserver(self, forKeyPath: SystemTemperatureUnit.defaultsKey)
    }

    // swiftlint:disable:next block_based_kvo
    override func observeValue(
        forKeyPath _: String?,
        of _: Any?,
        change _: [NSKeyValueChangeKey: Any]?,
        context _: UnsafeMutableRawPointer?)
    {
        self.onChange()
    }
}
