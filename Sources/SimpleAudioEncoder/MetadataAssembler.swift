//
//  MetadataAssembler.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// LLM が返す部品。並べ方や値の選び方は含まない
struct FormattedParts: Decodable, Equatable, Sendable {
    struct Person: Decodable, Equatable, Sendable {
        var name: String
        /// 姓（団体や、姓のない芸名なら name と同じ）
        var surname: String
    }
    enum Role: String, Decodable, CaseIterable, Sendable {
        /// 独奏者・独唱者
        case soloist
        case conductor
        case orchestra
        /// 合唱団・四重奏団・バンドなど
        case ensemble
        /// 合唱指揮者など、名前を載せない人
        case other
        
        var isGroup: Bool { self == .orchestra || self == .ensemble }
        /// 並べる順番
        fileprivate var order: Int { Self.allCases.firstIndex(of: self)! }
    }
    struct Performer: Decodable, Equatable, Sendable {
        var name: String
        var surname: String
        var role: Role
    }
    struct Album: Decodable, Equatable, Sendable {
        /// アルバム名に入れる作曲家の姓（クラシック以外は空）
        var composers: [String]
        /// 作曲家を除いたアルバム名
        var title: String
        var label: String
    }
    struct Track: Decodable, Equatable, Sendable {
        /// 一覧の行番号（1 始まり）
        var row: Int
        var isClassical: Bool
        /// 作品名（クラシック以外は曲名の全体）
        var work: String
        /// 楽章の順番（なければ 0）
        var movementNumber: Int
        var movement: String
        var composers: [Person]
        var performers: [Performer]
        var genre: String
    }
    var album: Album
    var tracks: [Track]
}

/// 部品を好みの設定どおりに組み立てる（通信しない計算だけを行う）
struct MetadataAssembler {
    let preferences: FormattingPreferences
    
    /// 整形を頼んでいない項目（コメントなど）は手元の値を引き継ぐ
    func assemble(_ parts: FormattedParts, for request: MetadataFormattingRequest) -> AlbumMetadata {
        let current = request.current
        let identified = request.release
        let release = identified.release
        
        /// 手元の値と取得した値のどちらを使うか
        func choose(_ own: String?, _ found: String?) -> String? {
            let own = own?.isEmpty == false ? own : nil
            let found = found?.isEmpty == false ? found : nil
            return preferences.replacesExistingValues ? found ?? own : own ?? found
        }
        
        var result = current
        result.album = choose(current.normalizedAlbum, albumTitle(parts.album))
        result.albumArtist = choose(current.normalizedAlbumArtist, albumArtist(parts.tracks, release: release))
        result.label = choose(current.normalizedLabel, parts.album.label)
        // 手元の規格番号は、同じ録音の別の盤を表すことがあるので、置き換える設定でも残す
        result.catalogNumber = current.normalizedCatalogNumber
            ?? (preferences.fillsCatalogNumber ? release.labels.lazy.compactMap(\.catalogNumber).first { !$0.isEmpty } : nil)
        
        // 曲ごとの値にそろえてから、最後に共通の値をアルバム側へまとめる
        result.genre = nil
        result.year = nil
        if request.includesClassicalFields {
            result.composer = nil
            result.conductor = nil
            result.orchestra = nil
        }
        // ディスク番号を付け直すときは、アルバム共通の番号と総トラック数は使えない
        let renumbersDiscs = preferences.discNumbering == .perDisc
            && identified.assignments.contains { $0.discNumber != nil }
        let isContinuous = preferences.discNumbering == .continuous
            && identified.assignments.contains { $0.discNumber != nil }
        let hasTrackTotal = current.trackTotal != nil || current.tracks.contains { $0.trackTotal != nil }
        if renumbersDiscs {
            result.discNumber = nil
            result.trackTotal = nil
        }
        
        let blankTracks = AlbumMetadata.empty(trackCount: identified.assignments.count).tracks
        result.tracks = zip(identified.assignments, parts.tracks).enumerated().map { index, pair in
            let (assignment, part) = pair
            var track = index < current.tracks.count ? current.tracks[index] : blankTracks[index]
            let own = current.resolvedTrack(atRow: index + 1)
            let source = identified.track(for: assignment)
            
            track.trackNumber = isContinuous ? index + 1 : assignment.trackNumber
            if renumbersDiscs, let discNumber = assignment.discNumber {
                track.discNumber = discNumber
                track.trackTotal = hasTrackTotal ? release.media[assignment.mediumIndex].trackCount : nil
            }
            track.title = choose(own?.title, title(part)) ?? ""
            track.artist = choose(own?.artist, names(of: part.performers, isClassical: part.isClassical, selection: preferences.artist))
            track.genre = choose(own?.genre, part.genre)
            // 選んだ年が分からないときに、もう一方の年では埋めない
            let year = preferences.year == .recording ? source.recordingYears?.lowerBound : release.releaseYear
            track.year = choose(own?.year, year.map(String.init))
            if request.includesClassicalFields {
                func fullNames(_ role: FormattedParts.Role) -> String {
                    part.performers.filter { $0.role == role }.map(\.name).joined(separator: ", ")
                }
                track.composer = choose(own?.composer, part.composers.map(\.name).joined(separator: ", "))
                track.conductor = choose(own?.conductor, fullNames(.conductor))
                track.orchestra = choose(own?.orchestra, fullNames(.orchestra))
            }
            return track
        }
        result.normalizeSharedTrackFields()
        return result
    }
    
