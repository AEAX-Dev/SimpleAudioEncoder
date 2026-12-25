//
//  ALACEncoder.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation
import AudioToolbox

/// リニア PCM データを ALAC (.m4a) へエンコードするエンコーダ
struct ALACEncoder: AudioTrackEncoder {
    let formatName = "ALAC"
    let fileExtension = "m4a"
    let supportsMetadata = true
    
    @discardableResult
    func encode(pcmData: Data, format: PCMFormat, to url: URL, metadata: ResolvedTrackMetadata?) async throws -> Bool {
        try await Task.detached(priority: .medium) {
            let fileManager = FileManager.default
            let localTempURL = fileManager.temporaryDirectory
                .appendingPathComponent("simpleaudioencoder_\(UUID().uuidString).m4a")
            defer { try? fileManager.removeItem(at: localTempURL) }
            
            // ローカル一時ファイルへエンコード＋メタデータ＆4 KB パディング付与まで完了させてから出力先へ 1 回だけ書き出す
            try self.writePCMData(url: localTempURL, pcmData: pcmData, format: format)
            let result = try MP4MetadataCodec.updateMetadata(
                at: localTempURL,
                metadata: metadata,
                ensurePadding: MP4MetadataCodec.defaultPaddingSize
            )
            try FileIOUtilities.replaceFileSafely(at: url, withLocalFileAt: localTempURL)
            return result.wroteTags
        }.value
    }
    
    /// PCM データから直接 ALAC をエンコードしてファイルを作成する
    private func writePCMData(url: URL, pcmData: Data, format: PCMFormat) throws {
        let bytesPerFrame = format.bytesPerFrame
        guard bytesPerFrame > 0, pcmData.count % bytesPerFrame == 0 else {
            throw AudioEncodeError.alacEncodeFailed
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
        
        // 2. 出力フォーマット (ALAC)
        let alacFormatFlags: AudioFormatFlags
        switch format.bitDepth {
        case 16: alacFormatFlags = kAppleLosslessFormatFlag_16BitSourceData
        case 20: alacFormatFlags = kAppleLosslessFormatFlag_20BitSourceData
        case 24: alacFormatFlags = kAppleLosslessFormatFlag_24BitSourceData
        case 32: alacFormatFlags = kAppleLosslessFormatFlag_32BitSourceData
        default: alacFormatFlags = 0
        }
        
        var outputDesc = AudioStreamBasicDescription()
        outputDesc.mSampleRate = format.sampleRate
        outputDesc.mFormatID = kAudioFormatAppleLossless
        outputDesc.mFormatFlags = alacFormatFlags
        outputDesc.mChannelsPerFrame = UInt32(format.channels)
        outputDesc.mFramesPerPacket = 0
        outputDesc.mBytesPerPacket = 0
        outputDesc.mBytesPerFrame = 0
        outputDesc.mBitsPerChannel = 0
        
        // 3. ファイル作成 (.m4a 形式で直接出力)
        var extFile: ExtAudioFileRef? = nil
        var status = ExtAudioFileCreateWithURL(
            url as CFURL,
            kAudioFileM4AType,
            &outputDesc,
            nil,
            AudioFileFlags.eraseFile.rawValue,
            &extFile
        )
        guard status == noErr, let fileRef = extFile else {
            throw AudioEncodeError.alacEncodeFailed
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
            throw AudioEncodeError.alacEncodeFailed
        }
        
        // 5. PCM データの書き込み（チャンク単位で書き込み）
        let totalFrames = pcmData.count / bytesPerFrame
        let framesPerChunk = 65536
        
        try pcmData.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                if totalFrames == 0 { return }
                throw AudioEncodeError.alacEncodeFailed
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
                    throw AudioEncodeError.alacEncodeFailed
                }
                frameOffset += chunkFrames
            }
        }
    }
}
