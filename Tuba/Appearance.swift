import SwiftUI

enum Palette {
    static let red = 0xFF3744
    static let white = 0xFFFFFF
    static let unset = -1

    struct BackgroundPreset: Identifiable, Sendable {
        let name: String
        let backgroundRGB: Int
        let surfaceRGB: Int
        var id: String { name }
    }

    static let backgroundPresets: [BackgroundPreset] = [
        BackgroundPreset(name: "Default", backgroundRGB: unset, surfaceRGB: unset),
        BackgroundPreset(name: "Midnight", backgroundRGB: 0x0B132B, surfaceRGB: 0x1C2541),
        BackgroundPreset(name: "Charcoal", backgroundRGB: 0x16181D, surfaceRGB: 0x22262E),
        BackgroundPreset(name: "Forest", backgroundRGB: 0x0C1D17, surfaceRGB: 0x162E25),
        BackgroundPreset(name: "Plum", backgroundRGB: 0x1B1124, surfaceRGB: 0x2A1B38),
        BackgroundPreset(name: "Espresso", backgroundRGB: 0x1C1410, surfaceRGB: 0x2B201A),
        BackgroundPreset(name: "Paper", backgroundRGB: 0xF5EFE6, surfaceRGB: 0xE8DFD1),
    ]

    static func color(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    static func encode(_ color: Color) -> Int? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: nil) else { return nil }
        func channel(_ value: CGFloat) -> Int { Int((max(0, min(1, value)) * 255).rounded()) }
        return channel(r) << 16 | channel(g) << 8 | channel(b)
    }

    static func luminance(_ rgb: Int) -> Double {
        func linear(_ value: Int) -> Double {
            let s = Double(value & 255) / 255.0
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb >> 16) + 0.7152 * linear(rgb >> 8) + 0.0722 * linear(rgb)
    }

    static func isLight(_ rgb: Int) -> Bool {
        luminance(rgb) > 0.35
    }

    static func contrastingTextRGB(for rgb: Int) -> Int {
        isLight(rgb) ? 0x000000 : 0xFFFFFF
    }

    static func derivedSurfaceRGB(for backgroundRGB: Int) -> Int {
        let clean = backgroundRGB & 0xFFFFFF
        let r = (clean >> 16) & 255
        let g = (clean >> 8) & 255
        let b = clean & 255
        if isLight(clean) {
            func darken(_ c: Int) -> Int { max(0, Int((Double(c) * 0.92).rounded())) }
            return darken(r) << 16 | darken(g) << 8 | darken(b)
        } else {
            func lift(_ c: Int) -> Int { min(255, Int((Double(c) + Double(255 - c) * 0.08).rounded())) }
            return lift(r) << 16 | lift(g) << 8 | lift(b)
        }
    }

    static func effectiveBackgroundRGB(theme: String, backgroundRGB: Int) -> Int? {
        if backgroundRGB >= 0 { return backgroundRGB & 0xFFFFFF }
        return theme == "OLED Black" ? 0x000000 : nil
    }

    static func effectiveSurfaceRGB(theme: String, backgroundRGB: Int, surfaceRGB: Int) -> Int? {
        if surfaceRGB >= 0 { return surfaceRGB & 0xFFFFFF }
        if backgroundRGB >= 0 { return derivedSurfaceRGB(for: backgroundRGB) }
        return theme == "OLED Black" ? 0x000000 : nil
    }

    static func effectiveCardRGB(theme: String, backgroundRGB: Int, surfaceRGB: Int) -> Int? {
        if surfaceRGB >= 0 { return surfaceRGB & 0xFFFFFF }
        if backgroundRGB >= 0 { return derivedSurfaceRGB(for: backgroundRGB) }
        return theme == "OLED Black" ? 0x1F1F1F : nil
    }

    static func preferredScheme(theme: String, backgroundRGB: Int) -> ColorScheme? {
        if backgroundRGB >= 0 { return isLight(backgroundRGB) ? .light : .dark }
        switch theme {
        case "Dark", "OLED Black": return .dark
        case "Light": return .light
        default: return nil
        }
    }
}

private struct OptionalColorRow: View {
    let title: String
    @Binding var code: Int
    let fallback: Int

    private var colorBinding: Binding<Color> {
        Binding(
            get: { Palette.color(code >= 0 ? code : fallback) },
            set: { color in
                if let rgb = Palette.encode(color) { code = rgb }
            }
        )
    }

