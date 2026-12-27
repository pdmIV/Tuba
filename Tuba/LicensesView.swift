import SwiftUI

struct LicensesView: View {
    private var source: URL {
        if let path = Bundle.main.object(forInfoDictionaryKey: "TubaSourceURL") as? String,
           let url = URL(string: path), url.scheme == "https", url.host == "github.com" {
            return url
        }
        return URL(string: "https://github.com/pdmIV/Tuba")!
    }

    var body: some View {
        List {
            Section("Tuba") {
                Text("© 2026 Peter D. Mora IV and Tuba contributors")
                Text("You may redistribute and modify Tuba under the GNU General Public License version 3 only. Tuba comes without warranty.")
                license("GNU GPL v3 (GPL-3.0-only)", resource: "Flow-License")
                Link("Tuba source code", destination: source)
            }
            Section("FlowNeuro") {
                Text("Tuba contributors adapted the recommendation engine and model data from the Flow Android Client to Swift in 2026.")
                Text("© 2025–2026 Flow | A-EDev")
                Link("Flow Android Client", destination: URL(string: "https://github.com/Flow-Tube/Flow")!)
                license("GNU GPL v3", resource: "Flow-License")
            }
            Section("YouTubeKit") {
                Text("© 2022 Alexander Eichhorn")
                Link("YouTubeKit source", destination: URL(string: "https://github.com/alexeichhorn/YouTubeKit")!)
                license("MIT license", resource: "YouTubeKit-License")
            }
            Section("Snowball") {
                Text("Stemmers by Dr Martin Porter, Richard Boulton, Yoshiki Shibukawa and Olly Betts")
                Link("Snowball project", destination: URL(string: "https://snowballstem.org/")!)
                license("BSD 3-Clause license", resource: "Snowball-License")
            }
        }
        .oledList()
        .navigationTitle("Open source licenses")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func license(_ title: String, resource: String) -> some View {
        NavigationLink(title) {
            ScrollView {
                if let url = Bundle.main.url(forResource: resource, withExtension: "txt"),
                   let notice = try? String(contentsOf: url, encoding: .utf8) {
                    Text(verbatim: notice)
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding()
                } else {
                    ContentUnavailableView("License unavailable", systemImage: "doc.text")
                    Link("View source repository", destination: source)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
