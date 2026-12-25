//
//  FLACEncoder.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation
import AudioToolbox

/// リニア PCM データを FLAC (.flac) へ直接エンコードするエンコーダ（中間 WAV なし）
struct FLACEncoder: AudioTrackEncoder {
    let formatName = "FLAC"
    let fileExtension = "flac"
    let supportsMetadata = true
    
    @discardableResult
    func encode(pcmData: Data, format: PCMFormat, to url: URL, metadata: ResolvedTrackMetadata?) async throws -> Bool {
        try await Task.detached(priority: .medium) {
            let fileManager = FileManager.default
            let localTempURL = fileManager.temporaryDirectory
                .appendingPathComponent("simpleaudioencoder_\(UUID().uuidString).flac")
            defer { try? fileManager.removeItem(at: localTempURL) }
            
            // ローカル一時ファイルへエンコード＋メタデータ＆4 KB パディング付与まで完了させてから出力先へ 1 回だけ書き出す
            try self.writePCMData(url: localTempURL, pcmData: pcmData, format: format)
            let comments = FLACMetadataCodec.makeVorbisComments(from: metadata)
            do {
                _ = try FLACMetadataCodec.updateVorbisComment(
                    in: localTempURL,
                    comments: comments,
                    vendor: "SimpleAudioEncoder",
                    ensurePadding: FLACMetadataCodec.defaultPaddingSize
                )
            } catch is FLACMetadataError {
                // エンコード中の失敗は、従来どおりエンコード失敗として伝える
                throw AudioEncodeError.flacEncodeFailed
            }
            try FileIOUtilities.replaceFileSafely(at: url, withLocalFileAt: localTempURL)
            return !comments.isEmpty
        }.value
    }
    
    /// PCM データから直接 FLAC をエンコードしてファイルを作成する（圧縮率はデフォルト固定）
    private func writePCMData(url: URL, pcmData: Data, format: PCMFormat) throws {
        let bytesPerFrame = format.bytesPerFrame
        guard bytesPerFrame > 0, pcmData.count % bytesPerFrame == 0 else {
            throw AudioEncodeError.flacEncodeFailed
        }
        
        // 1. 入力フォーマット (PCM: Signed Integer, Little-Endian, Packed)
        var inputDesc = AudioStreamBasicDescription(
            mSampleRate: format.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(bytesPerFrame),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(bytesPerFrame),
            mChannelsPerFrame: UInt32(format.channels),
            mBitsPerChannel: UInt32(format.bitDepth),
            mReserved: 0
        )
        
        // 2. 出力フォーマット (FLAC, 圧縮率は固定・デフォルト)
        // CoreAudio FLAC エンコーダは 16 / 20 / 24-bit に対応（32-bit 入力時は 24-bit へフォールバック）
        let flacFormatFlags: AudioFormatFlags
        switch format.bitDepth {
        case 16: flacFormatFlags = kAppleLosslessFormatFlag_16BitSourceData
        case 20: flacFormatFlags = kAppleLosslessFormatFlag_20BitSourceData
        case 24: flacFormatFlags = kAppleLosslessFormatFlag_24BitSourceData
        default: flacFormatFlags = kAppleLosslessFormatFlag_24BitSourceData
        }
        
        var outputDesc = AudioStreamBasicDescription()
        outputDesc.mSampleRate = format.sampleRate
        outputDesc.mFormatID = kAudioFormatFLAC
        outputDesc.mFormatFlags = flacFormatFlags
        outputDesc.mChannelsPerFrame = UInt32(format.channels)
        outputDesc.mFramesPerPacket = 0
        outputDesc.mBytesPerPacket = 0
        outputDesc.mBytesPerFrame = 0
        outputDesc.mBitsPerChannel = 0
        
        // 3. ファイル作成 (.flac 形式で直接出力)
        var extFile: ExtAudioFileRef? = nil
        var status = ExtAudioFileCreateWithURL(
            url as CFURL,
            kAudioFileFLACType,
            &outputDesc,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &extFile
        )
        guard status == noErr, let fileRef = extFile else {
            throw AudioEncodeError.flacEncodeFailed
        }
        
        defer {
            ExtAudioFileDispose(fileRef)
        }
        
        // 4. クライアントフォーマット (入力データ仕様) を指定
        status = ExtAudioFileSetProperty(
            fileRef,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &inputDesc
        )
        guard status == noErr else {
            throw AudioEncodeError.flacEncodeFailed
        }
        
        // 5. PCM データの書き込み（チャンク単位で書き込み）
        let totalFrames = pcmData.count / bytesPerFrame
        let framesPerChunk = 65536
        
        try pcmData.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                if totalFrames == 0 { return }
                throw AudioEncodeError.flacEncodeFailed
            }
            
            var frameOffset = 0
            while frameOffset < totalFrames {
                let chunkFrames = min(framesPerChunk, totalFrames - frameOffset)
                let byteOffset = frameOffset * bytesPerFrame
                let chunkBytes = chunkFrames * bytesPerFrame
                
                var bufferList = AudioBufferList()
                bufferList.mNumberBuffers = 1
                bufferList.mBuffers.mNumberChannels = UInt32(format.channels)
                bufferList.mBuffers.mDataByteSize = UInt32(chunkBytes)
                bufferList.mBuffers.mData = UnsafeMutableRawPointer(mutating: baseAddress.advanced(by: byteOffset))
                
                status = ExtAudioFileWrite(fileRef, UInt32(chunkFrames), &bufferList)
                guard status == noErr else {
                    throw AudioEncodeError.flacEncodeFailed
                }
                frameOffset += chunkFrames
            }
        }
    }
}
