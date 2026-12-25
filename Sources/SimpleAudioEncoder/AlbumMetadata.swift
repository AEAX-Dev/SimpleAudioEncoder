//
//  AlbumMetadata.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

// MARK: - JSON メタデータモデル

struct AlbumMetadata: Codable, Equatable {
    var album: String?
    var albumArtist: String?
    /// 規格品番（例: "NGR 7031-2"）。FLAC は Vorbis Comment の CATALOGNUMBER、ALAC は ----:com.apple.iTunes:CATALOGNUMBER として書き込む
    var catalogNumber: String? = nil
    /// レーベル名（例: "Northgate Records"）。FLAC は Vorbis Comment の LABEL、ALAC は ----:com.apple.iTunes:LABEL として書き込む
    var label: String? = nil
    var trackTotal: Int?
    var composer: String?
    var conductor: String? = nil
    var orchestra: String? = nil
    var genre: String?
    var year: String?
    var discNumber: Int?
    var discTotal: Int?
    var comment: String?
    var tracks: [TrackMetadata]
    
    // エンコード・デコードとも自前で実装しているため CodingKeys は自動生成されない。ここで明示する
    enum CodingKeys: String, CodingKey {
        case album, albumArtist, catalogNumber, label, trackTotal, composer, conductor, orchestra, genre, year
        case discNumber, discTotal, comment, tracks
    }
    
    static func empty(trackCount: Int) -> AlbumMetadata {
        let initialTracks: [TrackMetadata] = (0..<max(0, trackCount)).map { _ in
            TrackMetadata(
                trackNumber: nil,
                trackTotal: nil,
                title: "",
                artist: nil,
                composer: nil,
                conductor: nil,
                orchestra: nil,
                genre: nil,
                year: nil,
                comment: nil
            )
        }
        return AlbumMetadata(
            album: nil,
            albumArtist: nil,
            trackTotal: nil,
            composer: nil,
            conductor: nil,
            orchestra: nil,
            genre: nil,
            year: nil,
            discNumber: nil,
            discTotal: nil,
            comment: nil,
            tracks: initialTracks
        )
    }
    
    var normalizedAlbum: String? { Self.nonEmpty(album) }
    var normalizedAlbumArtist: String? { Self.nonEmpty(albumArtist) }
    var normalizedCatalogNumber: String? { Self.nonEmpty(catalogNumber) }
    var normalizedLabel: String? { Self.nonEmpty(label) }
    var normalizedComposer: String? { Self.nonEmpty(composer) }
    var normalizedConductor: String? { Self.nonEmpty(conductor) }
    var normalizedOrchestra: String? { Self.nonEmpty(orchestra) }
    var normalizedGenre: String? { Self.nonEmpty(genre) }
    var normalizedYear: String? { Self.nonEmpty(year) }
    var normalizedComment: String? { Self.nonEmpty(comment) }
    
    /// 作曲家・指揮者・オーケストラのいずれかに値が設定されているか
    var hasClassicalMetadata: Bool {
        normalizedComposer != nil
            || normalizedConductor != nil
            || normalizedOrchestra != nil
            || tracks.contains {
                Self.nonEmpty($0.composer) != nil
                    || Self.nonEmpty($0.conductor) != nil
                    || Self.nonEmpty($0.orchestra) != nil
            }
    }
    
    var discNumberDisplay: String? {
        guard let num = discNumber else { return nil }
        if let total = discTotal {
            return "\(num) / \(total)"
        }
        return "\(num)"
    }
    
    var hasAlbumLevelTag: Bool {
        normalizedAlbum != nil
            || normalizedAlbumArtist != nil
            || trackTotal != nil
            || normalizedComposer != nil
            || normalizedConductor != nil
            || normalizedOrchestra != nil
            || normalizedGenre != nil
            || normalizedYear != nil
            || normalizedComment != nil
            || discNumber != nil
    }
    
    /// アルバム項目またはトラック項目のいずれかに有効なメタデータが存在するか
    var hasAnyMetadata: Bool {
        hasAlbumLevelTag
            || normalizedCatalogNumber != nil
            || normalizedLabel != nil
            || discTotal != nil
            || tracks.contains { $0.hasAnyMetadata }
    }
    
