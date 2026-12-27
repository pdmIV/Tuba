"""Extract the portable production types without substituting any recommendation logic."""
from pathlib import Path
def src(name):
    return Path('Tuba',name+'.swift').read_text(encoding='utf8')
clip = src('Catalog').split('struct VideoLink')[0]
clip = clip[:clip.index('    var ageLabel')] + clip[clip.index('    var thumbnail'):]
# Foundation on Windows/Linux lacks the UI date formatter.
channel = "struct ChannelInfo:" + src('ChannelIdentity').split('struct ChannelInfo:')[1].split('    static func photoURL')[0] + "}\n"
clip = clip[:clip.index('enum RelativeDateLabel')] + channel + clip[clip.index('struct ChannelReference'):]
following = src('CollectionViews').split('nonisolated static func age(')[1].split('\n    }')[0]
feed = "enum Feed:" + src("Catalog").split("enum Feed:")[1].split("struct Chapter")[0]
core = src('FlowNeuro')
Path('.build').mkdir(exist_ok=True)
Path('.build/Portable.swift').write_text(clip+'\nenum Following {\n static func age('+following+'\n    }\n}\n'+feed+core,encoding='utf8')

# Include the same view-count parser and event schema as production. Replay
# has no cloud host or CryptoKit, so event IDs only need local uniqueness.
velocity = src('HomeQuality').split('struct HomeConsensusHit')[0]
event = 'struct FlowCloudEvent:' + src('CloudSnapshot').split('struct FlowCloudEvent:')[1].split('    static func deterministicID')[0]
event += """    static func deterministicID(kind: Kind, target: String, deviceID: String, timestamp: Date) -> String {
        [kind.rawValue, target, deviceID, String(timestamp.timeIntervalSince1970)].joined(separator: "|")
    }
}
enum CloudDeviceIdentity { static func current() -> String { "replay" } }
"""
with Path('.build/Portable.swift').open('a',encoding='utf8') as output:
    output.write('\n'+velocity+'\n'+event)
