//
//  AudioTrackEncoder.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// エンコード処理で発生するエラー
enum AudioEncodeError: LocalizedError {
    case alacEncodeFailed
    case flacEncodeFailed
    case wavPackPCMUnsupported
    
    var errorDescription: String? {
        switch self {
        case .alacEncodeFailed:
            return L10n.tr(
                "ALAC（Apple Lossless）エンコードに失敗しました。",
                "ALAC (Apple Lossless) encoding failed."
            )
        case .flacEncodeFailed:
            return L10n.tr(
                "FLAC エンコードに失敗しました。",
                "FLAC encoding failed."
            )
        case .wavPackPCMUnsupported:
            return L10n.tr(
                "WavPack 出力は DSF（DSD）入力のみ対応しています。",
                "WavPack output supports only DSF (DSD) input."
            )
        }
    }
}

/// 可逆圧縮の出力フォーマット
enum LosslessFormat: String, CaseIterable, Identifiable, Sendable {
    case alac = "ALAC"
    case flac = "FLAC"
    case flacForAudio = "FLAC for Audio"
    case wavPack = "WavPack"
    
    var id: String { self.rawValue }
    
    var fileExtension: String {
        switch self {
        case .alac: return "m4a"
        case .flac, .flacForAudio: return "flac"
        case .wavPack: return "wv"
        }
    }
    
    var displayName: String {
        switch self {
        case .alac: return "ALAC (Apple Lossless)"
        case .flac: return "FLAC"
        case .flacForAudio: return "FLAC for Audio"
        case .wavPack: return "WavPack (DSD)"
        }
    }
    
    func makeEncoder() -> any AudioTrackEncoder {
        switch self {
        case .alac: return ALACEncoder()
        case .flac: return FLACEncoder()
        case .flacForAudio: return FLACSimpleEncoder()
        case .wavPack: return WavPackDSDEncoder()
        }
    }
    
    /// 入力として DSF（DSD）を受け付ける形式か（false の場合は整数 PCM の WAV が入力）
    var takesDSDInput: Bool {
        self == .wavPack
    }
    
    /// DSF 入力用のエンコーダ（DSF を入力にしない形式では nil）
    func makeDSDEncoder() -> (any DSDTrackEncoder)? {
        switch self {
        case .wavPack: return WavPackDSDEncoder()
        case .alac, .flac, .flacForAudio: return nil
        }
    }
}

/// リニア PCM のフォーマット仕様（Signed Integer, Little-Endian, Interleaved / Packed）
struct PCMFormat: Equatable, Sendable {
    let sampleRate: Double
    let bitDepth: Int
    let channels: Int
    
    var bytesPerSample: Int { (bitDepth + 7) / 8 }
    var bytesPerFrame: Int { bytesPerSample * channels }
    
    static let cdQuality = PCMFormat(sampleRate: 44100.0, bitDepth: 16, channels: 2)
}

/// リニア PCM を任意の音声ファイルへ書き出す共通プロトコル
protocol AudioTrackEncoder: Sendable {
    var formatName: String { get }
    var fileExtension: String { get }
    var supportsMetadata: Bool { get }
    
    /// PCM データを指定 URL へエンコードして書き出す。
    /// - Returns: メタデータタグをファイルに反映した場合は `true`
    @discardableResult
    func encode(pcmData: Data, format: PCMFormat, to url: URL, metadata: ResolvedTrackMetadata?) async throws -> Bool
}
