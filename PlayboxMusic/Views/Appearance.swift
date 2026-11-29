import SwiftUI
import UIKit

/// App-wide look: the accent colour and the glass dock's transparency and
/// size, saved between launches. Same controls as SOMA's Setup › Dock.
final class Appearance: ObservableObject {
    static let shared = Appearance()

    static let swatches: [(name: String, hex: String)] = [
        ("Playbox", "#1FD661"), ("SOMA Lime", "#D3FD50"), ("Sky", "#4FB3FF"), ("Violet", "#A78BFA"),
        ("Pink", "#FF5FA2"), ("Apple Music", "#FA2D48"), ("Amber", "#FFB020"), ("Mint", "#4BE3C1"),
        ("Coral", "#FF6B5A"), ("White", "#F2F2F7")
    ]

    static let accentKey = "appearance.accent"
    static let transparencyKey = "appearance.dockTransparency"
    static let scaleKey = "appearance.dockScale"
    static let defaultAccent = "#1FD661"

    // The settings are published from here, not read with @AppStorage:
    // under ipakill (LiveContainer) one screen's @AppStorage isn't told when
    // another screen changes a value, so the dock kept its old colour.
    @Published var accentHex: String {
        didSet { UserDefaults.standard.set(accentHex, forKey: Self.accentKey) }
    }
    @Published var dockTransparency: Double {
        didSet { UserDefaults.standard.set(dockTransparency, forKey: Self.transparencyKey) }
    }
    @Published var dockScale: Double {
        didSet { UserDefaults.standard.set(dockScale, forKey: Self.scaleKey) }
    }
    /// "dark" (the default), "light" or "system".
    @Published var theme: String {
        didSet { UserDefaults.standard.set(theme, forKey: "appearance.theme") }
    }
    /// The dock's tabs in order, and the ones switched off.
    @Published var dockOrder: [String] {
        didSet { UserDefaults.standard.set(dockOrder, forKey: "appearance.dockOrder") }
    }
    @Published var hiddenTabs: [String] {
        didSet { UserDefaults.standard.set(hiddenTabs, forKey: "appearance.hiddenTabs") }
    }
    @Published var dockLabels: Bool {
        didSet { UserDefaults.standard.set(dockLabels, forKey: "appearance.dockLabels") }
    }

    static let allTabs = ["home", "search", "downloads", "library", "settings"]

    static func tabTitle(_ id: String) -> String {
        switch id {
        case "home": "Home"
        case "search": "Search"
        case "downloads": "Downloads"
        case "library": "Library"
        default: "Settings"
        }
    }

    static func tabSymbol(_ id: String) -> String {
        switch id {
        case "home": "house"
        case "search": "magnifyingglass"
        case "downloads": "arrow.down.circle"
        case "library": "music.note.list"
        default: "gearshape"
        }
    }

    /// Tabs to show, in order. Settings can't be hidden (it's where they come back).
    var visibleTabs: [String] {
        let ordered = dockOrder.filter(Self.allTabs.contains) + Self.allTabs.filter { !dockOrder.contains($0) }
        return ordered.filter { $0 == "settings" || !hiddenTabs.contains($0) }
    }

    var colorScheme: ColorScheme? {
        switch theme {
        case "light": .light
        case "system": nil
        default: .dark
        }
    }

    private init() {
        let defaults = UserDefaults.standard
        accentHex = defaults.string(forKey: Self.accentKey) ?? Self.defaultAccent
        dockTransparency = defaults.object(forKey: Self.transparencyKey) as? Double ?? 0.5
        dockScale = defaults.object(forKey: Self.scaleKey) as? Double ?? 1.0
        theme = defaults.string(forKey: "appearance.theme") ?? "dark"
        dockOrder = defaults.stringArray(forKey: "appearance.dockOrder") ?? Self.allTabs
        hiddenTabs = defaults.stringArray(forKey: "appearance.hiddenTabs") ?? []
        dockLabels = defaults.object(forKey: "appearance.dockLabels") as? Bool ?? true
    }

    private var parsed: (hex: String, color: UIColor)?

    /// Parsed once per colour, not on every use (rows ask for it constantly).
    var accentUIColor: UIColor {
        let hex = accentHex
        if let parsed, parsed.hex == hex { return parsed.color }
        let color = UIColor(somaHex: hex)
        parsed = (hex, color)
        return color
    }
}