    var body: some View {
        HStack(spacing: 8) {
            ColorPicker(selection: colorBinding, supportsOpacity: false) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    if code < 0 {
                        Text("Theme default")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if code >= 0 {
                Button("Reset") { code = Palette.unset }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
    }
}

struct ColorSettings: View {
    @AppStorage("theme") private var rowTheme = "Dark"
    @AppStorage("accentRGB") private var accent = Palette.red
    @AppStorage("progressRGB") private var progress = Palette.red
    @AppStorage("timestampRGB") private var timestamp = Palette.red
    @AppStorage("badgeRGB") private var badge = Palette.white
    @AppStorage("backgroundRGB") private var background = Palette.unset
    @AppStorage("surfaceRGB") private var surface = Palette.unset
    @AppStorage("chatOverlayRGB") private var chatOverlay = Palette.unset
    private let choices = [Palette.red, 0xFF8A32, 0x3DBC73, 0x16BCD6, 0x427CFF, 0xA472FF, 0xFA5594]

    private func binding(_ code: Binding<Int>) -> Binding<Color> {
        Binding(get: { Palette.color(code.wrappedValue) }, set: { color in
            if let rgb = Palette.encode(color) { code.wrappedValue = rgb }
        })
    }

    private var defaultBackgroundPreview: Int {
        switch rowTheme {
        case "Light": 0xFFFFFF
        case "OLED Black": 0x000000
        default: 0x1C1C1E
        }
    }

    private var defaultSurfacePreview: Int {
        if background >= 0 { return Palette.derivedSurfaceRGB(for: background) }
        return switch rowTheme {
        case "Light": 0xF2F2F7
        case "OLED Black": 0x141414
        default: 0x2C2C2E
        }
    }

    var body: some View {
        let previewBg = Palette.color(Palette.effectiveBackgroundRGB(theme: rowTheme, backgroundRGB: background) ?? defaultBackgroundPreview)
        let previewCard = Palette.color(Palette.effectiveCardRGB(theme: rowTheme, backgroundRGB: background, surfaceRGB: surface) ?? defaultSurfacePreview)
        let overlayBase = chatOverlay >= 0 ? Palette.color(chatOverlay) : Color.black
        let overlayInk: Color = (chatOverlay >= 0 && Palette.isLight(chatOverlay)) ? .black : .white

        Form {
            Group {
                Section {
                    VStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Label("Now playing", systemImage: "play.fill")
                                    .foregroundStyle(Palette.color(accent))
                                Spacer()
                                Text("New")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Palette.color(Palette.contrastingTextRGB(for: badge)))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(Palette.color(badge), in: .rect(cornerRadius: 5))
                                Text("1:42")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(Palette.color(timestamp))
                            }
                            ProgressView(value: 0.62).tint(Palette.color(progress))
                        }
                        .padding(12)
                        .background(previewCard, in: .rect(cornerRadius: 12))

                        HStack(spacing: 6) {
                            Circle().fill(.red).frame(width: 6, height: 6)
                            Text("Live chat overlay")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(overlayInk)
                            Spacer()
                            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                                .font(.caption2)
                                .foregroundStyle(overlayInk.opacity(0.85))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(overlayBase.opacity(chatOverlay >= 0 ? 0.50 : 0.42), in: .rect(cornerRadius: 10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(overlayInk.opacity(0.18), lineWidth: 0.5)
                        }
                    }
                    .padding(10)
                    .background(previewBg, in: .rect(cornerRadius: 14))
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                } header: { Text("Preview") }

                Section {
                    OptionalColorRow(title: "Background", code: $background, fallback: defaultBackgroundPreview)
                    OptionalColorRow(title: "Cards & rows", code: $surface, fallback: defaultSurfacePreview)
                } header: { Text("Background & surfaces") } footer: {
                    Text("Setting a custom background automatically adjusts light or dark text for readability.")
                }

                Section("Background presets") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 10)], spacing: 12) {
                        ForEach(Palette.backgroundPresets) { preset in
                            let selected = background == preset.backgroundRGB && surface == preset.surfaceRGB
                            let fillRGB = preset.backgroundRGB >= 0 ? preset.backgroundRGB : defaultBackgroundPreview
                            let innerRGB = preset.surfaceRGB >= 0 ? preset.surfaceRGB : defaultSurfacePreview
                            let checkColor: Color = Palette.isLight(fillRGB) ? .black : .white
                            Button {
                                background = preset.backgroundRGB
                                surface = preset.surfaceRGB
                            } label: {
                                VStack(spacing: 5) {
                                    ZStack {
                                        Circle()
                                            .fill(Palette.color(fillRGB))
                                            .frame(width: 40, height: 40)
                                        Circle()
                                            .fill(Palette.color(innerRGB))
                                            .frame(width: 18, height: 18)
                                        Circle()
                                            .strokeBorder(selected ? Palette.color(accent) : Color.secondary.opacity(0.45),
                                                          lineWidth: selected ? 2.5 : 1)
                                            .frame(width: 40, height: 40)
                                        if selected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(checkColor)
                                        }
                                    }
                                    Text(preset.name)
                                        .font(.caption2.weight(selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? .primary : .secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(preset.name) background preset")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Highlights & controls") {
                    ColorPicker("Accent", selection: binding($accent), supportsOpacity: false)
                    ColorPicker("Playback progress", selection: binding($progress), supportsOpacity: false)
                    ColorPicker("Comment timestamps", selection: binding($timestamp), supportsOpacity: false)
                    ColorPicker("New video badge", selection: binding($badge), supportsOpacity: false)
                    OptionalColorRow(title: "Live chat overlay", code: $chatOverlay, fallback: 0x000000)
                }

                Section("Match all highlight colors") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 36))]) {
                        ForEach(choices, id: \.self) { rgb in
                            Button { accent = rgb; progress = rgb; timestamp = rgb } label: {
                                Circle().fill(Palette.color(rgb)).frame(width: 34, height: 34).overlay {
                                    if accent == rgb && progress == rgb && timestamp == rgb {
                                        Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                                    }
                                }
                            }.buttonStyle(.plain).accessibilityLabel(String(format: "Color #%06X", rgb))
                        }
                    }
                    Button("Reset all colors") {
                        accent = Palette.red
                        progress = Palette.red
                        timestamp = Palette.red
                        badge = Palette.white
                        background = Palette.unset
                        surface = Palette.unset
                        chatOverlay = Palette.unset
                    }
                    .accessibilityIdentifier("reset-all-colors")
                }
            }.tubaRowBackground()
        }
        .oledList()
        .navigationTitle("Colors")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct OLEDCanvas: ViewModifier {
    @AppStorage("theme") private var theme = "Dark"
    @AppStorage("backgroundRGB") private var backgroundRGB = Palette.unset
    let list: Bool

    func body(content: Content) -> some View {
        let effective = Palette.effectiveBackgroundRGB(theme: theme, backgroundRGB: backgroundRGB)
        content
            .scrollContentBackground(list && effective != nil ? .hidden : .automatic)
            .background {
                if let effective {
                    Palette.color(effective).ignoresSafeArea()
                }
            }
    }
}

