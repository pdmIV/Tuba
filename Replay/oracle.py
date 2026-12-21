"""Build offline reference traces from an unmodified, pinned Flow checkout."""
import os, re, sys, json, subprocess, shutil
from pathlib import Path
sys.dont_write_bytecode=True
from dependencies import dependencies
PIN = "a1e067b06548c23d0bec569b56c79db8705e15f6"
root = Path(sys.argv[1] if len(sys.argv)>1 else "../Flow").resolve()
def git(*args):
    return subprocess.check_output(["git","-C",str(root),*args],text=True).strip()
assert git("rev-parse","HEAD")==PIN and not git("status","--porcelain","--","app/src")
src=root/"app/src/main"
pkg="io.github.aedev.flow"
base=src/"java/io/github/aedev/flow"
rec=base/"data/recommendation"
tmp=Path(".build/oracle")
tmp.mkdir(exist_ok=True,parents=True)
jar=Path(".build/jars")
cp=os.pathsep.join(map(str, [tmp,src/"resources",root/"app/src/test/resources",*dependencies(jar)]))
def run(cmd,*args):
    path=Path(os.environ.get("JAVA_HOME",""))/"bin"/(cmd+(".exe" if os.name=="nt" else ""))
    subprocess.run([str(path) if path.is_file() else cmd,*map(str,args)],check=True)
def write(name,txt):
    (tmp/(name+".kt")).write_text(txt,encoding="utf8")
def lines(name,*ranges):
    f=next(base.rglob(name+".kt")).read_text(encoding="utf8").splitlines()
    return "\n".join("\n".join(f[a-1:b]) for a,b in ranges)
def adapt(name,txt):
    # Freeze the calendar and inject one seeded random stream at the platform boundary.
    txt=txt.replace("Calendar.getInstance()", "Calendar.getInstance().apply { timeInMillis = replayClock }")
    txt=txt.replace(".shuffled()",".shuffled(replayRandom)").replace(".random()",".random(replayRandom)")
    write(name,txt)
java=list((src/"java/org/tartarus").rglob("*.java"))
if not (tmp/"org/tartarus/snowball/SnowballStemmer.class").exists():
    run("javac","-J-XX:-UsePerfData","-encoding","UTF-8","-d",tmp,*java)
for n in ("Models VectorMath Evidence Tokenizer Text Languages Stemmer Formats Chunker Phrases Categories Scoring "
          "Specificity TopicCatalog KeySpec Discovery LiveInterests Clusters QueryEvidence DisplayForms TitleVectors TitleReader TitleText "
          "TitleRules TitleGrammar TitleSegment TitlePhrases TitleSearches").split():
    name="Neuro"+n
    txt=(rec/(name+".kt")).read_text(encoding="utf8")
    if n=="Models":
        txt=txt.replace("import androidx.annotation.StringRes","").replace("import io.github.aedev.flow.R","")
        txt=re.sub(r"R\.string\.\w+","0",txt.replace("@StringRes ",""))
    if name=="NeuroTitleVectors": txt=re.sub(r'(?m)^.*(?:import android.util.Log|Log\.[de]\().*','',txt)
    adapt(name,txt)
