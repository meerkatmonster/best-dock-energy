import Foundation

/// The usage panel's words, drawn and spoken, looked up in the app's tables like ``DockAgentsText``'s. Durations in
/// words reuse that catalog's, so every sentence counts minutes and hours the same way.
public enum DockUsageText {
    /// The English text by key. A test keeps the app's English table equal to this.
    public static let catalog: [String: String] = [
        "dock_usage_no_limit": "No limit",
        "dock_usage_no_session_limit": "%@ isn't reporting a session limit right now; weekly limits still apply.",
        "dock_usage_no_weekly_limit": "%@ isn't reporting a weekly limit right now; session limits still apply.",
        "dock_usage_no_claude_session_limit": """
        %@ isn't reporting a session (5-hour) limit right now; weekly limits still apply. \
        Verified Ultra plans have no 5-hour limit.
        """,
        "dock_usage_no_named_limit": "%1$@ isn't reporting a “%2$@” limit right now; its other limit still applies.",
        "dock_usage_empty": "No usage yet",
        // Drawn beside a figure, in place of a countdown.
        "dock_usage_now": "now",
        "dock_usage_reset_passed": "reset",
        // Hover text and VoiceOver.
        "dock_usage_resets_in": "resets in %@",
        "dock_usage_resets_now": "resets now",
        "dock_usage_reset_ago": "reset %@ ago",
        "dock_usage_window_session": "session",
        "dock_usage_window_five_hour": "5-hour",
        "dock_usage_window_weekly": "weekly",
        "dock_usage_left": "%1$@ %2$d%% left",
        "dock_usage_used": "%1$@ %2$d%% used",
        "dock_usage_with_reset": "%1$@ (%2$@)",
        "dock_usage_list": "%1$@, %2$@",
        "dock_usage_reading": "%1$@: %2$@",
        // A provider and one of its limits: "Claude weekly".
        "dock_usage_provider_limit": "%1$@ %2$@",
        "dock_usage_sentences": "%1$@. %2$@",
        "dock_usage_no_data": "no data",
        "dock_usage_updated": "Updated %@.",
        "dock_usage_outdated": "Out of date: updated %@.",
        "dock_usage_refresh_failed": "Couldn't refresh. Showing figures from %@.",
        "dock_usage_refresh_failed_unknown": "Couldn't refresh. Figures may be out of date.",
        "dock_usage_failed_no_figures": "Couldn't get usage. Click for details.",
        // A reading with neither window, for a provider with a session and a week, and for any other.
        "dock_usage_no_limits": "%@ isn't reporting session or weekly limits.",
        "dock_usage_no_limits_any": "%@ isn't reporting any limits.",
        "dock_usage_click_for_credits": "Click for credits.",
        "dock_usage_credits_left": "%@ credits left",
        // Drawn beside a balance.
        "dock_usage_credits": "credits",
        // Where the present pace leads. The first argument is a window's name, such as "weekly".
        "dock_usage_pace_runs_out": "At this pace the %1$@ limit runs out in %2$@, %3$@ before it resets.",
        "dock_usage_pace_lasts": "At this pace the %@ limit lasts until it resets.",
        "dock_usage_pace_both_last": "At this pace both limits last until they reset.",
        "dock_usage_pace_all_last": "At this pace all limits last until they reset.",
        "dock_usage_pace_daily": "To make it last, use about %d%% a day.",
        "dock_usage_today": "Today: %@ tokens.",
        "dock_usage_today_cost": "Today: %1$@ tokens, about %2$@ at API prices.",
        "dock_usage_today_partial": "Today: at least %@ tokens.",
        // What the provider's own status page last said.
        "dock_usage_status_minor": "Its status page reports a partial outage.",
        "dock_usage_status_major": "Its status page reports a major outage.",
        "dock_usage_status_critical": "Its status page reports a critical issue.",
        "dock_usage_click_hint": "Click for details, right-click for options",
    ]

    /// Count phrases in English, singular and general. The app's plural table holds each language's forms.
    public static let pluralCatalog: [String: (one: String, other: String)] = [
        "dock_usage_more_providers": ("%d more provider in the usage menu", "%d more providers in the usage menu"),
    ]

    static func plural(_ key: String, count: Int) -> String {
        DockAgentsText.plural(key, count: count, english: self.pluralCatalog)
    }

    static func string(_ key: String) -> String {
        DockAgentsText.localized(key) ?? self.catalog[key] ?? key
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: self.string(key), locale: DockAgentsText.currentLocale, arguments: arguments)
    }
}
