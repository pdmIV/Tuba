// Reference driver for Flow Android Client https://github.com/Flow-Tube/Flow
// Copyright (C) 2025-2026 Flow | A-EDev. GPL-3.0-only.
import com.google.gson.GsonBuilder
import io.github.aedev.flow.data.model.Video
import io.github.aedev.flow.data.recommendation.*
import io.github.aedev.flow.data.recommendation.eval.*
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import io.github.aedev.flow.data.recommendation.music.*
import io.github.aedev.flow.data.shorts.ShortWatchClassifier
import io.github.aedev.flow.data.shorts.feed.*
import io.github.aedev.flow.ui.screens.home.*
import io.github.aedev.flow.ui.screens.settings.taste.*
import io.github.aedev.flow.ui.screens.player.*
import java.util.*
import java.io.File

fun main(){
    val result = linkedMapOf<String,Any>()
    replayClock = 1767618000000L
    replayRandom = kotlin.random.Random(7)
    Locale.setDefault(Locale.US)
    TimeZone.setDefault(TimeZone.getTimeZone("UTC"))
    result["environment"] = mapOf("pin" to "a1e067b06548c23d0bec569b56c79db8705e15f6","clock" to replayClock,"zone" to "UTC","locale" to "en-US","seed" to 7,"slot" to TimeBucket.current().ordinal)
    val baseClock = replayClock
    result["buckets"] = listOf("UTC","America/Chicago","Asia/Kathmandu","Asia/Tokyo").associateWith { zone ->
        TimeZone.setDefault(TimeZone.getTimeZone(zone))
        (-48..12).map { hour ->
            replayClock = baseClock + hour * 3600000L
            TimeBucket.current().ordinal
        }
    }
    replayClock = baseClock
    TimeZone.setDefault(TimeZone.getTimeZone("UTC"))
    val tokenizer = NeuroTokenizer(IcuWordBreaker)
    exportVocabulary(tokenizer)
    result["pickKeys"]=listOf("Guitar","Linux","Jazz","Chess","Black holes","Guitar and jazz","Rock | Linux","AI","Cooking","Machine learning").associateWith { tokenizer.keysOf(it) }
    result["stems"]=listOf("en","fr","es","it","pt","de","ru","uk","tr").associateWith { language ->
        val local=NeuroTokenizer(IcuWordBreaker).apply { keyLanguage=language }
        listOf("upgrading","headphones","guitars","cuisinières","croquetas","fotografie","corações",
            "häusern","машинами","écoles","videos","adventures","racing","8gb","casero").associateWith(local::keyOf)
    }
    val titles = NeuroLanguages::class.java.getResourceAsStream("/neuro/language_titles.tsv")!!.bufferedReader().readLines()
    result["languages"]=titles.filter{it.isNotBlank() && !it.startsWith("#")}.map {
        val title=it.substringAfter('\t')
        listOf(title,NeuroLanguages.detectText(title) ?: "")
    }
    val reader=NeuroTitleReader(tokenizer)
    val inputs=listOf(Video("a","A","Guitar","",600),Video("b","B","Linux","",400),
      Video("c","A","Chess","",90),Video("d","D","Guitar","",60,true),
      Video("e","E","École de musique","",0),Video("f","F","東京の音楽","",0),
      Video("g","G","Программирование на Python","",0),Video("h","H"),
      Video("i","I","Black holes explained","Space Lab",220,description="A documentary about gravity and astronomy",tags=listOf("black holes","gravity")),
      Video("j","J","Guitar lessons for beginners","",600), Video("k","K","臺灣音樂"),Video("l","L","موسيقى عربية"))
    val embeddings=NeuroTitleVectors()
    result["embedding"]=inputs.map{embeddings.vector(it.title)?.let(NeuroTitleVectors::pack)?:""}
    val vectors=inputs.map{tokenizer.extractFeatures(it,IdfSnapshot(emptyMap(),0))}
    result["features"]=inputs.mapIndexed { i,v->mapOf("video" to v,"vector" to vectors[i],"phrase" to reader.read(v.title).phrase,"tokens" to tokenizer.tokenize(v.title)) }
    var profile=ContentVector()
    var recent=ContentVector()
    var shortVector=ContentVector()
    val events=listOf(0,1,0,3,0,2,0,3,1,0,0,1,2,0,0,0,1,3,0)
    result["learning"]=events.mapIndexed { i,n ->
        val v=vectors[n]
        val fraction=0.25
        val minutes=inputs[n].duration*fraction/60.0
        val base=(0.15*fraction+0.08*kotlin.math.ln(1+minutes)/kotlin.math.ln(61.0))*(if(inputs[n].isShort) 0.01 else 1.0)
        val rate=base/(1+kotlin.math.ln(1+i/50.0))
        profile=NeuroVectorMath.learn(profile,NeuroVectorMath.phraseFirst(v),base/0.15,NeuroVectorMath.LONG_TERM,rate)
        recent=NeuroVectorMath.learn(recent,NeuroVectorMath.phraseFirst(v),base/0.15,NeuroVectorMath.RECENT,rate)
        if(inputs[n].isShort)shortVector=NeuroVectorMath.adjustVector(shortVector,v,0.10*fraction)
        mapOf("index" to n,"fraction" to fraction,"minutes" to minutes,"global" to profile,"recent" to recent,"shorts" to shortVector)
    }
    var boot=ContentVector()
    inputs.take(4).forEachIndexed { i,_->
        val rate=0.035*(1-i/500.0*0.4)
        boot=NeuroVectorMath.learn(boot,vectors[i],rate/NeuroVectorMath.DECAY_REFERENCE_RATE,NeuroVectorMath.LONG_TERM,rate)
    }
    result["bootstrap"]=boot
    var cats=emptyMap<String,Double>()
    repeat(20){cats=NeuroCategories.learn(cats,if(it==0)"gaming" else "music")}
    result["categoryPenalty"]=listOf("Music","Gaming","People & Blogs","Education").map{NeuroCategories.factor(cats,ChannelCategory(NeuroCategories.idOf(it)!!,1.0))}
    val brain=UserBrain(globalVector=profile,recentVector=recent,shortsVector=shortVector,totalInteractions=events.size)
    result["persona"]=getPersona(brain).name
    result["queries"]=NeuroDiscovery(NeuroTopicCatalog.TOPIC_CATEGORIES,tokenizer).generateQueries(brain,replayClock,personaProvider=::getPersona).map{it.query}
    val queries=listOf("guitar","linux","chess","astronomy","piano")
    result["rotation"]=NeuroScoring.rotateQueries(queries,listOf(setOf("guitar"))) {tokenizer.tokenize(it).toSet()}
    val params=ScoringParams(brain,emptySet(),ContentVector(),0.8,0.0,0.2,true,false,0.0,emptySet(),emptyList(),0,emptyMap(),emptyMap(),emptyList(),4,replayClock)
    val scored=inputs.take(4).mapIndexed{i,v->ScoredVideo(v,NeuroScoring.scoreCandidate(v,vectors[i],params),vectors[i])}.toMutableList()
    result["scores"]=scored.map{it.score}
    result["order"]=NeuroScoring.applySmartDiversity(scored,tokenizer).map{it.id}
    result["signals"]=listOf(1L,1000L,1999L,2000L,9999L,10000L,14999L,15000L,18000L,36000L,54000L,60000L).map{ t->
        mapOf("ms" to t,"regular" to (watchSignalFor(t,60000)?.type?.name?:"NONE"),
        "exit" to (ShortWatchClassifier.classifyAbandon(t,60000,0)?.interaction?.name?:"NONE"),
        "terminal" to ShortWatchClassifier.classify(t,60000,0).interaction.name)
    }
    val history=mapOf("a" to FeedEntry(replayClock,2),"b" to FeedEntry(replayClock,1))
    result["recount"]=listOf(0L,60000L,1799999L,1800000L,3600000L).map { elapsed ->
        FeedImpressionLedger.countable(listOf("a","a","c"),history,replayClock+elapsed)
    }
    result["gate"]=NeuroScoring.applySeenGate(inputs,history,replayClock){it.id}.map{it.id}
    result["pagination"]=(1..HOME_PREFETCH_EMPTY_PAGE_RETRIES).flatMap { attempt ->
        listOf(true,false).flatMap { failed -> listOf(0,1,3,4,8).map { n ->
            val outcome=loadMoreOutcome(n,attempt==HOME_PREFETCH_EMPTY_PAGE_RETRIES,failed)
            mapOf("attempt" to attempt,"failed" to failed,"n" to n,"outcome" to outcome.name,"step" to nextLoadMoreStep(outcome,attempt).name)
        } }
    }
    val subjects=inputs.mapIndexed { i,v -> v.id to if(i<5) setOf("a") else if(i<9) setOf("b") else emptySet() }.toMap()
    result["spacing"]=listOf(1,10).flatMap { gap -> listOf(0,2).map { exempt ->
        val order=spaceBySubject(inputs,{subjects.getValue(it.id)},gap,listOf("B"),listOf(setOf("a"),setOf("a")),exempt)
        mapOf("keys" to subjects,"gap" to gap,"exempt" to exempt,"order" to order.map{it.id})
    } }
    result["shortPager"]=kotlinx.coroutines.runBlocking {
        val bench=ShortsFeedBenchmark(seed=7L)
        val pager=ShortsFeedPager(bench.sources,bench.engine,bench.context,nowMillis={replayClock})
        List(30) { index ->
            val offers=mutableListOf<Map<String,String>>()
            captureOffer={lane,reels->reels.forEach { offers.add(mapOf("lane" to lane.name,"id" to it.id,"channel" to it.channelId)) }}
            val page=if(index==0) pager.open(null) else pager.nextPage()
            captureOffer=null
            bench.shown.addAll(page.map{it.id})
            mapOf("offers" to offers,"ids" to page.map{it.id})
        }
    }
    result["lanes"]=listOf(0,7,40).flatMap{ size->listOf(0,100).flatMap { count->listOf(false,true).map { subs->
        val mix=HomeLaneYield(mapOf(FeedSource.SUBS to 200.0,FeedSource.RELATED to 120.0,FeedSource.DISCOVERY to 100.0),mapOf(FeedSource.SUBS to 10.0,FeedSource.RELATED to 20.0,FeedSource.DISCOVERY to 4.0)).mix()
        val s=if(subs) 1 else 0
        val home=assembleHomeFeed(HomeFeedLanes(emptyList(),emptyList(),emptyList(),if(subs)inputs.take(3)else emptyList(),inputs.drop(4),emptyList(),emptyList(),emptySet(),inputs.drop(1).take(4),emptyList(),emptyMap(),emptyList(),0,0,0),emptySet(),s,count,size,mix)
        val q=shortsFeedQuotas(size,ShortsFeedProfile(if(subs)setOf("X")else emptySet(),count==0))
        val pools=ShortsFeedLane.entries.associateWith{ lane->inputs.filterIndexed{ i,_->i%4==lane.ordinal }.map{ShortsLaneItem(it,lane)}}
        val shorts=assembleShortsPage(pools,q,size,ShortsFeedFilters(watchedIds=setOf("e")),emptySet(),listOf("A"))
        mapOf("size" to size,"count" to count,"subs" to subs,"home" to home.videos.map{it.id},"homeQuota" to home.quotas,
            "shortQuota" to q,"shorts" to shorts.page.map{it.short.id},"consumed" to shorts.consumed.sorted())
    }}}
    val fit = FeedTasteProfile(3600,setOf("guitar"))
    val fitVideos = inputs.mapIndexed { i,v ->
        v.copy(title=if(i%2==0) v.title+" compilation" else v.title,duration=i*900)
    }
    result["fit"] = mapOf("videos" to fitVideos, "order" to demoteByFit(fitVideos,fit).map{it.id},
        "penalties" to fitVideos.map{feedFitPenalty(it,fit)})
    // A full page, with distinct channels and enough supply for quota changes to matter.
    val full = listOf(FeedSource.SUBS,FeedSource.DISCOVERY,FeedSource.RELATED).associateWith { lane ->
        (1..40).map { i ->
            val id=lane.name+i
            Video(id,id,"title",id,600,uploadDate="10 days ago",timestamp=replayClock-864000000L)
        }
    }
    result["fullPages"]=listOf(HomeLaneMix.NEUTRAL,HomeLaneYield(
        mapOf(FeedSource.SUBS to 300.0,FeedSource.RELATED to 500.0,FeedSource.DISCOVERY to 300.0),
        mapOf(FeedSource.SUBS to 30.0,FeedSource.RELATED to 90.0,FeedSource.DISCOVERY to 12.0)).mix()).map { mix ->
        val lanes=kotlinx.coroutines.runBlocking {
            buildHomeFeedLanes(full.getValue(FeedSource.SUBS),full.getValue(FeedSource.DISCOVERY),emptyList(),
                full.getValue(FeedSource.RELATED).mapIndexed{i,v->GraphCandidate(v,"seed",1.0,i,"cluster",40,1)},
                emptyList(),emptySet(),FeedExclusions.NONE,{false},taste=fit,now=replayClock,freshSlotTarget=3,
                subAvatarMap=emptyMap(),rank={it},laneMix=mix)
        }
        val page=assembleHomeFeed(lanes,emptySet(),20,200,laneMix=mix)
        val ordered=rhythmBySource(page.videos,{it.id.startsWith("SUBS")},
            {v->full.keys.first{v.id.startsWith(it.name)}},page.freshAdded,true,FIRST_PAGE_MIN_SIZE)
        mapOf("lanes" to mapOf("SUBS" to lanes.bestSubs.map{it.id},"DISCOVERY" to lanes.bestDiscovery.map{it.id},
                "RELATED" to lanes.bestRelated.map{it.id}),
            "mix" to page.videos.map{it.id},"order" to ordered.map{it.id})
    }
    val music=MusicBrain()
    result["music"]=listOf(0.14,0.15,0.50,0.90,1.0).mapIndexed{i,frac->
        val prev=listOf(0.0,0.14,0.15,0.50,0.90)[i]
        val signal=MusicSignal("x","UCArtist","Artist","Jazz",frac)
        val counted=MusicBrainLearn.applyMusicSignal(music,signal,MusicBrainLearn.newlyCrossed(prev,frac),replayClock,null)
        mapOf("fraction" to frac,"counted" to counted,"plays" to music.totalPlays,"affinity" to (music.artistAffinity["UCArtist"]?.score?:0.0),"rotation" to (music.recentRotation["UCArtist"]?:0.0),"appetite" to music.discoveryAppetite)
    }
    val songs=List(7){i->MusicRankInput("song000000"+i,listOf("A","B","A","C","D","A","E")[i],if(i%2==0)"Jazz" else "Soul")}
    val playOrder=listOf(0,1,2,0,3,0)
    val brainMusic=MusicBrain()
    var last:String?=null
    playOrder.forEachIndexed { i,index ->
        val item=songs[index]
        val sig=MusicSignal(item.trackId,item.artistKey,item.artistKey,item.genre,0.95,title=item.trackId)
        MusicBrainLearn.applyMusicSignal(brainMusic,sig,MusicBrainLearn.newlyCrossed(0.0,0.95),replayClock-600000L+i*90000L,last)
        last=item.artistKey
    }
    result["radio"]=listOf("quick_picks","radio","discover").map{MusicBrainRanker.rank(brainMusic,songs,it,replayClock).map{songs[it].trackId}}
    result["daily"]=MusicBrainMixes.dailyMixes(brainMusic,replayClock,8).map{it.seedTrackIds}
    result["graph"]=brainMusic.artistCooc
    result["heavy"]=MusicBrainRanker.heavyRotation(brainMusic,replayClock,10)
    MusicBrainLearn.recordArtistRelated(brainMusic,"A",listOf("A","B","B","","D"))
    MusicBrainLearn.setFavouriteArtist(brainMusic,"UCNew","New artist",true)
    brainMusic.backfilled=true
    val store=MusicBrainStorage(android.content.Context())
    val bytes=java.io.ByteArrayOutputStream()
    kotlinx.coroutines.runBlocking {
        store.save(brainMusic)
        store.exportToStream(bytes)
        check(store.importFromStream(bytes.toByteArray().inputStream()).toSerializable()==brainMusic.toSerializable())
    }
    result["musicBackup"]=bytes.toString("UTF-8")
    result["musicTaste"]=MusicBrainProfile.tasteProfile(brainMusic,replayClock)
    val played=List(40){i->LivePlay(NeuroTitleVectors.unpack(NeuroTitleVectors.pack(embeddings.vector(inputs[i%3].title)!!))!!,replayClock-i*86400000L)}
    val live=NeuroLiveInterests(played)
    result["live"]=inputs.map{v->embeddings.vector(v.title)?.let{live.liveness(it)}}
    val graphSeeds=inputs.take(6).mapIndexed{i,v->
        GraphSeedInput(v.id,v.title,v.channelId,when(i){1->GraphSeedSource.LIKED;4->GraphSeedSource.PLAYLIST;else->GraphSeedSource.WATCH_HISTORY},1.0,replayClock-i*86400000L,v.duration,listOf(35.0,0.0,69.0,90.0,0.0,85.0)[i],v.isShort)
    }
    result["seedWeights"]=graphSeeds.map{GraphSeedSelector.scoreSeed(it,replayClock)}
    result["graphSeeds"]=GraphSeedSelector.select(graphSeeds,4,replayClock)
    val shortSeeds=inputs.take(6).mapIndexed{i,v->ShortsSeedInput(v.id,v.channelId,ShortsSeedSource.WATCHED,replayClock-i*86400000L,listOf(60.0,59.9,95.0,85.0,91.0,70.0)[i])}
    result["shortSeeds"]=ShortsSeedSelector.select(shortSeeds,3,replayClock,cooldownIds=setOf("e"))
    val testRandom=kotlin.random.Random(7)
    result["randomDraws"]=List(8){testRandom.nextInt(2)}
    replayRandom=kotlin.random.Random(7)
    val established=UserBrain(totalInteractions=340,globalVector=ContentVector(mapOf("guitar" to 0.8,"linux" to 0.5,"jazz" to 0.4,"chess" to 0.3)),preferredTopics=setOf("guitar","linux"))
    result["establishedQueries"]=NeuroDiscovery(NeuroTopicCatalog.TOPIC_CATEGORIES,tokenizer).generateQueries(established,replayClock,personaProvider=::getPersona).map{it.query}
    val groups=NeuroClusters.buildClusters(established.interests.topics,emptyMap(),emptyMap(),NeuroTopicCatalog.TOPIC_CATEGORIES,tokenizer::keyOf)
    result["tasteTopics"]=tasteTopics(established,12,established.preferredTopics,tokenizer::specificity).map { it.id }
    result["tasteGroups"]=tasteGroups(established,groups,established.preferredTopics,tokenizer::specificity,8).map{g->g.members.map{it.id}}
    replayRandom = kotlin.random.Random(7)
    val learned = linkedMapOf<Int,ContentVector>()
    captureLearning = { index, vector -> if(index < 12 || index in listOf(20,21,40,41,58,59,60,61,100,101,200,201,298,299)) learned[index]=vector }
    val fixture = HomeReplayFixtures.techViewer(replayClock)
    captureLearning = null
    val snapshot = fixture.snapshot
    val json = Json { encodeDefaults=true }
    val trace = linkedMapOf<String,Any>()
    trace["snapshot"]=com.google.gson.JsonParser.parseString(json.encodeToString(snapshot))
    trace["training"]=(0 until 150).map { NeuroLearningBenchmark.tech(it) }
    trace["checkpoints"]=learned
    val scores=linkedMapOf<String,Double>()
    val homeVectors=linkedMapOf<String,ContentVector>()
    replayScores={ entries -> entries.forEach { (v,x,score) -> scores[v.id]=score; homeVectors[v.id]=x } }
    captureHome={ lanes,mix ->
        trace["lanes"]=mapOf("pins" to lanes.pinnedFresh,"subs" to lanes.bestSubs,"discovery" to lanes.bestDiscovery,
                "memory" to lanes.bestMemory,"related" to lanes.bestRelated).mapValues { (_,videos)-> videos.map{it.id} }
        trace["order"]=mix.videos.map{it.id}
    }
    val metrics=HomeReplay.replay(snapshot,fixture.labels,replayClock)
    trace["scores"]=scores
    trace["features"]=homeVectors
    replayScores=null
    captureHome=null
    val chipEngine=NeuroLearningBenchmark.engine(HomeReplay.brainOf(snapshot),NeuroLearningBenchmark.NO_JITTER)
    trace["chips"]=kotlinx.coroutines.runBlocking { chipEngine.interestChips(replayClock) }
    trace["masses"]=kotlinx.coroutines.runBlocking { chipEngine.getBrainSnapshot().interestChips.masses }
    val chipClusters=listOf(
        NeuroClusters.TopicCluster("piano",listOf("piano","piano lesson"),0.4),
        NeuroClusters.TopicCluster("guitar",listOf("guitar","guitar blues"),0.3),
        NeuroClusters.TopicCluster("chess",listOf("chess","chess opening"),0.2),
        NeuroClusters.TopicCluster("basketball",listOf("basketball","basketball drills"),0.1))
    var prior=InterestChipSet()
    result["chipTrace"]=listOf(0.0,0.2,0.4,0.4).mapIndexed { i,change ->
        val clusters=chipClusters.map { if(it.representative=="piano") it.copy(mass=it.mass+change) else it }
        val groups=InterestChips.groups(clusters,{true}) { if(it.representative in setOf("guitar","piano")) "music" else null }
        prior=InterestChips.stable(prior,groups,replayClock+listOf(0,1,2,26)[i]*3600000L)
        mapOf("set" to prior,"chips" to InterestChips.chips(prior,groups))
    }
    trace["negative"]=kotlinx.coroutines.runBlocking {
        val engine=NeuroLearningBenchmark.engine(HomeReplay.brainOf(snapshot),NeuroLearningBenchmark.NO_JITTER)
        val store=NeuroStorage(android.content.Context())
        List(3){ index ->
            val clip=NeuroLearningBenchmark.tech(index)
            engine.markNotInterested(clip)
            val after=engine.getBrainSnapshot()
            val saved=with(store) { after.toSerializable() }
            mapOf("patterns" to saved.rejectionPatterns,"global" to saved.global,"recent" to saved.recentVector,
                "channels" to saved.suppressedChannels,"videos" to saved.suppressedVideoIds,
                "time" to after.timeVectors.getValue(TimeBucket.current()),"scores" to saved.channelScores,
                "penalties" to listOf(0,15,30,60,90).map { days ->
                    NeuroScoring.calculateRejectionPatternPenalty(learned.getValue(0),after.rejectionPatterns,replayClock+days*86400000L)
                })
        }
    }
    println(metrics.render(fixture.name))
    File("Tests/FlowHome.json").writeText(GsonBuilder().disableHtmlEscaping().setPrettyPrinting().create().toJson(trace)+"\n")
    File("Tests/FlowReference.json").writeText(GsonBuilder().disableHtmlEscaping().setPrettyPrinting().create().toJson(result)+"\n")
}