    // MARK: - 曲名とアルバム名
    
    func title(_ track: FormattedParts.Track) -> String {
        let number = track.movementNumber > 0
            ? movementNumber(track.movementNumber, isJapanese: track.work.contains(where: \.isJapanese))
            : nil
        let movement: String
        switch (number, track.movement.isEmpty) {
        case (let number?, false): movement = "\(number) \(track.movement)"
        case (let number?, true): movement = number.hasSuffix(".") ? String(number.dropLast()) : number
        case (nil, _): movement = track.movement
        }
        return spaced([track.work, movement].filter { !$0.isEmpty }.joined(separator: preferences.separator.rawValue))
    }
    
    func albumTitle(_ album: FormattedParts.Album) -> String {
        let composers = preferences.includesComposerInAlbum ? album.composers.joined(separator: ", ") : ""
        return spaced([composers, album.title].filter { !$0.isEmpty }.joined(separator: ": "))
    }
    
    private func movementNumber(_ number: Int, isJapanese: Bool) -> String? {
        switch preferences.movementNumber {
        case .roman: return Self.roman(number) + "."
        case .arabic: return "\(number)."
        case .words: return isJapanese ? "第\(number)楽章" : Self.ordinal(number) + " Movement."
        case .none: return nil
        }
    }
    
    private static func roman(_ number: Int) -> String {
        var rest = number
        var text = ""
        for (value, symbol) in [(100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
            while rest >= value {
                text += symbol
                rest -= value
            }
        }
        return text
    }
    
    private static func ordinal(_ number: Int) -> String {
        if (11...13).contains(number % 100) { return "\(number)th" }
        switch number % 10 {
        case 1: return "\(number)st"
        case 2: return "\(number)nd"
        case 3: return "\(number)rd"
        default: return "\(number)th"
        }
    }
    
    /// 「No.」「Op.」や作品目録の略号と、数字の間の空白をそろえる
    private func spaced(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"(?<![\p{L}\p{N}])((?:Nos?|Nr|Opp?|KV|Vol|[BDHKLMPRS])\.)\s*(?=\d)"#,
            with: preferences.spacesAfterAbbreviations ? "$1 " : "$1",
            options: .regularExpression
        )
    }
    
    // MARK: - 演奏者
    
    /// 1 名なら正式な名前、複数なら人は姓だけにする
    private func names(
        of performers: [FormattedParts.Performer],
        isClassical: Bool,
        selection: FormattingPreferences.PerformerSelection
    ) -> String {
        var candidates: [FormattedParts.Performer] = []
        for performer in performers where performer.role != .other && !performer.name.isEmpty {
            // 弾き振りのように役割が複数ある人は、先に並べる役割で 1 回だけ載せる
            if let index = candidates.firstIndex(where: { $0.name == performer.name }) {
                if performer.role.order < candidates[index].role.order { candidates[index].role = performer.role }
            } else {
                candidates.append(performer)
            }
        }
        // クラシック以外は、役割で並べ替えずに元の順番のまま載せる
        if isClassical {
            candidates = FormattedParts.Role.allCases.flatMap { role in candidates.filter { $0.role == role } }
        }
        switch selection {
        case .one:
            candidates = Array(candidates.prefix(1))
        case .soloistsAndConductor where isClassical:
            let people = candidates.filter { !$0.role.isGroup }
            if !people.isEmpty { candidates = people }
        case .soloistsAndConductor, .withEnsembles:
            break
        }
        guard candidates.count > 1 else { return candidates.first?.name ?? "" }
        return candidates.map { performer in
            // 同じ姓の人が並ぶときは、区別できるように正式な名前にする
            let isShared = candidates.filter { $0.surname == performer.surname }.count > 1
            return performer.role.isGroup || performer.surname.isEmpty || isShared ? performer.name : performer.surname
        }.joined(separator: ", ")
    }
    
    /// 参加した曲が最も多い人（ふつうは全曲に参加している人）から選ぶ
    private func albumArtist(_ tracks: [FormattedParts.Track], release: ReleaseCandidate) -> String {
        var counts: [String: Int] = [:]
        for track in tracks {
            for name in Set(track.performers.filter { $0.role != .other }.map(\.name)) { counts[name, default: 0] += 1 }
        }
        let most = counts.values.max() ?? 0
        if most < tracks.count, release.artistNames == ["Various Artists"] { return "Various Artists" }
        return names(
            of: tracks.flatMap(\.performers).filter { counts[$0.name] == most },
            isClassical: tracks.contains(where: \.isClassical),
            selection: preferences.albumArtist
        )
    }
}

private extension Character {
    var isJapanese: Bool {
        unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
    }
}
