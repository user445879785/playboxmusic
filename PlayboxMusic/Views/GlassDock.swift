import SwiftUI

// ==========================================================================
// The tab dock, after SOMA's (kite-bay-otter-topaz NativeChrome.swift): one
// capsule of Liquid Glass holding every tab, and a glass bubble under the
// selected tab that springs between them (0.45 s, damping 0.72, like SOMA).
// Built in SwiftUI so taps drive the pages directly, every tab gets an equal
// share of the width, and the bubble fills its tab exactly.
// Real Liquid Glass (.glassEffect) on iOS 26+, a material blur before.
// Transparency and size come from Settings › Appearance.
// ==========================================================================

struct ChromeTab: Equatable {
    let id: String
    let title: String
    let symbol: String
    var badge: Int = 0
}

struct GlassDock: View {
    static let baseHeight: CGFloat = 64

    let tabs: [ChromeTab]
    @Binding var selection: String
    let accent: Color
    /// The accent as saved ("#RRGGBB"): the glass is redrawn when it changes.
    var accentKey: String = ""
    /// 0 = solid, 0.5 = standard glass, 1 = clearest glass.
    let transparency: Double
    /// 0.8 … 1.25.
    let scale: Double
    /// Tab names under the icons.
    var showLabels = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var inset: CGFloat { 6 * scale }

    var body: some View {
        HStack(spacing: 2 * scale) {
            ForEach(tabs, id: \.id) { tab in
                Button { select(tab.id) } label: { cell(tab) }
                    .buttonStyle(DockPressStyle())
                    .accessibilityLabel(tab.title)
                    .accessibilityValue(tab.badge > 0 ? "\(tab.badge) active" : "")
                    .accessibilityAddTraits(selection == tab.id ? .isSelected : [])
            }
        }
        // One bubble that slides under the tabs. (A bubble per tab, morphed
        // from one to the next, made Liquid Glass rebuild it on every switch,
        // which is what felt slow.)
        .background {
            GeometryReader { proxy in
                let gap = 2 * scale
                let count = CGFloat(max(tabs.count, 1))
                let width = (proxy.size.width - gap * (count - 1)) / count
                let index = CGFloat(tabs.firstIndex { $0.id == selection } ?? 0)
                pill
                    .frame(width: width, height: proxy.size.height)
                    .offset(x: index * (width + gap))
            }
        }
        .padding(inset)
        .frame(height: Self.baseHeight * scale)
        .background { capsule }
        .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        // Only the dock animates. Wrapping the tab change itself in an
        // animation made the page you switch to animate in as well.
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.2, dampingFraction: 0.86),
                   value: selection)
        .sensoryFeedback(.selection, trigger: selection)
    }

    private func select(_ id: String) {
        guard id != selection else { return }
        selection = id
    }

    private func cell(_ tab: ChromeTab) -> some View {
        let selected = selection == tab.id
        return VStack(spacing: 3 * scale) {
            Image(systemName: tab.symbol)
                .font(.system(size: 19 * scale, weight: .semibold))
                .frame(height: 22 * scale)
                .overlay(alignment: .topTrailing) {
                    if tab.badge > 0 {
                        Text(tab.badge > 99 ? "99+" : "\(tab.badge)")
                            .font(.system(size: 10 * scale, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4 * scale)
                            .frame(minWidth: 16 * scale, minHeight: 16 * scale)
                            .background(.red, in: Capsule())
                            .offset(x: 10 * scale, y: -6 * scale)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
            if showLabels {
                Text(tab.title)
                    .font(.system(size: 10.5 * scale, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .foregroundStyle(selected ? accent : .primary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Capsule())
        .animation(.snappy, value: tab.badge)
    }

    /// Liquid Glass keeps the tint it was first drawn with on some iOS 26
    /// builds, so the glass layers are rebuilt when the look changes, and
    /// the colour itself is painted in ordinary layers above the glass,
    /// which always follow the setting at once.
    private var glassKey: String { "\(accentKey)|\(transparency)|\(reduceTransparency)" }

    /// The bubble under the selected tab: interactive glass with an accent wash.
    private var pill: some View {
        ZStack {
            glassPill.id(glassKey)
            Capsule().fill(accent.opacity(0.30))
            Capsule().strokeBorder(accent.opacity(0.45), lineWidth: 1)
        }
    }

    @ViewBuilder
    private var glassPill: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            Capsule()
                .fill(.clear)
                .glassEffect(.regular.interactive(), in: .capsule)
        } else {
            Capsule().fill(.thinMaterial)
        }
        #else
        Capsule().fill(.thinMaterial)
        #endif
    }

    /// The dock's glass. Below the middle it fills in towards solid; above
    /// 75 % the clear glass style takes over, as in SOMA.
    private var capsule: some View {
        // Every step of the slider changes the look: a dark wash from fully
        // solid (0) to none (75 %+), where the clearer glass takes over.
        let solid = reduceTransparency ? 1 : min(1, max(0, 0.75 - transparency) / 0.75)
        return ZStack {
            glassCapsule.id(glassKey)
            Capsule().fill(Color(uiColor: .systemBackground).opacity(solid * 0.92))
            // The whole dock takes a faint wash of the accent colour.
            Capsule().fill(accent.opacity(0.10 + 0.06 * (1 - solid)))
            Capsule().strokeBorder(accent.opacity(0.28), lineWidth: 1)
        }
        .animation(.easeInOut(duration: 0.2), value: transparency)
    }

    @ViewBuilder
    private var glassCapsule: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            Capsule()
                .fill(.clear)
                .glassEffect(transparency > 0.75 ? Glass.clear : Glass.regular, in: .capsule)
        } else {
            Capsule().fill(.ultraThinMaterial)
        }
        #else
        Capsule().fill(.ultraThinMaterial)
        #endif
    }
}

/// Tabs shrink slightly while pressed, like SOMA's.
private struct DockPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