private fun exportVocabulary(t: NeuroTokenizer) {
    fun field(name:String):Any {
        val holder = listOf(t,NeuroTokenizer.Companion).first { o -> o.javaClass.declaredFields.any{it.name==name} }
        return holder.javaClass.getDeclaredField(name).apply{isAccessible=true}.get(holder)
    }
    val zipf=mutableMapOf<String,Int>()
    val translations=sortedMapOf<String,String>()
    val langs=listOf("en","fr","de","es","it","pt","ru","ar","cs","et","fa","id","pl","tr","uk","vi","zh")
    val vocab=t.curatedWords + t.lemmas.keys + langs.flatMap{NeuroSpecificity.words(it).keys}
    vocab.sorted().forEach { w ->
        val key=t.keyOf(w)
        if(key!=w) translations[w]=key
    }
    NeuroSpecificity.words("en").forEach{(word,n)->zipf.merge(t.keyOf(word),n,::maxOf)}
    val results=linkedMapOf(
        "han" to File(System.getenv("FLOW_FOLD")).readLines().filter{it.length==2 && !it.startsWith("#")}.associate{it[0].toString() to it[1].toString()},
        "keys" to translations, "zipf" to zipf.toSortedMap(),"lemmas" to t.lemmas,
        "unstemmed" to NeuroStemmer::class.java.getResourceAsStream("/neuro/keys/unstemmed.txt")!!.bufferedReader().readLines().map{it.trim()}.filter{it.isNotEmpty() && !it.startsWith("#")},
        "otherLatin" to NeuroStemmer.OtherLatinLanguages, "otherCyrillic" to NeuroStemmer.OtherCyrillicLanguages,
        "stop" to t.baseStopWords.sorted(), "never" to NeuroKeySpec.NEVER_ALONE,
        "language" to mapOf(
            "functions" to NeuroLanguages.FunctionWords, "own" to NeuroLanguages.OwnLetterSets,
            "uk" to NeuroLanguages.UkrainianWords, "french" to NeuroLanguages.FrenchElisions,
            "shared" to NeuroLanguages.SharedElisions, "italian" to NeuroLanguages.ItalianElisions,
            "persian" to NeuroLanguages.PERSIAN_LETTERS, "urdu" to NeuroLanguages.URDU_LETTERS,
            "ukrainian" to NeuroLanguages.UKRAINIAN_LETTERS, "other" to NeuroLanguages.OTHER_CYRILLIC_LETTERS,
            "vi" to NeuroLanguages.VIETNAMESE_LETTERS,
            "lists" to (langs+NeuroLanguages.FunctionWords.keys+listOf("ja","hi","ko")).distinct().associateWith{t.stopList(it).sorted()}
        ),
        "broad" to NeuroScoring::class.java.getDeclaredField("REJECTION_BROAD_TOPICS").apply { isAccessible=true }.get(NeuroScoring),
        "short" to NeuroText.SHORT_TOPICS, "expressions" to NeuroKeySpec.EXPRESSIONS,
        "phrases" to (t.compoundTerms+NeuroKeySpec.EXPRESSION_KEYS+NeuroTopicCatalog.TOPIC_CATEGORIES.flatMap{it.topics}.map{t.tokenize(it).joinToString(" ")}).sorted(),
        "formats" to NeuroFormats.SURFACES, "channels" to (NeuroLanguages.channelTopics+(field("alwaysTopical") as Set<*>).filterIsInstance<String>()).sorted(),
        "fast" to t.highPacingWords, "slow" to t.lowPacingWords,
        "sponsor" to t.sponsorLinePatterns, "spam" to field("tagSpamWords"), "domains" to field("domainDisambiguation"),
        "categories" to NeuroTopicCatalog.TOPIC_CATEGORIES.associate{it.name to it.topics},
        "noise" to vocab.filter{t.isNoiseTopic(it)}.sorted()
    )
    File("Tuba/FlowVocabulary.json").writeText(GsonBuilder().disableHtmlEscaping().create().toJson(results)+"\n")
}
