import SwiftUI

enum Palette {
    static let red = 0xFF3744
    static func color(_ rgb: Int) -> Color {
        Color(.sRGB, red:Double((rgb >> 16) & 255)/255,
              green:Double((rgb >> 8) & 255)/255,blue:Double(rgb & 255)/255)
    }
    static func encode(_ color:Color) -> Int? {
        var r:CGFloat = 0, g:CGFloat = 0, b:CGFloat = 0
        guard UIColor(color).getRed(&r,green:&g,blue:&b,alpha:nil) else { return nil }
        func channel(_ value:CGFloat) -> Int { Int((max(0,min(1,value)) * 255).rounded()) }
        return channel(r) << 16 | channel(g) << 8 | channel(b)
    }
}

struct ColorSettings: View {
    @AppStorage("theme") private var rowTheme = "Dark"
    @AppStorage("accentRGB") private var accent = Palette.red
    @AppStorage("progressRGB") private var progress = Palette.red
    @AppStorage("timestampRGB") private var timestamp = Palette.red
    private let choices = [Palette.red,0xFF8A32,0x3DBC73,0x16BCD6,0x427CFF,0xA472FF,0xFA5594]
    private func binding(_ code:Binding<Int>) -> Binding<Color> {
        Binding(get:{Palette.color(code.wrappedValue)},set:{ color in
            if let rgb = Palette.encode(color) { code.wrappedValue = rgb }
        })
    }
    var body: some View {
        Form {
            Group {
                Section {
                    HStack {
                        Label("Now playing",systemImage:"play.fill").foregroundStyle(Palette.color(accent))
                        Spacer()
                        Text("1:42").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(Palette.color(timestamp))
                    }
                    ProgressView(value:0.62).tint(Palette.color(progress))
                } header: { Text("Preview") }
                Section("Choose a color") {
                    ColorPicker("Accent",selection:binding($accent),supportsOpacity:false)
                    ColorPicker("Playback progress",selection:binding($progress),supportsOpacity:false)
                    ColorPicker("Comment timestamps",selection:binding($timestamp),supportsOpacity:false)
                }
                Section("Match all colors") {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:36))]) {
                        ForEach(choices,id:\.self) { rgb in
                            Button { accent = rgb; progress = rgb; timestamp = rgb } label: {
                                Circle().fill(Palette.color(rgb)).frame(width:34,height:34).overlay {
                                    if accent == rgb && progress == rgb && timestamp == rgb {
                                        Image(systemName:"checkmark").font(.caption.bold()).foregroundStyle(.white)
                                    }
                                }
                            }.buttonStyle(.plain).accessibilityLabel(String(format:"Color #%06X",rgb))
                        }
                    }
                    Button("Reset colors") { accent = Palette.red; progress = Palette.red; timestamp = Palette.red }
                }
            }.listRowBackground(rowTheme == "OLED Black" ? Color.black : nil)
        }.oledList().navigationTitle("Colors").navigationBarTitleDisplayMode(.inline)
    }
}


private struct OLEDCanvas: ViewModifier {
    @AppStorage("theme") private var theme = "Dark"
    let list:Bool
    func body(content:Content) -> some View {
        content.scrollContentBackground(list && theme == "OLED Black" ? .hidden : .automatic)
            .background { if theme == "OLED Black" { Color.black.ignoresSafeArea() } }
    }
}
extension View {
    func oledList() -> some View { modifier(OLEDCanvas(list:true)) }
    func oledCanvas() -> some View { modifier(OLEDCanvas(list:false)) }
}

struct UnwatchedBadge: View {
    @Environment(YouTubeAccount.self) private var account
    @Environment(Library.self) private var library
    let clip:Clip
    var body:some View {
        if WatchIndex(library.data,imported:account.importedIDs).showsNew(clip,paused:library.privateMode) {
            Text("New").font(.system(size:11,weight:.bold))
                .foregroundStyle(.black).padding(.horizontal,6).padding(.vertical,3)
                .background(.white,in:.rect(cornerRadius:5))
                .shadow(color:.black.opacity(0.22),radius:2,y:1)
                .padding(8).allowsHitTesting(false)
        }
    }
}
