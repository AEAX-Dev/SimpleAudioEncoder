//
//  ReleaseIdentificationTests.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import XCTest
@testable import SimpleAudioEncoder

/// 保存してある MusicBrainz の応答と、実際のディスク 3 枚の曲の長さを使って、盤の特定を確かめる
final class ReleaseIdentificationTests: XCTestCase {
    private static let kocsis = "def35f06-3e95-4975-b9b9-32eaf5a20c1c"
    private static let schiff = "b2b5814b-1b02-4ed8-b0c2-43f9d8f2f8e3"
    private static let zinman = "3563d90e-9ed2-467e-87d3-2dbb80a1c222"
    
    private let kocsisClue = ReleaseClue(
        artistNames: ["Zoltán Kocsis"],
        albumTitle: "Rachmaninov: Piano Concerto No.3 & 4",
        durations: [836.6, 595.293, 809.4, 561, 383.293, 531],
        discNumbers: Array(repeating: nil, count: 6)
    )
    private let schiffClue = ReleaseClue(
        artistNames: ["András Schiff"],
        albumTitle: "Schubert: Piano Sonatas Vol.1",
        durations: [1017.333, 582.173, 686, 712.333, 472.84, 315, 425.507],
        discNumbers: Array(repeating: nil, count: 7)
    )
    private let zinmanClue = ReleaseClue(
        artistNames: ["David Zinman"],
        albumTitle: "Koechlin: The Jungle Book",
        durations: [322.533, 197.44, 525.667, 298.44, 173.733, 1029.893, 414.773, 826.467, 554.907, 993.96],
        discNumbers: Array(repeating: nil, count: 10)
    )
    
    // MARK: - 同定
    
    func testThreeDiscsMatchOnlyTheirOwnReleases() throws {
        let all = try loadReleases(prefix: "release-")
        XCTAssertEqual(all.count, 18)
        
        let kocsis = ReleaseMatcher.identify(all, clue: kocsisClue)
        XCTAssertEqual(kocsis.map(\.id), [Self.kocsis])
        XCTAssertEqual(ReleaseMatcher.automaticChoice(from: kocsis, clue: kocsisClue)?.match.id, Self.kocsis)
        
        let schiff = ReleaseMatcher.identify(all, clue: schiffClue)
        // 差が 8 秒以内なのは 9 枚組の中の 1 枚だけなので、12 秒以内の 1 枚ものを優先する
        XCTAssertEqual(schiff.map(\.release.media.count), [1, 1])
        XCTAssertTrue(schiff.contains { $0.id == Self.schiff })
        let choice = ReleaseMatcher.automaticChoice(from: schiff, clue: schiffClue)
        XCTAssertEqual(choice?.match.release.labels.first?.name, "London Classics")
        XCTAssertEqual(choice?.reason, .id)
        XCTAssertEqual(
            all.filter { ReleaseMatcher.identify($0, clue: schiffClue) != nil }.count, 5, "12 秒以内の盤は 5 件ある"
        )
        XCTAssertTrue(schiff.allSatisfy(\.isArtistMatched))
        
        let zinman = ReleaseMatcher.identify(all, clue: zinmanClue)
        XCTAssertEqual(zinman.count, 2)
        XCTAssertTrue(zinman.allSatisfy { $0.release.title == "The Jungle Book" })
    }
    
    func testBoxSetIsMappedToTheMatchingDisc() throws {
        let boxes = try loadReleases(prefix: "release-")
            .filter { $0.media.count > 1 }
            .compactMap { ReleaseMatcher.identify($0, clue: schiffClue) }
        XCTAssertFalse(boxes.isEmpty)
        for box in boxes {
            XCTAssertEqual(Set(box.assignments.map(\.mediumIndex)), [1])
            XCTAssertEqual(box.assignments.map(\.trackNumber), Array(1...7))
            XCTAssertTrue(box.assignments.allSatisfy { $0.discNumber == nil })
        }
    }
    
