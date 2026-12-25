//
//  FormattingPreferences.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// 自動取得したメタデータの書き方と値の選び方の好み。各項目の最初の選択肢が既定
struct FormattingPreferences: Codable, Equatable, Sendable {
    enum TitleLanguage: String, Codable, CaseIterable, Sendable { case english, original, system }
    enum Separator: String, Codable, CaseIterable, Sendable {
        case colon = ": "
        case slash = " / "
        case hyphen = " - "
    }
    enum MovementNumber: String, Codable, CaseIterable, Sendable { case roman, arabic, words, none }
    enum PerformerSelection: String, Codable, CaseIterable, Sendable {
        /// 独奏者か指揮者を 1 名だけ
        case one
        case soloistsAndConductor
        case withEnsembles
    }
    enum NameLanguage: String, Codable, CaseIterable, Sendable { case latin, system }
    enum GenreLanguage: String, Codable, CaseIterable, Sendable { case english, system }
    enum YearSource: String, Codable, CaseIterable, Sendable { case recording, release }
    enum DiscNumbering: String, Codable, CaseIterable, Sendable { case perDisc, continuous }
    
    // 曲名とアルバム名
    var titleLanguage = TitleLanguage.english
    var separator = Separator.colon
    var movementNumber = MovementNumber.roman
    /// 「No.」などの略語と数字の間を空けるか
    var spacesAfterAbbreviations = false
    var includesComposerInAlbum = true
    
    // 演奏者
    var albumArtist = PerformerSelection.one
    var artist = PerformerSelection.withEnsembles
    var nameLanguage = NameLanguage.latin
    
    // 値の選び方
    var year = YearSource.recording
    var genreLanguage = GenreLanguage.english
    /// 空欄の規格番号に、特定した盤の番号を入れるか
    var fillsCatalogNumber = false
    /// 入力済みの値を、取得した値で置き換えるか
    var replacesExistingValues = false
    var discNumbering = DiscNumbering.perDisc
}

extension FormattingPreferences {
    /// 保存した後で項目や選択肢が変わっても、読めない項目だけを既定に戻す
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            if let saved = try? container.decode(T.self, forKey: key) { value = saved }
        }
        self.init()
        read(.titleLanguage, &titleLanguage)
        read(.separator, &separator)
        read(.movementNumber, &movementNumber)
        read(.spacesAfterAbbreviations, &spacesAfterAbbreviations)
        read(.includesComposerInAlbum, &includesComposerInAlbum)
        read(.albumArtist, &albumArtist)
        read(.artist, &artist)
        read(.nameLanguage, &nameLanguage)
        read(.year, &year)
        read(.genreLanguage, &genreLanguage)
        read(.fillsCatalogNumber, &fillsCatalogNumber)
        read(.replacesExistingValues, &replacesExistingValues)
        read(.discNumbering, &discNumbering)
    }
}
