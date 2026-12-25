//
//  MetadataFormattingTests.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import SwiftUI
import XCTest
@testable import SimpleAudioEncoder

/// 保存してある MusicBrainz の応答を使い、整形の依頼・部品の検査・好みの設定どおりの組み立てを確かめる
final class MetadataFormattingTests: XCTestCase {
    private typealias Parts = FormattedParts
    
    private let kocsis = Parts.Performer(name: "Zoltán Kocsis", surname: "Kocsis", role: .soloist)
    private let deWaart = Parts.Performer(name: "Edo de Waart", surname: "de Waart", role: .conductor)
    private let sanFrancisco = Parts.Performer(name: "San Francisco Symphony", surname: "San Francisco Symphony", role: .orchestra)
    
    // MARK: - 依頼と応答
    
    func testRequestDescribesEveryRow() throws {
        let request = try zinmanRequest()
        let data = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(request.dataJSON().utf8)) as? [String: Any])
        let tracks = try XCTUnwrap(data["tracks"] as? [[String: Any]])
        XCTAssertEqual(tracks.map { $0["row"] as? Int }, Array(1...10))
        let works = (tracks[0]["release"] as? [String: Any])?["works"] as? [String]
        XCTAssertEqual(works, [#"Trois poèmes du "Livre de la Jungle", op. 18: I. Berceuse phoque"#])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(request.responseSchema))
    }
    
    func testInstructionFollowsLanguageSettings() throws {
        let request = try zinmanRequest()
        func instruction(_ change: (inout FormattingPreferences) -> Void, system: String = "Japanese") -> String {
            var preferences = FormattingPreferences()
            change(&preferences)
            return request.systemInstruction(preferences: preferences, systemLanguage: system)
        }
        let standard = instruction { _ in }
        XCTAssertTrue(standard.contains("Op.125"))
        XCTAssertTrue(standard.contains(#"Genre: Write in English. Use "Classical""#))
        XCTAssertTrue(standard.contains("Write in English."))
        XCTAssertFalse(standard.contains("Japanese"))
        XCTAssertTrue(instruction { $0.titleLanguage = .original }.contains("Use the original language"))
        XCTAssertTrue(instruction { $0.titleLanguage = .system }.contains("Write in Japanese. If the input"))
        XCTAssertTrue(instruction { $0.nameLanguage = .system }.contains("Write in Japanese, using"))
        XCTAssertTrue(instruction { $0.genreLanguage = .system }.contains("Genre: Write in Japanese"))
        XCTAssertEqual(instruction({ $0.titleLanguage = .system; $0.nameLanguage = .system; $0.genreLanguage = .system }, system: "English"), standard)
    }
    
    func testResponseIsReadAsParts() throws {
        let text = """
        ```json
        {"album":{"composers":["Koechlin"],"title":"The Jungle Book","label":"RCA"},"tracks":[{"row":1,"isClassical":true,
        "work":"W","movementNumber":0,"movement":"","composers":[],"performers":[{"name":"A","surname":"A","role":"ensemble"}],"genre":"Classical"}]}
        ```
        """
        XCTAssertEqual(try AIFormattingService.extractParts(from: text).tracks[0].performers[0].role, .ensemble)
        XCTAssertThrowsError(try AIFormattingService.extractParts(from: "{}"))
        XCTAssertThrowsError(try AIFormattingService.extractParts(from: "no"))
    }
    
    // MARK: - 検査
    
    func testWrongRowsAreRejected() throws {
        let request = try kocsisRequest()
        var parts = kocsisParts()
        parts.tracks[1].row = 1
        XCTAssertThrowsError(try FormattedMetadataValidator.validate(parts, for: request))
        parts.tracks.removeLast()
        XCTAssertThrowsError(try FormattedMetadataValidator.validate(parts, for: request))
    }
    
    func testMadeUpNumbersAreReverted() throws {
        let request = try kocsisRequest()
        XCTAssertEqual(try FormattedMetadataValidator.validate(kocsisParts(), for: request), .init(parts: kocsisParts(), revertedNotes: []))
        
        var parts = kocsisParts()
        parts.tracks[0].work = "Piano Concerto No.3 in D minor, Op.31"
        parts.tracks[1].movementNumber = 5
        parts.album.title = "Piano Concertos Nos.3 & 5"
        let result = try FormattedMetadataValidator.validate(parts, for: request)
        XCTAssertEqual(result.revertedNotes.count, 2)
        XCTAssertEqual(result.parts.tracks[0].work, "Piano Concerto no. 3 in D minor: I. Allegro ma non tanto")
        XCTAssertEqual(result.parts.tracks[0].movementNumber, 0)
        XCTAssertEqual(result.parts.tracks[1].movementNumber, 2, "盤の情報にある楽章番号を使う")
        XCTAssertEqual(result.parts.album.title, "Piano Concertos 3 & 4")
        // 言葉で書かれた数は、数字に直してもよい
        var spelled = try zinmanParts()
        spelled.tracks[0].work = "3 Poems, Op.18"
        XCTAssertEqual(try FormattedMetadataValidator.validate(spelled, for: zinmanRequest()).revertedNotes, [])
    }
    
    // MARK: - 組み立て
    
    func testDefaultStyle() throws {
        let result = try assemble()
        XCTAssertEqual(result.album, "Rachmaninoff: Piano Concertos Nos.3 & 4")
        XCTAssertEqual(result.albumArtist, "Zoltán Kocsis")
        XCTAssertNil(result.catalogNumber)
        let track = try XCTUnwrap(result.resolvedTrack(atRow: 1))
        XCTAssertEqual(track.title, "Piano Concerto No.3 in D minor, Op.30: I. Allegro ma non tanto")
        XCTAssertEqual(track.artist, "Kocsis, de Waart, San Francisco Symphony")
        XCTAssertEqual(track.composer, "Sergei Rachmaninoff")
        XCTAssertEqual(track.conductor, "Edo de Waart")
        XCTAssertEqual(track.orchestra, "San Francisco Symphony")
        XCTAssertEqual(result.tracks.map(\.trackNumber), [1, 2, 3, 4, 5, 6])
        // 録音年は曲ごとに盤の情報から入れる
        let recorded = try kocsisRequest().release.release.media[0].tracks.map { $0.recordingYears.map { String($0.lowerBound) } }
        XCTAssertEqual((1...6).map { result.resolvedTrack(atRow: $0)?.year }, recorded)
    }
    
    func testTitleSettings() throws {
        func title(_ row: Int = 1, _ change: (inout FormattingPreferences) -> Void) throws -> String? {
            try assemble(change).resolvedTrack(atRow: row)?.title
        }
        let work = "Piano Concerto No.3 in D minor, Op.30"
        XCTAssertEqual(try title { $0.separator = .slash }, work + " / I. Allegro ma non tanto")
        XCTAssertEqual(try title { $0.separator = .hyphen }, work + " - I. Allegro ma non tanto")
        XCTAssertEqual(try title { $0.movementNumber = .arabic }, work + ": 1. Allegro ma non tanto")
        XCTAssertEqual(try title { $0.movementNumber = .words }, work + ": 1st Movement. Allegro ma non tanto")
        XCTAssertEqual(try title { $0.movementNumber = .none }, work + ": Allegro ma non tanto")
        XCTAssertEqual(
            try title { $0.spacesAfterAbbreviations = true },
            "Piano Concerto No. 3 in D minor, Op. 30: I. Allegro ma non tanto"
        )
        XCTAssertEqual(try assemble { $0.includesComposerInAlbum = false }.album, "Piano Concertos Nos.3 & 4")
    }
    
    func testTitleDetails() {
        func title(_ work: String, _ number: Int, _ movement: String, _ style: FormattingPreferences.MovementNumber = .roman) -> String {
            var preferences = FormattingPreferences()
            preferences.movementNumber = style
            return MetadataAssembler(preferences: preferences).title(
                Parts.Track(row: 1, isClassical: true, work: work, movementNumber: number, movement: movement,
                            composers: [], performers: [], genre: "")
            )
        }
        XCTAssertEqual(title("Requiem in D minor, K. 626", 14, "Lux aeterna"), "Requiem in D minor, K.626: XIV. Lux aeterna")
        XCTAssertEqual(title("Suite", 4, ""), "Suite: IV")
        XCTAssertEqual(title("Suite", 12, "Gigue", .words), "Suite: 12th Movement. Gigue")
        XCTAssertEqual(title("交響曲 第5番", 2, "Andante", .words), "交響曲 第5番: 第2楽章 Andante")
        XCTAssertEqual(title("Mr. 5 and BWV 1001", 0, ""), "Mr. 5 and BWV 1001", "略語でない語と、ピリオドのない略号は変えない")
    }
    
    func testPerformerSettings() throws {
        func names(_ selection: FormattingPreferences.PerformerSelection) throws -> [String?] {
            let result = try assemble { $0.artist = selection; $0.albumArtist = selection }
            return [result.resolvedTrack(atRow: 1)?.artist, result.albumArtist]
        }
        XCTAssertEqual(try names(.one), ["Zoltán Kocsis", "Zoltán Kocsis"])
        XCTAssertEqual(try names(.soloistsAndConductor), ["Kocsis, de Waart", "Kocsis, de Waart"])
        XCTAssertEqual(try names(.withEnsembles), Array(repeating: "Kocsis, de Waart, San Francisco Symphony", count: 2))
    }
    
    /// 一部の曲だけの歌手は、アルバムアーティストにしない
    func testAlbumArtistPerformsOnEveryTrack() throws {
        let request = try zinmanRequest()
        let parts = try zinmanParts()
        let standard = MetadataAssembler(preferences: .init()).assemble(parts, for: request)
        XCTAssertEqual(standard.albumArtist, "David Zinman")
        XCTAssertEqual(standard.resolvedTrack(atRow: 1)?.artist, "Vermillion, Zinman, Radio-Symphonie-Orchester Berlin, RIAS Kammerchor")
        XCTAssertEqual(standard.catalogNumber, "BVCC-8861")
        XCTAssertEqual(standard.comment, "my comment")
    }
    
    func testPerformersWithoutSoloistOrConductor() throws {
        func artist(_ performers: [Parts.Performer], isClassical: Bool = true, _ selection: FormattingPreferences.PerformerSelection) throws -> String? {
            var parts = kocsisParts()
            for index in parts.tracks.indices {
                parts.tracks[index].performers = performers
                parts.tracks[index].isClassical = isClassical
            }
            var preferences = FormattingPreferences()
            preferences.artist = selection
            return MetadataAssembler(preferences: preferences).assemble(parts, for: try kocsisRequest()).resolvedTrack(atRow: 1)?.artist
        }
        XCTAssertEqual(try artist([sanFrancisco], .one), "San Francisco Symphony")
        XCTAssertEqual(try artist([sanFrancisco], .soloistsAndConductor), "San Francisco Symphony")
        XCTAssertEqual(try artist([deWaart, sanFrancisco], .one), "Edo de Waart")
        // 弾き振りは 1 回だけ、同じ姓は正式な名前で載せる
        let both = Parts.Performer(name: "Zoltán Kocsis", surname: "Kocsis", role: .conductor)
        XCTAssertEqual(try artist([both, kocsis], .withEnsembles), "Zoltán Kocsis")
        let other = Parts.Performer(name: "Erika Kocsis", surname: "Kocsis", role: .soloist)
        XCTAssertEqual(try artist([kocsis, other], .withEnsembles), "Zoltán Kocsis, Erika Kocsis")
        // クラシック以外は元の順番のまま
        let queen = Parts.Performer(name: "Queen", surname: "Queen", role: .ensemble)
        let bowie = Parts.Performer(name: "David Bowie", surname: "Bowie", role: .soloist)
        XCTAssertEqual(try artist([queen, bowie], isClassical: false, .withEnsembles), "Queen, Bowie")
        XCTAssertEqual(try artist([queen, bowie], isClassical: false, .one), "Queen")
    }
    
    func testValueSettings() throws {
        let released = try assemble { $0.year = .release; $0.fillsCatalogNumber = true }
        XCTAssertEqual(released.year, "1985")
        XCTAssertEqual(released.catalogNumber, try kocsisRequest().release.release.labels.first?.catalogNumber)
        
        var current = AlbumMetadata.empty(trackCount: 6)
        current.album = "My Album"
        current.year = "1999"
        current.catalogNumber = "32CD 208"
        current.tracks[0].title = "My Title"
        let kept = try assemble(current: current)
        XCTAssertEqual(kept.album, "My Album")
        XCTAssertEqual(kept.year, "1999")
        XCTAssertEqual(kept.tracks[0].title, "My Title")
        XCTAssertTrue(kept.tracks[1].title.hasPrefix("Piano Concerto No.3"))
        
        let replaced = try assemble(current: current) { $0.replacesExistingValues = true; $0.fillsCatalogNumber = true }
        XCTAssertEqual(replaced.album, "Rachmaninoff: Piano Concertos Nos.3 & 4")
        XCTAssertNotEqual(replaced.resolvedTrack(atRow: 1)?.year, "1999")
        XCTAssertTrue(replaced.tracks[0].title.hasPrefix("Piano Concerto No.3"))
        XCTAssertEqual(replaced.catalogNumber, "32CD 208")
    }
    
    func testGenreIsKeptUnlessReplaced() throws {
        XCTAssertEqual(try assemble().genre, "Classical")
        var current = AlbumMetadata.empty(trackCount: 6)
        current.genre = "Piano"
        XCTAssertEqual(try assemble(current: current).genre, "Piano")
        XCTAssertEqual(try assemble(current: current) { $0.replacesExistingValues = true }.genre, "Classical")
    }
    
    func testUnknownYearIsLeftEmptyOrKept() throws {
        var request = try kocsisRequest()
        var release = request.release
        for index in release.release.media[0].tracks.indices { release.release.media[0].tracks[index].recordingYears = nil }
        request = .init(current: request.current, release: release, includesClassicalFields: true)
        XCTAssertNil(MetadataAssembler(preferences: .init()).assemble(kocsisParts(), for: request).resolvedTrack(atRow: 1)?.year)
        
        var current = request.current
        current.year = "1999"
        request = .init(current: current, release: release, includesClassicalFields: true)
        var preferences = FormattingPreferences()
        preferences.replacesExistingValues = true
        XCTAssertEqual(MetadataAssembler(preferences: preferences).assemble(kocsisParts(), for: request).year, "1999")
    }
    
    func testDiscNumbering() throws {
        let request = try zinmanRequest()
        let perDisc = MetadataAssembler(preferences: .init()).assemble(try zinmanParts(), for: request)
        XCTAssertEqual(perDisc.tracks.map(\.trackNumber), [1, 2, 3, 4, 5, 6, 7, 1, 2, 3])
        XCTAssertEqual(perDisc.tracks.map(\.discNumber), [1, 1, 1, 1, 1, 1, 1, 2, 2, 2])
        var preferences = FormattingPreferences()
        preferences.discNumbering = .continuous
        let continuous = MetadataAssembler(preferences: preferences).assemble(try zinmanParts(), for: request)
        XCTAssertEqual(continuous.tracks.map(\.trackNumber), Array(1...10))
        XCTAssertTrue(continuous.tracks.allSatisfy { $0.discNumber == nil })
    }
    
    // MARK: - 設定の保存
    
    func testPreferencesSurviveUnknownValues() throws {
        var preferences = FormattingPreferences()
        preferences.separator = .slash
        preferences.artist = .one
        preferences.replacesExistingValues = true
        preferences.genreLanguage = .system
        XCTAssertEqual(try JSONDecoder().decode(FormattingPreferences.self, from: JSONEncoder().encode(preferences)), preferences)
        let partial = try JSONDecoder().decode(FormattingPreferences.self, from: Data(#"{"separator":"?","artist":"one"}"#.utf8))
        XCTAssertEqual(partial.separator, .colon)
        XCTAssertEqual(partial.artist, .one)
    }
    
    // MARK: - 部品
    
    private func assemble(
        current: AlbumMetadata = .empty(trackCount: 6),
        _ change: (inout FormattingPreferences) -> Void = { _ in }
    ) throws -> AlbumMetadata {
        var preferences = FormattingPreferences()
        change(&preferences)
        return MetadataAssembler(preferences: preferences).assemble(kocsisParts(), for: try kocsisRequest(current: current))
    }
    
    private func request(_ id: String, durations: [TimeInterval], artist: String, current: AlbumMetadata) throws -> MetadataFormattingRequest {
        let directory = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let release = try MusicBrainzService.parseRelease(from: Data(contentsOf: directory.appendingPathComponent("details-\(id).json")))
        let clue = ReleaseClue(
            artistNames: [artist], albumTitle: nil, durations: durations,
            discNumbers: Array(repeating: nil, count: durations.count)
        )
        return MetadataFormattingRequest(
            current: current,
            release: try XCTUnwrap(ReleaseMatcher.identify(release, clue: clue)),
            includesClassicalFields: true
        )
    }
    
    private func kocsisRequest(current: AlbumMetadata = .empty(trackCount: 6)) throws -> MetadataFormattingRequest {
        try request("def35f06-3e95-4975-b9b9-32eaf5a20c1c", durations: [836.6, 595.293, 809.4, 561, 383.293, 531],
                    artist: "Zoltán Kocsis", current: current)
    }
    
    private func zinmanRequest() throws -> MetadataFormattingRequest {
        var current = AlbumMetadata.empty(trackCount: 10)
        current.catalogNumber = "BVCC-8861"
        current.comment = "my comment"
        return try request(
            "3563d90e-9ed2-467e-87d3-2dbb80a1c222",
            durations: [322.533, 197.44, 525.667, 298.44, 173.733, 1029.893, 414.773, 826.467, 554.907, 993.96],
            artist: "David Zinman", current: current
        )
    }
    
    private func kocsisParts() -> Parts {
        let movements = ["Allegro ma non tanto", "Intermezzo. Adagio", "Finale. Alla breve", "Allegro vivace", "Largo", "Allegro vivace"]
        return Parts(
            album: .init(composers: ["Rachmaninoff"], title: "Piano Concertos Nos. 3 & 4", label: "Philips"),
            tracks: movements.enumerated().map { index, movement in
                Parts.Track(
                    row: index + 1, isClassical: true,
                    work: index < 3 ? "Piano Concerto No. 3 in D minor, Op. 30" : "Piano Concerto No. 4 in G minor, Op. 40",
                    movementNumber: index % 3 + 1, movement: movement,
                    composers: [.init(name: "Sergei Rachmaninoff", surname: "Rachmaninoff")],
                    performers: [sanFrancisco, deWaart, kocsis], genre: "Classical"
                )
            }
        )
    }
    
    /// 1・2 曲目だけに歌手が入る、実際の盤と同じ構成
    private func zinmanParts() throws -> Parts {
        let common: [Parts.Performer] = [
            .init(name: "David Zinman", surname: "Zinman", role: .conductor),
            .init(name: "Radio-Symphonie-Orchester Berlin", surname: "Radio-Symphonie-Orchester Berlin", role: .orchestra)
        ]
        let singers: [Parts.Performer] = [
            .init(name: "RIAS Kammerchor", surname: "RIAS Kammerchor", role: .ensemble),
            .init(name: "Iris Vermillion", surname: "Vermillion", role: .soloist)
        ]
        return Parts(
            album: .init(composers: ["Koechlin"], title: "The Jungle Book", label: "RCA"),
            tracks: (1...10).map { row in
                Parts.Track(
                    row: row, isClassical: true, work: "Title", movementNumber: 0, movement: "",
                    composers: [.init(name: "Charles Koechlin", surname: "Koechlin")],
                    performers: common + (row <= 2 ? singers : []), genre: "Classical"
                )
            }
        )
    }
    
    /// macOS が英語のとき、「システムの言語」を英語と同じに見せても、保存した値は書き換えない
    func testHiddenSystemLanguageKeepsSavedValue() {
        var saved = FormattingPreferences.TitleLanguage.system
        let shown = Binding(get: { saved }, set: { saved = $0 }).showing(.system, as: .english)
        XCTAssertEqual(shown.wrappedValue, .english)
        shown.wrappedValue = .english
        XCTAssertEqual(saved, .system)
        shown.wrappedValue = .original
        XCTAssertEqual(saved, .original)
        shown.wrappedValue = .english
        XCTAssertEqual(saved, .english)
    }
}
