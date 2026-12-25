//
//  ID3v2TagCodec.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// WAV / DSF に付与する ID3v2 タグのバージョン（将来の設定画面からの切り替えに対応）
enum ID3TagVersion: String, CaseIterable, Identifiable, Codable, Sendable {
    case v2_3 = "ID3v2.3"
    case v2_4 = "ID3v2.4"
    
    var id: String { rawValue }
    
    var majorVersionByte: UInt8 {
        switch self {
        case .v2_3: return 3
        case .v2_4: return 4
        }
    }
}

/// WAV と DSF が共有する ID3v2 タグのパース・生成を行うコーデック
enum ID3v2TagCodec {
    static func detectID3VersionLabel(_ data: Data) -> String? {
        guard data.count >= 5,
              data[0] == 0x49, data[1] == 0x44, data[2] == 0x33 else { // "ID3"
            return nil
        }
        let major = data[3]
        guard major == 2 || major == 3 || major == 4 else { return nil }
        return "ID3v2.\(major)"
    }
    
    // MARK: - ID3v2 Building
    
    static func buildID3v2Tag(metadata: ResolvedTrackMetadata, version: ID3TagVersion) -> Data {
        var frames = Data()
        
        func appendTextFrame(_ frameID: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            frames.append(makeID3TextFrame(id: frameID, text: value, version: version))
        }
        
        appendTextFrame("TIT2", metadata.title)
        appendTextFrame("TPE1", metadata.artist)
        appendTextFrame("TALB", metadata.album)
        appendTextFrame("TPE2", metadata.albumArtist)
        appendTextFrame("TCOM", metadata.composer)
        appendTextFrame("TPE3", metadata.conductor)
        if let orchestra = metadata.orchestra, !orchestra.isEmpty {
            frames.append(makeID3TXXXFrame(description: "ORCHESTRA", text: orchestra, version: version))
        }
        appendTextFrame("TCON", metadata.genre)
        
        switch version {
        case .v2_3:
            appendTextFrame("TYER", metadata.year)
        case .v2_4:
            appendTextFrame("TDRC", metadata.year)
        }
        
        if let comment = metadata.comment, !comment.isEmpty {
            frames.append(makeID3CommentFrame(text: comment, version: version))
        }
        
        if let trackNumber = metadata.trackNumber {
            if let trackTotal = metadata.trackTotal, trackTotal > 0 {
                appendTextFrame("TRCK", "\(trackNumber)/\(trackTotal)")
            } else {
                appendTextFrame("TRCK", "\(trackNumber)")
            }
        }
        
        if let discNumber = metadata.discNumber {
            let discValue: String
            if let discTotal = metadata.discTotal, discTotal > 0 {
                discValue = "\(discNumber)/\(discTotal)"
            } else {
                discValue = "\(discNumber)"
            }
            appendTextFrame("TPOS", discValue)
        }
        
        guard !frames.isEmpty else { return Data() }
        
        var tag = Data()
        tag.reserveCapacity(10 + frames.count)
        tag.append(contentsOf: "ID3".utf8)
        tag.append(version.majorVersionByte)
        tag.append(0x00) // revision
        tag.append(0x00) // flags
        appendSynchsafe32(UInt32(frames.count), to: &tag)
        tag.append(frames)
        return tag
    }
    
    private static func makeID3TextFrame(id: String, text: String, version: ID3TagVersion) -> Data {
        var payload = Data()
        switch version {
        case .v2_3:
            // Encoding 0x01: UTF-16 with BOM (LE)
            payload.append(0x01)
            payload.append(contentsOf: [0xFF, 0xFE])
            if let utf16 = text.data(using: .utf16LittleEndian) {
                payload.append(utf16)
            }
        case .v2_4:
            // Encoding 0x03: UTF-8
            payload.append(0x03)
            payload.append(contentsOf: text.utf8)
        }
        return wrapID3Frame(id: id, payload: payload, version: version)
    }
    
    private static func makeID3TXXXFrame(description: String, text: String, version: ID3TagVersion) -> Data {
        var payload = Data()
        switch version {
        case .v2_3:
            // Encoding 0x01 + BOM + UTF-16LE description + NUL + BOM + UTF-16LE value
            payload.append(0x01)
            payload.append(contentsOf: [0xFF, 0xFE])
            if let descUTF16 = description.data(using: .utf16LittleEndian) {
                payload.append(descUTF16)
            }
            payload.append(contentsOf: [0x00, 0x00])
            payload.append(contentsOf: [0xFF, 0xFE])
            if let textUTF16 = text.data(using: .utf16LittleEndian) {
                payload.append(textUTF16)
            }
        case .v2_4:
            // Encoding 0x03 + UTF-8 description + NUL + UTF-8 value
            payload.append(0x03)
            payload.append(contentsOf: description.utf8)
            payload.append(0x00)
            payload.append(contentsOf: text.utf8)
        }
        return wrapID3Frame(id: "TXXX", payload: payload, version: version)
    }
    
