import SwiftUI

enum ChannelTab:String,CaseIterable {
    case featured = "Featured", uploads = "Uploads", recommended = "Recommended", streams = "Livestreams"

    func feed(_ id:String) -> Feed {
        switch self {
        case .featured: .channelHome(id)
        case .uploads,.recommended: .channel(id)
        case .streams: .channelStreams(id)
        }
    }
}

struct ChannelView: View {
    @Environment(Library.self) private var library
    @AppStorage("flowNeuro") private var flowEnabled = false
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
            .id(tab.rawValue + (tab == .recommended && flowEnabled && !library.privateMode ? "-personal" : ""))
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
                CachedArtwork(url:banner,size:.banner,mode:.fit) { Color.clear.aspectRatio(6,contentMode:.fit) }
                    .frame(minWidth:0,maxWidth:.infinity).clipShape(.rect(cornerRadius:14))
                    .accessibilityHidden(true)
            }
            HStack {
                ChannelIdentity(clip:owner)
                Spacer()
                ChannelAlertButton(clip:owner)
                ChannelButton(clip:owner)
            }
            ScrollView(.horizontal) {
                HStack(spacing:8) {
                    ForEach(ChannelTab.allCases,id:\.self) { choice in
                        Button(choice.rawValue) { TubaHaptic.buttons.play(); tab = choice }
                            .font(.subheadline.weight(.semibold)).buttonStyle(.bordered)
                            .buttonBorderShape(.capsule).tint(tab == choice ? Color.accentColor : .secondary)
                            .accessibilityAddTraits(tab == choice ? .isSelected : [])
                    }
                }
            }.scrollIndicators(.hidden).modifier(FeedScrollFeedback(horizontal:true))
        }
    }
}
