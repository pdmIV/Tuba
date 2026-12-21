import SwiftUI

enum ChannelTab:String,CaseIterable {
    case featured = "Featured", uploads = "Uploads", streams = "Livestreams"

    func feed(_ id:String) -> Feed {
        switch self {
        case .featured: .channelHome(id)
        case .uploads: .channel(id)
        case .streams: .channelStreams(id)
        }
    }
}

struct ChannelView: View {
    let owner:Clip
    @State private var tab = ChannelTab.featured
    @State private var profile:Page?

    private var creator:Clip {
        var clip = owner
        if let profile {
            if !profile.owner.isEmpty { clip.channel = profile.owner }
            clip.creator = profile.creator ?? owner.creator
        }
        return clip
    }

    var body:some View {
        Browsing(feed:tab.feed(owner.channelID),owner:creator,
                 channelHeader:ChannelHeader(owner:creator,banner:profile?.banner,tab:$tab),onChannelPage:{ page in
            if profile == nil || page.banner != nil { profile = page }
        })
            .navigationTitle(creator.channel)
            .navigationBarTitleDisplayMode(.inline)
    }

}

struct ChannelHeader: View {
    let owner:Clip
    let banner:URL?
    @Binding var tab:ChannelTab

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            if let banner {
                CachedArtwork(url:banner) { Color.clear }
                    .frame(height:108).frame(maxWidth:.infinity).clipShape(.rect(cornerRadius:14))
                    .accessibilityHidden(true)
            }
            HStack {
                ChannelIdentity(clip:owner)
                Spacer()
                ChannelButton(clip:owner)
            }
            Picker("Channel videos",selection:$tab) {
                ForEach(ChannelTab.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
        }
    }
}
