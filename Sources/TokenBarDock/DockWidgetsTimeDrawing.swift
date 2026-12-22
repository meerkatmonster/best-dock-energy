import AppKit

/// The strip's date and time widgets: the calendar, the clock and the world clock.
extension DockWidgetsContentView {
    // MARK: - Calendar

    /// Today's date on the left; the event in progress or coming up next on the right.
    func drawCalendar(in rect: CGRect) {
        guard self.edge.isHorizontal else {
            self.drawCalendarColumn(in: rect)
            return
        }
        let scale = self.metrics.scale
        let now = self.now()

        // Date block: weekday over the day of the month.
        let dateWidth = 30 * scale
        let weekday = NSAttributedString(
            string: self.formatters.weekday.string(from: now).uppercased(),
            attributes: [
                .font: NSFont.systemFont(ofSize: 7 * scale, weight: .bold),
                .foregroundColor: NSColor.systemRed,
                .kern: 0.4 * scale,
            ])
        let day = self.valueText(
            "\(self.formatters.calendar.component(.day, from: now))",
            unit: "",
            color: .labelColor,
            preferredSize: 21 * scale,
            fitting: dateWidth)
        let weekdaySize = weekday.size()
        let daySize = day.text.size()
        let gap = 3 * scale
        // The day sits on the strip's shared baseline, its weekday above it like the Calendar icon's.
        let dayBaseline = self.primaryBaseline(in: rect)
        let dateCenter = rect.minX + dateWidth / 2
        let weekdayFont = NSFont.systemFont(ofSize: 7 * scale, weight: .bold)
        weekday.draw(at: CGPoint(
            x: dateCenter - weekdaySize.width / 2,
            y: dayBaseline + day.font.capHeight + gap + weekdayFont.descender))
        day.text.draw(at: CGPoint(x: dateCenter - daySize.width / 2, y: dayBaseline + day.font.descender))

        // Divider between the date and the event.
        let dividerX = rect.minX + dateWidth + 5 * scale
        self.dividerColor.setFill()
        CGRect(x: dividerX, y: rect.midY - rect.height * 0.36, width: self.hairline, height: rect.height * 0.72).fill()

        let textRect = CGRect(
            x: dividerX + 6 * scale,
            y: rect.minY,
            width: rect.maxX - dividerX - 6 * scale,
            height: rect.height)
        let lines = self.calendarLines(now: now)
        self.drawCalendarLines(lines, in: textRect)
    }