    func testTwoDiscSetIsRenumberedFromTheRelease() throws {
        let release = try identified(Self.zinman, zinmanClue)
        XCTAssertEqual(release.assignments.map(\.trackNumber), [1, 2, 3, 4, 5, 6, 7, 1, 2, 3])
        XCTAssertEqual(release.assignments.map(\.discNumber), [1, 1, 1, 1, 1, 1, 1, 2, 2, 2])
    }
    
    func testExistingDiscNumbersAreKept() throws {
        let clue = ReleaseClue(
            artistNames: zinmanClue.artistNames,
            albumTitle: nil,
            durations: zinmanClue.durations,
            discNumbers: Array(repeating: 3, count: 7) + Array(repeating: 4, count: 3)
        )
        XCTAssertEqual(
            try identified(Self.zinman, clue).assignments.map(\.discNumber),
            Array(repeating: 3, count: 7) + Array(repeating: 4, count: 3)
        )
    }
    
    func testToleranceIsTwelveSecondsAndUnknownLengthIsExcluded() {
        func release(_ length: TimeInterval?) -> ReleaseCandidate {
            ReleaseCandidate(id: "x", title: "x", artistNames: ["Zoltán Kocsis"], releaseYear: nil, media: [
                .init(position: 1, trackCount: 1, tracks: [.init(position: 1, title: "x", duration: length)])
            ])
        }
        func clue(_ duration: TimeInterval) -> ReleaseClue {
            ReleaseClue(artistNames: ["Someone Else"], albumTitle: nil, durations: [duration], discNumbers: [nil])
        }
        XCTAssertNotNil(ReleaseMatcher.identify(release(100), clue: clue(112)))
        XCTAssertNotNil(ReleaseMatcher.identify(release(1000), clue: clue(988)))
        XCTAssertNil(ReleaseMatcher.identify(release(100), clue: clue(112.1)))
        XCTAssertNil(ReleaseMatcher.identify(release(1000), clue: clue(1012.1)), "長い曲でも秒数で判定する")
        XCTAssertNil(ReleaseMatcher.identify(release(nil), clue: clue(100)), "名前も長さも確かめられない盤は残さない")
        XCTAssertEqual(ReleaseMatcher.identify(release(100), clue: clue(100))?.isArtistMatched, false)
    }
    
    /// 差が 8 秒を超える盤は、8 秒以内の盤がないときだけ候補にする
    func testCloserReleasesArePreferred() {
        func release(_ id: String, _ length: TimeInterval) -> ReleaseCandidate {
            ReleaseCandidate(id: id, title: "x", artistNames: ["A"], releaseYear: nil, media: [
                .init(position: 1, trackCount: 1, tracks: [.init(position: 1, title: "x", duration: length)])
            ])
        }
        let clue = ReleaseClue(artistNames: ["A"], albumTitle: nil, durations: [100], discNumbers: [nil])
        func ids(_ releases: [ReleaseCandidate]) -> [String] { ReleaseMatcher.identify(releases, clue: clue).map(\.id) }
        XCTAssertEqual(ids([release("far", 111), release("edge", 108), release("near", 101)]), ["near", "edge"])
        XCTAssertEqual(ids([release("far", 111), release("mid", 108.5), release("out", 113)]), ["mid", "far"])
        XCTAssertEqual(ReleaseMatcher.automaticChoice(from: ReleaseMatcher.identify([release("far", 111)], clue: clue), clue: clue)?.match.id, "far")
    }
    
