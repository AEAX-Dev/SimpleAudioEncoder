//
//  MP4MetadataCodec.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation
import AVFoundation
import AudioToolbox
import CoreMedia

/// MP4 / ALAC (.m4a) のインプレース更新可否を事前判定するための検査結果
struct MP4InPlaceInspection: Equatable, Sendable {
    /// moov/udta/meta が存在し、ilst + free 領域のインプレース書き換えが可能か
    let hasWritableMetaBox: Bool
    /// meta 内の既存 ilst + free アトムの合計バイト数
    let availableIlstRegionBytes: Int
    /// 既存 ilst 内に含まれる、アプリ管理外アトム（covr アートワーク等）の合計バイト数
    let preservedOtherIlstBytes: Int
    
    static let unsupported = MP4InPlaceInspection(
        hasWritableMetaBox: false,
        availableIlstRegionBytes: 0,
        preservedOtherIlstBytes: 0
    )
}

/// MP4 / ALAC (.m4a) メタデータ更新結果
struct MP4MetadataUpdateResult: Sendable {
    let wroteTags: Bool
    let usedInPlaceUpdate: Bool
}

enum MP4MetadataError: LocalizedError {
    case invalidMP4Structure(String)
    case chunkOffsetOverflow(String)
    case writeFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .invalidMP4Structure(let detail):
            return L10n.tr(
                "M4A / MP4 の構造解析に失敗しました: \(detail)",
                "Failed to parse M4A / MP4 structure: \(detail)"
            )
        case .chunkOffsetOverflow(let detail):
            return L10n.tr(
                "M4A / MP4 のオフセット更新でサイズ上限を超えました: \(detail)",
                "M4A / MP4 chunk offset update exceeded the size limit: \(detail)"
            )
        case .writeFailed(let detail):
            return L10n.tr(
                "M4A / MP4 メタデータの書き込みに失敗しました: \(detail)",
                "Failed to write M4A / MP4 metadata: \(detail)"
            )
        }
    }
}

/// ALAC (.m4a) の MP4 アトム（moov/udta/meta/ilst + free）を直接操作して
/// 無劣化・高速インプレース更新およびパディング付き再構成を行うコーデック
struct MP4MetadataCodec: AudioMetadataCodec {
    let format: AudioSourceFormat = .alac
    let supportsLabelAndCatalogNumber = true
    
    /// 新規エンコード / 再構成時に meta 内に確保するデフォルトの free パディングサイズ（2 KB）
    static let defaultPaddingSize: Int = 2048
    
    // アプリが管理する iTunes メタデータアトムキー（4 バイト、© は 0xA9）
    private static let keyTitle: [UInt8]       = [0xA9, 0x6E, 0x61, 0x6D] // ©nam
    private static let keyArtist: [UInt8]      = [0xA9, 0x41, 0x52, 0x54] // ©ART
    private static let keyAlbum: [UInt8]       = [0xA9, 0x61, 0x6C, 0x62] // ©alb
    private static let keyAlbumArtist: [UInt8] = [0x61, 0x41, 0x52, 0x54] // aART
    private static let keyComposer: [UInt8]    = [0xA9, 0x77, 0x72, 0x74] // ©wrt
    private static let keyGenre: [UInt8]       = [0xA9, 0x67, 0x65, 0x6E] // ©gen
    private static let keyPredefGenre: [UInt8] = [0x67, 0x6E, 0x72, 0x65] // gnre
    private static let keyYear: [UInt8]        = [0xA9, 0x64, 0x61, 0x79] // ©day
    private static let keyComment: [UInt8]     = [0xA9, 0x63, 0x6D, 0x74] // ©cmt
    private static let keyTrack: [UInt8]       = [0x74, 0x72, 0x6B, 0x6E] // trkn
    private static let keyDisc: [UInt8]        = [0x64, 0x69, 0x73, 0x6B] // disk
    
    private static let managedIlstKeys: Set<[UInt8]> = [
        keyTitle, keyArtist, keyAlbum, keyAlbumArtist,
        keyComposer, keyGenre, keyPredefGenre, keyYear,
        keyComment, keyTrack, keyDisc
    ]
    
    // freeform アトム（----:mean:name）。Mp3tag / foobar2000 / MusicBrainz Picard / kid3 などと同じ名前で書き込む
    private static let keyFreeform: [UInt8] = [0x2D, 0x2D, 0x2D, 0x2D] // ----
    private static let freeformMeanITunes = "com.apple.iTunes"
    private static let freeformNameLabel = "LABEL"
    private static let freeformNameCatalogNumber = "CATALOGNUMBER"
    private static let freeformNameConductor = "CONDUCTOR"
    private static let freeformNameOrchestra = "ORCHESTRA"
    /// アプリが管理する freeform の name（大文字で比較する）
    private static let managedFreeformNames: Set<String> = [
        freeformNameLabel,
        freeformNameCatalogNumber,
        freeformNameConductor,
        freeformNameOrchestra
    ]
    
    private struct BoxHeader {
        let offset: UInt64
        let size: UInt64
        let headerSize: UInt64
        let type: String
        
        var payloadOffset: UInt64 { offset + headerSize }
        var payloadSize: UInt64 { size - headerSize }
        var endOffset: UInt64 { offset + size }
    }
    
    // MARK: - AudioMetadataCodec
    
    func tagFormatDisplayName(options: MetadataWriteOptions) -> String {
        "iTunes (MP4)"
    }
    