    /// 1 始まりの行インデックスに対応するトラックメタデータを返す
    func track(atRow rowIndex: Int) -> TrackMetadata? {
        let idx = rowIndex - 1
        guard idx >= 0 && idx < tracks.count else { return nil }
        return tracks[idx]
    }
    
    /// 指定行インデックス（1 始まり）に対する最終的な（共通値継承解決済みの）メタデータを返す
    func resolvedTrack(atRow rowIndex: Int) -> ResolvedTrackMetadata? {
        let track = track(atRow: rowIndex)
        if track == nil && !hasAlbumLevelTag {
            return nil
        }
        
        let resolvedTrackNumber = track?.trackNumber
        let resolvedTrackTotal = track?.trackTotal ?? trackTotal
        let resolvedDiscNumber = track?.discNumber ?? discNumber
        let resolvedDiscTotal = track?.discTotal ?? discTotal
        let trackComposer = Self.nonEmpty(track?.composer)
        let trackConductor = Self.nonEmpty(track?.conductor)
        let trackOrchestra = Self.nonEmpty(track?.orchestra)
        let trackGenre = Self.nonEmpty(track?.genre)
        let trackYear = Self.nonEmpty(track?.year)
        let trackComment = Self.nonEmpty(track?.comment)
        
        return ResolvedTrackMetadata(
            trackNumber: resolvedTrackNumber,
            trackTotal: resolvedTrackTotal,
            title: track?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            artist: Self.nonEmpty(track?.artist),
            album: normalizedAlbum,
            albumArtist: normalizedAlbumArtist,
            composer: trackComposer ?? normalizedComposer,
            conductor: trackConductor ?? normalizedConductor,
            orchestra: trackOrchestra ?? normalizedOrchestra,
            genre: trackGenre ?? normalizedGenre,
            year: trackYear ?? normalizedYear,
            comment: trackComment ?? normalizedComment,
            discNumber: resolvedDiscNumber,
            discTotal: resolvedDiscTotal,
            isComposerOverridden: trackComposer != nil,
            isConductorOverridden: trackConductor != nil,
            isOrchestraOverridden: trackOrchestra != nil,
            isGenreOverridden: trackGenre != nil,
            isYearOverridden: trackYear != nil,
            isCommentOverridden: trackComment != nil
        )
    }
    
    fileprivate static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
    
    /// JSON 文字列を読み込む。エラーにするのは JSON として読めない場合（空・構文・型違いなど）だけで、
    /// 1 未満の番号は nil として扱い、その内容を ignoredValues で返す
    static func parse(from rawString: String) throws -> (metadata: AlbumMetadata, ignoredValues: [String]) {
        var trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw AlbumMetadataError.emptyInput
        }
        
        // Markdown のコードブロック（```json ... ```）で貼り付けられた場合も許容する
        if trimmed.hasPrefix("```") {
            var lines = trimmed.components(separatedBy: .newlines)
            if let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                lines.removeFirst()
            }
            if let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "```" {
                lines.removeLast()
            }
            trimmed = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        
        guard let data = trimmed.data(using: .utf8) else {
            throw AlbumMetadataError.invalidUTF8
        }
        
        var decoded: AlbumMetadata
        do {
            decoded = try JSONDecoder().decode(AlbumMetadata.self, from: data)
        } catch {
            throw AlbumMetadataError.decodeFailed(error.localizedDescription)
        }
        