    /// A side Dock's calendar: the date block, and under it when today's next event starts (or, for one in progress,
    /// when it ends). The title is in the hover text; the column is too narrow for it.
    private func drawCalendarColumn(in rect: CGRect) {
        let scale = self.metrics.scale
        let now = self.now()
        let weekday = NSAttributedString(
            string: self.formatters.weekday.string(from: now).uppercased(),
            attributes: [
                .font: NSFont.systemFont(ofSize: 7 * scale, weight: .bold),
                .foregroundColor: NSColor.systemRed,
                .kern: 0.4 * scale,
            ])
        let day = self.valueText(
            "\(self.formatters.calendar.component(.day, from: now))",
            unit: "",
            color: .labelColor,
            preferredSize: 21 * scale,
            fitting: rect.width)
        let time = self.calendarColumnTime(now: now).map { text in
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            var size = 8 * scale
            var line: NSAttributedString
            // Shrink a long "Until" line a little before it is cut short.
            repeat {
                line = NSAttributedString(string: text, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
                    .foregroundColor: self.secondaryTextColor,
                    .paragraphStyle: paragraph,
                ])
                size -= 0.5
            } while line.size().width > rect.width && size >= 6.5 * scale
            return line
        }
        let weekdaySize = weekday.size()
        let daySize = day.text.size()
        let gap = 3 * scale
        let timeHeight = time.map { ceil($0.size().height) } ?? 0
        let blockHeight = weekdaySize.height * 0.8 + gap + day.font.capHeight
            + (time == nil ? 0 : gap + timeHeight * 0.8)
        let top = rect.midY + blockHeight / 2
        weekday.draw(at: CGPoint(x: rect.midX - weekdaySize.width / 2, y: top - weekdaySize.height * 0.9))
        let dayBaseline = top - weekdaySize.height * 0.8 - gap - day.font.capHeight
        day.text.draw(at: CGPoint(x: rect.midX - daySize.width / 2, y: dayBaseline + day.font.descender))
        if let time {
            time.draw(
                with: CGRect(
                    x: rect.minX,
                    y: dayBaseline - gap - timeHeight * 0.9,
                    width: rect.width,
                    height: timeHeight),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// The side Dock calendar's third line: today's next start time, "Until 8:00 PM" for an event in progress, or
    /// "All day". Nil without access, without an event, and for an event tomorrow, whose time alone would read as
    /// today's.
    private func calendarColumnTime(now: Date) -> String? {
        guard self.calendar.access == .granted, let event = self.calendar.nextEvent(now: now) else { return nil }
        if event.isAllDay || event.start <= now {
            return DockCalendarFormatting.timeRange(for: event, now: now, timeZone: self.formatters.calendar.timeZone)
        }
        guard self.formatters.calendar.isDate(event.start, inSameDayAs: now) else { return nil }
        return self.formatters.time.string(from: event.start)
    }

    struct CalendarLines {
        var caption: String
        var title: String
        var detail: String
        /// Other events still ahead today, appended to `detail` (" · +2 more") only when the whole line still fits.
        var others = 0

        var detailSuffix: String {
            self.others > 0 ? " · " + DockWidgetText.format("dock_widget_strip_more", self.others) : ""
        }
    }

    func calendarLines(now: Date) -> CalendarLines {
        func text(_ key: String) -> String {
            DockWidgetText.string(key)
        }
        let caption = text("dock_widget_strip_calendar")
        switch self.calendar.access {
        case .notDetermined:
            return CalendarLines(
                caption: caption,
                title: text("dock_widget_strip_allow_access"),
                detail: text("dock_widget_strip_click_to_allow"))
        case .denied:
            return CalendarLines(
                caption: caption,
                title: text("dock_widget_strip_no_access"),
                detail: text("dock_widget_strip_click_for_options"))
        case .unavailable:
            return CalendarLines(
                caption: caption,
                title: text("dock_widget_strip_not_available"),
                detail: text("dock_widget_strip_click_for_details"))
        case .granted:
            guard let event = self.calendar.nextEvent(now: now) else {
                // The widget looks through tomorrow; "TODAY" over "no more events" contradicted itself.
                return CalendarLines(
                    caption: caption,
                    title: text("dock_widget_strip_no_events"),
                    detail: text("dock_widget_strip_today_or_tomorrow"))
            }
            // The count of other events still ahead today, shown when there is room to say so. "more" keeps it
            // from reading as the world clock's "+1", which means the next day.
            let others = self.calendar.otherEventsTodayCount(
                besides: event,
                now: now,
                calendar: self.formatters.calendar)
            return CalendarLines(
                caption: DockCalendarFormatting.caption(for: event, now: now, calendar: self.formatters.calendar),
                title: event.title,
                detail: DockCalendarFormatting.timeRange(
                    for: event,
                    now: now,
                    timeZone: self.formatters.calendar.timeZone),
                others: others)
        }
    }

    /// The event's title on the strip's shared baseline, its time on the caption line under it, and the caption
    /// ("UP NEXT") above.
    private func drawCalendarLines(_ lines: CalendarLines, in rect: CGRect) {
        let scale = self.metrics.scale
        let truncating = NSMutableParagraphStyle()
        truncating.lineBreakMode = .byTruncatingTail
        let captionFont = NSFont.systemFont(ofSize: 6.5 * scale, weight: .semibold)
        let titleFont = NSFont.systemFont(ofSize: 10.5 * scale, weight: .semibold)
        let detailFont = NSFont.monospacedDigitSystemFont(ofSize: 8 * scale, weight: .medium)
        let caption = NSAttributedString(string: lines.caption, attributes: [
            .font: captionFont,
            .foregroundColor: self.secondaryTextColor,
            .kern: 0.4 * scale,
            .paragraphStyle: truncating,
        ])
        let title = NSAttributedString(string: lines.title, attributes: [
            .font: titleFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: truncating,
        ])
        let detailAttributes: [NSAttributedString.Key: Any] = [
            .font: detailFont,
            .foregroundColor: self.secondaryTextColor,
            .paragraphStyle: truncating,
        ]
        let fullDetail = NSAttributedString(string: lines.detail + lines.detailSuffix, attributes: detailAttributes)
        let detail = fullDetail.size().width <= rect.width
            ? fullDetail
            : NSAttributedString(string: lines.detail, attributes: detailAttributes)
        let titleBaseline = self.primaryBaseline(in: rect)
        let rows: [(NSAttributedString, NSFont, CGFloat)] = [
            (caption, captionFont, titleBaseline + titleFont.capHeight + 3.5 * scale),
            (title, titleFont, titleBaseline),
            (detail, detailFont, self.captionBaseline(in: rect)),
        ]
        for (row, font, baseline) in rows {
            let height = ceil(row.size().height)
            // Drawing into a rect, not at a point, is what lets a long title truncate with an ellipsis.
            row.draw(
                with: CGRect(x: rect.minX, y: baseline - height + font.ascender, width: rect.width, height: height),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    // MARK: - Clock

    /// Splits a localized short time such as "6:03 PM" into its digits and its day-period suffix.
    static func timeParts(_ text: String) -> (time: String, suffix: String) {
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{202F}\u{00A0}"))
        let pieces = text.components(separatedBy: separators).filter { !$0.isEmpty }
        guard pieces.count > 1 else { return (text, "") }
        // The piece with digits is the time; whatever else there is ("PM", "a.m.") is the suffix.
        guard let timeIndex = pieces.firstIndex(where: { $0.contains(where: \.isNumber) }) else { return (text, "") }
        let suffix = pieces.enumerated().filter { $0.offset != timeIndex }.map(\.element).joined(separator: " ")
        return (pieces[timeIndex], suffix)
    }

    /// The clock's date line repeats the calendar widget's date, so it shows only without one.
    var clockShowsDate: Bool {
        !self.kinds.contains(.calendar)
    }

    /// The time over the date. Beside the calendar widget the date would only repeat it, so the time stands alone.
    func drawClock(in rect: CGRect) {
        let scale = self.metrics.scale
        let now = self.now()
        let parts = Self.timeParts(self.formatters.time.string(from: now))
        let suffix = NSAttributedString(string: parts.suffix, attributes: [
            .font: NSFont.systemFont(ofSize: 7 * scale, weight: .semibold),
            .foregroundColor: self.secondaryTextColor,
        ])
        let suffixWidth = parts.suffix.isEmpty ? 0 : suffix.size().width + 2 * scale
        let time = self.valueText(
            parts.time,
            unit: "",
            color: .labelColor,
            preferredSize: 20 * scale,
            fitting: rect.width - suffixWidth)
        let showsDate = self.clockShowsDate
        // Even alone it keeps the shared baseline, level with the world clock and the event title beside it.
        let baseline = self.primaryBaseline(in: rect)
        let timeSize = time.text.size()
        let startX = rect.midX - (timeSize.width + suffixWidth) / 2
        time.text.draw(at: CGPoint(x: startX, y: baseline + time.font.descender))
        if !parts.suffix.isEmpty {
            suffix.draw(at: CGPoint(x: startX + timeSize.width + 2 * scale, y: baseline - 1 * scale))
        }
        guard showsDate else { return }
        let date = NSAttributedString(string: self.formatters.date.string(from: now), attributes: [
            .font: NSFont.systemFont(ofSize: 8 * scale, weight: .medium),
            .foregroundColor: self.secondaryTextColor,
        ])
        self.drawCaptionLine(date, centeredIn: rect, width: date.size().width)
    }

    // MARK: - World clock

    /// The time in the chosen zone, with its place name and a day marker when the date differs.
    func drawWorldClock(in rect: CGRect) {
        let scale = self.metrics.scale
        let now = self.now()
        let zone = self.worldClockTimeZone
        let formatter = self.formatters.worldTime
        formatter.timeZone = zone
        let parts = Self.timeParts(formatter.string(from: now))
        let suffix = NSAttributedString(string: parts.suffix, attributes: [
            .font: NSFont.systemFont(ofSize: 7 * scale, weight: .semibold),
            .foregroundColor: self.secondaryTextColor,
        ])
        let suffixWidth = parts.suffix.isEmpty ? 0 : suffix.size().width + 2 * scale
        let time = self.valueText(
            parts.time,
            unit: "",
            color: .labelColor,
            preferredSize: 20 * scale,
            fitting: rect.width - suffixWidth)

        // Place name, then the day marker in a stronger colour so "+1" is not mistaken for part of the name.
        let label = NSMutableAttributedString(
            string: DockWorldClock.placeLabel(for: zone.identifier),
            attributes: [
                .font: NSFont.systemFont(ofSize: 8 * scale, weight: .medium),
                .foregroundColor: self.secondaryTextColor,
            ])
        let offset = DockWorldClock.dayOffset(of: zone, relativeTo: self.formatters.calendar.timeZone, at: now)
        let marker = DockWorldClock.dayMarker(forOffset: offset).map { marker in
            NSAttributedString(string: marker, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 8 * scale, weight: .bold),
                .foregroundColor: NSColor.labelColor,
            ])
        }
        let markerGap = 3 * scale
        let markerWidth = marker.map { ceil($0.size().width) + markerGap } ?? 0
        let labelSize = label.size()
        // A long place name truncates; the marker always stays whole.
        let labelWidth = min(ceil(labelSize.width), max(0, rect.width - markerWidth))

        let timeSize = time.text.size()
        let baseline = self.primaryBaseline(in: rect)
        let startX = rect.midX - (timeSize.width + suffixWidth) / 2
        time.text.draw(at: CGPoint(x: startX, y: baseline + time.font.descender))
        if !parts.suffix.isEmpty {
            suffix.draw(at: CGPoint(x: startX + timeSize.width + 2 * scale, y: baseline - 1 * scale))
        }

        let labelFont = NSFont.systemFont(ofSize: 8 * scale, weight: .medium)
        let lineY = self.captionBaseline(in: rect) - ceil(labelSize.height) + labelFont.ascender
        let lineStartX = rect.midX - (labelWidth + markerWidth) / 2
        let truncating = NSMutableParagraphStyle()
        truncating.lineBreakMode = .byTruncatingTail
        label.addAttribute(.paragraphStyle, value: truncating, range: NSRange(location: 0, length: label.length))
        label.draw(
            with: CGRect(x: lineStartX, y: lineY, width: labelWidth, height: ceil(labelSize.height)),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        marker?.draw(at: CGPoint(x: lineStartX + labelWidth + markerGap, y: lineY))
    }

    /// "Tokyo: 9:05 AM, tomorrow", for the tooltip and VoiceOver.
    func worldClockDescription(now: Date) -> String {
        let zone = self.worldClockTimeZone
        let formatter = self.formatters.worldTime
        formatter.timeZone = zone
        var text = "\(DockWorldClock.placeLabel(for: zone.identifier)): \(formatter.string(from: now))"
        let offset = DockWorldClock.dayOffset(of: zone, relativeTo: self.formatters.calendar.timeZone, at: now)
        if let day = DockWorldClock.dayDescription(forOffset: offset) {
            text += ", \(day)"
        }
        return text
    }
}

/// The widget strip's formatters, made for the zone and locale current when they were built.
@MainActor
struct DockWidgetFormatters {
    let calendar: Calendar
    let weekday: DateFormatter
    let time: DateFormatter
    let date: DateFormatter
    /// Short time in whatever zone it is given.
    let worldTime: DateFormatter

    init() {
        let zone = TimeZone.current
        let locale = Locale.current
        var calendar = Calendar.current
        calendar.timeZone = zone
        self.calendar = calendar
        func formatter(_ configure: (DateFormatter) -> Void) -> DateFormatter {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = zone
            configure(formatter)
            return formatter
        }
        self.weekday = formatter { $0.setLocalizedDateFormatFromTemplate("EEE") }
        self.time = formatter {
            $0.dateStyle = .none
            $0.timeStyle = .short
        }
        self.date = formatter { $0.setLocalizedDateFormatFromTemplate("EEEMMMd") }
        self.worldTime = formatter {
            $0.dateStyle = .none
            $0.timeStyle = .short
        }
    }
}