    func loadFile(from url: URL) async -> CodecFileLoadResult {
        guard let spec = await Self.inspectALACFile(url: url) else {
            return .unmatchedFormat(reason: L10n.tr(
                "ALAC 以外の M4A ファイルです",
                "M4A file is not ALAC"
            ))
        }
        let metadata = await Self.extractALACMetadata(from: url)
        let duration = await Self.extractDuration(from: url)
        return .loaded(LoadedAudioFile(
            url: url,
            format: format,
            duration: duration,
            sampleRate: spec.sampleRate,
            bitDepth: spec.bitDepth,
            metadata: metadata,
            detectedMetadataSources: metadata != nil ? [L10n.tr("iTunes タグ", "iTunes tag")] : [],
            appliedMetadataSource: metadata != nil ? L10n.tr("iTunes タグ", "iTunes tag") : nil,
            inPlaceInfo: inspectInPlace(at: url)
        ))
    }
    
    func inspectInPlace(at url: URL) -> MetadataInPlaceInfo {
        MetadataInPlaceInfo(Self.inspectMetaBox(at: url))
    }
    
    func canUpdateInPlace(
        _ info: MetadataInPlaceInfo,
        metadata: ResolvedTrackMetadata?,
        options: MetadataWriteOptions
    ) -> Bool {
        guard let inspection = info.inspection(as: MP4InPlaceInspection.self) else { return false }
        return Self.canUpdateInPlace(inspection: inspection, metadata: metadata)
    }
    
    func applyMetadata(
        _ metadata: ResolvedTrackMetadata?,
        to url: URL,
        options: MetadataWriteOptions
    ) throws -> AudioMetadataApplyResult {
        let result = try Self.updateMetadata(at: url, metadata: metadata)
        return AudioMetadataApplyResult(
            format: format,
            tagKind: .iTunes,
            wroteTag: result.wroteTags,
            usedInPlaceUpdate: result.usedInPlaceUpdate
        )
    }
    
    // MARK: - ALAC Reading
    
