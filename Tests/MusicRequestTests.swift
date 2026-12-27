import XCTest
@testable import Tuba

final class MusicRequestTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func imported() -> FlowMusic {
        var model = FlowMusic()
        model.mergeSpotifyPlays([SpotifyPlayEvent(artist: "Tame Impala", track: "Let It Happen",
                                                  playedAt: now, msPlayed: 180000)], now: now)
        return model
    }

    func testImpressionsAndRelatedLearningKeepRequestStable() {
        var model = imported()
        for surface in FlowMusic.Surface.allCases {
            let request = MusicRequest(surface: surface, personal: true, seed: "", model: model)
            model.markShown([surface.rawValue], now: now)
            model.recordRelated(for: Clip(id: "a", title: "Song", channel: "Tame Impala - Topic"),
                                related: [Clip(id: "b", title: "Track", channel: "Neighbor - Topic")])
            XCTAssertEqual(request, MusicRequest(surface: surface, personal: true, seed: "", model: model))
            XCTAssertNotEqual(request, MusicRequest(surface: surface, personal: true, seed: "", model: FlowMusic()))
        }
    }

    func testRadioUsesImportedSongsAndArtistOnEveryPage() {
        let model = imported()
        for seed in ["", "Tame Impala"] {
            let request = MusicRequest(surface: .radio, personal: true, seed: seed, model: model)
            for depth in 0...2 {
                let sources = request.sources(model: model, rotation: 0, depth: depth)
                XCTAssertEqual(sources.first?.feed, .search("Tame Impala Let It Happen official audio"))
                XCTAssertTrue(sources.allSatisfy { $0.artist == "Tame Impala" })
                XCTAssertFalse(sources.contains { $0.accepts(Clip(id: "a", title: "Radio (Official Audio)", channel: "Other")) })
                XCTAssertTrue(sources.contains { $0.accepts(Clip(id: "b", title: "Radio", channel: "Tame Impala - Topic")) })
                XCTAssertTrue(sources.contains { $0.accepts(Clip(id: "c", title: "Tame Impala - Let It Happen (Official Audio)", channel: "Label")) })
                XCTAssertTrue(sources.contains { $0.accepts(Clip(id: "d", title: "Song (Official Video)", channel: "TameImpalaVEVO")) })
            }
        }
    }

    func testRadioUsesMatchingLocalSeedAndRespectsOptOut() {
        var model = imported()
        let song = Clip(id: "abcdefghijk", title: "Song", channel: "Tame Impala - Topic")
        model.tracks[song.id] = song
        let radio = MusicRequest(surface: .radio, personal: true, seed: "Tame Impala", model: model)
        XCTAssertEqual(radio.radioSeeds(model: model, matches: [], rotation: 0), [song])
        let publicMix = MusicRequest(surface: .radio, personal: false, seed: "Tame Impala", model: model)
        XCTAssertEqual(publicMix.seed, "")
        XCTAssertTrue(publicMix.radioSeeds(model: model, matches: [song], rotation: 0).isEmpty)
        XCTAssertEqual(publicMix.sources(model: model, rotation: 0).map(\.feed), [.search("top songs official audio")])
    }

    func testRadioBalancesArtistsAndRejectsDuplicateOrExcludedSeeds() {
        var model = imported()
        model.mergeSpotifyArtists([("Neighbor",0.8,now),("Third",0.7,now)],now:now)
        let first = Clip(id:"aaaaaaaaaaa",title:"Song",channel:"Tame Impala - Topic")
        let copy = Clip(id:"bbbbbbbbbbb",title:"Song",channel:first.channel)
        let second = Clip(id:"ccccccccccc",title:"Another",channel:first.channel)
        let hidden = Clip(id:"ddddddddddd",title:"Hidden",channel:first.channel)
        let neighbor = Clip(id:"eeeeeeeeeee",title:"Other",channel:"Neighbor - Topic")
        let third = Clip(id:"fffffffffff",title:"Third Song",channel:"Third - Topic")
        let candidates = [hidden,first,copy,second,neighbor,third]
        let mix = MusicRequest(surface:.radio,personal:true,seed:"",model:model)
        let seeds = mix.radioSeeds(model:model,matches:candidates,rotation:0) { $0.id != hidden.id }
        XCTAssertEqual(Set(seeds.map(\.id)),Set([first.id,neighbor.id,third.id]))
        let artist = MusicRequest(surface:.radio,personal:true,seed:"Tame Impala",model:model)
        XCTAssertEqual(artist.radioSeeds(model:model,matches:candidates,rotation:0) { $0.id != hidden.id },[first,second])
    }

    func testRadioVotesCountDistinctSourcesAndLiftSharedSongs() {
        let solo = Clip(id:"one",title:"Solo",channel:"A - Topic")
        let shared = Clip(id:"two",title:"Shared",channel:"B - Topic")
        let alternate = Clip(id:"three",title:"Shared",channel:shared.channel)
        let other = Clip(id:"four",title:"Different",channel:shared.channel)
        var votes = FlowMusic.RadioConsensus()
        votes.record(shared,from:"first")
        votes.record(alternate,from:"first")
        XCTAssertEqual(votes.bonus(shared),0)
        votes.record(other,from:"second")
        XCTAssertTrue(votes.bonus(other) > 0)
        votes.record(alternate,from:"second")
        XCTAssertTrue(votes.bonus(shared) > votes.bonus(other))
        let model = FlowMusic()
        XCTAssertEqual(model.mix([solo,shared],surface:.radio,now:now,radio:votes).first,shared)
        XCTAssertEqual(model.mix([solo,shared],surface:.quick,now:now,radio:votes).first,solo)
    }

    func testPrivateModeIsolatesAndClearsCache() {
        let model = imported()
        let publicNormal = MusicRequest(surface: .quick, personal: false, seed: "", model: model, privateMode: false)
        let publicPrivate = MusicRequest(surface: .quick, personal: false, seed: "", model: model, privateMode: true)
        XCTAssertNotEqual(publicNormal, publicPrivate)

        let personalNormal = MusicRequest(surface: .radio, personal: true, seed: "Tame Impala", model: model, privateMode: false)
        let personalPrivate = MusicRequest(surface: .radio, personal: true, seed: "Tame Impala", model: model, privateMode: true)
        XCTAssertFalse(personalPrivate.personal)
        XCTAssertFalse(personalPrivate.hasSeeds)
        XCTAssertEqual(personalPrivate.seed, "")

        var cache = MusicRequestCache<String>(capacity: 4)
        cache.activate(publicNormal, initial: "normal")
        cache.activate(personalNormal, initial: "personal")
        XCTAssertEqual(cache[publicNormal], "normal")
        XCTAssertEqual(cache[personalNormal], "personal")

        cache.activate(publicPrivate, initial: "private")
        XCTAssertNil(cache[publicNormal])
        XCTAssertNil(cache[personalNormal])
        XCTAssertEqual(cache[publicPrivate], "private")

        cache.activate(publicNormal, initial: "reloaded")
        XCTAssertNil(cache[publicPrivate])
        XCTAssertEqual(cache[publicNormal], "reloaded")
    }

    func testMusicRequestCacheBoundsMemoryWithLRU() {
        let model = imported()
        let first = MusicRequest(surface: .quick, personal: false, seed: "", model: model)
        let second = MusicRequest(surface: .radio, personal: false, seed: "", model: model)
        let third = MusicRequest(surface: .discover, personal: false, seed: "", model: model)

        var cache = MusicRequestCache<Int>(capacity: 2)
        cache.activate(first, initial: 1)
        cache.activate(second, initial: 2)
        cache.activate(first, initial: 99) // Refreshes recency without overwriting value.
        XCTAssertEqual(cache[first], 1)

        cache.activate(third, initial: 3)
        XCTAssertEqual(cache[first], 1)
        XCTAssertNil(cache[second])
        XCTAssertEqual(cache[third], 3)
    }
}
