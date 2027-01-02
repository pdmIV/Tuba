import SwiftUI

struct LaunchMarkView:View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playing = false
    private let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
    private let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? ""

    var body:some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing:0) {
                Spacer()
                ZStack {
                    if !reduceMotion {
                        ForEach(0..<3,id:\.self) { index in
                            RoundedRectangle(cornerRadius:30,style:.continuous)
                                .stroke(LinearGradient(colors:[.white,.red,.orange,.red],startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:1.5)
                                .frame(width:116,height:116)
                                .scaleEffect(playing ? 1.95 : 1)
                                .opacity(playing ? 0 : 0.6)
                                .animation(.easeOut(duration:1.65).repeatForever(autoreverses:false)
                                    .delay(Double(index) * 0.34),value:playing)
                        }
                    }
                    Image("LaunchMark")
                        .resizable().scaledToFit().frame(width:116,height:116)
                        .clipShape(.rect(cornerRadius:27,style:.continuous))
                        .shadow(color:.red.opacity(0.22),radius:24)
                        .scaleEffect(playing ? 1.045 : 1)
                        .animation(.easeInOut(duration:0.85).repeatForever(autoreverses:true),value:playing)
                }
                .frame(height:216)
                .accessibilityHidden(true)
                Text("Tuba").font(.system(size:38,weight:.bold,design:.rounded))
                Spacer()
                VStack(spacing:6) {
                    Text("Developed by Peter D. Mora IV").font(.subheadline.weight(.medium))
                    Text("Version \(version) · Build \(build)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center).padding(.horizontal).padding(.bottom,28)
            }
            .foregroundStyle(.white)
        }
        .accessibilityElement(children:.combine)
        .accessibilityIdentifier("home-launch")
        .onAppear { playing = !reduceMotion }
    }
}