extension UIColor {
    /// "#RRGGBB" to a colour; Playbox green if it can't be read.
    convenience init(somaHex hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        guard s.count == 6, Scanner(string: s).scanHexInt64(&v) else {
            self.init(red: 0.12, green: 0.84, blue: 0.38, alpha: 1)
            return
        }
        self.init(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                  blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        let c = { (x: CGFloat) in Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }
}

/// Settings › Appearance: accent swatches plus a custom picker, and the
/// dock's transparency and size. Kept in `Appearance.shared`, which the dock
/// and every screen watch, so changes apply immediately.
struct AppearanceSection: View {
    @ObservedObject private var appearance = Appearance.shared

    private var accent: Binding<Color> {
        Binding(get: { Color(uiColor: UIColor(somaHex: appearance.accentHex)) },
                set: { appearance.accentHex = UIColor($0).hexString })
    }

    var body: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Appearance.swatches, id: \.hex) { swatch in
                        let selected = appearance.accentHex.caseInsensitiveCompare(swatch.hex) == .orderedSame
                        let colour = Color(uiColor: UIColor(somaHex: swatch.hex))
                        Button {
                            appearance.accentHex = swatch.hex
                        } label: {
                            Circle()
                                .fill(colour)
                                .frame(width: 34, height: 34)
                                .overlay(Circle().stroke(.white, lineWidth: selected ? 3 : 0).padding(-4))
                                .shadow(color: colour.opacity(0.45), radius: 8, y: 3)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(swatch.name)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 6)
            }
            .sensoryFeedback(.selection, trigger: appearance.accentHex)
            ColorPicker("Custom colour", selection: accent, supportsOpacity: false)

            Picker("Theme", selection: $appearance.theme) {
                Text("Dark").tag("dark")
                Text("Light").tag("light")
                Text("System").tag("system")
            }
            .pickerStyle(.segmented)
            NavigationLink {
                DockTabsEditor()
            } label: {
                LabeledContent("Dock Tabs", value: "\(appearance.visibleTabs.count) shown")
            }
            Toggle("Tab names under icons", isOn: $appearance.dockLabels)
            NavigationLink {
                AppIconPicker()
            } label: {
                Label("App Icon", systemImage: "app.badge")
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Dock transparency")
                    Spacer()
                    Text(abs(appearance.dockTransparency - 0.5) < 0.01 ? "Standard" : "\(Int((appearance.dockTransparency * 100).rounded()))%")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                HStack {
                    Text("Solid").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $appearance.dockTransparency, in: 0...1, step: 0.05)
                    Text("Clear").font(.caption).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Dock size")
                    Spacer()
                    Text("\(Int((appearance.dockScale * 100).rounded()))%").foregroundStyle(.secondary).monospacedDigit()
                }
                HStack {
                    Text("S").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $appearance.dockScale, in: 0.8...1.25, step: 0.05)
                    Text("L").font(.caption).foregroundStyle(.secondary)
                }
            }
            Button("Reset Appearance") {
                appearance.accentHex = Appearance.defaultAccent
                appearance.dockTransparency = 0.5
                appearance.dockScale = 1
                appearance.theme = "dark"
                appearance.dockOrder = Appearance.allTabs
                appearance.hiddenTabs = []
                appearance.dockLabels = true
            }
        } header: {
            Text("Appearance")
        } footer: {
            Text("The dock is real Liquid Glass on iOS 26 and later.")
        }
    }
}

/// Settings › Appearance › Dock Tabs: drag to reorder, switch tabs off.
struct DockTabsEditor: View {
    @ObservedObject private var appearance = Appearance.shared

    private var order: [String] {
        appearance.dockOrder.filter(Appearance.allTabs.contains)
            + Appearance.allTabs.filter { !appearance.dockOrder.contains($0) }
    }

    var body: some View {
        List {
            Section {
                ForEach(order, id: \.self) { id in
                    HStack {
                        Label(Appearance.tabTitle(id), systemImage: Appearance.tabSymbol(id))
                        Spacer()
                        if id == "settings" {
                            Text("Always shown").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Toggle("Show \(Appearance.tabTitle(id))", isOn: Binding(
                                get: { !appearance.hiddenTabs.contains(id) },
                                set: { show in
                                    if show { appearance.hiddenTabs.removeAll { $0 == id } }
                                    else if appearance.visibleTabs.count > 2 { appearance.hiddenTabs.append(id) }
                                }))
                            .labelsHidden()
                        }
                    }
                }
                .onMove { source, destination in
                    var next = order
                    next.move(fromOffsets: source, toOffset: destination)
                    appearance.dockOrder = next
                }
            } footer: {
                Text("Drag to change the order. At least two tabs stay on.")
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Dock Tabs")
    }
}

/// Settings › Appearance › App Icon.
struct AppIconPicker: View {
    @State private var current = UIApplication.shared.alternateIconName
    @State private var failed: String?

    private static let icons: [(name: String?, asset: String, title: String)] = [
        (nil, "AppIcon", "Playbox"), ("AppIcon-Lime", "AppIcon-Lime", "Lime"), ("AppIcon-Sky", "AppIcon-Sky", "Sky"),
        ("AppIcon-Pink", "AppIcon-Pink", "Pink"), ("AppIcon-Mono", "AppIcon-Mono", "Midnight")
    ]

    var body: some View {
        List {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 16)], spacing: 16) {
                    ForEach(Self.icons, id: \.asset) { icon in
                        Button {
                            UIApplication.shared.setAlternateIconName(icon.name) { error in
                                Task { @MainActor in
                                    if let error { failed = error.localizedDescription } else { current = icon.name }
                                }
                            }
                        } label: {
                            VStack(spacing: 6) {
                                Image("Preview-" + icon.asset)
                                    .resizable()
                                    .frame(width: 72, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .strokeBorder(Color.brand, lineWidth: current == icon.name ? 3 : 0)
                                            .padding(-4)
                                    }
                                Text(icon.title).font(.caption)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!UIApplication.shared.supportsAlternateIcons)
                    }
                }
                .padding(.vertical, 8)
            } footer: {
                Text(failed ?? (UIApplication.shared.supportsAlternateIcons
                     ? "iOS confirms the change with a message."
                     : "This install can't change its icon (apps opened inside another app, such as LiveContainer, keep theirs)."))
            }
        }
        .navigationTitle("App Icon")
    }
}
