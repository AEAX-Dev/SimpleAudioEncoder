//
//  AudioMetadataCodec.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation
import AVFoundation
import CoreMedia

// MARK: - Format Resolution

extension AudioSourceFormat {
    /// 拡張子から形式を決める（拡張子と形式の対応はここにのみ記述する）
    init?(fileExtension: String) {
        switch fileExtension.lowercased() {
        case "wav": self = .wav
        case "flac": self = .flac
        case "m4a": self = .alac
        case "dsf": self = .dsf
        case "wv": self = .wavPack
        default: return nil
        }
    }
    
    /// 拡張子だけでは形式を確定できず、中身の確認が必要か（.m4a は ALAC とは限らない）
    var requiresContentVerification: Bool {
        self == .alac
    }
    
    /// 形式に対応するメタデータコーデックを返す（形式ごとの唯一の分岐点）
    func makeMetadataCodec() -> any AudioMetadataCodec {
        switch self {
        case .wav: return WAVMetadataCodec()
        case .alac: return MP4MetadataCodec()
        case .flac: return FLACMetadataCodec()
        case .dsf: return DSFMetadataCodec()
        case .wavPack: return WavPackMetadataCodec()
        }
    }
}

// MARK: - Common Types

/// メタデータ書き込み時の共通オプション（該当しないコーデックは無視する）
struct MetadataWriteOptions: Sendable {
    var id3Version: ID3TagVersion = .v2_3
}

/// コーデックによるファイル読み込みの結果
enum CodecFileLoadResult: Sendable {
    case loaded(LoadedAudioFile)
    /// この形式ではなかった（例: AAC の .m4a、不正な DSF など）
    case unmatchedFormat(reason: String)
}

/// 書き込み対象のタグの種類
enum MetadataTagKind: Equatable, Sendable {
    case id3(ID3TagVersion)
    case vorbisComment
    case iTunes
    case apeV2
}

/// 既存音声ファイルへのメタデータ適用結果（事実のみ。表示文言は AudioMetadataWriter 側で作る）
struct AudioMetadataApplyResult: Sendable {
    let format: AudioSourceFormat
    let tagKind: MetadataTagKind
    /// タグを書き込んだ場合は true、タグを削除した場合は false
    let wroteTag: Bool
    /// WAV の LIST/INFO チャンクを削除したか
    var removedListInfo: Bool = false
    /// このアプリで扱わないため、そのまま残したタグ項目の数（WavPack のみ）
    var preservedItemCount: Int = 0
    let usedInPlaceUpdate: Bool
    /// 適用後のファイルを FLAC for Audio で出力された FLAC と判別できるか
    var isFLACForAudio: Bool = false
}

/// 音声ファイルのストリーム仕様
struct AudioStreamSpec {
    let sampleRate: Double?
    let bitDepth: Int?
    let isFloatPCM: Bool
    
    init(sampleRate: Double?, bitDepth: Int?, isFloatPCM: Bool = false) {
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.isFloatPCM = isFloatPCM
    }
}

// MARK: - Protocol

/// 既存音声ファイルのメタデータを読み書きする共通プロトコル
protocol AudioMetadataCodec: Sendable {
    var format: AudioSourceFormat { get }
    
    /// レーベル・規格番号をタグとして読み書きできる形式か
    var supportsLabelAndCatalogNumber: Bool { get }
    
    /// ログ等に表示するタグ形式名（例: "ID3v2.3", "Vorbis Comment", "iTunes (MP4)"）
    func tagFormatDisplayName(options: MetadataWriteOptions) -> String
    
    /// 音声ファイルからストリーム情報・メタデータ・インプレース検査情報を読み込む
    func loadFile(from url: URL) async -> CodecFileLoadResult
    
    /// 既存ファイルのインプレース更新可否を再検査する（メタデータ適用後の更新用）
    func inspectInPlace(at url: URL) -> MetadataInPlaceInfo
    
    /// 検査情報と新しいメタデータから、インプレース更新可能かを判定する
    func canUpdateInPlace(
        _ info: MetadataInPlaceInfo,
        metadata: ResolvedTrackMetadata?,
        options: MetadataWriteOptions
    ) -> Bool
    
    /// メタデータを無劣化で書き込む
    func applyMetadata(
        _ metadata: ResolvedTrackMetadata?,
        to url: URL,
        options: MetadataWriteOptions
    ) throws -> AudioMetadataApplyResult
}

// MARK: - Shared Helpers

extension AudioMetadataCodec {
    /// 音声ファイルの再生時間（秒）を取得する
    static func extractDuration(from url: URL) async -> TimeInterval? {
        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite && seconds >= 0 {
                return seconds
            }
        }
        if let audioFile = try? AVAudioFile(forReading: url) {
            let sampleRate = audioFile.fileFormat.sampleRate
            if sampleRate > 0 {
                let seconds = Double(audioFile.length) / sampleRate
                if seconds.isFinite && seconds >= 0 {
                    return seconds
                }
            }
        }
        return nil
    }
    
    var supportsLabelAndCatalogNumber: Bool { false }
    
    static func parseLeadingInt(_ value: String) -> Int? {
        let firstPart = value.split(separator: "/").first.map(String.init) ?? value
        guard let num = Int(firstPart.trimmingCharacters(in: .whitespaces)), num > 0 else {
            return nil
        }
        return num
    }
    
    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
