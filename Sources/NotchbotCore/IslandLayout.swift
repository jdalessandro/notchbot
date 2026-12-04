import Foundation

/// How tall the island's parts draw, in points, so the app can fit a page to the screen: the widget can't report its
/// size back. Estimates err on the tall side; `--snapshot` measures the real views and fails when one runs over.
public enum IslandLayout {
    /// The most of the screen's height the expanded island may take.
    public static let screenFraction = 0.5
    /// Screen points the system draws one point of a Live Activity's view as (measured on macOS 27.3: about 0.8).
    public static let systemScale = 0.8
    /// The height budget, in view points, on a screen `screenHeight` points tall.
    public static func maxHeight(screenHeight: Double) -> Double { screenHeight * screenFraction / systemScale }
    /// Used when the screen is unknown: a 14" MacBook's.
    public static let defaultMaxHeight = maxHeight(screenHeight: 982)
    /// Session cards and lines on one page, however tall the screen.
    public static let maxRows = 12
    public static let maxTreeLines = 10
    /// The space between stacked cards.
    public static let spacing = 10.0

    /// Everything around the cards: the header band beside the cutout, the footer and the island's insets.
    public static func chrome(scale k: Double) -> Double { 96 + 40 * k }
    /// A session card; taller when its last line carries a button.
    public static func card(scale k: Double, action: Bool) -> Double { action ? 29 + 60 * k : 30 + 50 * k }
    /// A spawned session's compact line.
    public static func childLine(scale k: Double) -> Double { 15 + 28 * k }
    /// The title above spawned sessions whose parent has no card on this page.
    public static func groupHeader(scale k: Double) -> Double { 6 + 15 * k }
    /// The "+N more sessions" line under a question with choices.
    public static func moreHint(scale k: Double) -> Double { 4 + 14 * k }
    public static func treeFrame(scale k: Double) -> Double { 24 + 24 * k }
    public static func treeLine(scale k: Double) -> Double { 6 + 16 * k }

    public static func prompt(_ p: NotchActivityState.Prompt, scale k: Double) -> Double {
        // Padding, the name and badge lines, and the buttons.
        var h = 40 + 44 * k + max(26 * k, 24)
        if p.isQuestion {
            h += 8 + lines(p.text.count, per: 34 / k, max: 3) * 19 * k
            if p.canChoose {
                for c in p.choices {
                    h += 6 + 10 + lines(c.label.count, per: 38 / k, max: 2) * 17 * k + (c.detail.isEmpty ? 0 : 15 * k)
                }
                h += 6 + 10 + 32 * k  // "Other…"
            } else if !p.options.isEmpty {
                h += 6 + 22 * k
            }
        } else {
            h += 8 + 16 + lines(p.text.count, per: 40 / k, max: 4) * 16 * k
        }
        if p.parent != nil { h += groupHeader(scale: k) }
        return h
    }

    private static func lines(_ characters: Int, per line: Double, max most: Int) -> Double {
        Double(min(most, max(1, Int((Double(characters) / line).rounded(.up)))))
    }
}
