"""Build offline reference traces from an unmodified, pinned Flow checkout."""
import os, re, sys, json, subprocess, shutil
from pathlib import Path
sys.dont_write_bytecode=True
os.environ.pop("NEURO_WRITE_UNSTEMMED",None)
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
tmp=Path(".build/engine")
tmp.mkdir(exist_ok=True,parents=True)
jar=Path(".build/jars")
cp=os.pathsep.join(map(str, [tmp,src/"resources",root/"app/src/test/resources",*dependencies(jar)]))
def run(cmd,*args):
    path=Path(os.environ.get("JAVA_HOME",""))/"bin"/(cmd+(".exe" if os.name=="nt" else ""))
    subprocess.run([str(path) if path.is_file() else cmd,*map(str,args)],check=True)
def write(name,txt):
    (tmp/(name+".kt")).write_text(txt,encoding="utf8")
if "--exchange" in sys.argv:
    assert (tmp/"DriverKt.class").is_file(), "Regenerate the reference first"
    run("java","-XX:-UsePerfData","-cp",cp,"org.jetbrains.kotlin.cli.jvm.K2JVMCompiler","-no-stdlib","-no-reflect",
        "-Xfriend-paths="+str(tmp.resolve()),"-classpath",cp,"-d",".build/exchange","Replay/Exchange.kt")
    run("java","-XX:-UsePerfData","-Duser.timezone=UTC","-cp",cp+os.pathsep+".build/exchange","ExchangeKt")
    sys.exit()
def lines(name,*ranges):
    f=next(base.rglob(name+".kt")).read_text(encoding="utf8").splitlines()
    return "\n".join("\n".join(f[a-1:b]) for a,b in ranges)
def adapt(name,txt):
    txt=txt.replace("System.currentTimeMillis()",pkg+".data.recommendation.replayClock")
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
import {pkg}.data.model.Video
var replayClock=1767618000000L
var replayRandom=kotlin.random.Random(7)
internal var replayScores:((List<Triple<Video,ContentVector,Double>>)->Unit)?=null
internal var captureLearning:((Int,ContentVector)->Unit)?=null
{lines("FlowNeuroEngine",(3345,3437))}
""")
write("Video",f"""package {pkg}.data.model
data class Video(val id:String,val channelId:String="",val title:String="",val channelName:String="",
 val duration:Int=0,val isShort:Boolean=false,val isLive:Boolean=false,val description:String="",
 val tags:List<String> = emptyList(),val uploadDate:String="",val viewCount:Long=0,val likeCount:Long=0,
 val category:String?=null,val isMusic:Boolean=false,val thumbnailUrl:String="",
 val timestamp:Long=0L,val isUpcoming:Boolean=false,val channelThumbnailUrl:String="",
 val channelThumbnailUrls:List<String> = emptyList(),val isMembersOnly:Boolean=false,val membersOnlyText:String?=null,val isVerifiedChannel:Boolean=false,val badges:List<String> = emptyList()) {{
 constructor(i:String,t:String,c:String,k:String,url:String,d:Int,v:Long,uploadDate:String,tags:List<String> = emptyList()):
   this(id=i,title=t,channelName=c,channelId=k,thumbnailUrl=url,duration=d,viewCount=v,uploadDate=uploadDate,tags=tags)
 fun featuresAnyChannel(ids:Set<String>) = channelId.isNotBlank() && channelId in ids
}}
typealias ShortVideo=Video
fun ShortVideo.toVideo()=copy(isShort=true)
""")
write("Home",f"""package {pkg}.ui.screens.home
import {pkg}.data.model.Video
import {pkg}.data.recommendation.GraphSeedInput
{lines("HomeFeedGraphCandidates",(37,48),(56,65),(111,160))}
{lines("HomeCardOrigin",(15,34))}
{lines("HomeLaneYieldRecorder",(57,63))}
{lines("HomePagination",(28,28))}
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
                     ('data/recommendation/music','MusicBrainModels MusicBrainLearn MusicBrainRanker MusicBrainMixes MusicBrainProfile MusicBrainStorage')]:
    files.extend(base/folder/(n+".kt") for n in names.split())