private struct TubaListRowBackground: ViewModifier {
    @AppStorage("theme") private var theme = "Dark"
    @AppStorage("backgroundRGB") private var backgroundRGB = Palette.unset
    @AppStorage("surfaceRGB") private var surfaceRGB = Palette.unset

    func body(content: Content) -> some View {
        let rgb = Palette.effectiveSurfaceRGB(theme: theme, backgroundRGB: backgroundRGB, surfaceRGB: surfaceRGB)
        content.listRowBackground(rgb.map(Palette.color))
    }
}

private struct TubaCardBackground<S: Shape>: ViewModifier {
    @AppStorage("theme") private var theme = "Dark"
    @AppStorage("backgroundRGB") private var backgroundRGB = Palette.unset
    @AppStorage("surfaceRGB") private var surfaceRGB = Palette.unset
    let shape: S
    let composer: Bool

    func body(content: Content) -> some View {
        if let rgb = Palette.effectiveCardRGB(theme: theme, backgroundRGB: backgroundRGB, surfaceRGB: surfaceRGB) {
            content.background(Palette.color(rgb), in: shape)
        } else if composer {
            content.background(Color(.secondarySystemBackground), in: shape)
        } else {
            content.background(.quaternary, in: shape)
        }
    }
}

extension View {
    func oledList() -> some View { modifier(OLEDCanvas(list: true)) }
    func oledCanvas() -> some View { modifier(OLEDCanvas(list: false)) }
    func tubaRowBackground() -> some View { modifier(TubaListRowBackground()) }
    func tubaCardBackground<S: Shape>(in shape: S, composer: Bool = false) -> some View {
        modifier(TubaCardBackground(shape: shape, composer: composer))
    }
}

struct UnwatchedBadge: View {
    @AppStorage("badgeRGB") private var badgeRGB = Palette.white
    @Environment(YouTubeAccount.self) private var account
    @Environment(Library.self) private var library
    let clip: Clip

    var body: some View {
        if WatchIndex(local:library.watched, imported: account.importedIDs).showsNew(clip, paused: library.privateMode) {
            Text("New").font(.system(size: 11, weight: .bold))
                .foregroundStyle(Palette.color(Palette.contrastingTextRGB(for: badgeRGB)))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Palette.color(badgeRGB), in: .rect(cornerRadius: 5))
                .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                .padding(8).allowsHitTesting(false)
        }
    }
}