    /// 題名・品番・長さが同じ盤だけが残ったら、レーベル、発売日、ID の順で自動で決める
    func testSameContentIsChosenAutomatically() {
        func choose(_ label: String?, _ releases: [ReleaseCandidate]) -> ReleaseMatcher.AutomaticChoice? {
            let clue = ReleaseClue(artistNames: ["A"], albumTitle: nil, label: label, durations: [100], discNumbers: [nil])
            return ReleaseMatcher.automaticChoice(from: ReleaseMatcher.identify(releases, clue: clue), clue: clue)
        }
        func release(
            _ id: String, _ label: String, _ date: String?, title: String = "x", number: String? = "440 305-2", length: TimeInterval = 100
        ) -> ReleaseCandidate {
            ReleaseCandidate(
                id: id, title: title, artistNames: ["A"], releaseYear: nil, releaseDate: date,
                labels: [.init(name: label, catalogNumber: number)],
                media: [.init(position: 1, trackCount: 1, tracks: [.init(position: 1, title: "x", duration: length)])]
            )
        }
        let decca = release("b", "Decca Classics", "1993"), london = release("a", "London Classics", "1993", number: "440305-2")
        
        XCTAssertEqual(choose("Decca", [london, decca])?.match.id, "b")
        XCTAssertEqual(choose("Decca", [london, decca])?.reason, .label)
        XCTAssertEqual(choose("London Records", [decca, london])?.match.id, "a")
        // 並びによらず同じ盤に決まる
        for releases in [[decca, london], [london, decca]] {
            XCTAssertEqual(choose(nil, releases)?.match.id, "a")
            XCTAssertEqual(choose("Philips", releases)?.reason, .id)
            XCTAssertEqual(choose(nil, releases)?.others.map(\.id), ["b"])
        }
        let dated = release("c", "Decca Classics", "1993-05")
        XCTAssertEqual(choose(nil, [london, decca, dated])?.match.id, "c")
        XCTAssertEqual(choose(nil, [london, dated])?.reason, .date)
        
        // どれかが違えば、これまでどおり選んでもらう
        XCTAssertNil(choose(nil, [decca, release("d", "Decca", "1993", title: "y")]))
        XCTAssertNil(choose(nil, [decca, release("d", "Decca", "1993", number: "1")]))
        XCTAssertNil(choose(nil, [decca, release("d", "Decca", "1993", length: 102)]))
        XCTAssertNil(choose(nil, [release("e", "Decca", "1993", number: nil), release("d", "Decca", "1993", number: nil)]))
        XCTAssertNil(choose("Decca", [decca, london, release("d", "Decca", "1993", length: 102)]))
    }
    
    func testReleaseDatesAreOrderedWithUnknownPartsLast() {
        let sorted = ["1994", nil, "1993", "1993-05", "1993-05-10", "1992", ""].sorted {
            ReleaseMatcher.dateOrder($0) < ReleaseMatcher.dateOrder($1)
        }
        XCTAssertEqual(sorted.prefix(5), ["1992", "1993-05-10", "1993-05", "1993", "1994"])
    }
    
    /// 全集の中の 1 枚は、元の盤が 12 秒以内にないときだけ候補にする
    func testOriginalReleaseIsPreferredToBoxSet() {
        func release(_ id: String, _ length: TimeInterval, isBox: Bool = false) -> ReleaseCandidate {
            var media = [ReleaseCandidate.Medium(position: 1, trackCount: 1, tracks: [.init(position: 1, title: "x", duration: length)])]
            if isBox {
                media.append(.init(position: 2, trackCount: 2, tracks: [
                    .init(position: 1, title: "y", duration: 1), .init(position: 2, title: "z", duration: 1)
                ]))
            }
            return ReleaseCandidate(id: id, title: "x", artistNames: ["A"], releaseYear: nil, media: media)
        }
        let clue = ReleaseClue(artistNames: ["A"], albumTitle: nil, durations: [100], discNumbers: [nil])
        func ids(_ releases: [ReleaseCandidate]) -> [String] { ReleaseMatcher.identify(releases, clue: clue).map(\.id) }
        let box = release("box", 101, isBox: true)
        XCTAssertEqual(ids([release("far", 111), box, release("farBox", 110, isBox: true)]), ["far"])
        XCTAssertEqual(ids([release("far", 111), box, release("near", 105)]), ["near"])
        XCTAssertEqual(ids([release("out", 113), box]), ["box"])
    }
    