        var ignoredValues: [String] = []
        if let trackTotal = decoded.trackTotal, trackTotal < 1 {
            ignoredValues.append("trackTotal \(trackTotal)")
            decoded.trackTotal = nil
        }
        if let discNumber = decoded.discNumber, discNumber < 1 {
            ignoredValues.append("discNumber \(discNumber)")
            decoded.discNumber = nil
        }
        if let discTotal = decoded.discTotal, discTotal < 1 {
            ignoredValues.append("discTotal \(discTotal)")
            decoded.discTotal = nil
        }
        for index in decoded.tracks.indices {
            if let num = decoded.tracks[index].trackNumber, num < 1 {
                ignoredValues.append(L10n.tr(
                    "trackNumber \(num)（\(index + 1) 行目）",
                    "trackNumber \(num) (row \(index + 1))"
                ))
                decoded.tracks[index].trackNumber = nil
            }
            if let num = decoded.tracks[index].discNumber, num < 1 {
                ignoredValues.append(L10n.tr(
                    "discNumber \(num)（\(index + 1) 行目）",
                    "discNumber \(num) (row \(index + 1))"
                ))
                decoded.tracks[index].discNumber = nil
            }
            if let num = decoded.tracks[index].discTotal, num < 1 {
                ignoredValues.append(L10n.tr(
                    "discTotal \(num)（\(index + 1) 行目）",
                    "discTotal \(num) (row \(index + 1))"
                ))
                decoded.tracks[index].discTotal = nil
            }
        }
        
        decoded.normalizeSharedTrackFields()
        return (decoded, ignoredValues)
    }
    
    /// アルバムレベルとトラックレベルで共有する項目（composer / genre / year / comment）を正規化する。
    /// 全トラックで値が揃っていればアルバムレベルのみに一本化し、トラックごとに異なればトラックレベルのみに残す。
    mutating func normalizeSharedTrackFields() {
        guard !tracks.isEmpty else { return }
        
        func normalize(
            _ albumKeyPath: WritableKeyPath<AlbumMetadata, String?>,
            _ trackKeyPath: WritableKeyPath<TrackMetadata, String?>
        ) {
            let albumVal = Self.nonEmpty(self[keyPath: albumKeyPath])
            let resolved: [String?] = tracks.map { track in
                Self.nonEmpty(track[keyPath: trackKeyPath]) ?? albumVal
            }
            if let first = resolved.first ?? nil,
               resolved.allSatisfy({ $0 == first }) {
                self[keyPath: albumKeyPath] = first
                for i in tracks.indices {
                    tracks[i][keyPath: trackKeyPath] = nil
                }
            } else {
                self[keyPath: albumKeyPath] = nil
                for i in tracks.indices {
                    tracks[i][keyPath: trackKeyPath] = resolved[i]
                }
            }
        }
        
        normalize(\.composer, \.composer)
        normalize(\.conductor, \.conductor)
        normalize(\.orchestra, \.orchestra)
        normalize(\.genre, \.genre)
        normalize(\.year, \.year)
        normalize(\.comment, \.comment)
    }
    
    /// JSON 文字列を生成する。
    /// - includeEmptyFields: false なら値のある項目だけを出す（ファイルのメタデータをそのまま書き出す用）。
    ///   true なら値のない項目も文字列は ""、数値は null で出す（AI に空欄を埋めてもらう用）。
    /// - includeClassicalEmptyFields: includeEmptyFields が true のとき、クラシック用項目（composer / conductor / orchestra）の空欄も出すか。
    func toJSONString(includeEmptyFields: Bool = false, includeClassicalEmptyFields: Bool = false) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        encoder.userInfo[.includeEmptyMetadataFields] = includeEmptyFields
        encoder.userInfo[.includeClassicalEmptyFields] = includeClassicalEmptyFields
        let data = try encoder.encode(self)
        guard let jsonString = String(data: data, encoding: .utf8) else {
            throw AlbumMetadataError.invalidUTF8
        }
        return jsonString
    }
}

