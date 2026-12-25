//
//  FormattedMetadataValidator.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// LLM が返した部品を、特定した盤と手元の値に照らして確かめる（通信しない計算だけを行う）
enum FormattedMetadataValidator {
    struct Result: Equatable {
        var parts: FormattedParts
        /// 根拠のない番号があったため、盤の情報の表記へ戻した項目の説明
        var revertedNotes: [String]
    }
    
    /// 曲数・行番号が盤と違えばエラーにし、盤にも手元にもない番号を含む曲名は、盤の情報の表記へ戻す
    static func validate(_ parts: FormattedParts, for request: MetadataFormattingRequest) throws -> Result {
        let sources = request.release.assignments.map(request.release.track(for:))
        guard !sources.isEmpty, parts.tracks.map(\.row) == Array(1...sources.count) else {
            throw AIMetadataError.trackMismatch
        }
        
        var result = parts
        var notes: [String] = []
        for (index, source) in sources.enumerated() {
            let track = parts.tracks[index]
            let sourceTitles = [source.title] + source.works
            // 盤の情報に楽章番号があれば、それを正しい値とする
            if track.movementNumber > 0, let number = sourceTitles.lazy.compactMap(movementNumber).first {
                result.tracks[index].movementNumber = number
            }
            let known = numbers(in: sourceTitles + [request.current.track(atRow: index + 1)?.title ?? ""])
            let unknown = numbers(in: [track.work, track.movement], readsWords: false).subtracting(known)
            if !unknown.isEmpty || (track.work.isEmpty && track.movement.isEmpty) {
                result.tracks[index].work = source.title
                result.tracks[index].movementNumber = 0
                result.tracks[index].movement = ""
                notes.append(L10n.tr(
                    "\(index + 1) 行目の曲名「\(track.work) \(track.movement)」は、ディスクの情報にない番号を含むか空のため、ディスクの表記に戻しました",
                    "Reverted the title \"\(track.work) \(track.movement)\" in row \(index + 1) to the release's own title because it is empty or has a number that is not in the release information"
                ))
            }
        }
        
        let release = request.release.release
        let known = numbers(
            in: [release.title, request.current.album ?? ""]
                + sources.flatMap { [$0.title] + $0.works }
                + request.current.tracks.map(\.title)
        )
        if !numbers(in: [parts.album.title], readsWords: false).isSubset(of: known) || parts.album.title.isEmpty {
            result.album.title = release.title
            result.album.composers = []
            notes.append(L10n.tr(
                "アルバム名「\(parts.album.title)」は、ディスクの情報にない番号を含むか空のため、ディスクの表記に戻しました",
                "Reverted the album title \"\(parts.album.title)\" to the release's own title because it is empty or has a number that is not in the release information"
            ))
        }
        return Result(parts: result, revertedNotes: notes)
    }
    
    /// "作品名: III. 楽章名" の楽章番号
    private static func movementNumber(in title: String) -> Int? {
        guard let range = title.range(of: #"(?<=: )[IVXL]+(?=\. )"#, options: .regularExpression) else { return nil }
        let values: [Character: Int] = ["I": 1, "V": 5, "X": 10, "L": 50]
        let digits = title[range].compactMap { values[$0] }
        return digits.enumerated().reduce(0) { sum, digit in
            let isSubtracted = digit.offset + 1 < digits.count && digits[digit.offset + 1] > digit.element
            return sum + (isSubtracted ? -digit.element : digit.element)
        }
    }
    
    private static let numberWords: [String: Int] = {
        let cardinals = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
        let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth"]
        let french = ["un", "deux", "trois", "quatre", "cinq", "six", "sept", "huit", "neuf", "dix", "onze", "douze"]
        let german = ["ein", "zwei", "drei", "vier", "fünf", "sechs", "sieben", "acht", "neun", "zehn", "elf", "zwölf"]
        let italian = ["uno", "due", "tre", "quattro", "cinque", "sei", "sette", "otto", "nove", "dieci", "undici", "dodici"]
        var words: [String: Int] = [:]
        for list in [cardinals, ordinals, french, german, italian] {
            for (index, word) in list.enumerated() { words[word] = index + 1 }
        }
        return words
    }()
    
    /// 文字列に含まれる番号。根拠を集めるときは、"Fifth" や "Trois" のような言葉も数として読む
    private static func numbers(in texts: [String], readsWords: Bool = true) -> Set<Int> {
        var found = Set<Int>()
        for text in texts {
            var digits = ""
            var word = ""
            func flush() {
                if let number = Int(digits) { found.insert(number) }
                if readsWords, let number = numberWords[word.lowercased()] { found.insert(number) }
                digits = ""
                word = ""
            }
            for character in text {
                if let value = character.wholeNumberValue, character.isNumber, (0...9).contains(value) {
                    if !word.isEmpty { flush() }
                    digits.append(String(value))
                } else if character.isLetter {
                    if !digits.isEmpty { flush() }
                    word.append(character)
                } else {
                    flush()
                }
            }
            flush()
        }
        return found
    }
}

/// 応答は届いたが、メタデータ JSON として使えなかった場合のエラー
enum AIMetadataError: LocalizedError {
    case noJSON
    case noMetadata
    /// トラック数・番号・ディスク番号が、特定した盤と違う
    case trackMismatch
    
    var errorDescription: String? {
        switch self {
        case .noJSON:
            return L10n.tr("応答に JSON が含まれていませんでした。", "The response did not contain JSON.")
        case .noMetadata:
            return L10n.tr("応答の JSON にメタデータが含まれていませんでした。", "The JSON in the response contained no metadata.")
        case .trackMismatch:
            return L10n.tr(
                "応答のトラック数または番号が、特定したディスクと一致しませんでした。もう一度試すか、別のモデルを選択してください。",
                "The number of tracks or their numbers in the response did not match the identified release. Try again or choose another model."
            )
        }
    }
}