    /// 全体の曲数が手元と同じ盤と違う盤は、一緒に候補にしない
    func testDifferentTrackCountsAreNotMixed() {
        func release(
            _ id: String, _ length: TimeInterval?, discs: Int = 1, number: String? = nil, artist: String = "A"
        ) -> ReleaseCandidate {
            let own = ReleaseCandidate.Medium(position: 1, trackCount: 1, tracks: [.init(position: 1, title: "x", duration: length)])
            let others = (1..<discs).map { disc in
                ReleaseCandidate.Medium(position: disc + 1, trackCount: 2, tracks: (1...2).map {
                    .init(position: $0, title: "y", duration: 1)
                })
            }
            return ReleaseCandidate(id: id, title: id, artistNames: [artist], releaseYear: nil,
                                    labels: [.init(name: nil, catalogNumber: number)], media: [own] + others)
        }
        let clue = ReleaseClue(artistNames: ["A"], albumTitle: nil, catalogNumber: "N 1", durations: [100], discNumbers: [nil])
        func ids(_ releases: [ReleaseCandidate]) -> [String] { ReleaseMatcher.identify(releases, clue: clue).map(\.id) }
        
        // 1 枚ものと全集の差がどちらも 8 秒を超えるとき
        let single = release("single", 108.8), box = release("box", 108.8, discs: 5)
        XCTAssertEqual(ids([box, single]), ["single"])
        let matches = ReleaseMatcher.identify([box, single], clue: clue)
        XCTAssertEqual(ReleaseMatcher.automaticChoice(from: matches, clue: clue)?.match.id, "single")
        XCTAssertEqual(ids([box, single, release("single2", 109)]), ["single", "single2"])
        // 曲数の同じ盤がなければ、全集を残す
        XCTAssertEqual(ids([box, release("box2", 109, discs: 9)]), ["box", "box2"])
        
        // 品番が全集とだけ一致するなら、全集だけを残す
        let numberedBox = release("numbered", 108.8, discs: 5, number: "N1")
        XCTAssertEqual(ids([single, numberedBox, box]), ["numbered"])
        XCTAssertEqual(ids([release("near", 101), numberedBox]), ["numbered"])
        XCTAssertEqual(ids([release("own", 108.8, number: "N 1"), numberedBox]), ["own"])
        
        // 長さが偶然合った別の演奏者の盤は、名前の合う全集より優先しない
        XCTAssertEqual(ids([release("other", 101, artist: "B"), box]), ["box"])
        // 長さが未登録でも同じ
        XCTAssertEqual(ids([release("unknownBox", nil, discs: 5), release("unknown", nil)]), ["unknown"])
    }
    
    /// 同じ演奏者が短い曲を録音し直した盤（ポリーニのショパン前奏曲、1974 年と 2011 年）は、長めの曲の差で区別できる
    func testReRecordingOfShortPiecesIsRejected() {
        let first: [TimeInterval] = [38, 136, 57, 121, 36, 106, 42, 103, 74, 34, 33, 69, 157, 30, 299, 64, 168, 50, 79, 105, 100, 42, 51, 145]
        let second: [TimeInterval] = [38, 113, 57, 107, 34, 95, 35, 96, 74, 30, 34, 68, 142, 32, 263, 67, 156, 50, 78, 86, 92, 43, 48, 145]
        func release(_ lengths: [TimeInterval]) -> ReleaseCandidate {
            ReleaseCandidate(id: "x", title: "Preludes", artistNames: ["Maurizio Pollini"], releaseYear: nil, media: [
                .init(position: 1, trackCount: lengths.count, tracks: lengths.enumerated().map {
                    .init(position: $0.offset + 1, title: "x", duration: $0.element)
                })
            ])
        }
        let clue = ReleaseClue(
            artistNames: ["Maurizio Pollini"], albumTitle: "Preludes", durations: first, discNumbers: first.map { _ in nil }
        )
        XCTAssertEqual(ReleaseMatcher.identify(release(first), clue: clue)?.maxDurationDifference, 0)
        XCTAssertNil(ReleaseMatcher.identify(release(second), clue: clue))
    }
    
    // MARK: - 長さが登録されていない盤
    
    private static let haitink = "11a6f4f5-63b9-48c3-a11f-aacd5db2b849"
    