tests=root/"app/src/test/java/io/github/aedev/flow/data"
from android import install
install(write,adapt,rec,tests,pkg)
short=base/"data/shorts/feed"
srcText=(short/"ShortsFeedSources.kt").read_text(encoding="utf8")
write("Sources",f"package {pkg}.data.shorts.feed\nimport {pkg}.data.model.ShortVideo\n"+
      srcText[srcText.index("data class ShortsSourceBatch"):srcText.index("\n}",srcText.index("interface ShortsFeedSources"))+2])
write("Poster",f'package {pkg}.innertube.pages.reel\nfun reelPosterUrl(id:String)=""')
pager=(short/"ShortsFeedPager.kt").read_text(encoding="utf8")
hook="val pool = pools.getValue(lane)"
assert pager.count(hook)==1
write("ShortsFeedPager",pager.replace(hook,"captureOffer?.invoke(lane,reels)\n        "+hook)+
      "\ninternal var captureOffer:((ShortsFeedLane,List<ShortVideo>)->Unit)?=null\n")
files.extend([tests/"shorts/feed/ShortsFeedBenchmark.kt",tests/"recommendation/eval/RealTitleCorpus.kt"])
write("RunSuites",'''fun main(names:Array<String>) {
    val result=org.junit.runner.JUnitCore.runClasses(*names.map {Class.forName(it)}.toTypedArray())
    result.failures.forEach { println(it.trace) }
    check(result.wasSuccessful()) { "FAILED " + result.failureCount }
    println("OK (${result.runCount} tests) ${result.assumptionFailureCount} assumptions skipped, ${result.ignoreCount} ignored, ${names.size} suites")
}''')
classes=[pkg+".data.recommendation.eval.HomeReplayTest"]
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
    ("recommendation/music", "MusicBrainLearn MusicBrainRanker MusicBrainMixes MusicBrainProfile"),
    ("recommendation","NeuroFormats NeuroInterestShare NeuroLearningDynamics NeuroTitleReader NeuroStemmer InterestChips NeuroCooldown NeuroRejection"),
    ("shorts/feed", "ShortsFeedAssembly ShortsFeedMixer ShortsFeedQuotas ShortsFeedPager ShortsFeedBenchmark")]:
    for name in names.split():
        source=tests/subdir/(name+"Test.kt")
        if name in ("NeuroTitleReader","NeuroStemmer","ShortsFeedBenchmark"):
            write(name+"Test",source.read_text(encoding="utf8").replace('File("src/', 'File("'+(root/"app/src").as_posix()+'/').replace('File("build/reports','File(".build/reports'))
        else:
            files.append(source)
        classes.append(pkg+".data."+subdir.replace("/",".")+"."+name+"Test")
run("java","-XX:-UsePerfData","-cp",cp,"org.jetbrains.kotlin.cli.jvm.K2JVMCompiler","-no-stdlib","-no-reflect",
    "-Xplugin="+str(jar/"kotlin-serialization-compiler-plugin.jar"),"-classpath",cp,"-d",tmp,*sorted(tmp.glob("*.kt")),*files)
run("java","-XX:-UsePerfData","-Duser.timezone=UTC","-Duser.language=en","-cp",cp,"RunSuitesKt",*classes)
import base64
embedded={f.name:base64.b64encode(f.read_bytes()).decode() for f in sorted((src/"resources/neuro/embedding").glob("*"))}
Path("Tuba/FlowEmbedding.json").write_text(json.dumps(embedded,separators=(",",":"))+"\n",encoding="utf8")
shutil.copyfile(root/"License","Tuba/Flow-License.txt")
os.environ['FLOW_FOLD']=str(src/'resources/neuro/fold/hant-hans.txt')
run("java","-XX:-UsePerfData","-Dfile.encoding=UTF-8","-cp",cp,"DriverKt")
