//
//  AudioFileModels.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// ドロップで受け付ける音声ファイル形式
enum AudioSourceFormat: String, CaseIterable, Equatable, Sendable {
    case wav = "WAV"
    case alac = "ALAC"
    case flac = "FLAC"
    case dsf = "DSF"
    case wavPack = "WavPack"
}

/// 音声ファイルから抽出したトラック単位のメタデータ
struct ExtractedTrackMetadata: Equatable, Sendable {
    var trackNumber: Int?
    var trackTotal: Int?
    var title: String?
    var artist: String?
    var album: String?
    var albumArtist: String?
    var composer: String?
    var conductor: String? = nil
    var orchestra: String? = nil
    var genre: String?
    var year: String?
    var comment: String?
    var discNumber: Int?
    var discTotal: Int?
    /// レーベル（FLAC の LABEL、無ければ ORGANIZATION / ALAC の ----:com.apple.iTunes:LABEL / WavPack の Label）。FLAC / ALAC / WavPack から読み取る
    var label: String? = nil
    /// 規格番号（FLAC の CATALOGNUMBER / ALAC の ----:com.apple.iTunes:CATALOGNUMBER / WavPack の CatalogNumber）。FLAC / ALAC / WavPack から読み取る
    var catalogNumber: String? = nil
    
    var hasAnyTag: Bool {
        trackNumber != nil
            || trackTotal != nil
            || title != nil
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
            || discTotal != nil
            || label != nil
            || catalogNumber != nil
    }
}

/// 読み込み済みの音声ファイル情報
struct LoadedAudioFile: Equatable, Sendable {
    let url: URL
    let format: AudioSourceFormat
    let duration: TimeInterval?
    let sampleRate: Double?
    let bitDepth: Int?
    let isFloatPCM: Bool
    let metadata: ExtractedTrackMetadata?
    let detectedMetadataSources: [String]
    let appliedMetadataSource: String?
    let inPlaceInfo: MetadataInPlaceInfo?
    /// FLAC for Audio で出力された FLAC と判別できたか
    let isFLACForAudio: Bool
    
    init(
        url: URL,
        format: AudioSourceFormat,
        duration: TimeInterval? = nil,
        sampleRate: Double? = nil,
        bitDepth: Int? = nil,
        isFloatPCM: Bool = false,
        metadata: ExtractedTrackMetadata?,
        detectedMetadataSources: [String] = [],
        appliedMetadataSource: String? = nil,
        inPlaceInfo: MetadataInPlaceInfo? = nil,
        isFLACForAudio: Bool = false
    ) {
        self.url = url
        self.format = format
        self.duration = duration
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.isFloatPCM = isFloatPCM
        self.metadata = metadata
        self.detectedMetadataSources = detectedMetadataSources
        self.appliedMetadataSource = appliedMetadataSource
        self.inPlaceInfo = inPlaceInfo
        self.isFLACForAudio = isFLACForAudio
    }
}

/// 各コーデック固有のインプレース検査結果を型消去して保持する
struct MetadataInPlaceInfo: Equatable, Sendable {
    private let base: any Equatable & Sendable
    
    init<Inspection: Equatable & Sendable>(_ inspection: Inspection) {
        self.base = inspection
    }
    
    /// コーデック固有の検査結果を取り出す（型が異なる場合は nil）
    func inspection<Inspection: Equatable & Sendable>(as type: Inspection.Type) -> Inspection? {
        base as? Inspection
    }
    
    static func == (lhs: MetadataInPlaceInfo, rhs: MetadataInPlaceInfo) -> Bool {
        func isEqual<Inspection: Equatable & Sendable>(_ inspection: Inspection) -> Bool {
            rhs.inspection(as: Inspection.self) == inspection
        }
        return isEqual(lhs.base)
    }
}
