import CodexBarCore
import Foundation

/// A model's own weekly limit, where it is tighter than the regular week. The usage panel names it, judges its pace,
/// and the pace warnings watch it, all through this one choice.
struct TokenBarModelWeek: Equatable {
    /// The model's name, as written: "Fable".
    let model: String
    let window: RateWindow

    /// The model limit with the least left, when that is less than the week has left as drawn.
    static func tightest(in snapshot: UsageSnapshot, provider: UsageProvider) -> Self? {
        guard let week = snapshot.secondary?.measured else { return nil }
        var limits: [Self] = []
        if let scoped = snapshot.claudeScopedWeeklyWindow, let window = scoped.window.measured {
            limits.append(Self(
                model: AccountMenuLayoutPlanner.shortLabel(forWindowTitle: scoped.title), window: window))
        }
        // Provider-specific by design: only Claude's third window is a model's week; others put a month there.
        if provider == .claude, let model = ProviderDefaults.metadata[.claude]?.opusLabel,
           let window = snapshot.tertiary?.measured
        {
            limits.append(Self(model: model, window: window))
        }
        return limits
            .min { $0.window.remainingPercent < $1.window.remainingPercent }
            .flatMap { $0.window.remainingPercent.rounded() < week.remainingPercent.rounded() ? $0 : nil }
    }
}
