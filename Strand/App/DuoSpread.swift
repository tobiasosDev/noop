import SwiftUI
import StrandDesign

/// The iPhone Duo's open "book" layout, as measured by the iOS tab shell (`RootTabView`).
///
/// Closed, the Duo is an ordinary phone (the 466 x 678 pt outer panel) and nothing here applies. Open, the
/// app gets a 951 x 669 pt landscape window on the inner panel, folded down the middle. The system keeps a
/// column on the trailing edge for the clock and, in Apple's own apps, the tab bar, which stands upright in
/// that column. The shell follows it: the system tab bar and every other control go into that column, and
/// each tab root gets one page either side of the hinge, so nothing is ever drawn across the crease:
///
///     | leading page  ‖  trailing page | status column: clock, controls, tab bar |
///
/// A tab root reads this from the environment. Most roots never look at it: `ScreenScaffold` splits its
/// column at a `DuoPageBreak()` and leaves the trailing page to the shell when the screen has none.
/// `isActive` is false everywhere else (closed Duo, every other iPhone, iPad, macOS), so the phone layout
/// is untouched.
struct DuoSpread: Equatable {
    var isActive = false
    /// From the receiving view's leading edge to the hinge.
    var leadingPageWidth: CGFloat = 0
    /// From the hinge to the trailing safe-area edge.
    var trailingPageWidth: CGFloat = 0
    /// The system's column beyond the trailing safe-area edge, where the controls stand.
    var statusColumnWidth: CGFloat = 0

    static let inactive = DuoSpread()

    /// The narrowest page the phone layouts are built for. A wide window whose pages would come out
    /// narrower than this keeps the single phone column instead.
    static let minimumPageWidth: CGFloat = 340

    /// Resolves the spread for a window, or `.inactive` when the window is not an unfolded Duo.
    ///
    /// The test is the window's shape, not a device model: a phone-idiom window wider than it is tall can
    /// only be the Duo's inner panel, because NOOP pins every other iPhone to portrait. The hinge runs down
    /// the middle of the WINDOW, not of the safe area: the system status column sits on one side only.
    static func resolve(windowWidth: CGFloat, windowHeight: CGFloat, leadingInset: CGFloat,
                        trailingInset: CGFloat, isPhone: Bool) -> DuoSpread {
        guard isPhone, windowWidth > windowHeight else { return .inactive }
        let hinge = windowWidth / 2
        let leading = hinge - leadingInset
        let trailing = windowWidth - trailingInset - hinge
        guard leading >= minimumPageWidth, trailing >= minimumPageWidth else { return .inactive }
        return DuoSpread(isActive: true, leadingPageWidth: leading, trailingPageWidth: trailing,
                         statusColumnWidth: trailingInset)
    }
}

private struct DuoSpreadKey: EnvironmentKey {
    static let defaultValue = DuoSpread.inactive
}

extension EnvironmentValues {
    var duoSpread: DuoSpread {
        get { self[DuoSpreadKey.self] }
        set { self[DuoSpreadKey.self] = newValue }
    }
}

#if os(iOS)
@available(iOS 18.0, *)
extension ContainerValues {
    /// Marks the subview where an open Duo's trailing page begins (see `DuoPageBreak`).
    @Entry var duoPageBreak: Bool = false
}
#endif

/// Where an open Duo starts the trailing page in a `ScreenScaffold` column. Everything above it fills the
/// leading page, everything below it the trailing one, and each page scrolls by itself.
///
/// It renders NOTHING on the phone layout: an empty view adds no subview to the column, so the column's
/// spacing is exactly what it was without the marker.
struct DuoPageBreak: View {
    @Environment(\.duoSpread) private var duo

    var body: some View {
        #if os(iOS)
        if duo.isActive, #available(iOS 18.0, *) {
            Color.clear.frame(height: 0).containerValue(\.duoPageBreak, true)
        }
        #endif
    }
}

/// The trailing page of a screen that has nothing of its own to put there: the place a row on the leading
/// page opens into. It says what to do rather than looking broken, and steps aside for the opened screen.
struct DuoEmptyPage: View {
    var body: some View {
        VStack(spacing: 14) {
            NoopIconTile("book-open")
                .accessibilityHidden(true)
            Text("Open something on the left to see it here.")
                .font(StrandFont.light(15, relativeTo: .body))
                .foregroundStyle(StrandPalette.textTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 240)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Two pages side by side, each exactly its page's width. For a screen that lays out its own spread
/// (Today, the Coach chat) rather than going through `ScreenScaffold`.
struct DuoPages<Leading: View, Trailing: View>: View {
    let duo: DuoSpread
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            leading().frame(width: duo.leadingPageWidth)
            trailing().frame(width: duo.trailingPageWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