    private func haitinkClue(catalogNumber: String?) -> ReleaseClue {
        ReleaseClue(
            artistNames: ["Bernard Haitink"],
            albumTitle: "Beethoven: Symphony No.1 & No.2",
            catalogNumber: catalogNumber,
            durations: [556, 467, 210, 359, 739, 658, 258, 395],
            discNumbers: Array(repeating: nil, count: 8)
        )
    }
    
    func testReleaseWithoutLengthsIsOfferedButNeverChosenAutomatically() throws {
        let all = try loadReleases(prefix: "release-")
        for number in ["420537-2", nil] {
            let matches = ReleaseMatcher.identify(all, clue: haitinkClue(catalogNumber: number))
            // 一部の曲だけ長さの分かるハイドンの盤は、その曲の長さが違うので残らない
            XCTAssertEqual(matches.map(\.id), [Self.haitink])
            XCTAssertEqual(matches.first?.isCatalogNumberMatched, number != nil)
            XCTAssertNil(matches.first?.maxDurationDifference ?? nil)
            XCTAssertNil(ReleaseMatcher.automaticChoice(from: matches, clue: haitinkClue(catalogNumber: number)))
        }
    }
    
    func testLookupOrderPrefersCatalogNumberThenTitle() throws {
        let all = try loadReleases(prefix: "release-").reversed()
        for number in ["420 537-2", nil] {
            let sorted = ReleaseMatcher.sortedForLookup(Array(all), clue: haitinkClue(catalogNumber: number))
            XCTAssertEqual(sorted.first?.id, Self.haitink)
        }
    }
    
    /// 同じ内容らしい盤どうしの順だけを決まった順にし、違う盤の間では検索結果の順を保つ
    func testLookupOrderOfSameListingsIsStable() {
        func release(_ id: String, _ number: String?) -> ReleaseCandidate {
            ReleaseCandidate(id: id, title: "x", artistNames: ["A"], releaseYear: nil,
                             labels: [.init(name: nil, catalogNumber: number)], media: [.init(position: 1, trackCount: 1)])
        }
        let clue = ReleaseClue(artistNames: ["A"], albumTitle: "x", durations: [100], discNumbers: [nil])
        func ids(_ releases: [ReleaseCandidate]) -> [String] { ReleaseMatcher.sortedForLookup(releases, clue: clue).map(\.id) }
        XCTAssertEqual(ids([release("z", "9"), release("c", "1"), release("m", nil), release("b", "1")]), ["z", "b", "c", "m"])
        XCTAssertEqual(ids([release("z", "9"), release("b", "1"), release("m", nil), release("c", "1")]), ["z", "b", "c", "m"])
    }
    
    func testUnknownLengthsDoNotHideAMismatch() {
        func release(_ id: String, _ lengths: [TimeInterval?], number: String? = nil) -> ReleaseCandidate {
            ReleaseCandidate(
                id: id, title: "x", artistNames: ["Bernard Haitink"], releaseYear: nil,
                labels: [.init(name: nil, catalogNumber: number)],
                media: [.init(position: 1, trackCount: lengths.count, tracks: lengths.enumerated().map {
                    .init(position: $0.offset + 1, title: "x", duration: $0.element)
                })]
            )
        }
        let clue = ReleaseClue(artistNames: ["Bernard Haitink"], albumTitle: nil, catalogNumber: "A 1",
                               durations: [100, 200], discNumbers: [nil, nil])
        XCTAssertNil(ReleaseMatcher.identify(release("a", [nil, 300]), clue: clue))
        XCTAssertNotNil(ReleaseMatcher.identify(release("a", [nil, 200]), clue: clue))
        // 長さの合う盤があれば、未確認の盤は品番が一致するものだけを残し、その場合は選んでもらう
        let confirmed = release("ok", [100, 200])
        XCTAssertEqual(ReleaseMatcher.identify([release("a", [nil, nil]), confirmed], clue: clue).map(\.id), ["ok"])
        let withNumber = ReleaseMatcher.identify([confirmed, release("a", [nil, nil], number: "A-1")], clue: clue)
        XCTAssertEqual(withNumber.map(\.id), ["a", "ok"])
        XCTAssertNil(ReleaseMatcher.automaticChoice(from: withNumber, clue: clue))
    }
    
