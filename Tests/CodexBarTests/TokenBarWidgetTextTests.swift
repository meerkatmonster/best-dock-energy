import Foundation
import Testing
@testable import CodexBar
@testable import TokenBarDock

/// The widget strip's and widget menu's words come from the app's tables through `DockWidgetText`. These tests read
/// the tables directly and never install a lookup, so other suites keep seeing English.
struct TokenBarWidgetTextTests {
    @Test
    func `the app's English table matches the widget text catalog`() {
        for (key, english) in DockWidgetText.catalog {
            #expect(L(key, language: "en") == english, "\(key)")
        }
    }

    @Test
    func `every language has every widget string with the same placeholders`() {
        func placeholders(_ text: String) -> [String] {
            let pattern = /%(?:\d\$)?[@d]/
            return text.matches(of: pattern).map { String($0.output) }.sorted()
        }
        for language in TokenBarAgentsTextTests.locales {
            for (key, english) in DockWidgetText.catalog {
                let text = L(key, language: language)
                #expect(!text.isEmpty && text != key, "\(language) \(key)")
                #expect(placeholders(text) == placeholders(english), "\(language) \(key): \(text)")
            }
        }
    }

    @Test
    func `the widget menu titles the capacity section as Settings does`() {
        for language in TokenBarAgentsTextTests.locales {
            #expect(
                L("dock_widget_menu_capacity", language: language) == L("dock_section_capacity", language: language),
                "\(language)")
        }
    }

    @Test
    func `the capacity advice is translated in every language`() {
        let advice = DockWidgetText.catalog.filter { $0.key.hasPrefix("dock_capacity_advice_") }
        #expect(advice.count == 40)
        for language in TokenBarAgentsTextTests.locales where language != "en" {
            // Swedish says "under 1%" too.
            for (key, english) in advice where key != "dock_capacity_advice_under_one_percent" {
                #expect(L(key, language: language) != english, "\(language) \(key)")
            }
        }
    }

    @Test
    func `the heat, battery and charger rows are shown whole in every language`() {
        for language in TokenBarAgentsTextTests.locales {
            func row(_ label: String, _ value: String) -> SystemStatsMenuRow {
                SystemStatsMenuRow(label: L(label, language: language), value: value)
            }
            let capacity = String(format: L("dock_widget_menu_battery_capacity", language: language), "100%")
            let rows = [
                row("dock_widget_menu_heat", L("dock_widget_menu_heat_high", language: language)),
                row("dock_widget_menu_heat", L("dock_widget_menu_heat_critical", language: language)),
                row("dock_widget_menu_battery_health", capacity),
                row("dock_widget_menu_battery_cycles", "1000"),
                row(
                    "dock_widget_menu_charger",
                    String(format: L("dock_widget_menu_charger_watts", language: language), 140)),
            ]
            for row in rows {
                let layout = SystemStatsRowLayout(rows: [row])
                #expect(layout.label(for: row) == row.label, "\(language) \(row.label)")
                #expect(layout.value(for: row) == row.value, "\(language) \(row.value)")
            }
        }
    }
}