    private static func makeID3CommentFrame(text: String, version: ID3TagVersion) -> Data {
        var payload = Data()
        switch version {
        case .v2_3:
            // Encoding 0x01 + language "eng" + empty description (BOM + NUL) + BOM + UTF-16LE text
            payload.append(0x01)
            payload.append(contentsOf: "eng".utf8)
            payload.append(contentsOf: [0xFF, 0xFE, 0x00, 0x00])
            payload.append(contentsOf: [0xFF, 0xFE])
            if let utf16 = text.data(using: .utf16LittleEndian) {
                payload.append(utf16)
            }
        case .v2_4:
            // Encoding 0x03 + language "eng" + empty description (NUL) + UTF-8 text
            payload.append(0x03)
            payload.append(contentsOf: "eng".utf8)
            payload.append(0x00)
            payload.append(contentsOf: text.utf8)
        }
        return wrapID3Frame(id: "COMM", payload: payload, version: version)
    }
    
    private static func wrapID3Frame(id: String, payload: Data, version: ID3TagVersion) -> Data {
        var frame = Data()
        frame.reserveCapacity(10 + payload.count)
        frame.append(contentsOf: id.utf8.prefix(4))
        switch version {
        case .v2_3:
            appendUInt32BE(UInt32(payload.count), to: &frame)
        case .v2_4:
            appendSynchsafe32(UInt32(payload.count), to: &frame)
        }
        frame.append(contentsOf: [0x00, 0x00]) // flags
        frame.append(payload)
        return frame
    }
    
    // MARK: - ID3v2 Parsing (v2.2 / v2.3 / v2.4)
    
    static func parseID3v2Tag(_ data: Data) -> ExtractedTrackMetadata? {
        guard data.count >= 10,
              data[0] == 0x49, data[1] == 0x44, data[2] == 0x33 else { // "ID3"
            return nil
        }
        
        let majorVersion = data[3]
        guard majorVersion == 2 || majorVersion == 3 || majorVersion == 4 else {
            return nil
        }
        
        let flags = data[5]
        let isUnsynchronized = (flags & 0x80) != 0
        let hasExtendedHeader = (flags & 0x40) != 0
        let tagSize = Int(readSynchsafe32(from: data, at: 6))
        let bodyEnd = min(data.count, 10 + tagSize)
        guard bodyEnd > 10 else { return nil }
        
        var body = data.subdata(in: 10..<bodyEnd)
        if isUnsynchronized && majorVersion <= 3 {
            body = removeUnsynchronisation(body)
        }
        
        var offset = 0
        if hasExtendedHeader && majorVersion >= 3 && body.count >= 4 {
            let extSize: Int
            if majorVersion == 4 {
                extSize = Int(readSynchsafe32(from: body, at: 0))
            } else {
                extSize = Int(readUInt32BE(from: body, at: 0)) + 4
            }
            if extSize > 0 && extSize <= body.count {
                offset = extSize
            }
        }
        
        var meta = ExtractedTrackMetadata()
        var hasPrimaryComment = false
        
        if majorVersion == 2 {
            // ID3v2.2: 3-byte ID + 3-byte size
            while offset + 6 <= body.count {
                if body[offset] == 0x00 { break }
                let frameID = String(data: body.subdata(in: offset..<(offset + 3)), encoding: .ascii) ?? ""
                let frameSize = (Int(body[offset + 3]) << 16) | (Int(body[offset + 4]) << 8) | Int(body[offset + 5])
                offset += 6
                guard frameSize > 0, offset + frameSize <= body.count else { break }
                let payload = body.subdata(in: offset..<(offset + frameSize))
                offset += frameSize
                applyID3Frame(id: frameID, payload: payload, to: &meta, hasPrimaryComment: &hasPrimaryComment)
            }
        } else {
            // ID3v2.3 / v2.4: 4-byte ID + 4-byte size + 2-byte flags
            while offset + 10 <= body.count {
                if body[offset] == 0x00 { break }
                let frameID = String(data: body.subdata(in: offset..<(offset + 4)), encoding: .ascii) ?? ""
                let frameSize: Int
                if majorVersion == 4 {
                    frameSize = Int(readSynchsafe32(from: body, at: offset + 4))
                } else {
                    frameSize = Int(readUInt32BE(from: body, at: offset + 4))
                }
                let frameFlagsLow = body[offset + 9]
                offset += 10
                guard frameSize > 0, offset + frameSize <= body.count else { break }
                var payload = body.subdata(in: offset..<(offset + frameSize))
                offset += frameSize
                
                // v2.4 フレーム単位の unsynchronisation / data length indicator に対応
                if majorVersion == 4 {
                    let hasDataLengthIndicator = (frameFlagsLow & 0x01) != 0
                    let frameUnsync = (frameFlagsLow & 0x02) != 0
                    if hasDataLengthIndicator && payload.count >= 4 {
                        payload = payload.subdata(in: 4..<payload.count)
                    }
                    if frameUnsync || isUnsynchronized {
                        payload = removeUnsynchronisation(payload)
                    }
                }
                
                applyID3Frame(id: frameID, payload: payload, to: &meta, hasPrimaryComment: &hasPrimaryComment)
            }
        }
        
        return meta.hasAnyTag ? meta : nil
    }
    
