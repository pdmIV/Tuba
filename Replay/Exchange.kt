// Synthetic round trip for Tuba and Flow Android Client https://github.com/Flow-Tube/Flow
// Copyright (C) 2025-2026 Flow | A-EDev. GPL-3.0-only.
import io.github.aedev.flow.data.recommendation.*
import io.github.aedev.flow.data.recommendation.music.*
import kotlinx.serialization.json.*
import java.io.File

fun main() {
    val json = Json { ignoreUnknownKeys = true }
    fun fixture(name:String) = json.parseToJsonElement(File("Tests/$name.json").readText()).jsonObject
    fun brain(obj:JsonElement) = json.decodeFromJsonElement<NeuroStorage.SerializableBrain>(obj).toUserBrain()
    val before = brain(fixture("FlowHome").getValue("snapshot").jsonObject.getValue("brain"))
    val after = brain(json.parseToJsonElement(File(".build/swift-video.json").readText()))
    val video = NeuroStorage(android.content.Context())
    with(video) {
        val original = json.encodeToJsonElement(before.toSerializable()).jsonObject
        val copy = json.encodeToJsonElement(after.toSerializable()).jsonObject
        val changes = (original.keys + copy.keys).filter { original[it] != copy[it] }
        check(changes.isEmpty()) { "Video fields changed: $changes" }
    }
    val music = MusicBrainStorage(android.content.Context())
    kotlinx.coroutines.runBlocking {
        val original = music.importFromStream(fixture("FlowReference").getValue("musicBackup").jsonPrimitive.content.byteInputStream())
        val copy = File(".build/swift-music.json").inputStream().use { music.importFromStream(it) }
        check(original.toSerializable() == copy.toSerializable()) { "Music fields changed" }
    }
    println("Both Swift exports match the synthetic profiles after Kotlin import.")
}