// memberwise init を残すため、デコード・エンコード処理は extension で定義する
extension AlbumMetadata {
    func encode(to encoder: Encoder) throws {
        let includeEmpty = encoder.includesEmptyMetadataFields
        let includeClassicalEmpty = includeEmpty && encoder.includesClassicalEmptyFields
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeText(album, forKey: .album, includeEmpty: includeEmpty)
        try container.encodeText(albumArtist, forKey: .albumArtist, includeEmpty: includeEmpty)
        try container.encodeText(catalogNumber, forKey: .catalogNumber, includeEmpty: includeEmpty)
        try container.encodeText(label, forKey: .label, includeEmpty: includeEmpty)
        // trackTotal は通常の JSON 書き出し時のみ、アルバムレベルに値があれば出力する（AI 依頼用 JSON には出さない）
        if !includeEmpty {
            try container.encodeNumber(trackTotal, forKey: .trackTotal, includeEmpty: false)
        }
        try container.encodeText(composer, forKey: .composer, includeEmpty: includeClassicalEmpty)
        try container.encodeText(conductor, forKey: .conductor, includeEmpty: includeClassicalEmpty)
        try container.encodeText(orchestra, forKey: .orchestra, includeEmpty: includeClassicalEmpty)
        try container.encodeText(genre, forKey: .genre, includeEmpty: includeEmpty)
        try container.encodeText(year, forKey: .year, includeEmpty: includeEmpty)
        // ディスク番号は AI 依頼用でも空欄では出さない（値があるときだけ出す）
        try container.encodeNumber(discNumber, forKey: .discNumber, includeEmpty: false)
        try container.encodeNumber(discTotal, forKey: .discTotal, includeEmpty: false)
        try container.encodeText(comment, forKey: .comment, includeEmpty: includeEmpty)
        try container.encode(tracks, forKey: .tracks)
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        album = try container.decodeNonEmptyStringIfPresent(forKey: .album)
        albumArtist = try container.decodeNonEmptyStringIfPresent(forKey: .albumArtist)
        catalogNumber = try container.decodeNonEmptyStringIfPresent(forKey: .catalogNumber)
        label = try container.decodeNonEmptyStringIfPresent(forKey: .label)
        trackTotal = try container.decodeLenientIntIfPresent(forKey: .trackTotal)
        composer = try container.decodeNonEmptyStringIfPresent(forKey: .composer)
        conductor = try container.decodeNonEmptyStringIfPresent(forKey: .conductor)
        orchestra = try container.decodeNonEmptyStringIfPresent(forKey: .orchestra)
        genre = try container.decodeNonEmptyStringIfPresent(forKey: .genre)
        year = try container.decodeYearIfPresent(forKey: .year)
        discNumber = try container.decodeLenientIntIfPresent(forKey: .discNumber)
        discTotal = try container.decodeLenientIntIfPresent(forKey: .discTotal)
        comment = try container.decodeNonEmptyStringIfPresent(forKey: .comment)
        tracks = try container.decodeIfPresent([TrackMetadata].self, forKey: .tracks) ?? []
    }
}

struct TrackMetadata: Codable, Equatable {
    var trackNumber: Int?
    var trackTotal: Int?
    var discNumber: Int? = nil
    var discTotal: Int? = nil
    var title: String
    /// 再生時間（例: "4:32"）。AI 依頼用 JSON を作るときだけ入れる参考情報で、
    /// JSON を読み込むときはデコードしない（ファイル情報へは反映しない一方通行）
    var length: String? = nil
    var artist: String?
    var composer: String?
    var conductor: String? = nil
    var orchestra: String? = nil
    var genre: String?
    var year: String?
    var comment: String?
    
    // エンコード・デコードとも自前で実装しているため CodingKeys は自動生成されない。ここで明示する
    enum CodingKeys: String, CodingKey {
        case trackNumber, trackTotal, discNumber, discTotal, title, length
        case artist, composer, conductor, orchestra, genre, year, comment
    }
    
    /// いずれかのメタデータ項目に有効な値が存在するか（参考情報の length は除く）
    var hasAnyMetadata: Bool {
        trackNumber != nil
            || trackTotal != nil
            || discNumber != nil
            || discTotal != nil
            || AlbumMetadata.nonEmpty(title) != nil
            || AlbumMetadata.nonEmpty(artist) != nil
            || AlbumMetadata.nonEmpty(composer) != nil
            || AlbumMetadata.nonEmpty(conductor) != nil
            || AlbumMetadata.nonEmpty(orchestra) != nil
            || AlbumMetadata.nonEmpty(genre) != nil
            || AlbumMetadata.nonEmpty(year) != nil
            || AlbumMetadata.nonEmpty(comment) != nil
    }
}

