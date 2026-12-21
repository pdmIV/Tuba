"""Extract the portable production types without substituting any recommendation logic."""
from pathlib import Path
def src(name):
    return Path('Tuba',name+'.swift').read_text(encoding='utf8')
clip = src('Catalog').split('struct VideoLink')[0].replace('    var creator:ChannelInfo?', '')
clip = clip[:clip.index('    var ageLabel')] + clip[clip.index('    var thumbnail'):]
following = src('CollectionViews').split('nonisolated static func age(')[1].split('\n    }')[0]
feed = "enum Feed:" + src("Catalog").split("enum Feed:")[1].split("struct Chapter")[0]
core = src('FlowNeuro')
Path('.build').mkdir(exist_ok=True)
Path('.build/Portable.swift').write_text(clip+'\nenum Following {\n static func age('+following+'\n    }\n}\n'+feed+core,encoding='utf8')
