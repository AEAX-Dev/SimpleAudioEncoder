//
//  FLACSimpleEncoder.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation
import CryptoKit

/// リニア PCM データ用の軽量デコード FLAC (.flac) エンコーダ
///
/// - LPC なし（SUBFRAME_FIXED 次数 0...4 のみ）
/// - ステレオ相関なし（チャンネル独立）
/// - 単一 Rice パーティション
/// - 中間 WAV なし・CryptoKit によるネイティブ MD5・ポインタ直書きによる高速処理
struct FLACSimpleEncoder: AudioTrackEncoder {
    let formatName = "FLAC for Audio"
    let fileExtension = "flac"
    let supportsMetadata = true
    
    private static let defaultBlockSize: Int = 4096
    private static let defaultPaddingSize: Int = 2048
    
    // MARK: - CRC Tables
    
    private static let crc8Table: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 {
            var crc = UInt8(i)
            for _ in 0..<8 {
                crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) : (crc << 1)
            }
            table[i] = crc
        }
        return table
    }()
    
    private static let crc16Table: [UInt16] = {
        var table = [UInt16](repeating: 0, count: 256)
        for i in 0..<256 {
            var crc = UInt16(i) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x8005) : (crc << 1)
            }
            table[i] = crc
        }
        return table
    }()
    
    // MARK: - AudioTrackEncoder
    
    @discardableResult
    func encode(pcmData: Data, format: PCMFormat, to url: URL, metadata: ResolvedTrackMetadata?) async throws -> Bool {
        try await Task.detached(priority: .userInitiated) {
            let t0 = Date()
            NSLog("[FLACSimpleEncoder] Start encoding %d bytes (%.0f Hz / %d-bit / %dch) -> %@", pcmData.count, format.sampleRate, format.bitDepth, format.channels, url.lastPathComponent)
            let comments = FLACMetadataCodec.makeVorbisComments(from: metadata)
            // ローカル一時ファイルへエンコードを完了させてから出力先へ 1 回だけ配置する
            // （失敗時に既存の出力ファイルを壊さない・ネットワークドライブへの細かい書き込みを避ける）
            let fileManager = FileManager.default
            let localTempURL = fileManager.temporaryDirectory
                .appendingPathComponent("simpleaudioencoder_\(UUID().uuidString).flac")
            defer { try? fileManager.removeItem(at: localTempURL) }
            try await self.encodePCM(pcmData, format: format, to: localTempURL, comments: comments)
            try FileIOUtilities.replaceFileSafely(at: url, withLocalFileAt: localTempURL)
            let elapsed = Date().timeIntervalSince(t0)
            NSLog("[FLACSimpleEncoder] Finished in %.2f sec", elapsed)
            return !comments.isEmpty
        }.value
    }
    
    // MARK: - Core Encoding Pipeline
    
    private struct EncodedChunk: Sendable {
        let chunkIndex: Int
        let frameCount: Int
        let data: Data
        let minFrameSize: UInt32
        let maxFrameSize: UInt32
    }
    
    private func encodePCM(_ pcmData: Data, format: PCMFormat, to url: URL, comments: [(key: String, value: String)]) async throws {
        let bytesPerFrame = format.bytesPerFrame
        guard format.channels >= 1, format.channels <= 8,
              format.bitDepth == 16 || format.bitDepth == 24 || format.bitDepth == 32,
              format.sampleRate > 0, format.sampleRate <= 655350,
              bytesPerFrame > 0, pcmData.count % bytesPerFrame == 0 else {
            throw AudioEncodeError.flacEncodeFailed
        }
        let totalSamples = pcmData.count / bytesPerFrame
        
        // 1. MD5 計算をフレームエンコードと並列で開始
        let md5Task = Task.detached(priority: .userInitiated) {
            Array(Insecure.MD5.hash(data: pcmData))
        }
        
        // 2. 出力ファイルを新規作成
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            md5Task.cancel()
            throw AudioEncodeError.flacEncodeFailed
        }
        let fileHandle: FileHandle
        do {
            fileHandle = try FileHandle(forWritingTo: url)
        } catch {
            md5Task.cancel()
            throw AudioEncodeError.flacEncodeFailed
        }
        
        let hasComments = !comments.isEmpty
        
        do {
            // 3. 仮の STREAMINFO ヘッダ（42バイト）を書き込む（後続に PADDING ブロックがあるため last=false）
            let placeholderHeader = makeStreamHeader(
                format: format,
                minFrameSize: 0,
                maxFrameSize: 0,
                totalSamples: UInt64(totalSamples),
                md5: [UInt8](repeating: 0, count: 16),
                isLastMetadataBlock: false
            )
            try fileHandle.write(contentsOf: placeholderHeader)
            
            // 4. メタデータがあれば VORBIS_COMMENT ブロックを続けて書き込む
            if hasComments {
                let vorbisBlock = try makeVorbisCommentBlock(comments: comments, isLastMetadataBlock: false)
                try fileHandle.write(contentsOf: vorbisBlock)
            }
            
            // 4.5 今後のメタデータ編集をインプレースで行えるよう PADDING ブロック (2 KB) を書き込む
            let paddingBlock = makePaddingBlock(length: Self.defaultPaddingSize, isLastMetadataBlock: true)
            try fileHandle.write(contentsOf: paddingBlock)
            
            // 5. チャンク単位でマルチコア並列エンコードし、チャンク順に書き出す
            let blockSize = Self.defaultBlockSize
            let totalFLACFrames = (totalSamples + blockSize - 1) / blockSize
            let framesPerChunk = 64
            let totalChunks = (totalFLACFrames + framesPerChunk - 1) / framesPerChunk
            let maxConcurrency = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))
            
            var minFrameSize: UInt32 = .max
            var maxFrameSize: UInt32 = 0
            var writtenSamples = 0
            let loopStart = Date()
            var nextProgressPercent = 25
            
            if totalChunks > 0 {
                try await withThrowingTaskGroup(of: EncodedChunk.self) { group in
                    var nextSubmitChunk = 0
                    var nextWriteChunk = 0
                    var pendingChunks: [Int: EncodedChunk] = [:]
                    pendingChunks.reserveCapacity(maxConcurrency * 2)
                    
                    func submitNextChunk() {
                        guard nextSubmitChunk < totalChunks else { return }
                        let chunkIdx = nextSubmitChunk
                        nextSubmitChunk += 1
                        let startFLACFrame = chunkIdx * framesPerChunk
                        let endFLACFrame = min(startFLACFrame + framesPerChunk, totalFLACFrames)
                        group.addTask(priority: .userInitiated) {
                            try self.encodeChunk(
                                pcmData: pcmData,
                                format: format,
                                totalSamples: totalSamples,
                                chunkIndex: chunkIdx,
                                startFLACFrame: startFLACFrame,
                                endFLACFrame: endFLACFrame
                            )
                        }
                    }
                    
                    let initialBatch = min(maxConcurrency, totalChunks)
                    for _ in 0..<initialBatch {
                        submitNextChunk()
                    }
                    
                    while let finished = try await group.next() {
                        try Task.checkCancellation()
                        pendingChunks[finished.chunkIndex] = finished
                        
                        while let ready = pendingChunks.removeValue(forKey: nextWriteChunk) {
                            try fileHandle.write(contentsOf: ready.data)
                            if ready.minFrameSize < minFrameSize { minFrameSize = ready.minFrameSize }
                            if ready.maxFrameSize > maxFrameSize { maxFrameSize = ready.maxFrameSize }
                            writtenSamples += ready.frameCount
                            nextWriteChunk += 1
                            
                            if totalSamples > 0 {
                                let percent = Int((Double(writtenSamples) / Double(totalSamples)) * 100.0)
                                if percent >= nextProgressPercent {
                                    NSLog("[FLACSimpleEncoder] Progress: %d%% (%.2f sec elapsed)", percent, Date().timeIntervalSince(loopStart))
                                    while nextProgressPercent <= percent {
                                        nextProgressPercent += 25
                                    }
                                }
                            }
                        }
                        
                        submitNextChunk()
                    }
                }
            }
            
            // 6. 並列計算していた MD5 の完了を待ち、先頭 42 バイトの STREAMINFO を確定値で上書き
            let md5Digest = await md5Task.value
            let finalMinFrameSize = (minFrameSize == .max) ? 0 : minFrameSize
            let finalHeader = makeStreamHeader(
                format: format,
                minFrameSize: finalMinFrameSize,
                maxFrameSize: maxFrameSize,
                totalSamples: UInt64(totalSamples),
                md5: md5Digest,
                isLastMetadataBlock: false
            )
            try fileHandle.seek(toOffset: 0)
            try fileHandle.write(contentsOf: finalHeader)
            try fileHandle.close()
        } catch is CancellationError {
            md5Task.cancel()
            try? fileHandle.close()
            try? FileManager.default.removeItem(at: url)
            throw CancellationError()
        } catch {
            md5Task.cancel()
            try? fileHandle.close()
            try? FileManager.default.removeItem(at: url)
            throw AudioEncodeError.flacEncodeFailed
        }
    }
    
    /// 指定された FLAC フレーム範囲 `[startFLACFrame, endFLACFrame)` を独立してエンコードする
    private func encodeChunk(
        pcmData: Data,
        format: PCMFormat,
        totalSamples: Int,
        chunkIndex: Int,
        startFLACFrame: Int,
        endFLACFrame: Int
    ) throws -> EncodedChunk {
        let blockSize = Self.defaultBlockSize
        let channels = format.channels
        let bitsPerSample = format.bitDepth
        let bytesPerSample = format.bytesPerSample
        let bytesPerFrame = format.bytesPerFrame
        
        let channelBufs = UnsafeMutablePointer<Int32>.allocate(capacity: channels * blockSize)
        let folded = UnsafeMutablePointer<UInt64>.allocate(capacity: blockSize)
        let frameBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: blockSize * bytesPerFrame + 1024)
        defer {
            channelBufs.deallocate()
            folded.deallocate()
            frameBuf.deallocate()
        }
        
        let frameCountInChunk = endFLACFrame - startFLACFrame
        var chunkData = Data()
        chunkData.reserveCapacity(frameCountInChunk * blockSize * bytesPerFrame / 2)
        
        var minFrameSize: UInt32 = .max
        var maxFrameSize: UInt32 = 0
        var encodedSamples = 0
        
        try Self.crc8Table.withUnsafeBufferPointer { crc8Buf in
            try Self.crc16Table.withUnsafeBufferPointer { crc16Buf in
                let crc8Ptr = crc8Buf.baseAddress!
                let crc16Ptr = crc16Buf.baseAddress!
                
                try pcmData.withUnsafeBytes { rawBuffer in
                    guard let basePtr = rawBuffer.baseAddress else { return }
                    
                    for flacFrameIdx in startFLACFrame..<endFLACFrame {
                        if (flacFrameIdx & 0x7) == 0 {
                            try Task.checkCancellation()
                        }
                        
                        let sampleOffset = flacFrameIdx * blockSize
                        let count = min(blockSize, totalSamples - sampleOffset)
                        
                        // デインターリーブ & Int32 へ符号拡張
                        switch bytesPerSample {
                        case 2:
                            let int16Ptr = basePtr.assumingMemoryBound(to: Int16.self)
                            var samplePtr = int16Ptr.advanced(by: sampleOffset &* channels)
                            var i = 0
                            while i < count {
                                var ch = 0
                                while ch < channels {
                                    channelBufs[ch &* blockSize &+ i] = Int32(Int16(littleEndian: samplePtr[ch]))
                                    ch &+= 1
                                }
                                samplePtr = samplePtr.advanced(by: channels)
                                i &+= 1
                            }
                        case 3:
                            let bytePtr = basePtr.assumingMemoryBound(to: UInt8.self)
                            var ptr = bytePtr.advanced(by: sampleOffset &* bytesPerFrame)
                            var i = 0
                            while i < count {
                                var ch = 0
                                while ch < channels {
                                    let b0 = Int32(ptr[0])
                                    let b1 = Int32(ptr[1]) &<< 8
                                    let b2 = Int32(Int8(bitPattern: ptr[2])) &<< 16
                                    channelBufs[ch &* blockSize &+ i] = b0 | b1 | b2
                                    ptr = ptr.advanced(by: 3)
                                    ch &+= 1
                                }
                                i &+= 1
                            }
                        default:
                            let int32Ptr = basePtr.assumingMemoryBound(to: Int32.self)
                            var samplePtr = int32Ptr.advanced(by: sampleOffset &* channels)
                            var i = 0
                            while i < count {
                                var ch = 0
                                while ch < channels {
                                    channelBufs[ch &* blockSize &+ i] = Int32(littleEndian: samplePtr[ch])
                                    ch &+= 1
                                }
                                samplePtr = samplePtr.advanced(by: channels)
                                i &+= 1
                            }
                        }
                        
                        var outIdx = writeFrameHeader(
                            to: frameBuf,
                            format: format,
                            blockSize: count,
                            frameNumber: UInt64(flacFrameIdx),
                            crc8Ptr: crc8Ptr
                        )
                        
                        var bitBuf: UInt64 = 0
                        var bitCnt: Int = 0
                        var ch = 0
                        while ch < channels {
                            writeSubframe(
                                samples: channelBufs.advanced(by: ch &* blockSize),
                                count: count,
                                bitsPerSample: bitsPerSample,
                                folded: folded,
                                out: frameBuf,
                                outIdx: &outIdx,
                                bitBuf: &bitBuf,
                                bitCnt: &bitCnt
                            )
                            ch &+= 1
                        }
                        
                        while bitCnt >= 8 {
                            bitCnt &-= 8
                            frameBuf[outIdx] = UInt8(truncatingIfNeeded: bitBuf &>> bitCnt)
                            outIdx &+= 1
                        }
                        if bitCnt > 0 {
                            frameBuf[outIdx] = UInt8(truncatingIfNeeded: bitBuf &<< (8 &- bitCnt))
                            outIdx &+= 1
                        }
                        
                        var crc16: UInt16 = 0
                        var c = 0
                        while c < outIdx {
                            let idx = Int(((crc16 &>> 8) ^ UInt16(frameBuf[c])) & 0xFF)
                            crc16 = (crc16 &<< 8) ^ crc16Ptr[idx]
                            c &+= 1
                        }
                        frameBuf[outIdx] = UInt8(truncatingIfNeeded: crc16 &>> 8)
                        frameBuf[outIdx &+ 1] = UInt8(truncatingIfNeeded: crc16)
                        outIdx &+= 2
                        
                        let frameLen = UInt32(outIdx)
                        if frameLen < minFrameSize { minFrameSize = frameLen }
                        if frameLen > maxFrameSize { maxFrameSize = frameLen }
                        
                        chunkData.append(frameBuf, count: outIdx)
                        encodedSamples &+= count
                    }
                }
            }
        }
        
        return EncodedChunk(
            chunkIndex: chunkIndex,
            frameCount: encodedSamples,
            data: chunkData,
            minFrameSize: minFrameSize,
            maxFrameSize: maxFrameSize
        )
    }
    
    // MARK: - STREAMINFO & VORBIS_COMMENT
    
    private func makeStreamHeader(
        format: PCMFormat,
        minFrameSize: UInt32,
        maxFrameSize: UInt32,
        totalSamples: UInt64,
        md5: [UInt8],
        isLastMetadataBlock: Bool
    ) -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(42)
        
        // "fLaC"
        bytes.append(0x66)
        bytes.append(0x4C)
        bytes.append(0x61)
        bytes.append(0x43)
        
        // Metadata block header: STREAMINFO (type 0), length = 34
        bytes.append(isLastMetadataBlock ? 0x80 : 0x00)
        bytes.append(0x00)
        bytes.append(0x00)
        bytes.append(34)
        
        // min/max block size (4096 = 0x1000)
        let bs = UInt16(Self.defaultBlockSize)
        bytes.append(UInt8((bs >> 8) & 0xFF))
        bytes.append(UInt8(bs & 0xFF))
        bytes.append(UInt8((bs >> 8) & 0xFF))
        bytes.append(UInt8(bs & 0xFF))
        
        // min/max frame size (24-bit each)
        bytes.append(UInt8((minFrameSize >> 16) & 0xFF))
        bytes.append(UInt8((minFrameSize >> 8) & 0xFF))
        bytes.append(UInt8(minFrameSize & 0xFF))
        bytes.append(UInt8((maxFrameSize >> 16) & 0xFF))
        bytes.append(UInt8((maxFrameSize >> 8) & 0xFF))
        bytes.append(UInt8(maxFrameSize & 0xFF))
        
        // 64-bit packed field: sampleRate(20) | (channels-1)(3) | (bps-1)(5) | totalSamples(36)
        let sr = UInt64(format.sampleRate.rounded())
        let packed: UInt64 = (sr << 44)
            | (UInt64(format.channels - 1) << 41)
            | (UInt64(format.bitDepth - 1) << 36)
            | (totalSamples & 0x000F_FFFF_FFFF)
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((packed >> shift) & 0xFF))
        }
        
        // 16-byte MD5 signature
        bytes.append(contentsOf: md5)
        return bytes
    }
    
    private func makeVorbisCommentBlock(
        comments: [(key: String, value: String)],
        isLastMetadataBlock: Bool
    ) throws -> Data {
        func appendUInt32LE(_ value: UInt32, to data: inout Data) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        
        var payload = Data()
        let vendorData = Data("SimpleAudioEncoderEx".utf8)
        appendUInt32LE(UInt32(vendorData.count), to: &payload)
        payload.append(vendorData)
        appendUInt32LE(UInt32(comments.count), to: &payload)
        for (key, value) in comments {
            let entryData = Data("\(key)=\(value)".utf8)
            appendUInt32LE(UInt32(entryData.count), to: &payload)
            payload.append(entryData)
        }
        
        guard payload.count <= 0xFFFFFF else {
            throw AudioEncodeError.flacEncodeFailed
        }
        
        var block = Data(capacity: 4 + payload.count)
        let headerByte: UInt8 = (isLastMetadataBlock ? 0x80 : 0x00) | 4 // VORBIS_COMMENT
        let len = payload.count
        block.append(headerByte)
        block.append(UInt8((len >> 16) & 0xFF))
        block.append(UInt8((len >> 8) & 0xFF))
        block.append(UInt8(len & 0xFF))
        block.append(payload)
        return block
    }
    
    private func makePaddingBlock(length: Int, isLastMetadataBlock: Bool) -> Data {
        var block = Data(capacity: 4 + length)
        let headerByte: UInt8 = (isLastMetadataBlock ? 0x80 : 0x00) | 1 // PADDING
        block.append(headerByte)
        block.append(UInt8((length >> 16) & 0xFF))
        block.append(UInt8((length >> 8) & 0xFF))
        block.append(UInt8(length & 0xFF))
        block.append(Data(count: length))
        return block
    }
    
    // MARK: - Frame Header
    
    private static func flacSampleRateCode(_ sampleRate: UInt32) -> UInt8 {
        switch sampleRate {
        case 88200:  return 0b0001
        case 176400: return 0b0010
        case 192000: return 0b0011
        case 8000:   return 0b0100
        case 16000:  return 0b0101
        case 22050:  return 0b0110
        case 24000:  return 0b0111
        case 32000:  return 0b1000
        case 44100:  return 0b1001
        case 48000:  return 0b1010
        case 96000:  return 0b1011
        default:     return 0b0000 // get from STREAMINFO
        }
    }
    
    private static func flacSampleSizeCode(_ bitsPerSample: Int) -> UInt8 {
        switch bitsPerSample {
        case 8:  return 0b001
        case 12: return 0b010
        case 16: return 0b100
        case 20: return 0b101
        case 24: return 0b110
        default: return 0b000 // get from STREAMINFO
        }
    }
    
    private func writeFrameHeader(
        to out: UnsafeMutablePointer<UInt8>,
        format: PCMFormat,
        blockSize: Int,
        frameNumber: UInt64,
        crc8Ptr: UnsafePointer<UInt8>
    ) -> Int {
        var idx = 0
        // Sync (14b = 0x3FFE) + Reserved (1b = 0) + Fixed blocking strategy (1b = 0)
        out[idx] = 0xFF; idx &+= 1
        out[idx] = 0xF8; idx &+= 1
        
        // Block size (4b) + Sample rate code (4b)
        let isStandardBlock = (blockSize == Self.defaultBlockSize)
        let srCode = Self.flacSampleRateCode(UInt32(format.sampleRate.rounded()))
        out[idx] = (isStandardBlock ? 0xC0 : 0x70) | srCode; idx &+= 1
        
        // Channel assignment: independent (channels - 1) (4b) + Sample size (3b) + Reserved (1b = 0)
        let bpsCode = Self.flacSampleSizeCode(format.bitDepth)
        out[idx] = (UInt8(format.channels - 1) << 4) | (bpsCode << 1); idx &+= 1
        
        // UTF-8 coded frame number
        if frameNumber <= 0x7F {
            out[idx] = UInt8(frameNumber); idx &+= 1
        } else if frameNumber <= 0x7FF {
            out[idx] = UInt8(0xC0 | (frameNumber >> 6)); idx &+= 1
            out[idx] = UInt8(0x80 | (frameNumber & 0x3F)); idx &+= 1
        } else if frameNumber <= 0xFFFF {
            out[idx] = UInt8(0xE0 | (frameNumber >> 12)); idx &+= 1
            out[idx] = UInt8(0x80 | ((frameNumber >> 6) & 0x3F)); idx &+= 1
            out[idx] = UInt8(0x80 | (frameNumber & 0x3F)); idx &+= 1
        } else if frameNumber <= 0x1F_FFFF {
            out[idx] = UInt8(0xF0 | (frameNumber >> 18)); idx &+= 1
            out[idx] = UInt8(0x80 | ((frameNumber >> 12) & 0x3F)); idx &+= 1
            out[idx] = UInt8(0x80 | ((frameNumber >> 6) & 0x3F)); idx &+= 1
            out[idx] = UInt8(0x80 | (frameNumber & 0x3F)); idx &+= 1
        } else if frameNumber <= 0x3FF_FFFF {
            out[idx] = UInt8(0xF8 | (frameNumber >> 24)); idx &+= 1
            out[idx] = UInt8(0x80 | ((frameNumber >> 18) & 0x3F)); idx &+= 1
            out[idx] = UInt8(0x80 | ((frameNumber >> 12) & 0x3F)); idx &+= 1
            out[idx] = UInt8(0x80 | ((frameNumber >> 6) & 0x3F)); idx &+= 1
            out[idx] = UInt8(0x80 | (frameNumber & 0x3F)); idx &+= 1
        } else {
            out[idx] = UInt8(0xFC | (frameNumber >> 30)); idx &+= 1
            out[idx] = UInt8(0x80 | ((frameNumber >> 24) & 0x3F)); idx &+= 1
            out[idx] = UInt8(0x80 | ((frameNumber >> 18) & 0x3F)); idx &+= 1
            out[idx] = UInt8(0x80 | ((frameNumber >> 12) & 0x3F)); idx &+= 1
            out[idx] = UInt8(0x80 | ((frameNumber >> 6) & 0x3F)); idx &+= 1
            out[idx] = UInt8(0x80 | (frameNumber & 0x3F)); idx &+= 1
        }
        
        if !isStandardBlock {
            let encodedSize = UInt16(blockSize - 1)
            out[idx] = UInt8((encodedSize >> 8) & 0xFF); idx &+= 1
            out[idx] = UInt8(encodedSize & 0xFF); idx &+= 1
        }
        
        var crc8: UInt8 = 0
        var c = 0
        while c < idx {
            crc8 = crc8Ptr[Int(crc8 ^ out[c])]
            c &+= 1
        }
        out[idx] = crc8; idx &+= 1
        return idx
    }
    
    // MARK: - Subframe Encoding (CONSTANT / FIXED 0...4 / VERBATIM)
    
    private func writeSubframe(
        samples: UnsafePointer<Int32>,
        count: Int,
        bitsPerSample: Int,
        folded: UnsafeMutablePointer<UInt64>,
        out: UnsafeMutablePointer<UInt8>,
        outIdx: inout Int,
        bitBuf: inout UInt64,
        bitCnt: inout Int
    ) {
        var oIdx = outIdx
        var bBuf = bitBuf
        var bCnt = bitCnt
        let sampleMask: UInt64 = (UInt64(1) &<< bitsPerSample) &- 1
        
        // 1. Check SUBFRAME_CONSTANT
        let first = samples[0]
        var isConstant = true
        var i = 1
        while i < count {
            if samples[i] != first {
                isConstant = false
                break
            }
            i &+= 1
        }
        if isConstant {
            // 8-bit header (0x00)
            bBuf = (bBuf &<< 8)
            bCnt &+= 8
            while bCnt >= 8 {
                bCnt &-= 8
                out[oIdx] = UInt8(truncatingIfNeeded: bBuf &>> bCnt)
                oIdx &+= 1
            }
            bBuf &= (UInt64(1) &<< bCnt) &- 1
            // bitsPerSample-bit signed sample
            bBuf = (bBuf &<< bitsPerSample) | (UInt64(bitPattern: Int64(first)) & sampleMask)
            bCnt &+= bitsPerSample
            while bCnt >= 8 {
                bCnt &-= 8
                out[oIdx] = UInt8(truncatingIfNeeded: bBuf &>> bCnt)
                oIdx &+= 1
            }
            bBuf &= (UInt64(1) &<< bCnt) &- 1
            outIdx = oIdx; bitBuf = bBuf; bitCnt = bCnt
            return
        }
        
        // 2. Select best FIXED predictor order (0...4) in a single pass
        let maxOrder = count > 4 ? 4 : (count &- 1)
        var err0: UInt64 = 0
        var err1: UInt64 = 0
        var err2: UInt64 = 0
        var err3: UInt64 = 0
        var err4: UInt64 = 0
        var prev0: Int64 = 0
        var prev1: Int64 = 0
        var prev2: Int64 = 0
        var prev3: Int64 = 0
        
        i = 0
        while i < count {
            let d0 = Int64(samples[i])
            err0 &+= UInt64(d0 < 0 ? (0 &- d0) : d0)
            if i >= 1 {
                let d1 = d0 &- prev0
                err1 &+= UInt64(d1 < 0 ? (0 &- d1) : d1)
                if i >= 2 {
                    let d2 = d1 &- prev1
                    err2 &+= UInt64(d2 < 0 ? (0 &- d2) : d2)
                    if i >= 3 {
                        let d3 = d2 &- prev2
                        err3 &+= UInt64(d3 < 0 ? (0 &- d3) : d3)
                        if i >= 4 {
                            let d4 = d3 &- prev3
                            err4 &+= UInt64(d4 < 0 ? (0 &- d4) : d4)
                        }
                        prev3 = d3
                    }
                    prev2 = d2
                }
                prev1 = d1
            }
            prev0 = d0
            i &+= 1
        }
        
        var order = 0
        var bestErr = err0
        if maxOrder >= 1 && err1 < bestErr { bestErr = err1; order = 1 }
        if maxOrder >= 2 && err2 < bestErr { bestErr = err2; order = 2 }
        if maxOrder >= 3 && err3 < bestErr { bestErr = err3; order = 3 }
        if maxOrder >= 4 && err4 < bestErr { order = 4 }
        
        // 3. Compute zigzag-folded residuals directly into `folded`
        let residualCount = count &- order
        var foldedSum: UInt64 = 0
        
        switch order {
        case 0:
            i = 0
            while i < count {
                let r = Int64(samples[i])
                let u = UInt64(bitPattern: (r &<< 1) ^ (r &>> 63))
                folded[i] = u
                foldedSum &+= u
                i &+= 1
            }
        case 1:
            i = 1
            while i < count {
                let r = Int64(samples[i]) &- Int64(samples[i &- 1])
                let u = UInt64(bitPattern: (r &<< 1) ^ (r &>> 63))
                folded[i &- 1] = u
                foldedSum &+= u
                i &+= 1
            }
        case 2:
            i = 2
            while i < count {
                let r = Int64(samples[i]) &- (Int64(samples[i &- 1]) &<< 1) &+ Int64(samples[i &- 2])
                let u = UInt64(bitPattern: (r &<< 1) ^ (r &>> 63))
                folded[i &- 2] = u
                foldedSum &+= u
                i &+= 1
            }
        case 3:
            i = 3
            while i < count {
                let r = Int64(samples[i]) &- 3 &* Int64(samples[i &- 1]) &+ 3 &* Int64(samples[i &- 2]) &- Int64(samples[i &- 3])
                let u = UInt64(bitPattern: (r &<< 1) ^ (r &>> 63))
                folded[i &- 3] = u
                foldedSum &+= u
                i &+= 1
            }
        default:
            i = 4
            while i < count {
                let r = Int64(samples[i]) &- 4 &* Int64(samples[i &- 1]) &+ 6 &* Int64(samples[i &- 2]) &- 4 &* Int64(samples[i &- 3]) &+ Int64(samples[i &- 4])
                let u = UInt64(bitPattern: (r &<< 1) ^ (r &>> 63))
                folded[i &- 4] = u
                foldedSum &+= u
                i &+= 1
            }
        }
        
        // 4. Estimate optimal Rice parameter k and evaluate [k-1 ... k+1]
        let mean = residualCount > 0 ? (foldedSum / UInt64(residualCount)) : 0
        let estK = (mean == 0) ? 0 : min(30, 63 &- mean.leadingZeroBitCount)
        let minK = estK > 0 ? (estK &- 1) : 0
        let maxK = estK < 30 ? (estK &+ 1) : 30
        
        var bestK = minK
        var bestRiceBits = UInt64.max
        
        var k = minK
        while k <= maxK {
            let paramBitWidth: UInt64 = (k <= 14) ? 4 : 5
            var bits: UInt64 = 2 &+ 4 &+ paramBitWidth &+ UInt64(residualCount) &* UInt64(1 &+ k)
            let kUInt = UInt64(k)
            i = 0
            while i < residualCount {
                bits &+= folded[i] &>> kUInt
                if bits >= bestRiceBits { break }
                i &+= 1
            }
            if bits < bestRiceBits {
                bestRiceBits = bits
                bestK = k
            }
            k &+= 1
        }
        
        let fixedTotalBits = UInt64(8 &+ order &* bitsPerSample) &+ bestRiceBits
        let verbatimBits = UInt64(8 &+ count &* bitsPerSample)
        
        if fixedTotalBits < verbatimBits {
            // SUBFRAME_FIXED header (8 bits)
            let subframeHeader = UInt64((0b001000 | order) &<< 1)
            bBuf = (bBuf &<< 8) | subframeHeader
            bCnt &+= 8
            while bCnt >= 8 {
                bCnt &-= 8
                out[oIdx] = UInt8(truncatingIfNeeded: bBuf &>> bCnt)
                oIdx &+= 1
            }
            bBuf &= (UInt64(1) &<< bCnt) &- 1
            
            // Warm-up samples (order * bitsPerSample bits)
            i = 0
            while i < order {
                bBuf = (bBuf &<< bitsPerSample) | (UInt64(bitPattern: Int64(samples[i])) & sampleMask)
                bCnt &+= bitsPerSample
                while bCnt >= 8 {
                    bCnt &-= 8
                    out[oIdx] = UInt8(truncatingIfNeeded: bBuf &>> bCnt)
                    oIdx &+= 1
                }
                bBuf &= (UInt64(1) &<< bCnt) &- 1
                i &+= 1
            }
            
            // Residual header: coding method (2b) + partition order 0 (4b) + rice param (4b or 5b)
            let isRice2 = bestK > 14
            let headerWidth = isRice2 ? 11 : 10
            let headerVal: UInt64 = ((isRice2 ? UInt64(0b01) : UInt64(0b00)) &<< (headerWidth &- 2)) | UInt64(bestK)
            bBuf = (bBuf &<< headerWidth) | headerVal
            bCnt &+= headerWidth
            while bCnt >= 8 {
                bCnt &-= 8
                out[oIdx] = UInt8(truncatingIfNeeded: bBuf &>> bCnt)
                oIdx &+= 1
            }
            bBuf &= (UInt64(1) &<< bCnt) &- 1
            
            // Write Rice-coded residuals directly into `bBuf` / `out` (zero function calls)
            let kUInt = UInt64(bestK)
            let remainderMask: UInt64 = (bestK == 0) ? 0 : ((UInt64(1) &<< kUInt) &- 1)
            
            i = 0
            while i < residualCount {
                let u = folded[i]
                var q = u &>> kUInt
                
                // Unary part: q zero bits + one '1' bit
                while q >= 32 {
                    bBuf = bBuf &<< 32
                    bCnt &+= 32
                    while bCnt >= 8 {
                        bCnt &-= 8
                        out[oIdx] = UInt8(truncatingIfNeeded: bBuf &>> bCnt)
                        oIdx &+= 1
                    }
                    bBuf &= (UInt64(1) &<< bCnt) &- 1
                    q &-= 32
                }
                let unaryLen = Int(q) &+ 1
                if bCnt &+ unaryLen > 64 {
                    while bCnt >= 8 {
                        bCnt &-= 8
                        out[oIdx] = UInt8(truncatingIfNeeded: bBuf &>> bCnt)
                        oIdx &+= 1
                    }
                    bBuf &= (UInt64(1) &<< bCnt) &- 1
                }
                bBuf = (bBuf &<< unaryLen) | 1
                bCnt &+= unaryLen
                
                // Remainder part: bestK bits
                if bestK > 0 {
                    if bCnt &+ bestK > 64 {
                        while bCnt >= 8 {
                            bCnt &-= 8
                            out[oIdx] = UInt8(truncatingIfNeeded: bBuf &>> bCnt)
                            oIdx &+= 1
                        }
                        bBuf &= (UInt64(1) &<< bCnt) &- 1
                    }
                    bBuf = (bBuf &<< bestK) | (u & remainderMask)
                    bCnt &+= bestK
                }
                
                if bCnt >= 32 {
                    while bCnt >= 8 {
                        bCnt &-= 8
                        out[oIdx] = UInt8(truncatingIfNeeded: bBuf &>> bCnt)
                        oIdx &+= 1
                    }
                    bBuf &= (UInt64(1) &<< bCnt) &- 1
                }
                i &+= 1
            }
        } else {
            // SUBFRAME_VERBATIM
            bBuf = (bBuf &<< 8) | 0b0_000001_0
            bCnt &+= 8
            while bCnt >= 8 {
                bCnt &-= 8
                out[oIdx] = UInt8(truncatingIfNeeded: bBuf &>> bCnt)
                oIdx &+= 1
            }
            bBuf &= (UInt64(1) &<< bCnt) &- 1
            
            i = 0
            while i < count {
                bBuf = (bBuf &<< bitsPerSample) | (UInt64(bitPattern: Int64(samples[i])) & sampleMask)
                bCnt &+= bitsPerSample
                while bCnt >= 8 {
                    bCnt &-= 8
                    out[oIdx] = UInt8(truncatingIfNeeded: bBuf &>> bCnt)
                    oIdx &+= 1
                }
                bBuf &= (UInt64(1) &<< bCnt) &- 1
                i &+= 1
            }
        }
        
        outIdx = oIdx
        bitBuf = bBuf
        bitCnt = bCnt
    }
}