extension TrackMetadata {
    func encode(to encoder: Encoder) throws {
        let includeEmpty = encoder.includesEmptyMetadataFields
        let includeClassicalEmpty = includeEmpty && encoder.includesClassicalEmptyFields
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeNumber(trackNumber, forKey: .trackNumber, includeEmpty: includeEmpty)
        // trackTotal は JSON へは書き出さない。ディスク番号はアルバム共通値の上書き用なので、値があるときだけ出す
        try container.encodeNumber(discNumber, forKey: .discNumber, includeEmpty: false)
        try container.encodeNumber(discTotal, forKey: .discTotal, includeEmpty: false)
        try container.encodeText(title, forKey: .title, includeEmpty: includeEmpty)
        try container.encodeText(length, forKey: .length, includeEmpty: includeEmpty)
        try container.encodeText(artist, forKey: .artist, includeEmpty: includeEmpty)
        try container.encodeText(composer, forKey: .composer, includeEmpty: includeClassicalEmpty)
        try container.encodeText(conductor, forKey: .conductor, includeEmpty: includeClassicalEmpty)
        try container.encodeText(orchestra, forKey: .orchestra, includeEmpty: includeClassicalEmpty)
        try container.encodeText(genre, forKey: .genre, includeEmpty: includeEmpty)
        try container.encodeText(year, forKey: .year, includeEmpty: includeEmpty)
        // トラックごとのコメントは AI 依頼用でも空欄では出さない（値があるときだけ出す）
        try container.encodeText(comment, forKey: .comment, includeEmpty: false)
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        trackNumber = try container.decodeLenientIntIfPresent(forKey: .trackNumber)
        trackTotal = try container.decodeLenientIntIfPresent(forKey: .trackTotal)
        discNumber = try container.decodeLenientIntIfPresent(forKey: .discNumber)
        discTotal = try container.decodeLenientIntIfPresent(forKey: .discTotal)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        // length は書き出し専用のため読み込まない（値の型や書式が何であってもエラーにしない）
        length = nil
        artist = try container.decodeNonEmptyStringIfPresent(forKey: .artist)
        composer = try container.decodeNonEmptyStringIfPresent(forKey: .composer)
        conductor = try container.decodeNonEmptyStringIfPresent(forKey: .conductor)
        orchestra = try container.decodeNonEmptyStringIfPresent(forKey: .orchestra)
        genre = try container.decodeNonEmptyStringIfPresent(forKey: .genre)
        year = try container.decodeYearIfPresent(forKey: .year)
        comment = try container.decodeNonEmptyStringIfPresent(forKey: .comment)
    }
}

extension CodingUserInfoKey {
    /// true のとき、値のない項目も JSON に出す（文字列は ""、数値は null）
    static let includeEmptyMetadataFields = CodingUserInfoKey(rawValue: "includeEmptyMetadataFields")!
    /// true のとき、AI 依頼用 JSON にクラシック用項目（composer / conductor / orchestra）の空欄も含める
    static let includeClassicalEmptyFields = CodingUserInfoKey(rawValue: "includeClassicalEmptyFields")!
}

private extension Encoder {
    var includesEmptyMetadataFields: Bool {
        (userInfo[.includeEmptyMetadataFields] as? Bool) ?? false
    }
    
    var includesClassicalEmptyFields: Bool {
        (userInfo[.includeClassicalEmptyFields] as? Bool) ?? false
    }
}

private extension KeyedEncodingContainer {
    /// 空白だけ・空の文字列は「値なし」とみなし、includeEmpty のときだけ "" を出す
    mutating func encodeText(_ value: String?, forKey key: Key, includeEmpty: Bool) throws {
        if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try encode(value, forKey: key)
        } else if includeEmpty {
            try encode("", forKey: key)
        }
    }
    
    /// 値がなければ includeEmpty のときだけ null を出す
    mutating func encodeNumber(_ value: Int?, forKey key: Key, includeEmpty: Bool) throws {
        if let value {
            try encode(value, forKey: key)
        } else if includeEmpty {
            try encodeNil(forKey: key)
        }
    }
}

