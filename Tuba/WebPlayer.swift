import SwiftUI
import WebKit

// This path deliberately uses the visible site. It has its own controls and no
// access to the app's player queue or any persistent session.
struct WebPlayer: UIViewRepresentable {
    let clip: Clip
    let seconds: Int

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        let view = WKWebView(frame:.zero, configuration:config)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        view.load(URLRequest(url: Self.address(clip, seconds:seconds)))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.pauseAllMediaPlayback(completionHandler:nil)
        view.stopLoading()
        view.navigationDelegate = nil
    }
    static func address(_ clip:Clip,seconds:Int) -> URL {
        let timestamp = seconds > 0 && clip.live != true ? "&t=\(seconds)s" : ""
        return URL(string:"https://m.youtube.com/watch?v=\(clip.id)\(timestamp)")!
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let host = action.request.url?.host?.lowercased() ?? ""
            let allowed = action.request.url?.scheme == "https" &&
                (host == "youtube.com" || host.hasSuffix(".youtube.com"))
            if action.targetFrame?.isMainFrame == true && !allowed { decisionHandler(.cancel) }
            else { decisionHandler(.allow) }
        }
    }
}

struct WebSheet: View {
    let clip: Clip
    let seconds: Int
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            WebPlayer(clip:clip,seconds:seconds)
                .navigationTitle("YouTube web player")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.topBarLeading) { Button("Done") { dismiss() } }
                    ToolbarItem(placement:.topBarTrailing) {
                        Link("Open in YouTube",destination:clip.link).font(.caption)
                    }
                }
        }
    }
}