write("Adapters",f"""package {pkg}.data.recommendation
class ChannelMemoryState
class InterestChipSet
object NeuroMaintenance {{ const val TARGET_SCHEMA_VERSION = 21 }}
object FlowNeuroEngine {{ {lines("FlowNeuroEngine",(114,114))} }}
var replayClock=0L
var replayRandom=kotlin.random.Random(7)
class NeuroContentStore {{
{lines("NeuroContentStore",(49,52),(56,59))}
val revision=0
fun titles()=emptyList<StoredTitle>()
}}
{lines("FlowNeuroEngine",(3345,3437))}
""")
write("Video",f"""package {pkg}.data.model
data class Video(val id:String,val channelId:String,val title:String="",val channelName:String="",
 val duration:Int=0,val isShort:Boolean=false,val isLive:Boolean=false,val description:String="",
 val tags:List<String> = emptyList(),val uploadDate:String="",val viewCount:Long=0,val likeCount:Long=0,
 val category:String?=null,val isMusic:Boolean=false,val thumbnailUrl:String="",
 val timestamp:Long=0L,val isUpcoming:Boolean=false,val channelThumbnailUrl:String="",
 val channelThumbnailUrls:List<String> = emptyList(),val isMembersOnly:Boolean=false) {{
 constructor(i:String,t:String,c:String,k:String,url:String,d:Int,v:Long,uploadDate:String):
   this(id=i,title=t,channelName=c,channelId=k,thumbnailUrl=url,duration=d,viewCount=v,uploadDate=uploadDate)
 fun featuresAnyChannel(ids:Set<String>) = channelId.isNotBlank() && channelId in ids
}}
typealias ShortVideo=Video
""")
write("Home",f"""package {pkg}.ui.screens.home
import {pkg}.data.model.Video
import {pkg}.data.recommendation.GraphSeedInput
{lines("HomeFeedGraphCandidates",(37,48),(56,65),(111,160))}
{lines("HomeCardOrigin",(15,34))}
{lines("HomeLaneYieldRecorder",(57,63))}
{lines("HomePagination",(28,28))}
""")
write("Exclusions",f"""package {pkg}.data.recommendation
import {pkg}.data.model.Video
class AiListMatcher {{
    val isActive=false
    fun blocks(video:Video)=false
    companion object {{val NONE=AiListMatcher()}}
}}
{lines("FeedExclusions",(6,66))}
""")
write("Watch",f"""package {pkg}.ui.screens.player
import {pkg}.data.recommendation.InteractionType
{lines('WatchSessionTracker',(27,30),(35,38),(48,52),(86,89),(99,108),(114,123))}
""")
files=[rec/"RankTrace.kt",rec/"GraphSeedSelector.kt",rec/"ShortsSeedSelector.kt",rec/"FeedImpressionLedger.kt",root/"app/src/test/java/io/github/aedev/flow/data/recommendation/IcuWordBreaker.kt",
       base/"data/shorts/ShortWatchClassifier.kt",Path("Replay/Driver.kt")]
for folder,names in [('ui/screens/home','HomeFeedMixer HomeLaneMix HomeFeedAssembly HomeFeedRanking HomeFeedFilters HomeSubjectSpacing HomeLoadMorePolicy'),
                     ('data/recommendation','NeuroCooldown'),
                     ('data/shorts/feed','ShortsFeedAssembly ShortsFeedLane ShortsFeedMixer ShortsFeedQuotas'),
                     ('data/recommendation/music','MusicBrainModels MusicBrainLearn MusicBrainRanker MusicBrainMixes')]:
    files.extend(base/folder/(n+".kt") for n in names.split())
tests=root/"app/src/test/java/io/github/aedev/flow/data"
classes=[]
for test in ("HomeFeedAssemblyTest","HomeLaneMixTest","HomeSubjectSpacingTest","HomeLoadMorePolicyTest"):
    files.append(tests.parent/"ui/screens/home"/(test+".kt"))
    classes.append(pkg+".ui.screens.home."+test)
taste="ui/screens/settings/taste"
write("TasteModels","package "+pkg+".ui.screens.settings.taste\n"+lines("TasteViewModel",(55,62),(65,73)))
files.append(base/taste/"TasteTopics.kt")
for test in ("TasteTopicsTest","TasteGroupsTest"):
    files.append(tests.parent/taste/(test+".kt"))
    classes.append(pkg+".ui.screens.settings.taste."+test)
for subdir,names in [
    ("recommendation", "NeuroScoringParity NeuroVectorMath NeuroQueryEvidence NeuroLanguages NeuroClusters NeuroLiveInterests NeuroPhraseLearning GraphSeedSelector ShortsSeedSelector FeedImpressionLedger"),
    ("recommendation/music", "MusicBrainLearn MusicBrainRanker MusicBrainMixes"),
    ("shorts/feed", "ShortsFeedAssembly ShortsFeedMixer ShortsFeedQuotas")]:
    for name in names.split():
        files.append(tests/subdir/(name+"Test.kt"))
        classes.append(pkg+".data."+subdir.replace("/",".")+"."+name+"Test")
run("java","-XX:-UsePerfData","-cp",cp,"org.jetbrains.kotlin.cli.jvm.K2JVMCompiler","-no-stdlib","-no-reflect",
    "-classpath",cp,"-d",tmp,*sorted(tmp.glob("*.kt")),*files)
run("java","-XX:-UsePerfData","-Duser.timezone=UTC","-Duser.language=en","-cp",cp,"org.junit.runner.JUnitCore",*classes)
import base64
embedded={f.name:base64.b64encode(f.read_bytes()).decode() for f in sorted((src/"resources/neuro/embedding").glob("*"))}
Path("Tuba/FlowEmbedding.json").write_text(json.dumps(embedded,separators=(",",":"))+"\n",encoding="utf8")
shutil.copyfile(root/"License","Tuba/Flow-License.txt")
os.environ['FLOW_FOLD']=str(src/'resources/neuro/fold/hant-hans.txt')
run("java","-XX:-UsePerfData","-Dfile.encoding=UTF-8","-cp",cp,"DriverKt")
