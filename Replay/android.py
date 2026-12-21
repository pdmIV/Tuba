"""Platform boundaries for Flow Android Client https://github.com/Flow-Tube/Flow.
Copyright (C) 2025-2026 Flow | A-EDev. GPL-3.0-only.
Keep the real engine, maintenance, stores, JSON serializers and HomeReplay in the JVM.
"""
def install(write, adapt, rec, tests, pkg):
    write("Context","""package android.content
class Context {
 val applicationContext get()=this
 fun registerComponentCallbacks(v:ComponentCallbacks2){}
 fun unregisterComponentCallbacks(v:ComponentCallbacks2){}
}
interface ComponentCallbacks2 {
 fun onTrimMemory(level:Int)
 fun onLowMemory()
 fun onConfigurationChanged(newConfig:android.content.res.Configuration)
 companion object {const val TRIM_MEMORY_UI_HIDDEN=20}
}""")
    write("Config","package android.content.res\nclass Configuration")
    write("Log","package android.util\nobject Log {\n" +
          "\n".join(f"fun {name}(tag:String,msg:String,t:Throwable?=null)=0" for name in "diwev")+"\n}")
    write("Local","""package io.github.aedev.flow.data.local
class PlayerPreferences(context:android.content.Context) {
 fun isDeepFlowCurrentlyActive()=false
 val homeTitlePhrases=kotlinx.coroutines.flow.flowOf(false)
}
class LikedVideoInfo(val channelId:String?,val isMusic:Boolean,val likedAt:Long)
class VideoHistoryEntry(val channelId:String,val isShort:Boolean,val isLocal:Boolean,val isMusic:Boolean,
 val timestamp:Long,val duration:Long,val progressPercentage:Float,val channelName:String,val position:Long)
""")
    write("Trace","""package io.github.aedev.flow.utils
inline fun <T> traced(name:String,block:()->T):T=block()""")
    write("ProfileFiles","""package io.github.aedev.flow.data.profile
import java.io.File
import android.content.Context
enum class StoreScope { PROFILE_PRIVATE,DEFAULT_ONLY }
object ProfileFiles {
 fun noBackupRoot(c:Context)=File(".build/oracle/platform")
 fun file(c:Context,s:StoreScope,n:String)=File(noBackupRoot(c),n)
 fun dataStore(c:Context,s:StoreScope,n:String)=file(c,s,n)
}""")
    write("Track","package io.github.aedev.flow.data.music.model\nclass MusicTrack")
    write("Handler","""package androidx.datastore.core.handlers
class ReplaceFileCorruptionHandler<T>(val replace:()->T)""")
    write("DataStore","""package androidx.datastore.core
import java.io.*
import kotlinx.coroutines.flow.MutableStateFlow
class CorruptionException(message:String,cause:Throwable):IOException(message,cause)
interface Serializer<T> {
 val defaultValue:T
 suspend fun readFrom(input:InputStream):T
 suspend fun writeTo(t:T,output:OutputStream)
}
class DataStore<T>(initial:T) {
 val data=MutableStateFlow(initial)
 suspend fun updateData(transform:suspend (T)->T):T=transform(data.value).also {data.value=it}
}
object DataStoreFactory {
 fun <T> create(serializer:Serializer<T>,corruptionHandler:androidx.datastore.core.handlers.ReplaceFileCorruptionHandler<T>?=null,produceFile:()->File)=DataStore(serializer.defaultValue)
}""")
    write("AI","""package io.github.aedev.flow.data.contentfilter.aislist
import io.github.aedev.flow.data.model.Video
class AiListMatcher {
 val isActive=false
 fun blocks(video:Video)=false
 companion object {val NONE=AiListMatcher()}
}""")
    write("Filter","""package io.github.aedev.flow.data.contentfilter
val io.github.aedev.flow.data.model.Video.isMembersOnly:Boolean get()=membersOnlyText!=null""")
    for name in ("FlowNeuroEngine FeedExclusions ChannelMemory InterestChips NeighbourChannels NeuroCardSubject "
                 "NeuroCategoryStore NeuroChannelKnowledge NeuroContentStore NeuroCoWatchStore NeuroDeepFlowHousekeeping "
                 "NeuroDiagnosticState NeuroInterestShare NeuroKeyMigration NeuroLiveTitles NeuroMaintenance "
                 "NeuroSearchLearning NeuroStorage BrainRevert snapshot/HomeSnapshot").split():
        text=(rec/(name+".kt")).read_text(encoding="utf8")
        if name=="NeuroStorage":
            text=text.replace("suspend fun load(): UserBrain? =", "var injected:UserBrain?=null\n    suspend fun load(): UserBrain? = injected ?:")
        if name=="NeuroContentStore":
            text=text.replace("= vectors[videoId]?.topics","= null") # Same empty lookup as the test's mock.
        if name=="FlowNeuroEngine":
            text=text.replace("val medianScore =","replayScores?.invoke(baseScored)\n            val medianScore =")
            text=text.replace("val absoluteMinutesWatched =", "captureLearning?.invoke(currentUserBrain.totalInteractions,videoVector)\n        val absoluteMinutesWatched =")
        adapt(name.split("/")[-1],text)
    def test(name):
        return (tests/("recommendation/eval/"+name+".kt")).read_text(encoding="utf8")
    def part(name,*ranges):
        source=test(name).splitlines()
        return "\n".join("\n".join(source[a-1:b]) for a,b in ranges)
    # Replace MockK setup with an injected initial snapshot. Keep upstream data, watch and click hooks.
    benchmark=part("NeuroLearningBenchmark",(1,21),(25,330))
    benchmark=benchmark.split("        val storage:")[0].replace("mockk(relaxed = true)","android.content.Context()")
    benchmark+="""
        val context=android.content.Context()
        val storage=NeuroStorage(context).apply { injected=brain }
        return FlowNeuroEngine(context,storage,NeuroContentStore(context),categoryStore,coWatchStore,
            learningPaused={false},rankRandom=random,titleSearching={false})
    }
"""+part("NeuroLearningBenchmark",(343,355))+"\n}"
    adapt("NeuroLearningBenchmark",benchmark)
    adapt("Issue907Scenarios",part("Issue907Scenarios",(1,27),(30,88),(112,138),(150,157))+"\n}")
    for name in ["HomeReplayFixtures","HomeReplay","HomeReplayTest"]:
        text=test(name).replace("import io.mockk.mockk","").replace("mockk(relaxed = true)","android.content.Context()")
        text=text.replace('File("../notes/neuro/replay")','File(".build/oracle/no-personal-snapshots")')
        text=text.replace('File("build/reports/neuro-benchmark")','File(".build/oracle/reports")')
        text=text.replace("val page = mix.videos","captureHome?.invoke(lanes,mix)\n            val page = mix.videos")
        adapt(name,text)
    write("Capture","""package io.github.aedev.flow.data.recommendation.eval
import io.github.aedev.flow.ui.screens.home.*
internal var captureHome:((HomeFeedLanes,HomeFeedMix)->Unit)?=null
""")
