import SwiftUI

// Between a page and the tab view: the page shrinks into its card, and grows out of the one picked. The tab
// view lies behind the page, which is what moves; its card's picture is hidden until the page has landed.

/// Where each card is on the screen, for the cards that are laid out.
@MainActor final class Cards { var frames: [UUID: CGRect] = [:] }

/// The page on its way: `at` is 0 for the whole screen and 1 for its card.
struct Shrink: ViewModifier, Animatable {
    var at: Double
    let card: CGRect, screen: CGSize, insets: EdgeInsets
    /// Fades instead of moving (Reduce Motion, or a tab without a card on the screen).
    let fades: Bool
    /// A start page has no picture for its card to take over with.
    let melts: Bool

    nonisolated var animatableData: Double { get { at } set { at = newValue } }

    func body(content: Content) -> some View {
        let p = fades || screen.width == 0 ? 0 : at
        let to = { (a: Double, b: Double) in a + (b - a) * p }
        // As the card's picture does: fills it, cut at the bottom (or, on a wide screen, the sides).
        let scale = to(1, screen.width == 0 ? 1 : max(card.width / screen.width, card.height / screen.height))
        let w = to(screen.width, card.width) / scale, h = to(screen.height, card.height) / scale, x = (screen.width - w) / 2
        content
            .clipShape(Window(rect: at == 0 ? nil : CGRect(x: x - insets.leading, y: -insets.top, width: w, height: h), radius: p == 0 ? 0 : to(44, 18 / scale)))
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: to(0, card.minX) - scale * x + (scale - 1) * insets.leading, y: to(0, card.minY) + (scale - 1) * insets.top)
            .opacity(fades ? 1 - at : melts ? 1 - max(0, at - 0.4) / 0.6 : 1)
    }
}

/// A rounded window onto the page, which reaches outside its own bounds (under the clock and the bar).
private struct Window: Shape {
    let rect: CGRect?, radius: Double
    func path(in r: CGRect) -> Path {
        guard let rect else { return Path(r.insetBy(dx: -500, dy: -500)) }
        return Path(roundedRect: rect, cornerRadius: max(0, radius), style: .continuous)
    }
}