private extension KeyedDecodingContainer {
    /// 空文字・空白のみの文字列は nil（未設定）として読み込む
    func decodeNonEmptyStringIfPresent(forKey key: Key) throws -> String? {
        guard let raw = try decodeIfPresent(String.self, forKey: key) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    
    /// 番号は数値のほか、AI が空欄のまま返した "" や "3" のような文字列でも受け取る（"" は値なし）
    func decodeLenientIntIfPresent(forKey key: Key) throws -> Int? {
        do {
            return try decodeIfPresent(Int.self, forKey: key)
        } catch DecodingError.typeMismatch(let type, let context) {
            guard let text = try? decodeIfPresent(String.self, forKey: key) else {
                throw DecodingError.typeMismatch(type, context)
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return nil }
            guard let number = Int(trimmed) else {
                throw DecodingError.typeMismatch(type, context)
            }
            return number
        }
    }
    
    /// AI などが年を数値（例: 1978）で返した場合も文字列として受け取る（空文字は nil）
    func decodeYearIfPresent(forKey key: Key) throws -> String? {
        do {
            return try decodeNonEmptyStringIfPresent(forKey: key)
        } catch DecodingError.typeMismatch {
            return try decodeIfPresent(Int.self, forKey: key).map(String.init)
        }
    }
}

struct ResolvedTrackMetadata: Equatable {
    let trackNumber: Int?
    let trackTotal: Int?
    let title: String
    let artist: String?
    var album: String?
    var albumArtist: String?
    let composer: String?
    let conductor: String?
    let orchestra: String?
    let genre: String?
    let year: String?
    let comment: String?
    let discNumber: Int?
    let discTotal: Int?
    
    let isComposerOverridden: Bool
    let isConductorOverridden: Bool
    let isOrchestraOverridden: Bool
    let isGenreOverridden: Bool
    let isYearOverridden: Bool
    let isCommentOverridden: Bool
    
    /// レーベル（FLAC の LABEL / ALAC の ----:com.apple.iTunes:LABEL / WavPack の Label）。FLAC / ALAC / WavPack へ書き込む場合のみ値を入れる
    var label: String? = nil
    /// 規格番号（FLAC の CATALOGNUMBER / ALAC の ----:com.apple.iTunes:CATALOGNUMBER / WavPack の CatalogNumber）。FLAC / ALAC / WavPack へ書き込む場合のみ値を入れる
    var catalogNumber: String? = nil
    
    /// タグを一切持たない解決済みメタデータ（レーベル・規格番号だけを書き込む場合の土台）
    static let blank = ResolvedTrackMetadata(
        trackNumber: nil,
        trackTotal: nil,
        title: "",
        artist: nil,
        album: nil,
        albumArtist: nil,
        composer: nil,
        conductor: nil,
        orchestra: nil,
        genre: nil,
        year: nil,
        comment: nil,
        discNumber: nil,
        discTotal: nil,
        isComposerOverridden: false,
        isConductorOverridden: false,
        isOrchestraOverridden: false,
        isGenreOverridden: false,
        isYearOverridden: false,
        isCommentOverridden: false
    )
    
    var hasAnyTag: Bool {
        trackNumber != nil
            || trackTotal != nil
            || !title.isEmpty
            || artist != nil
            || album != nil
            || albumArtist != nil
            || composer != nil
            || conductor != nil
            || orchestra != nil
            || genre != nil
            || year != nil
            || comment != nil
            || discNumber != nil
            || label != nil
            || catalogNumber != nil
    }
}

enum AlbumMetadataError: LocalizedError {
    case emptyInput
    case invalidUTF8
    case decodeFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return L10n.tr("JSON が入力されていません。", "No JSON input provided.")
        case .invalidUTF8:
            return L10n.tr("テキストを UTF-8 として読み込めませんでした。", "Could not read text as UTF-8.")
        case .decodeFailed(let detail):
            return L10n.tr("JSON の解析に失敗しました: \(detail)", "Failed to parse JSON: \(detail)")
        }
    }
}
