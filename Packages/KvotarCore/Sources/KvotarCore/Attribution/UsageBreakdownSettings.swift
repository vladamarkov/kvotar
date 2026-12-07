import Foundation

/// The usage breakdown's hidden off switch (docs/spec/usage-breakdown.md, "The off switch"): one
/// row in the settings table, with no menu item. It hides the product views and every no-split
/// line on both tabs; Claude's split is still saved whatever it says.
public enum UsageBreakdownSettings {
    /// The settings key.
    public static let productsEnabledKey = "usage_breakdown_products_enabled"

    /// Whether the product views are on for the stored value `raw`: an absent row (or a row with
    /// no value) is on, the literal `false` is off, and every other value is on.
    public static func isEnabled(_ raw: String?) -> Bool { raw != "false" }
}