    // MARK: - 検索条件・詳細
    
    func testSearchConditions() {
        XCTAssertEqual(
            MusicBrainzService.searchQuery(for: kocsisClue),
            #"artist:(("Zoltán" AND "Kocsis")) AND release:("Rachmaninov" OR "Piano" OR "Concerto" OR "3" OR "4")"#
        )
        let unnamed = ReleaseClue(artistNames: [], albumTitle: nil, durations: [60, 120], discNumbers: [nil, nil])
        XCTAssertNil(MusicBrainzService.searchQuery(for: unnamed))
        XCTAssertEqual(MusicBrainzService.tableOfContents(for: unnamed), ["1 2 13650 150 4650"])
        // 1 枚に収まらない長さで、ディスクの分かれ方も分からないときは作らない
        XCTAssertEqual(MusicBrainzService.tableOfContents(for: zinmanClue), [])
    }
    
    func testJointNamesAreSplit() {
        let clue = ReleaseClue(
            artistNames: ["Zoltán Kocsis (piano), Edo de Waart; San Francisco Symphony", "Kocsis, Zoltán"],
            albumTitle: nil, durations: [], discNumbers: []
        )
        XCTAssertEqual(clue.artistNames, ["Zoltán Kocsis", "Edo de Waart", "San Francisco Symphony", "Kocsis, Zoltán"])
    }
    
    func testDetailsContainPerformersComposersAndRecordingYears() throws {
        let track = try identified(Self.kocsis, kocsisClue).release.media[0].tracks[0]
        XCTAssertTrue(track.performers.contains(.init(role: "piano", name: "Zoltán Kocsis")), "\(track.performers)")
        XCTAssertTrue(track.performers.contains(.init(role: "conductor", name: "Edo de Waart")), "\(track.performers)")
        XCTAssertTrue(track.performers.contains(.init(role: "orchestra", name: "San Francisco Symphony")), "\(track.performers)")
        XCTAssertEqual(track.composers.count, 1)
        XCTAssertTrue(track.composers[0].contains("Rachmaninoff"), "\(track.composers)")
        XCTAssertNotNil(track.recordingYears)
        XCTAssertEqual(track.works, ["Piano Concerto no. 3 in D minor, op. 30: I. Allegro ma non tanto"])
    }
    
    // MARK: - main から取り込んだ修正
    
    func testTwoDiscJSONMatchesFilesWithoutDiscNumbers() throws {
        var model = FileMetadataModel()
        let urls = (1...10).map { URL(fileURLWithPath: "/tmp/t\($0).wav") }
        let carryOver = model.beginLoading(candidates: [])
        _ = model.finishLoading(loadedFiles: urls.map { LoadedAudioFile(url: $0, format: .wav, metadata: nil) }, carryOver: carryOver)
        var json = AlbumMetadata.empty(trackCount: 10)
        for index in 0..<10 {
            json.tracks[index].title = "Title \(index + 1)"
            json.tracks[index].discNumber = index < 7 ? 1 : 2
            json.tracks[index].trackNumber = index < 7 ? index + 1 : index - 6
        }
        let outcome = try model.applyJSONMetadata(json.toJSONString())
        XCTAssertEqual(outcome.match?.matchedCount, 10)
        XCTAssertEqual(model.albumMetadata?.tracks.map(\.title), (1...10).map { "Title \($0)" })
    }
    
    // MARK: - 部品
    
    private func loadReleases(prefix: String) throws -> [ReleaseCandidate] {
        let directory = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { $0.path < $1.path }
            .map { try MusicBrainzService.parseRelease(from: Data(contentsOf: $0)) }
    }
    
    private func identified(_ id: String, _ clue: ReleaseClue) throws -> IdentifiedRelease {
        let details = try XCTUnwrap(try loadReleases(prefix: "details-").first { $0.id == id })
        return try XCTUnwrap(ReleaseMatcher.identify(details, clue: clue))
    }
}