    private static func applyID3Frame(
        id: String,
        payload: Data,
        to meta: inout ExtractedTrackMetadata,
        hasPrimaryComment: inout Bool
    ) {
        switch id {
        case "TIT2", "TT2":
            if let text = decodeID3TextPayload(payload) { meta.title = text }
        case "TPE1", "TP1":
            if let text = decodeID3TextPayload(payload) { meta.artist = text }
        case "TALB", "TAL":
            if let text = decodeID3TextPayload(payload) { meta.album = text }
        case "TPE2", "TP2":
            if let text = decodeID3TextPayload(payload) { meta.albumArtist = text }
        case "TCOM", "TCM":
            if let text = decodeID3TextPayload(payload) { meta.composer = text }
        case "TPE3", "TP3":
            if let text = decodeID3TextPayload(payload) { meta.conductor = text }
        case "TXXX", "TXX":
            if let entry = decodeID3TXXXPayload(payload),
               entry.description.uppercased() == "ORCHESTRA",
               meta.orchestra == nil {
                meta.orchestra = entry.text
            }
        case "TCON", "TCO":
            if let text = decodeID3TextPayload(payload) { meta.genre = text }
        case "TDRC", "TYER", "TYE":
            if let text = decodeID3TextPayload(payload) {
                if meta.year == nil || id == "TDRC" || id == "TYER" {
                    meta.year = text
                }
            }
        case "COMM", "COM":
            if let comment = decodeID3CommentPayload(payload) {
                // iTunes 内部用の COMM フレーム（iTunNORM / iTunPGAP / iTunSMPB / iTunes_CDDB_... 等）はスキップ
                if comment.description.lowercased().hasPrefix("itun") {
                    break
                }
                if comment.description.isEmpty {
                    if !hasPrimaryComment {
                        meta.comment = comment.text
                        hasPrimaryComment = true
                    }
                } else if meta.comment == nil {
                    meta.comment = comment.text
                }
            }
        case "TRCK", "TRK":
            if let text = decodeID3TextPayload(payload) {
                let parts = text.split(separator: "/")
                if let first = parts.first.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), first > 0 {
                    meta.trackNumber = first
                }
                if parts.count >= 2,
                   let second = Int(parts[1].trimmingCharacters(in: .whitespaces)), second > 0 {
                    meta.trackTotal = second
                }
            }
        case "TPOS", "TPA":
            if let text = decodeID3TextPayload(payload) {
                let parts = text.split(separator: "/")
                if let first = parts.first.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), first > 0 {
                    meta.discNumber = first
                }
                if parts.count >= 2,
                   let second = Int(parts[1].trimmingCharacters(in: .whitespaces)), second > 0 {
                    meta.discTotal = second
                }
            }
        default:
            break
        }
    }
    
    private static func decodeID3TextPayload(_ payload: Data) -> String? {
        guard payload.count >= 2 else { return nil }
        let encoding = payload[0]
        let textBytes = payload.subdata(in: 1..<payload.count)
        return decodeID3String(textBytes, encodingByte: encoding)
    }
    
    private static func decodeID3TXXXPayload(_ payload: Data) -> (description: String, text: String)? {
        // encoding (1B) + description (NUL terminated) + value text
        guard payload.count >= 2 else { return nil }
        let encoding = payload[0]
        let rest = payload.subdata(in: 1..<payload.count)
        
        let isUTF16 = (encoding == 0x01 || encoding == 0x02)
        let descEnd: Int
        let textStart: Int
        if isUTF16 {
            var idx = 0
            var found = false
            while idx + 1 < rest.count {
                if rest[idx] == 0x00 && rest[idx + 1] == 0x00 {
                    found = true
                    break
                }
                idx += 2
            }
            guard found else { return nil }
            descEnd = idx
            textStart = idx + 2
        } else {
            guard let nulIndex = rest.firstIndex(of: 0x00) else { return nil }
            descEnd = nulIndex
            textStart = nulIndex + 1
        }
        
        guard textStart < rest.count else { return nil }
        let description: String
        if descEnd > 0 {
            description = decodeID3String(rest.subdata(in: 0..<descEnd), encodingByte: encoding) ?? ""
        } else {
            description = ""
        }
        let valueBytes = rest.subdata(in: textStart..<rest.count)
        guard let text = decodeID3String(valueBytes, encodingByte: encoding) else { return nil }
        return (description: description, text: text)
    }
    
    private static func decodeID3CommentPayload(_ payload: Data) -> (description: String, text: String)? {
        // encoding (1B) + language (3B) + short description (NUL terminated) + comment text
        guard payload.count >= 5 else { return nil }
        let encoding = payload[0]
        let rest = payload.subdata(in: 4..<payload.count)
        
        let isUTF16 = (encoding == 0x01 || encoding == 0x02)
        let descEnd: Int
        let textStart: Int
        if isUTF16 {
            var idx = 0
            var found = false
            while idx + 1 < rest.count {
                if rest[idx] == 0x00 && rest[idx + 1] == 0x00 {
                    found = true
                    break
                }
                idx += 2
            }
            descEnd = found ? idx : 0
            textStart = found ? (idx + 2) : 0
        } else {
            if let nulIndex = rest.firstIndex(of: 0x00) {
                descEnd = nulIndex
                textStart = nulIndex + 1
            } else {
                descEnd = 0
                textStart = 0
            }
        }
        
        guard textStart < rest.count else { return nil }
        let description: String
        if descEnd > 0 {
            description = decodeID3String(rest.subdata(in: 0..<descEnd), encodingByte: encoding) ?? ""
        } else {
            description = ""
        }
        let commentBytes = rest.subdata(in: textStart..<rest.count)
        guard let text = decodeID3String(commentBytes, encodingByte: encoding) else { return nil }
        return (description: description, text: text)
    }
    
    private static func decodeID3String(_ data: Data, encodingByte: UInt8) -> String? {
        guard !data.isEmpty else { return nil }
        let raw: String?
        switch encodingByte {
        case 0x00:
            let trimmed = trimTrailingNulls(data, isUTF16: false)
            raw = String(data: trimmed, encoding: .utf8)
                ?? String(data: trimmed, encoding: .shiftJIS)
                ?? String(data: trimmed, encoding: .isoLatin1)
        case 0x01:
            let trimmed = trimTrailingNulls(data, isUTF16: true)
            if trimmed.count >= 2, trimmed[0] == 0xFF, trimmed[1] == 0xFE {
                raw = String(data: trimmed.subdata(in: 2..<trimmed.count), encoding: .utf16LittleEndian)
            } else if trimmed.count >= 2, trimmed[0] == 0xFE, trimmed[1] == 0xFF {
                raw = String(data: trimmed.subdata(in: 2..<trimmed.count), encoding: .utf16BigEndian)
            } else {
                raw = String(data: trimmed, encoding: .utf16)
            }
        case 0x02:
            let trimmed = trimTrailingNulls(data, isUTF16: true)
            raw = String(data: trimmed, encoding: .utf16BigEndian)
        case 0x03:
            let trimmed = trimTrailingNulls(data, isUTF16: false)
            raw = String(data: trimmed, encoding: .utf8)
        default:
            return nil
        }
        return nonEmpty(raw)
    }
    
    static func trimTrailingNulls(_ data: Data, isUTF16: Bool) -> Data {
        var end = data.count
        if isUTF16 {
            while end >= 2 && data[end - 1] == 0x00 && data[end - 2] == 0x00 {
                end -= 2
            }
        } else {
            while end > 0 && data[end - 1] == 0x00 {
                end -= 1
            }
        }
        return end == data.count ? data : data.subdata(in: 0..<end)
    }
    
    private static func removeUnsynchronisation(_ data: Data) -> Data {
        var result = Data()
        result.reserveCapacity(data.count)
        var i = 0
        while i < data.count {
            let byte = data[i]
            result.append(byte)
            if byte == 0xFF && i + 1 < data.count && data[i + 1] == 0x00 {
                i += 2
            } else {
                i += 1
            }
        }
        return result
    }
    
    // MARK: - Helpers
    
    private static func readUInt32BE(from data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }
    
    private static func readSynchsafe32(from data: Data, at offset: Int) -> UInt32 {
        ((UInt32(data[offset]) & 0x7F) << 21)
            | ((UInt32(data[offset + 1]) & 0x7F) << 14)
            | ((UInt32(data[offset + 2]) & 0x7F) << 7)
            | (UInt32(data[offset + 3]) & 0x7F)
    }
    
    private static func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }
    
    private static func appendSynchsafe32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 21) & 0x7F))
        data.append(UInt8((value >> 14) & 0x7F))
        data.append(UInt8((value >> 7) & 0x7F))
        data.append(UInt8(value & 0x7F))
    }
    
    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