    /// M4A ファイルの中身が ALAC (Apple Lossless) かどうかを判定し、ALAC の場合はサンプルレートとビット深度を返す
    private static func inspectALACFile(url: URL) async -> AudioStreamSpec? {
        let asset = AVURLAsset(url: url)
        do {
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            for track in tracks {
                let descriptions = try await track.load(.formatDescriptions)
                for desc in descriptions {
                    let subType = CMFormatDescriptionGetMediaSubType(desc)
                    if subType == kAudioFormatAppleLossless {
                        var sampleRate: Double? = nil
                        var bitDepth: Int? = nil
                        if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                            if asbd.mSampleRate > 0 {
                                sampleRate = asbd.mSampleRate
                            }
                            switch asbd.mFormatFlags {
                            case kAppleLosslessFormatFlag_16BitSourceData:
                                bitDepth = 16
                            case kAppleLosslessFormatFlag_20BitSourceData:
                                bitDepth = 20
                            case kAppleLosslessFormatFlag_24BitSourceData:
                                bitDepth = 24
                            case kAppleLosslessFormatFlag_32BitSourceData:
                                bitDepth = 32
                            default:
                                if asbd.mBitsPerChannel > 0 {
                                    bitDepth = Int(asbd.mBitsPerChannel)
                                }
                            }
                        }
                        return AudioStreamSpec(sampleRate: sampleRate, bitDepth: bitDepth)
                    }
                }
            }
            return nil
        } catch {
            return nil
        }
    }
    
    /// ALAC (.m4a) から iTunes メタデータを読み取る
    private static func extractALACMetadata(from url: URL) async -> ExtractedTrackMetadata? {
        let asset = AVURLAsset(url: url)
        let items = (try? await asset.load(.metadata)) ?? []
        
        var meta = ExtractedTrackMetadata()
        // レーベル・規格番号・指揮者・オーケストラは freeform アトムを直接読む（AVFoundation の識別子に依存しない）
        let freeform = readManagedFreeformTags(at: url)
        meta.label = freeform.label
        meta.catalogNumber = freeform.catalogNumber
        meta.conductor = freeform.conductor
        meta.orchestra = freeform.orchestra
        
        for item in items {
            if let identifier = item.identifier {
                switch identifier {
                case .iTunesMetadataSongName:
                    meta.title = nonEmpty(try? await item.load(.stringValue))
                case .iTunesMetadataArtist:
                    meta.artist = nonEmpty(try? await item.load(.stringValue))
                case .iTunesMetadataAlbum:
                    meta.album = nonEmpty(try? await item.load(.stringValue))
                case .iTunesMetadataAlbumArtist:
                    meta.albumArtist = nonEmpty(try? await item.load(.stringValue))
                case .iTunesMetadataComposer:
                    meta.composer = nonEmpty(try? await item.load(.stringValue))
                case .iTunesMetadataUserGenre:
                    if let genre = nonEmpty(try? await item.load(.stringValue)) {
                        meta.genre = genre
                    }
                case .iTunesMetadataPredefinedGenre:
                    if meta.genre == nil {
                        meta.genre = await parseITunesPredefinedGenre(item)
                    }
                case .quickTimeMetadataGenre, .quickTimeUserDataGenre:
                    if meta.genre == nil {
                        meta.genre = nonEmpty(try? await item.load(.stringValue))
                    }
                case .iTunesMetadataReleaseDate:
                    if let str = nonEmpty(try? await item.load(.stringValue)) {
                        meta.year = str
                    } else if let num = try? await item.load(.numberValue), num.intValue > 0 {
                        meta.year = String(num.intValue)
                    }
                case .quickTimeMetadataCreationDate, .quickTimeUserDataCreationDate:
                    if meta.year == nil {
                        meta.year = nonEmpty(try? await item.load(.stringValue))
                    }
                case .iTunesMetadataUserComment:
                    meta.comment = nonEmpty(try? await item.load(.stringValue))
                case .iTunesMetadataTrackNumber:
                    if let data = try? await item.load(.dataValue), let pair = parseITunesNumberPair(data) {
                        if pair.first > 0 {
                            meta.trackNumber = pair.first
                        }
                        if pair.second > 0 {
                            meta.trackTotal = pair.second
                        }
                    } else if let num = try? await item.load(.numberValue), num.intValue > 0 {
                        meta.trackNumber = num.intValue
                    } else if let str = try? await item.load(.stringValue), let parsed = parseLeadingInt(str) {
                        meta.trackNumber = parsed
                    }
                case .iTunesMetadataDiscNumber:
                    if let data = try? await item.load(.dataValue), let pair = parseITunesNumberPair(data) {
                        if pair.first > 0 {
                            meta.discNumber = pair.first
                        }
                        if pair.second > 0 {
                            meta.discTotal = pair.second
                        }
                    } else if let num = try? await item.load(.numberValue), num.intValue > 0 {
                        meta.discNumber = num.intValue
                    } else if let str = try? await item.load(.stringValue), let parsed = parseLeadingInt(str) {
                        meta.discNumber = parsed
                    }
                default:
                    break
                }
            }
            
            // commonKey によるフォールバック
            if let commonKey = item.commonKey {
                switch commonKey {
                case .commonKeyTitle where meta.title == nil:
                    meta.title = nonEmpty(try? await item.load(.stringValue))
                case .commonKeyArtist where meta.artist == nil:
                    meta.artist = nonEmpty(try? await item.load(.stringValue))
                case .commonKeyAlbumName where meta.album == nil:
                    meta.album = nonEmpty(try? await item.load(.stringValue))
                case .commonKeyCreationDate where meta.year == nil:
                    meta.year = nonEmpty(try? await item.load(.stringValue))
                default:
                    break
                }
            }
        }
        
        return meta.hasAnyTag ? meta : nil
    }
    
    private static func parseITunesNumberPair(_ data: Data) -> (first: Int, second: Int)? {
        guard data.count >= 4 else { return nil }
        let first = (Int(data[2]) << 8) | Int(data[3])
        let second = data.count >= 6 ? ((Int(data[4]) << 8) | Int(data[5])) : 0
        return (first, second)
    }
    
    /// iTunes の `gnre` (Predefined Genre) アトムをジャンル名に変換する
    /// 標準仕様では 2 バイト big-endian の 1-based ID3v1 ジャンル番号（例: 33 = Classical）が格納される
    private static func parseITunesPredefinedGenre(_ item: AVMetadataItem) async -> String? {
        if let data = try? await item.load(.dataValue), !data.isEmpty {
            let code: Int
            if data.count >= 2 {
                code = (Int(data[0]) << 8) | Int(data[1])
            } else {
                code = Int(data[0])
            }
            if let name = id3v1GenreName(oneBasedCode: code) {
                return name
            }
        }
        if let num = try? await item.load(.numberValue),
           let name = id3v1GenreName(oneBasedCode: num.intValue) {
            return name
        }
        if let str = nonEmpty(try? await item.load(.stringValue)) {
            if let code = Int(str), let name = id3v1GenreName(oneBasedCode: code) {
                return name
            }
            return str
        }
        return nil
    }
    
    private static func id3v1GenreName(oneBasedCode: Int) -> String? {
        let index = oneBasedCode - 1
        guard index >= 0, index < id3v1Genres.count else { return nil }
        return id3v1Genres[index]
    }
    
    /// ID3v1 + Winamp 拡張ジャンル一覧（0-based; iTunes の `gnre` は 1-based で参照する）
    private static let id3v1Genres: [String] = [
        "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop",
        "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap",
        "Reggae", "Rock", "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks",
        "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance",
        "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
        "AlternRock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock",
        "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream",
        "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40", "Christian Rap", "Pop/Funk", "Jungle",
        "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes", "Trailer", "Lo-Fi",
        "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock",
        "Folk", "Folk-Rock", "National Folk", "Swing", "Fast Fusion", "Bebop", "Latin", "Revival",
        "Celtic", "Bluegrass", "Avantgarde", "Gothic Rock", "Progressive Rock", "Psychedelic Rock", "Symphonic Rock", "Slow Rock",
        "Big Band", "Chorus", "Easy Listening", "Acoustic", "Humour", "Speech", "Chanson", "Opera",
        "Chamber Music", "Sonata", "Symphony", "Booty Bass", "Primus", "Porn Groove", "Satire", "Slow Jam",
        "Club", "Tango", "Samba", "Folklore", "Ballad", "Power Ballad", "Rhythmic Soul", "Freestyle",
        "Duet", "Punk Rock", "Drum Solo", "A capella", "Euro-House", "Dance Hall", "Goa", "Drum & Bass",
        "Club-House", "Hardcore", "Terror", "Indie", "BritPop", "Negerpunk", "Polsk Punk", "Beat",
        "Christian Gangsta Rap", "Heavy Metal", "Black Metal", "Crossover", "Contemporary Christian", "Christian Rock", "Merengue", "Salsa",
        "Thrash Metal", "Anime", "JPop", "Synthpop"
    ]
    
    // MARK: - Inspection
    
    /// M4A ファイルを走査してインプレース更新に使える空き領域を検査する（mdat 本体は読み込まない）
    static func inspectMetaBox(at url: URL) -> MP4InPlaceInspection {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .unsupported
        }
        defer { try? handle.close() }
        
        guard let fileSize = try? handle.seekToEnd(), fileSize >= 8 else {
            return .unsupported
        }
        
        // トップレベルから moov を探す
        guard let moovBox = findTopLevelBox(named: "moov", in: handle, fileSize: fileSize),
              moovBox.size <= 64 * 1024 * 1024 else {
            return .unsupported
        }
        
        try? handle.seek(toOffset: moovBox.offset)
        guard let moovData = try? handle.read(upToCount: Int(moovBox.size)),
              moovData.count == Int(moovBox.size) else {
            return .unsupported
        }
        
        guard let udta = findChildBox(named: "udta", in: moovData, parentHeaderSize: Int(moovBox.headerSize)) else {
            return .unsupported
        }
        let udtaData = moovData.subdata(in: Int(udta.offset)..<Int(udta.endOffset))
        guard let meta = findChildBox(named: "meta", in: udtaData, parentHeaderSize: Int(udta.headerSize)),
              meta.headerSize == 8,
              meta.payloadSize >= 4 else {
            return .unsupported
        }
        
        let metaData = udtaData.subdata(in: Int(meta.offset)..<Int(meta.endOffset))
        // meta は FullBox (header 8B + version/flags 4B = 12B)
        let children = parseChildBoxes(in: metaData, startOffset: 12, endOffset: metaData.count)
        
        var availableRegion = 0
        var preservedOtherIlst = 0
        
        for child in children {
            if child.type == "free" {
                availableRegion += Int(child.size)
            } else if child.type == "ilst" {
                availableRegion += Int(child.size)
                let ilstPayloadStart = Int(child.payloadOffset)
                let ilstEnd = Int(child.endOffset)
                let items = parseChildBoxes(in: metaData, startOffset: ilstPayloadStart, endOffset: ilstEnd)
                for item in items where !isManagedIlstItem(item, in: metaData) {
                    preservedOtherIlst += Int(item.size)
                }
            }
        }
        
        return MP4InPlaceInspection(
            hasWritableMetaBox: true,
            availableIlstRegionBytes: availableRegion,
            preservedOtherIlstBytes: preservedOtherIlst
        )
    }
    
    /// 指定されたメタデータをファイル再構成なし（インプレース）で更新できるか判定する
    static func canUpdateInPlace(
        inspection: MP4InPlaceInspection,
        metadata: ResolvedTrackMetadata?
    ) -> Bool {
        guard inspection.hasWritableMetaBox else { return false }
        let managedBytes = buildManagedIlstItems(from: metadata).count
        let totalIlstPayload = inspection.preservedOtherIlstBytes + managedBytes
        let newIlstAtomSize = totalIlstPayload > 0 ? (8 + totalIlstPayload) : 0
        let remaining = inspection.availableIlstRegionBytes - newIlstAtomSize
        return remaining == 0 || remaining >= 8
    }
    
    // MARK: - Update
    
    /// ALAC (.m4a) のメタデータを更新する。
    /// 既存の moov/udta/meta 内の ilst + free 領域に収まる場合は音声データに触れずインプレース更新し、
    /// 収まらない場合のみ既存のアートワーク等を保持しつつ 4 KB パディング付きでローカル一時ファイルへ再構成して置換する。
    @discardableResult
    static func updateMetadata(
        at url: URL,
        metadata: ResolvedTrackMetadata?,
        ensurePadding: Int = defaultPaddingSize
    ) throws -> MP4MetadataUpdateResult {
        let readHandle = try FileHandle(forReadingFrom: url)
        defer { try? readHandle.close() }
        
        let fileSize = try readHandle.seekToEnd()
        guard fileSize >= 8 else {
            throw MP4MetadataError.invalidMP4Structure(url.lastPathComponent)
        }
        
        // トップレベルボックス一覧を収集
        let topBoxes = listTopLevelBoxes(in: readHandle, fileSize: fileSize)
        guard let moovBox = topBoxes.first(where: { $0.type == "moov" }),
              moovBox.size <= 128 * 1024 * 1024 else {
            throw MP4MetadataError.invalidMP4Structure(L10n.tr(
                "moov アトムが見つかりません: \(url.lastPathComponent)",
                "moov atom not found: \(url.lastPathComponent)"
            ))
        }
        
        try readHandle.seek(toOffset: moovBox.offset)
        guard let moovData = try readHandle.read(upToCount: Int(moovBox.size)),
              moovData.count == Int(moovBox.size) else {
            throw MP4MetadataError.invalidMP4Structure(url.lastPathComponent)
        }
        
        let managedItemsData = buildManagedIlstItems(from: metadata)
        let wroteTags = !managedItemsData.isEmpty
        
        // 1. 既存 moov/udta/meta 内でのインプレース更新を試行
        if let udta = findChildBox(named: "udta", in: moovData, parentHeaderSize: Int(moovBox.headerSize)) {
            let udtaData = moovData.subdata(in: Int(udta.offset)..<Int(udta.endOffset))
            if let meta = findChildBox(named: "meta", in: udtaData, parentHeaderSize: Int(udta.headerSize)),
               meta.headerSize == 8,
               meta.payloadSize >= 4 {
                let metaFileOffset = moovBox.offset + udta.offset + meta.offset
                let metaData = udtaData.subdata(in: Int(meta.offset)..<Int(meta.endOffset))
                let metaChildren = parseChildBoxes(in: metaData, startOffset: 12, endOffset: metaData.count)
                
                var otherMetaChildren = Data()
                var preservedIlstItems = Data()
                var availableRegion = 0
                
                for child in metaChildren {
                    if child.type == "free" {
                        availableRegion += Int(child.size)
                    } else if child.type == "ilst" {
                        availableRegion += Int(child.size)
                        let items = parseChildBoxes(in: metaData, startOffset: Int(child.payloadOffset), endOffset: Int(child.endOffset))
                        for item in items where !isManagedIlstItem(item, in: metaData) {
                            preservedIlstItems.append(metaData.subdata(in: Int(item.offset)..<Int(item.endOffset)))
                        }
                    } else {
                        otherMetaChildren.append(metaData.subdata(in: Int(child.offset)..<Int(child.endOffset)))
                    }
                }
                
                let combinedIlstPayload = preservedIlstItems + managedItemsData
                let newIlstAtom = combinedIlstPayload.isEmpty ? Data() : makeBox(type: "ilst", payload: combinedIlstPayload)
                let remaining = availableRegion - newIlstAtom.count
                
                if remaining == 0 || remaining >= 8 {
                    var newMetaBody = Data(capacity: Int(meta.size) - 12)
                    newMetaBody.append(otherMetaChildren)
                    newMetaBody.append(newIlstAtom)
                    if remaining >= 8 {
                        newMetaBody.append(makeFreeBox(totalSize: remaining))
                    }
                    
                    if newMetaBody.count == Int(meta.size) - 12 {
                        let originalMetaBody = metaData.subdata(in: 12..<metaData.count)
                        try? readHandle.close()
                        let writeHandle = try FileHandle(forUpdating: url)
                        defer { try? writeHandle.close() }
                        try FileIOUtilities.writeChangedRange(
                            to: writeHandle,
                            baseOffset: metaFileOffset + 12,
                            original: originalMetaBody,
                            updated: newMetaBody
                        )
                        return MP4MetadataUpdateResult(wroteTags: wroteTags, usedInPlaceUpdate: true)
                    }
                }
            }
        }
        
        // 2. インプレースに収まらない（または meta が無い）場合: moov を再構成（4 KB パディング付き）
        var newMoovData = rebuildMoov(
            originalMoov: moovData,
            moovHeaderSize: Int(moovBox.headerSize),
            managedIlstItems: managedItemsData,
            paddingSize: ensurePadding
        )
        
        let sizeDelta = Int64(newMoovData.count) - Int64(moovBox.size)
        if sizeDelta != 0 {
            // rebuildMoov は常に 8 バイトヘッダの moov を生成するため、走査開始位置は 8 固定
            try shiftChunkOffsets(
                in: &newMoovData,
                range: 8..<newMoovData.count,
                thresholdOffset: moovBox.endOffset,
                delta: sizeDelta,
                fileName: url.lastPathComponent
            )
        }
        
        // ローカル一時ファイルへストリーミング書き出ししてから安全に置換
        let fileManager = FileManager.default
        let localTempURL = fileManager.temporaryDirectory
            .appendingPathComponent("simpleaudioencoder_\(UUID().uuidString).m4a")
        defer { try? fileManager.removeItem(at: localTempURL) }
        
        guard fileManager.createFile(atPath: localTempURL.path, contents: nil) else {
            throw MP4MetadataError.writeFailed(url.lastPathComponent)
        }
        let outHandle = try FileHandle(forWritingTo: localTempURL)
        do {
            // moov より前のデータをコピー
            if moovBox.offset > 0 {
                try copyRange(from: readHandle, to: outHandle, offset: 0, length: moovBox.offset)
            }
            // 新しい moov を書き込み
            try outHandle.write(contentsOf: newMoovData)
            // moov より後ろのデータをコピー
            if moovBox.endOffset < fileSize {
                try copyRange(from: readHandle, to: outHandle, offset: moovBox.endOffset, length: fileSize - moovBox.endOffset)
            }
            try outHandle.synchronize()
            try outHandle.close()
        } catch {
            try? outHandle.close()
            throw error
        }
        try? readHandle.close()
        
        try FileIOUtilities.replaceFileSafely(at: url, withLocalFileAt: localTempURL)
        return MP4MetadataUpdateResult(wroteTags: wroteTags, usedInPlaceUpdate: false)
    }
    
    // MARK: - moov Rebuilding & Chunk Offset Shifting
    
    private static func rebuildMoov(
        originalMoov: Data,
        moovHeaderSize: Int,
        managedIlstItems: Data,
        paddingSize: Int
    ) -> Data {
        let moovChildren = parseChildBoxes(in: originalMoov, startOffset: moovHeaderSize, endOffset: originalMoov.count)
        
        var otherMoovChildren = Data()
        var existingUdtaData: Data? = nil
        
        for child in moovChildren {
            if child.type == "udta", existingUdtaData == nil {
                existingUdtaData = originalMoov.subdata(in: Int(child.offset)..<Int(child.endOffset))
            } else {
                otherMoovChildren.append(originalMoov.subdata(in: Int(child.offset)..<Int(child.endOffset)))
            }
        }
        
        var otherUdtaChildren = Data()
        var otherMetaChildren = Data()
        var preservedIlstItems = Data()
        var hasHdlr = false
        
        if let udtaData = existingUdtaData {
            let udtaHeaderSize = (readUInt32BE(from: udtaData, at: 0) == 1) ? 16 : 8
            let udtaChildren = parseChildBoxes(in: udtaData, startOffset: udtaHeaderSize, endOffset: udtaData.count)
            for child in udtaChildren {
                if child.type == "meta", child.payloadSize >= 4 {
                    let metaData = udtaData.subdata(in: Int(child.offset)..<Int(child.endOffset))
                    let metaChildrenStart = Int(child.headerSize) + 4
                    let metaChildren = parseChildBoxes(in: metaData, startOffset: metaChildrenStart, endOffset: metaData.count)
                    for metaChild in metaChildren {
                        if metaChild.type == "free" {
                            continue
                        } else if metaChild.type == "ilst" {
                            let items = parseChildBoxes(in: metaData, startOffset: Int(metaChild.payloadOffset), endOffset: Int(metaChild.endOffset))
                            for item in items where !isManagedIlstItem(item, in: metaData) {
                                preservedIlstItems.append(metaData.subdata(in: Int(item.offset)..<Int(item.endOffset)))
                            }
                        } else {
                            if metaChild.type == "hdlr" { hasHdlr = true }
                            otherMetaChildren.append(metaData.subdata(in: Int(metaChild.offset)..<Int(metaChild.endOffset)))
                        }
                    }
                } else {
                    otherUdtaChildren.append(udtaData.subdata(in: Int(child.offset)..<Int(child.endOffset)))
                }
            }
        }
        
        var metaPayload = Data([0x00, 0x00, 0x00, 0x00]) // FullBox version + flags
        if !hasHdlr {
            metaPayload.append(makeMdirHdlrBox())
        }
        metaPayload.append(otherMetaChildren)
        
        let combinedIlstPayload = preservedIlstItems + managedIlstItems
        if !combinedIlstPayload.isEmpty {
            metaPayload.append(makeBox(type: "ilst", payload: combinedIlstPayload))
        }
        if paddingSize >= 8 {
            metaPayload.append(makeFreeBox(totalSize: paddingSize))
        }
        
        let newMetaBox = makeBox(type: "meta", payload: metaPayload)
        let newUdtaBox = makeBox(type: "udta", payload: otherUdtaChildren + newMetaBox)
        return makeBox(type: "moov", payload: otherMoovChildren + newUdtaBox)
    }
    
    /// moov 内の stco / co64 を再帰的に走査し、thresholdOffset 以降のオフセットを delta だけシフトする
    private static func shiftChunkOffsets(
        in data: inout Data,
        range: Range<Int>,
        thresholdOffset: UInt64,
        delta: Int64,
        fileName: String
    ) throws {
        let containerTypes: Set<String> = ["trak", "mdia", "minf", "stbl"]
        let children = parseChildBoxes(in: data, startOffset: range.lowerBound, endOffset: range.upperBound)
        
        for child in children {
            let payloadStart = Int(child.payloadOffset)
            let boxEnd = Int(child.endOffset)
            
            if containerTypes.contains(child.type) {
                try shiftChunkOffsets(
                    in: &data,
                    range: payloadStart..<boxEnd,
                    thresholdOffset: thresholdOffset,
                    delta: delta,
                    fileName: fileName
                )
            } else if child.type == "stco", boxEnd - payloadStart >= 8 {
                let entryCount = Int(readUInt32BE(from: data, at: payloadStart + 4))
                let entriesStart = payloadStart + 8
                for i in 0..<entryCount {
                    let pos = entriesStart + i * 4
                    guard pos + 4 <= boxEnd else { break }
                    let oldVal = UInt64(readUInt32BE(from: data, at: pos))
                    if oldVal >= thresholdOffset {
                        let newVal = Int64(oldVal) + delta
                        guard newVal >= 0 && newVal <= Int64(UInt32.max) else {
                            throw MP4MetadataError.chunkOffsetOverflow(fileName)
                        }
                        writeUInt32BE(UInt32(newVal), to: &data, at: pos)
                    }
                }
            } else if child.type == "co64", boxEnd - payloadStart >= 8 {
                let entryCount = Int(readUInt32BE(from: data, at: payloadStart + 4))
                let entriesStart = payloadStart + 8
                for i in 0..<entryCount {
                    let pos = entriesStart + i * 8
                    guard pos + 8 <= boxEnd else { break }
                    let oldVal = readUInt64BE(from: data, at: pos)
                    if oldVal >= thresholdOffset {
                        let newVal = Int64(bitPattern: oldVal) &+ delta
                        guard newVal >= 0 else {
                            throw MP4MetadataError.chunkOffsetOverflow(fileName)
                        }
                        writeUInt64BE(UInt64(newVal), to: &data, at: pos)
                    }
                }
            }
        }
    }
    
    // MARK: - ilst Building
    
    static func buildManagedIlstItems(from metadata: ResolvedTrackMetadata?) -> Data {
        guard let metadata, metadata.hasAnyTag else { return Data() }
        var data = Data()
        
        func appendUTF8(_ key: [UInt8], _ value: String?) {
            guard let value, !value.isEmpty else { return }
            let utf8 = Data(value.utf8)
            let dataAtom = makeDataAtom(typeIndicator: 1, payload: utf8)
            data.append(makeBox(typeBytes: key, payload: dataAtom))
        }
        
        func appendPair(_ key: [UInt8], first: Int, second: Int, eightBytes: Bool) {
            let f = UInt16(clamping: max(0, first))
            let s = UInt16(clamping: max(0, second))
            var bytes: [UInt8] = [
                0, 0,
                UInt8((f >> 8) & 0xFF), UInt8(f & 0xFF),
                UInt8((s >> 8) & 0xFF), UInt8(s & 0xFF)
            ]
            if eightBytes {
                bytes.append(contentsOf: [0, 0])
            }
            let dataAtom = makeDataAtom(typeIndicator: 0, payload: Data(bytes))
            data.append(makeBox(typeBytes: key, payload: dataAtom))
        }
        
        appendUTF8(keyTitle, metadata.title)
        appendUTF8(keyArtist, metadata.artist)
        appendUTF8(keyAlbum, metadata.album)
        appendUTF8(keyAlbumArtist, metadata.albumArtist)
        appendUTF8(keyComposer, metadata.composer)
        appendUTF8(keyGenre, metadata.genre)
        appendUTF8(keyYear, metadata.year)
        appendUTF8(keyComment, metadata.comment)
        if metadata.trackNumber != nil || metadata.trackTotal != nil {
            appendPair(keyTrack, first: metadata.trackNumber ?? 0, second: metadata.trackTotal ?? 0, eightBytes: true)
        }
        if let discNumber = metadata.discNumber {
            appendPair(keyDisc, first: discNumber, second: metadata.discTotal ?? 0, eightBytes: false)
        }
        appendFreeform(name: freeformNameLabel, value: metadata.label, to: &data)
        appendFreeform(name: freeformNameCatalogNumber, value: metadata.catalogNumber, to: &data)
        appendFreeform(name: freeformNameConductor, value: metadata.conductor, to: &data)
        appendFreeform(name: freeformNameOrchestra, value: metadata.orchestra, to: &data)
        
        return data
    }
    
    /// `----:com.apple.iTunes:<name>` 形式の freeform アトム（mean + name + data）を追加する
    private static func appendFreeform(name: String, value: String?, to data: inout Data) {
        guard let value, !value.isEmpty else { return }
        var meanPayload = Data([0x00, 0x00, 0x00, 0x00]) // FullBox version + flags
        meanPayload.append(contentsOf: freeformMeanITunes.utf8)
        var namePayload = Data([0x00, 0x00, 0x00, 0x00])
        namePayload.append(contentsOf: name.utf8)
        
        var payload = Data()
        payload.append(makeBox(type: "mean", payload: meanPayload))
        payload.append(makeBox(type: "name", payload: namePayload))
        payload.append(makeDataAtom(typeIndicator: 1, payload: Data(value.utf8)))
        data.append(makeBox(typeBytes: keyFreeform, payload: payload))
    }
    
    // MARK: - ilst Item Classification
    
    /// アプリが書き換える ilst アイテムか（4 文字キーの管理対象、または LABEL / CATALOGNUMBER の freeform）
    private static func isManagedIlstItem(_ item: BoxHeader, in data: Data) -> Bool {
        let keyBytes = Array(data[(Int(item.offset) + 4)..<(Int(item.offset) + 8)])
        if managedIlstKeys.contains(keyBytes) { return true }
        guard keyBytes == keyFreeform,
              let freeform = parseFreeformItem(item, in: data),
              freeform.mean == freeformMeanITunes else { return false }
        return managedFreeformNames.contains(freeform.name.uppercased())
    }
    
    /// freeform アトムの mean / name / 文字列値を取り出す
    private static func parseFreeformItem(_ item: BoxHeader, in data: Data) -> (mean: String, name: String, value: String?)? {
        let children = parseChildBoxes(in: data, startOffset: Int(item.payloadOffset), endOffset: Int(item.endOffset))
        var mean: String? = nil
        var name: String? = nil
        var value: String? = nil
        for child in children {
            let start = Int(child.payloadOffset)
            let end = Int(child.endOffset)
            switch child.type {
            case "mean", "name":
                // FullBox: version + flags (4 バイト) の後に文字列
                guard end - start >= 4 else { continue }
                let text = String(decoding: data.subdata(in: (start + 4)..<end), as: UTF8.self)
                if child.type == "mean" { mean = text } else { name = text }
            case "data":
                // type indicator (4 バイト) + locale (4 バイト) の後に値。最初の data だけを使う
                guard value == nil, end - start >= 8 else { continue }
                value = String(decoding: data.subdata(in: (start + 8)..<end), as: UTF8.self)
            default:
                continue
            }
        }
        guard let mean, let name else { return nil }
        return (mean, name, value)
    }
    
    // MARK: - Freeform Reading
    
    /// M4A の freeform アトムからアプリ管理タグ（LABEL / CATALOGNUMBER / CONDUCTOR / ORCHESTRA）を読み取る
    static func readManagedFreeformTags(at url: URL) -> (
        label: String?,
        catalogNumber: String?,
        conductor: String?,
        orchestra: String?
    ) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return (nil, nil, nil, nil) }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), fileSize >= 8,
              let moovBox = findTopLevelBox(named: "moov", in: handle, fileSize: fileSize),
              moovBox.size <= 64 * 1024 * 1024 else { return (nil, nil, nil, nil) }
        
        try? handle.seek(toOffset: moovBox.offset)
        guard let moovData = try? handle.read(upToCount: Int(moovBox.size)),
              moovData.count == Int(moovBox.size),
              let udta = findChildBox(named: "udta", in: moovData, parentHeaderSize: Int(moovBox.headerSize)) else {
            return (nil, nil, nil, nil)
        }
        let udtaData = moovData.subdata(in: Int(udta.offset)..<Int(udta.endOffset))
        guard let meta = findChildBox(named: "meta", in: udtaData, parentHeaderSize: Int(udta.headerSize)),
              meta.payloadSize >= 4 else { return (nil, nil, nil, nil) }
        let metaData = udtaData.subdata(in: Int(meta.offset)..<Int(meta.endOffset))
        let metaChildren = parseChildBoxes(in: metaData, startOffset: Int(meta.headerSize) + 4, endOffset: metaData.count)
        guard let ilst = metaChildren.first(where: { $0.type == "ilst" }) else { return (nil, nil, nil, nil) }
        
        var label: String? = nil
        var catalogNumber: String? = nil
        var conductor: String? = nil
        var orchestra: String? = nil
        let items = parseChildBoxes(in: metaData, startOffset: Int(ilst.payloadOffset), endOffset: Int(ilst.endOffset))
        for item in items where item.type == "----" {
            guard let freeform = parseFreeformItem(item, in: metaData),
                  freeform.mean == freeformMeanITunes,
                  let value = freeform.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { continue }
            // 同じ name が複数ある場合は最初の値を使う
            switch freeform.name.uppercased() {
            case freeformNameLabel where label == nil:
                label = value
            case freeformNameCatalogNumber where catalogNumber == nil:
                catalogNumber = value
            case freeformNameConductor where conductor == nil:
                conductor = value
            case freeformNameOrchestra where orchestra == nil:
                orchestra = value
            default:
                break
            }
        }
        return (label, catalogNumber, conductor, orchestra)
    }
    
    private static func makeDataAtom(typeIndicator: UInt32, payload: Data) -> Data {
        var body = Data(capacity: 8 + payload.count)
        appendUInt32BE(typeIndicator, to: &body)
        appendUInt32BE(0, to: &body) // locale
        body.append(payload)
        return makeBox(type: "data", payload: body)
    }
    
    private static func makeMdirHdlrBox() -> Data {
        // QuickTime / iTunes standard metadata handler: "mdir" + "appl"
        var payload = Data(capacity: 25)
        payload.append(contentsOf: [0, 0, 0, 0]) // version + flags
        payload.append(contentsOf: [0, 0, 0, 0]) // predefined
        payload.append(contentsOf: "mdir".utf8)
        payload.append(contentsOf: "appl".utf8)
        payload.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0, 0]) // reserved + empty name
        return makeBox(type: "hdlr", payload: payload)
    }
    
    private static func makeFreeBox(totalSize: Int) -> Data {
        let payloadLen = max(0, totalSize - 8)
        return makeBox(type: "free", payload: Data(count: payloadLen))
    }
    
    private static func makeBox(type: String, payload: Data) -> Data {
        makeBox(typeBytes: Array(type.utf8.prefix(4)), payload: payload)
    }
    
    private static func makeBox(typeBytes: [UInt8], payload: Data) -> Data {
        var box = Data(capacity: 8 + payload.count)
        appendUInt32BE(UInt32(8 + payload.count), to: &box)
        box.append(contentsOf: typeBytes)
        box.append(payload)
        return box
    }
    
    // MARK: - Box Scanning Helpers
    
    private static func listTopLevelBoxes(in handle: FileHandle, fileSize: UInt64) -> [BoxHeader] {
        var boxes: [BoxHeader] = []
        var offset: UInt64 = 0
        
        while offset + 8 <= fileSize {
            try? handle.seek(toOffset: offset)
            guard let header = try? handle.read(upToCount: 8), header.count == 8 else { break }
            let size32 = UInt64(readUInt32BE(from: header, at: 0))
            let typeStr = String(data: header.subdata(in: 4..<8), encoding: .isoLatin1) ?? ""
            
            let boxSize: UInt64
            let headerSize: UInt64
            if size32 == 1 {
                guard offset + 16 <= fileSize,
                      let ext = try? handle.read(upToCount: 8), ext.count == 8 else { break }
                boxSize = readUInt64BE(from: ext, at: 0)
                headerSize = 16
            } else if size32 == 0 {
                boxSize = fileSize - offset
                headerSize = 8
            } else {
                boxSize = size32
                headerSize = 8
            }
            
            guard boxSize >= headerSize, offset + boxSize <= fileSize else { break }
            boxes.append(BoxHeader(offset: offset, size: boxSize, headerSize: headerSize, type: typeStr))
            offset += boxSize
        }
        return boxes
    }
    
    private static func findTopLevelBox(named name: String, in handle: FileHandle, fileSize: UInt64) -> BoxHeader? {
        listTopLevelBoxes(in: handle, fileSize: fileSize).first { $0.type == name }
    }
    
    private static func parseChildBoxes(in data: Data, startOffset: Int, endOffset: Int) -> [BoxHeader] {
        var boxes: [BoxHeader] = []
        var offset = startOffset
        let limit = min(endOffset, data.count)
        
        while offset + 8 <= limit {
            let size32 = UInt64(readUInt32BE(from: data, at: offset))
            let typeStr = String(data: data.subdata(in: (offset + 4)..<(offset + 8)), encoding: .isoLatin1) ?? ""
            
            let boxSize: UInt64
            let headerSize: UInt64
            if size32 == 1 {
                guard offset + 16 <= limit else { break }
                boxSize = readUInt64BE(from: data, at: offset + 8)
                headerSize = 16
            } else if size32 == 0 {
                boxSize = UInt64(limit - offset)
                headerSize = 8
            } else {
                boxSize = size32
                headerSize = 8
            }
            
            guard boxSize >= headerSize, UInt64(offset) + boxSize <= UInt64(limit) else { break }
            boxes.append(BoxHeader(offset: UInt64(offset), size: boxSize, headerSize: headerSize, type: typeStr))
            offset += Int(boxSize)
        }
        return boxes
    }
    
    private static func findChildBox(named name: String, in data: Data, parentHeaderSize: Int) -> BoxHeader? {
        parseChildBoxes(in: data, startOffset: parentHeaderSize, endOffset: data.count).first { $0.type == name }
    }
    
    private static func copyRange(from src: FileHandle, to dst: FileHandle, offset: UInt64, length: UInt64) throws {
        try src.seek(toOffset: offset)
        var remaining = length
        let chunkSize: UInt64 = 1024 * 1024
        while remaining > 0 {
            let toRead = Int(min(chunkSize, remaining))
            guard let chunk = try src.read(upToCount: toRead), !chunk.isEmpty else {
                break
            }
            try dst.write(contentsOf: chunk)
            remaining -= UInt64(chunk.count)
        }
    }
    
    private static func readUInt32BE(from data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }
    
    private static func readUInt64BE(from data: Data, at offset: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(from: data, at: offset))
        let lo = UInt64(readUInt32BE(from: data, at: offset + 4))
        return (hi << 32) | lo
    }
    
    private static func writeUInt32BE(_ value: UInt32, to data: inout Data, at offset: Int) {
        data[offset]     = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }
    
    private static func writeUInt64BE(_ value: UInt64, to data: inout Data, at offset: Int) {
        writeUInt32BE(UInt32((value >> 32) & 0xFFFFFFFF), to: &data, at: offset)
        writeUInt32BE(UInt32(value & 0xFFFFFFFF), to: &data, at: offset + 4)
    }
    
    private static func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }
}
