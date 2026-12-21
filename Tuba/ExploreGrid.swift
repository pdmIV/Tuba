import SwiftUI

enum ExploreCategory:String,CaseIterable {
    case music = "Music", gaming = "Gaming", technology = "Technology", news = "News"
    case podcasts = "Podcasts", sports = "Sports", live = "Live"

    var symbol:String {
        switch self {
        case .music: "music.note"
        case .gaming: "gamecontroller.fill"
        case .technology: "cpu"
        case .news: "newspaper.fill"
        case .podcasts: "mic.fill"
        case .sports: "sportscourt.fill"
        case .live: "dot.radiowaves.left.and.right"
        }
    }
    var color:Color {
        switch self {
        case .music: .purple
        case .gaming: .indigo
        case .technology: .blue
        case .news: .orange
        case .podcasts: .teal
        case .sports: .green
        case .live: .red
        }
    }
    var feed:Feed { self == .live ? .live : .search(rawValue) }
}

struct ExploreGrid: View {
    let suggested:[String]
    @Environment(\.dynamicTypeSize) private var textSize

    var body:some View {
        let columns = [GridItem(.adaptive(minimum:textSize.isAccessibilitySize ? 230 : 136),spacing:10)]
        VStack(alignment:.leading,spacing:12) {
            LazyVGrid(columns:columns,spacing:10) {
                ForEach(ExploreCategory.allCases,id:\.self) { category in
                    tile(category.rawValue,icon:category.symbol,color:category.color,feed:category.feed)
                        .accessibilityIdentifier("explore-\(category.rawValue.lowercased())")
                }
            }
            if !suggested.isEmpty {
                Text("Suggested topics").font(.headline)
                LazyVGrid(columns:columns,spacing:10) {
                    ForEach(suggested,id:\.self) { topic in
                        tile(topic,icon:"sparkles",color:.accentColor,feed:.search(topic))
                    }
                }
            }
        }
    }

    private func tile(_ title:String,icon:String,color:Color,feed:Feed) -> some View {
        NavigationLink(value:ExploreDestination(title:title,feed:feed)) {
            VStack(alignment:.leading,spacing:9) {
                Image(systemName:icon).font(.title3.weight(.semibold))
                    .foregroundStyle(color).accessibilityHidden(true)
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            }
            .frame(maxWidth:.infinity,minHeight:66,alignment:.leading)
            .padding(.horizontal,14).padding(.vertical,4)
            .background(color.opacity(0.13),in:.rect(cornerRadius:16))
            .contentShape(.rect(cornerRadius:16))
        }.buttonStyle(.plain)
    }
}

struct ExploreDestination:Hashable {
    let title:String
    let feed:Feed
}
