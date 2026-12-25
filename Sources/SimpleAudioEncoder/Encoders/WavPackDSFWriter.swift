//
//  WavPackDSFWriter.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation
import CryptoKit

enum WavPackDSFError: LocalizedError {
    case invalidDSF(String)
    case unsupported(String)
    case readFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidDSF(let detail):
            return L10n.tr("有効な DSF ファイルではありません: \(detail)", "Not a valid DSF file: \(detail)")
        case .unsupported(let detail):
            return L10n.tr("この DSF ファイルは WavPack 変換に未対応です: \(detail)", "This DSF file cannot be converted to WavPack: \(detail)")
        case .readFailed(let detail):
            return L10n.tr("DSF ファイルの読み込みに失敗しました: \(detail)", "Failed to read DSF file: \(detail)")
        }
    }
}

/// DSF (Sony DSD Stream File) を WavPack 5 の DSD 形式 (.wv) へ変換する
///
/// 出力は `wavpack` コマンド (libwavpack 5.x) で DSF を圧縮した場合と同じ構成で、
/// DSF のヘッダ（92 バイト）と末尾データ（ID3v2 タグ等）をラッパーとして保持するため、
/// `wvunpack` で元の DSF をビット単位で完全に復元できる。
///
/// 圧縮は libwavpack の "fast" モード（`wavpack` コマンドの既定）のみ。ブロック間で状態を持たないため
/// ブロックを並列に圧縮しても、出力は `wavpack -m` とバイト単位で一致する。
enum WavPackDSFWriter {
    // MARK: - WavPack constants (wavpack.h)

    private static let streamVersion: UInt16 = 0x410

    private static let monoFlag: UInt32 = 0x4
    private static let initialBlock: UInt32 = 0x800
    private static let finalBlock: UInt32 = 0x1000
    private static let magLSB: UInt32 = 18
    private static let srateLSB: UInt32 = 23
    private static let falseStereo: UInt32 = 0x40000000
    private static let hasChecksum: UInt32 = 0x10000000
    private static let dsdFlag: UInt32 = 0x80000000

    private static let idOddSize: UInt8 = 0x40
    private static let idLarge: UInt8 = 0x80
    private static let idDSDBlock: UInt8 = 0x0e
    private static let idAltHeader: UInt8 = 0x23
    private static let idAltTrailer: UInt8 = 0x24
    private static let idConfigBlock: UInt8 = 0x25
    private static let idSampleRate: UInt8 = 0x27
    private static let idAltExtension: UInt8 = 0x28
    private static let idAltMD5Checksum: UInt8 = 0x29
    private static let idNewConfigBlock: UInt8 = 0x2a
    private static let idBlockChecksum: UInt8 = 0x2f

    private static let configMD5Checksum: UInt32 = 0x8000000
    private static let qmodeDSDLSBFirst: UInt8 = 0x10
    private static let qmodeDSDMSBFirst: UInt8 = 0x20
    private static let qmodeDSDInBlocks: UInt8 = 0x40
    private static let fileFormatDSF: UInt8 = 4

    private static let standardSampleRates: [UInt32] = [
        6000, 8000, 9600, 11025, 12000, 16000, 22050,
        24000, 32000, 44100, 48000, 64000, 88200, 96000, 192000
    ]

    /// libwavpack がメタデータを 1 ブロックへまとめる上限
    private static let maxMetadataBytesPerBlock = 1_000_000

    // MARK: - DSF constants

    private static let dsfBlockSize = 4096
    private static let dsfHeaderSize = 92 // DSD (28) + fmt (52) + data ヘッダ (12)
    private static let readChunkBytes = 4 * 1024 * 1024

    /// 読み込んだ DSF 生チャンク内の一部区間（コピーせず参照でワーカーへ渡す）
    private struct RawSegment: Sendable {
        let chunk: Data
        let groupBase: Int
        let offsetInGroup: Int
        let count: Int
    }

    private struct RawBlockJob: Sendable {
        let sequence: Int
        let segments: [RawSegment]
        let sampleCount: Int
        let blockIndex: UInt64
        let leadingMetadata: [(UInt8, Data)]
    }

    /// 並列ワーカーと Writer 間のパイプライン同期状態（固定リングバッファでメモリ上限を一定に保つ）
    private final class PipelineState: @unchecked Sendable {
        let ringSize: Int
        private let slotSemaphore: DispatchSemaphore

        // jobCondition で保護する状態（Producer -> Workers）
        private let jobCondition = NSCondition()
        private var jobQueue: [RawBlockJob] = []
        private var jobHead = 0
        private var noMoreJobs = false
        private var jobAborted = false
        private var firstError: Error?

        // writeCondition で保護する状態（Workers -> Writer）
        private let writeCondition = NSCondition()
        private var completed: [Data?]
        private var nextWriteSequence = 0
        private var finalBlockCount: Int?
        private var writeAborted = false

        init(ringSize: Int) {
            self.ringSize = ringSize
            self.slotSemaphore = DispatchSemaphore(value: ringSize)
            self.completed = Array(repeating: nil, count: ringSize)
        }

        func enqueue(_ job: RawBlockJob) -> Bool {
            slotSemaphore.wait()
            jobCondition.lock()
            if jobAborted {
                jobCondition.unlock()
                slotSemaphore.signal()
                return false
            }
            jobQueue.append(job)
            jobCondition.signal()
            jobCondition.unlock()
            return true
        }

        /// Producer が全ブロックを投入し終えたことを通知する（確定件数を Writer 側へ共有する）
        func finishProducing(totalBlocks: Int) {
            jobCondition.lock()
            noMoreJobs = true
            jobCondition.broadcast()
            jobCondition.unlock()

            writeCondition.lock()
            finalBlockCount = totalBlocks
            writeCondition.broadcast()
            writeCondition.unlock()
        }

        func dequeueJob() -> RawBlockJob? {
            jobCondition.lock()
            defer { jobCondition.unlock() }
            while jobHead >= jobQueue.count {
                if jobAborted || noMoreJobs { return nil }
                jobCondition.wait()
            }
            if jobAborted { return nil }
            let job = jobQueue[jobHead]
            jobHead += 1
            if jobHead >= 64 && jobHead * 2 >= jobQueue.count {
                jobQueue.removeFirst(jobHead)
                jobHead = 0
            }
            return job
        }

        func publishCompleted(sequence: Int, block: Data) {
            writeCondition.lock()
            if !writeAborted {
                completed[sequence % ringSize] = block
                if sequence == nextWriteSequence {
                    writeCondition.signal()
                }
            }
            writeCondition.unlock()
        }

        /// 指定シーケンス番号の完了ブロックを待つ。全ブロック書き出し完了または中断時は `nil` を返す
        func waitForNextCompleted(sequence: Int) -> Data? {
            let slot = sequence % ringSize
            writeCondition.lock()
            nextWriteSequence = sequence
            while !writeAborted && completed[slot] == nil {
                if let total = finalBlockCount, sequence >= total {
                    writeCondition.unlock()
                    return nil
                }
                writeCondition.wait()
            }
            if writeAborted {
                writeCondition.unlock()
                return nil
            }
            let data = completed[slot]
            completed[slot] = nil
            nextWriteSequence = sequence + 1
            writeCondition.unlock()
            slotSemaphore.signal()
            return data
        }

        func abort(with error: Error) {
            jobCondition.lock()
            let wasAborted = jobAborted
            jobAborted = true
            if firstError == nil { firstError = error }
            jobCondition.broadcast()
            jobCondition.unlock()

            writeCondition.lock()
            writeAborted = true
            writeCondition.broadcast()
            writeCondition.unlock()

            if !wasAborted {
                for _ in 0..<ringSize {
                    slotSemaphore.signal()
                }
            }
        }

        var error: Error? {
            jobCondition.lock()
            defer { jobCondition.unlock() }
            return firstError
        }
    }

    /// 逐次 MD5 を専用スレッドで非同期実行するワーカー（読み込み・圧縮と並列に走らせる）
    ///
    /// MD5 は逐次計算で単体ファイル全体のクリティカルパスになりやすいため、
    /// 高優先度（P コア優先）で途切れなく実行しつつ、未処理チャンク数に上限を設けてメモリ使用量を抑える。
    private final class AsyncMD5: @unchecked Sendable {
        private let queue = DispatchQueue(label: "com.simpleaudioencoder.wavpack.md5", qos: .userInteractive)
        private var hasher = Insecure.MD5()
        private let pendingLimit = DispatchSemaphore(value: 4)

        func update(chunk: Data) {
            pendingLimit.wait()
            queue.async { [self] in
                hasher.update(data: chunk)
                pendingLimit.signal()
            }
        }

        func finalize() -> Data {
            var digest = Data()
            queue.sync {
                digest = Data(hasher.finalize())
            }
            return digest
        }

        func drain() {
            queue.sync {}
        }
    }

    /// 出力先への 4 MB バッファリング書き込み（Writer スレッド完了後にトレーラー追記でも使用）
    private final class BufferedFileWriter: @unchecked Sendable {
        private let handle: FileHandle
        private var buffer = Data()
        private(set) var bytesWritten: UInt64 = 0
        private let flushThreshold = 4 * 1024 * 1024

        init(handle: FileHandle) {
            self.handle = handle
            buffer.reserveCapacity(flushThreshold)
        }

        func write(_ data: Data, force: Bool = false) throws {
            buffer.append(data)
            if force || buffer.count >= flushThreshold {
                if !buffer.isEmpty {
                    try handle.write(contentsOf: buffer)
                    bytesWritten += UInt64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
        }
    }

    struct Result: Sendable {
        let channels: Int
        let dsdSampleRate: UInt32
        let totalSamples: UInt64
        let outputBytes: UInt64
    }

    // MARK: - Public API

    /// DSF ファイルを WavPack (.wv) へ変換して書き出す
    /// - Parameters:
    ///   - apeTag: 末尾に付与する APEv2 タグ（不要なら nil）
    ///   - progress: 音声ブロックの書き出し進捗（0.0〜0.999）。Writer スレッドから単調増加で呼ばれる
    @discardableResult
    static func convert(
        dsfAt inputURL: URL,
        to outputURL: URL,
        apeTag: Data? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> Result {
        let input = try FileHandle(forReadingFrom: inputURL)
        defer { try? input.close() }

        let fileSize = try input.seekToEnd()
        try input.seek(toOffset: 0)
        guard let header = try input.read(upToCount: dsfHeaderSize), header.count == dsfHeaderSize else {
            throw WavPackDSFError.invalidDSF(L10n.tr("ヘッダが短すぎます", "The header is too short"))
        }
        let format = try parseHeader(header)

        let channels = format.channels
        let totalSamples = (format.sampleCount + 7) / 8 // 1 チャンネルあたりのバイト数 = WavPack のサンプル数
        let totalDSFBlocks = (totalSamples + UInt64(dsfBlockSize) - 1) / UInt64(dsfBlockSize)
        let audioBytes = totalDSFBlocks * UInt64(dsfBlockSize) * UInt64(channels)
        guard UInt64(dsfHeaderSize) + audioBytes <= fileSize else {
            throw WavPackDSFError.invalidDSF(L10n.tr("音声データが途中で切れています", "The audio data is truncated"))
        }

        // サンプルレート: DSD レート / 8 を標準レート × 2^n に分解（WavpackSetConfiguration64 と同じ手順）
        var baseRate = (format.sampleRate + 7) / 8
        var dsdMultiplier: UInt32 = 1
        for rate in standardSampleRates.reversed() where baseRate % rate == 0 {
            let divisor = baseRate / rate
            if divisor != 0 && (divisor & (divisor - 1)) == 0 {
                baseRate /= divisor
                dsdMultiplier = divisor
                break
            }
        }
        let srateIndex = UInt32(standardSampleRates.firstIndex(of: baseRate) ?? 15)
        var dsdPower: UInt8 = 0
        var m = dsdMultiplier
        while m > 1 { m >>= 1; dsdPower += 1 }

        // ブロックサイズ（pack_utils.c の DSD 既定値）
        var blockSamples = (baseRate % 7 != 0) ? 48000 : 44100
        if channels == 1 { blockSamples *= 2 }
        while blockSamples > 12000 && blockSamples * channels > 300000 {
            blockSamples /= 2
        }
        let maxSamples = blockSamples + (blockSamples >> 1)

        let qmode = qmodeDSDInBlocks | (format.bitsPerSample == 1 ? qmodeDSDLSBFirst : qmodeDSDMSBFirst)
        let reverseBits = format.bitsPerSample == 1

        var baseFlags = dsdFlag | (7 << magLSB) | (srateIndex << srateLSB) | initialBlock | finalBlock
        if channels == 1 { baseFlags |= monoFlag }

        let context = StreamContext(
            totalSamples: totalSamples,
            baseFlags: baseFlags,
            dsdPower: dsdPower,
            srateIndex: srateIndex,
            baseRate: baseRate,
            configFlags: configMD5Checksum,
            qmode: qmode
        )

        // 進捗表示・ワーカー数上限の目安（Writer の終了判定は Producer が確定件数を通知するためズレても安全）
        let estimatedTotalBlocks = max(1, Int((totalSamples + UInt64(blockSamples) - 1) / UInt64(blockSamples)))

        // 出力
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: outputURL)
        let fileWriter = BufferedFileWriter(handle: output)

        // パイプライン構成:
        // - 呼び出しスレッド: 約 4 MB ずつシーケンシャルリードし、生チャンク参照を MD5 キューとブロックキューへ投入
        // - 専用 MD5 スレッド: 逐次 MD5 を読み込み・圧縮と並列実行（クリティカルパスなので P コアを優先確保）
        // - 並列圧縮ワーカー群: ビット反転・インターリーブ・圧縮・チェックサムをワーカー専用バッファで並列実行
        // - 専用 Writer スレッド: 完了したブロックを順序通りに 4 MB バッファ経由で書き出し
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let targetWorkers = cores >= 8 ? max(5, (cores * 2) / 3) : max(1, cores - 1)
        let workerCount = max(1, min(estimatedTotalBlocks, targetWorkers))
        let ringSize = max(96, workerCount * 8)
        let pipeline = PipelineState(ringSize: ringSize)
        let asyncMD5 = AsyncMD5()

        let workerQueue = DispatchQueue(
            label: "com.simpleaudioencoder.wavpack.workers",
            qos: .userInitiated,
            attributes: .concurrent
        )
        let writerQueue = DispatchQueue(
            label: "com.simpleaudioencoder.wavpack.writer",
            qos: .userInitiated
        )
        let workerGroup = DispatchGroup()
        let writerGroup = DispatchGroup()

        let bitReverse = Self.bitReverseTable
        let maxBufferBytes = max(maxSamples, blockSamples) * channels

        // 並列圧縮ワーカーを起動（各ワーカーが専用 Scratch と sampleBuffer を最後まで使い回す）
        for _ in 0..<workerCount {
            workerGroup.enter()
            workerQueue.async {
                defer { workerGroup.leave() }
                let scratch = WavPackDSDCompressor.Scratch(initialDestinationCapacity: maxBufferBytes + 16 * 1024)
                var sampleBuffer = [UInt8](repeating: 0, count: maxBufferBytes)
                var monoBuffer = [UInt8](repeating: 0, count: channels == 2 ? max(maxSamples, blockSamples) : 0)

                while let job = pipeline.dequeueJob() {
                    let needed = job.sampleCount * channels
                    if sampleBuffer.count < needed {
                        sampleBuffer = [UInt8](repeating: 0, count: needed)
                    }
                    assembleBlockSamples(
                        segments: job.segments,
                        channels: channels,
                        reverseBits: reverseBits,
                        bitReverse: bitReverse,
                        into: &sampleBuffer
                    )
                    let block = sampleBuffer.withUnsafeBufferPointer { fullBuf in
                        let slice = UnsafeBufferPointer(start: fullBuf.baseAddress, count: needed)
                        return buildAudioBlock(
                            samples: slice,
                            channels: channels,
                            blockIndex: job.blockIndex,
                            context: context,
                            leadingMetadata: job.leadingMetadata,
                            scratch: scratch,
                            monoBuffer: &monoBuffer
                        )
                    }
                    pipeline.publishCompleted(sequence: job.sequence, block: block)
                }
            }
        }

        // 専用 Writer スレッドを起動
        writerGroup.enter()
        writerQueue.async {
            defer { writerGroup.leave() }
            var lastReportedPermille = -1
            var seq = 0
            do {
                while let block = pipeline.waitForNextCompleted(sequence: seq) {
                    try fileWriter.write(block)
                    seq += 1
                    if let progress {
                        let permille = min(999, seq * 1000 / estimatedTotalBlocks)
                        if permille != lastReportedPermille {
                            lastReportedPermille = permille
                            progress(Double(permille) / 1000)
                        }
                    }
                }
            } catch {
                pipeline.abort(with: error)
            }
        }

        do {
            // 先頭ブロックで送るラッパー情報（libwavpack の send_pending_metadata と同じ順序）
            var pendingFirstBlockMetadata: [(UInt8, Data)] = [
                (idAltExtension, Data("dsf".utf8)),
                (idAltHeader, header)
            ]

            var pendingSegments: [RawSegment] = []
            var pendingHead = 0
            var accSamples = 0
            var blockIndex: UInt64 = 0
            var nextSequence = 0
            var samplesRemaining = totalSamples

            func emitBlock(_ count: Int) throws {
                var jobSegments: [RawSegment] = []
                jobSegments.reserveCapacity(16)
                var remaining = count
                while remaining > 0 {
                    let seg = pendingSegments[pendingHead]
                    if seg.count <= remaining {
                        jobSegments.append(seg)
                        remaining -= seg.count
                        pendingHead += 1
                    } else {
                        jobSegments.append(RawSegment(
                            chunk: seg.chunk,
                            groupBase: seg.groupBase,
                            offsetInGroup: seg.offsetInGroup,
                            count: remaining
                        ))
                        pendingSegments[pendingHead] = RawSegment(
                            chunk: seg.chunk,
                            groupBase: seg.groupBase,
                            offsetInGroup: seg.offsetInGroup + remaining,
                            count: seg.count - remaining
                        )
                        remaining = 0
                    }
                }
                if pendingHead >= 64 && pendingHead * 2 >= pendingSegments.count {
                    pendingSegments.removeFirst(pendingHead)
                    pendingHead = 0
                }

                let job = RawBlockJob(
                    sequence: nextSequence,
                    segments: jobSegments,
                    sampleCount: count,
                    blockIndex: blockIndex,
                    leadingMetadata: blockIndex == 0 ? pendingFirstBlockMetadata : []
                )
                if blockIndex == 0 { pendingFirstBlockMetadata = [] }
                nextSequence += 1
                accSamples -= count
                blockIndex += UInt64(count)

                if !pipeline.enqueue(job) {
                    throw pipeline.error ?? CancellationError()
                }
            }

            let groupBytes = dsfBlockSize * channels
            // ネットワークボリューム上でも往復回数を抑えるため、DSD ブロックをまとめて約 4 MB ずつ読み込む
            let groupsPerRead = max(1, readChunkBytes / groupBytes)
            var groupsRemaining = totalDSFBlocks

            while groupsRemaining > 0 {
                try Task.checkCancellation()
                let groupsThisRead = Int(min(groupsRemaining, UInt64(groupsPerRead)))
                let bytesThisRead = groupsThisRead * groupBytes
                guard let chunk = try input.read(upToCount: bytesThisRead), chunk.count == bytesThisRead else {
                    throw WavPackDSFError.readFailed(L10n.tr("DSD ブロックが不完全です", "Incomplete DSD block"))
                }
                groupsRemaining -= UInt64(groupsThisRead)

                // 生チャンクをコピーせずにそのまま MD5 専用スレッドへ渡す
                asyncMD5.update(chunk: chunk)

                for g in 0..<groupsThisRead {
                    let count = Int(min(samplesRemaining, UInt64(dsfBlockSize)))
                    samplesRemaining -= UInt64(count)
                    pendingSegments.append(RawSegment(
                        chunk: chunk,
                        groupBase: g * groupBytes,
                        offsetInGroup: 0,
                        count: count
                    ))
                    accSamples += count

                    // WavpackPackSamples と同じく、1.5 ブロック分溜まったら 1 ブロック分を投入する
                    while accSamples >= maxSamples {
                        try emitBlock(blockSamples)
                    }
                }
            }

            // WavpackFlushSamples と同じ分割で残りを投入する
            while accSamples > 0 {
                try emitBlock(accSamples > blockSamples ? accSamples / 2 : accSamples)
            }
            pipeline.finishProducing(totalBlocks: nextSequence)

            // 全ワーカーと Writer の完了、および MD5 計算の完了を待つ
            workerGroup.wait()
            writerGroup.wait()
            if let error = pipeline.error {
                throw error
            }

            // 末尾メタデータ: MD5 → 末尾データ（ID3v2 タグ等）を 0 サンプルブロックで書き出す
            let digest = asyncMD5.finalize()
            var trailerItems: [(UInt8, Data)] = [(idAltMD5Checksum, digest)]

            let trailerOffset = UInt64(dsfHeaderSize) + audioBytes
            if trailerOffset < fileSize {
                try input.seek(toOffset: trailerOffset)
                let trailer = try input.readToEnd() ?? Data()
                var offset = 0
                while offset < trailer.count {
                    let used = trailerItems.reduce(0) { $0 + $1.1.count }
                    let room = max(1, maxMetadataBytesPerBlock - used)
                    let chunkEnd = min(trailer.count, offset + room)
                    trailerItems.append((idAltTrailer, trailer.subdata(in: offset..<chunkEnd)))
                    offset = chunkEnd
                    if offset < trailer.count {
                        try fileWriter.write(buildMetadataBlock(items: trailerItems, totalSamples: totalSamples))
                        trailerItems = []
                    }
                }
            }
            if !trailerItems.isEmpty {
                try fileWriter.write(buildMetadataBlock(items: trailerItems, totalSamples: totalSamples))
            }

            if let apeTag, !apeTag.isEmpty {
                try fileWriter.write(apeTag)
            }
            try fileWriter.write(Data(), force: true)
            try output.close()
        } catch {
            pipeline.abort(with: error)
            workerGroup.wait()
            writerGroup.wait()
            asyncMD5.drain()
            try? output.close()
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }

        return Result(
            channels: channels,
            dsdSampleRate: format.sampleRate,
            totalSamples: format.sampleCount,
            outputBytes: fileWriter.bytesWritten
        )
    }

    // MARK: - DSF header

    private struct DSFFormat {
        let channels: Int
        let sampleRate: UInt32
        let bitsPerSample: UInt32
        let sampleCount: UInt64
    }

    private static func parseHeader(_ h: Data) throws -> DSFFormat {
        func u32(_ o: Int) -> UInt32 {
            UInt32(h[o]) | UInt32(h[o + 1]) << 8 | UInt32(h[o + 2]) << 16 | UInt32(h[o + 3]) << 24
        }
        func u64(_ o: Int) -> UInt64 { UInt64(u32(o)) | UInt64(u32(o + 4)) << 32 }
        func id(_ o: Int) -> String { String(decoding: h[o..<(o + 4)], as: UTF8.self) }

        guard id(0) == "DSD ", u64(4) == 28 else {
            throw WavPackDSFError.invalidDSF(L10n.tr("DSD チャンクが不正です", "Invalid DSD chunk"))
        }
        guard id(28) == "fmt ", u64(32) == 52 else {
            throw WavPackDSFError.invalidDSF(L10n.tr("fmt チャンクが不正です", "Invalid fmt chunk"))
        }
        let formatVersion = u32(40)
        let formatID = u32(44)
        let chanType = u32(48)
        let channels = u32(52)
        let sampleRate = u32(56)
        let bitsPerSample = u32(60)
        let sampleCount = u64(64)
        let blockSize = u32(72)
        let reserved = u32(76)
        guard formatVersion == 1, formatID == 0, blockSize == UInt32(dsfBlockSize), reserved == 0,
              sampleCount > 0, bitsPerSample == 1 || bitsPerSample == 8,
              chanType >= 1, chanType <= 7, sampleRate > 0 else {
            throw WavPackDSFError.invalidDSF(L10n.tr("fmt チャンクの値が不正です", "Invalid values in the fmt chunk"))
        }
        guard id(80) == "data" else {
            throw WavPackDSFError.invalidDSF(L10n.tr("data チャンクが見つかりません", "The data chunk was not found"))
        }
        // 3 チャンネル以上は WavPack 側でチャンネルペアごとのストリーム分割が必要になるため未対応
        guard channels == 1 || channels == 2 else {
            throw WavPackDSFError.unsupported(L10n.tr("\(channels) チャンネル（現在はモノラル / ステレオのみ対応）", "\(channels) channels (only mono and stereo are supported)"))
        }
        guard (chanType == 1 && channels == 1) || (chanType == 2 && channels == 2) else {
            throw WavPackDSFError.unsupported(L10n.tr("チャンネル種別 \(chanType)", "Channel type \(chanType)"))
        }
        return DSFFormat(
            channels: Int(channels),
            sampleRate: sampleRate,
            bitsPerSample: bitsPerSample,
            sampleCount: sampleCount
        )
    }

    // MARK: - WavPack block construction

    private struct StreamContext: Sendable {
        let totalSamples: UInt64
        let baseFlags: UInt32
        let dsdPower: UInt8
        let srateIndex: UInt32
        let baseRate: UInt32
        let configFlags: UInt32
        let qmode: UInt8
    }

    /// DSF のチャンネル別セグメント群から、インターリーブ済み MSB-first サンプル列をワーカー用バッファへ構築する
    private static func assembleBlockSamples(
        segments: [RawSegment],
        channels: Int,
        reverseBits: Bool,
        bitReverse: [UInt8],
        into buffer: inout [UInt8]
    ) {
        buffer.withUnsafeMutableBufferPointer { dstBuf in
            guard let dst = dstBuf.baseAddress else { return }
            bitReverse.withUnsafeBufferPointer { tableBuf in
                guard let table = tableBuf.baseAddress else { return }
                var di = 0
                if channels == 2 {
                    if reverseBits {
                        for seg in segments {
                            let count = seg.count
                            seg.chunk.withUnsafeBytes { raw in
                                guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                                let srcL = src + seg.groupBase + seg.offsetInGroup
                                let srcR = srcL + dsfBlockSize
                                var i = 0
                                while i < count {
                                    dst[di] = table[Int(srcL[i])]
                                    dst[di &+ 1] = table[Int(srcR[i])]
                                    di &+= 2
                                    i &+= 1
                                }
                            }
                        }
                    } else {
                        for seg in segments {
                            let count = seg.count
                            seg.chunk.withUnsafeBytes { raw in
                                guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                                let srcL = src + seg.groupBase + seg.offsetInGroup
                                let srcR = srcL + dsfBlockSize
                                var i = 0
                                while i < count {
                                    dst[di] = srcL[i]
                                    dst[di &+ 1] = srcR[i]
                                    di &+= 2
                                    i &+= 1
                                }
                            }
                        }
                    }
                } else {
                    if reverseBits {
                        for seg in segments {
                            let count = seg.count
                            seg.chunk.withUnsafeBytes { raw in
                                guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                                let src0 = src + seg.groupBase + seg.offsetInGroup
                                var i = 0
                                while i < count {
                                    dst[di] = table[Int(src0[i])]
                                    di &+= 1
                                    i &+= 1
                                }
                            }
                        }
                    } else {
                        for seg in segments {
                            let count = seg.count
                            seg.chunk.withUnsafeBytes { raw in
                                guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                                let src0 = src + seg.groupBase + seg.offsetInGroup
                                (dst + di).update(from: src0, count: count)
                                di &+= count
                            }
                        }
                    }
                }
            }
        }
    }

    private static func buildAudioBlock(
        samples: UnsafeBufferPointer<UInt8>,
        channels: Int,
        blockIndex: UInt64,
        context: StreamContext,
        leadingMetadata: [(UInt8, Data)],
        scratch: WavPackDSDCompressor.Scratch,
        monoBuffer: inout [UInt8]
    ) -> Data {
        let sampleCount = samples.count / channels
        var flags = context.baseFlags

        // 左右が完全に一致するステレオはモノラルデータとして格納（FALSE_STEREO）
        var useFalseStereo = false
        if channels == 2, let base = samples.baseAddress {
            var identical = true
            var i = 0
            let total = samples.count
            while i < total {
                if base[i] != base[i &+ 1] { identical = false; break }
                i &+= 2
            }
            if identical {
                flags |= falseStereo
                useFalseStereo = true
                if monoBuffer.count < sampleCount {
                    monoBuffer = [UInt8](repeating: 0, count: sampleCount)
                }
                monoBuffer.withUnsafeMutableBufferPointer { dst in
                    guard let mp = dst.baseAddress else { return }
                    var j = 0
                    while j < sampleCount {
                        mp[j] = base[j &<< 1]
                        j &+= 1
                    }
                }
            }
        }

        let payloadPtr: UnsafePointer<UInt8>?
        let payloadCount: Int
        let crc: UInt32
        if useFalseStereo {
            (payloadPtr, payloadCount, crc) = monoBuffer.withUnsafeBufferPointer { fullBuf in
                let slice = UnsafeBufferPointer(start: fullBuf.baseAddress, count: sampleCount)
                return WavPackDSDCompressor.encodeBlockIntoScratch(slice, monoData: true, scratch: scratch)
            }
        } else {
            (payloadPtr, payloadCount, crc) = WavPackDSDCompressor.encodeBlockIntoScratch(
                samples,
                monoData: channels == 1,
                scratch: scratch
            )
        }

        // 中間コピー（payload -> dsd -> body -> block）を避け、最終ブロック Data へ直接書き込む
        let dsdPayloadLength: Int
        if payloadPtr != nil {
            dsdPayloadLength = 1 + payloadCount
        } else {
            dsdPayloadLength = 1 + 1 + (useFalseStereo ? sampleCount : samples.count)
        }
        let estimatedSize = 32 + 256 + 4 + dsdPayloadLength + 1 + 6
        var block = Data(count: 32)
        block.reserveCapacity(estimatedSize)

        for (id, data) in leadingMetadata {
            appendMetadata(id: id, data, to: &block)
        }
        // send_general_metadata
        if context.srateIndex == 15 {
            var rate = Data([
                UInt8(truncatingIfNeeded: context.baseRate),
                UInt8(truncatingIfNeeded: context.baseRate >> 8),
                UInt8(truncatingIfNeeded: context.baseRate >> 16)
            ])
            if context.baseRate & 0x7f000000 != 0 {
                rate.append(UInt8(truncatingIfNeeded: context.baseRate >> 24) & 0x7f)
            }
            appendMetadata(id: idSampleRate, rate, to: &block)
        }
        if blockIndex == 0 {
            appendMetadata(id: idConfigBlock, Data([
                UInt8(truncatingIfNeeded: context.configFlags >> 8),
                UInt8(truncatingIfNeeded: context.configFlags >> 16),
                UInt8(truncatingIfNeeded: context.configFlags >> 24)
            ]), to: &block)
        }
        appendMetadata(id: idNewConfigBlock, Data([fileFormatDSF, context.qmode]), to: &block)

        // ID_DSD_BLOCK（pack_dsd.c と同様に常に ID_LARGE 形式）を直接追記
        appendSubblockHeader(id: idDSDBlock, length: dsdPayloadLength, to: &block, forceLarge: true)
        block.append(context.dsdPower)
        if let payloadPtr {
            block.append(payloadPtr, count: payloadCount)
        } else {
            // 無圧縮フォールバック（モード 0）
            block.append(0)
            if useFalseStereo {
                monoBuffer.withUnsafeBufferPointer { buf in
                    if let base = buf.baseAddress {
                        block.append(base, count: sampleCount)
                    }
                }
            } else if let base = samples.baseAddress {
                block.append(base, count: samples.count)
            }
        }
        if dsdPayloadLength & 1 != 0 { block.append(0) }

        finalizeBlockInPlace(
            &block,
            totalSamples: context.totalSamples,
            blockIndex: blockIndex,
            blockSamples: UInt32(sampleCount),
            flags: flags,
            crc: crc
        )
        return block
    }

    private static func buildMetadataBlock(items: [(UInt8, Data)], totalSamples: UInt64) -> Data {
        let totalPayload = items.reduce(0) { $0 + $1.1.count + 8 }
        var block = Data(count: 32)
        block.reserveCapacity(32 + totalPayload + 6)
        for (id, data) in items {
            appendMetadata(id: id, data, to: &block)
        }
        finalizeBlockInPlace(&block, totalSamples: totalSamples, blockIndex: 0, blockSamples: 0, flags: 0, crc: 0)
        return block
    }

    private static func appendSubblockHeader(id: UInt8, length: Int, to body: inout Data, forceLarge: Bool = false) {
        let words = (length + 1) >> 1
        var headerID = id
        if length & 1 != 0 { headerID |= idOddSize }
        if length > 510 || forceLarge {
            headerID |= idLarge
            body.append(headerID)
            body.append(UInt8(truncatingIfNeeded: words))
            body.append(UInt8(truncatingIfNeeded: words >> 8))
            body.append(UInt8(truncatingIfNeeded: words >> 16))
        } else {
            body.append(headerID)
            body.append(UInt8(truncatingIfNeeded: words))
        }
    }

    private static func appendMetadata(id: UInt8, _ data: Data, to body: inout Data, forceLarge: Bool = false) {
        appendSubblockHeader(id: id, length: data.count, to: &body, forceLarge: forceLarge)
        body.append(data)
        if data.count & 1 != 0 { body.append(0) }
    }

    /// 予約済みの先頭 32 バイトヘッダを埋め、末尾に ID_BLOCK_CHECKSUM を追加してブロックを完成させる
    private static func finalizeBlockInPlace(
        _ block: inout Data,
        totalSamples: UInt64,
        blockIndex: UInt64,
        blockSamples: UInt32,
        flags: UInt32,
        crc: UInt32
    ) {
        // SET_TOTAL_SAMPLES: 下位 32 ビットが全 1 の値は「不明」を意味するため補正する
        let adjustedTotal = totalSamples + totalSamples / 0xffffffff
        let ckSize = UInt32(block.count - 8 + 6) // + チェックサムサブブロック (2 + 4)

        var csum: UInt32 = 0xffffffff
        block.withUnsafeMutableBytes { raw in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = raw.count
            p[0] = 0x77; p[1] = 0x76; p[2] = 0x70; p[3] = 0x6b // "wvpk"
            writeUInt32LE(ckSize, to: p, at: 4)
            p[8] = UInt8(truncatingIfNeeded: streamVersion)
            p[9] = UInt8(truncatingIfNeeded: streamVersion >> 8)
            p[10] = UInt8(truncatingIfNeeded: blockIndex >> 32)
            p[11] = UInt8(truncatingIfNeeded: adjustedTotal >> 32)
            writeUInt32LE(UInt32(truncatingIfNeeded: adjustedTotal), to: p, at: 12)
            writeUInt32LE(UInt32(truncatingIfNeeded: blockIndex), to: p, at: 16)
            writeUInt32LE(blockSamples, to: p, at: 20)
            writeUInt32LE(flags | hasChecksum, to: p, at: 24)
            writeUInt32LE(crc, to: p, at: 28)

            // block_add_checksum: ヘッダ込みのブロック全体を 16 ビット LE 単位で csum = csum * 3 + word
            // computeCRC と同じく 8 ワード分を c_{k+8} = 3^8 c_k + ... に展開して乗算の依存チェインを短縮する
            var i = 0
            let limit = count &- 15
            while i < limit {
                let w0 = UInt32(p[i]) | (UInt32(p[i &+ 1]) &<< 8)
                let w1 = UInt32(p[i &+ 2]) | (UInt32(p[i &+ 3]) &<< 8)
                let w2 = UInt32(p[i &+ 4]) | (UInt32(p[i &+ 5]) &<< 8)
                let w3 = UInt32(p[i &+ 6]) | (UInt32(p[i &+ 7]) &<< 8)
                let w4 = UInt32(p[i &+ 8]) | (UInt32(p[i &+ 9]) &<< 8)
                let w5 = UInt32(p[i &+ 10]) | (UInt32(p[i &+ 11]) &<< 8)
                let w6 = UInt32(p[i &+ 12]) | (UInt32(p[i &+ 13]) &<< 8)
                let w7 = UInt32(p[i &+ 14]) | (UInt32(p[i &+ 15]) &<< 8)
                let a = (w0 &* 3 &+ w1) &* 9 &+ (w2 &* 3 &+ w3)
                let b = (w4 &* 3 &+ w5) &* 9 &+ (w6 &* 3 &+ w7)
                csum = csum &* 6561 &+ (a &* 81 &+ b)
                i &+= 16
            }
            while i &+ 1 < count {
                csum = csum &* 3 &+ (UInt32(p[i]) | (UInt32(p[i &+ 1]) &<< 8))
                i &+= 2
            }
        }
        block.append(idBlockChecksum)
        block.append(2) // 4 バイト = 2 ワード
        appendUInt32(csum, to: &block)
    }

    @inline(__always)
    private static func writeUInt32LE(_ v: UInt32, to p: UnsafeMutablePointer<UInt8>, at offset: Int) {
        p[offset] = UInt8(truncatingIfNeeded: v)
        p[offset &+ 1] = UInt8(truncatingIfNeeded: v &>> 8)
        p[offset &+ 2] = UInt8(truncatingIfNeeded: v &>> 16)
        p[offset &+ 3] = UInt8(truncatingIfNeeded: v &>> 24)
    }

    private static func appendUInt32(_ v: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: v))
        data.append(UInt8(truncatingIfNeeded: v >> 8))
        data.append(UInt8(truncatingIfNeeded: v >> 16))
        data.append(UInt8(truncatingIfNeeded: v >> 24))
    }

    private static let bitReverseTable: [UInt8] = (0..<256).map { v in
        var r: UInt8 = 0
        var x = UInt8(v)
        for _ in 0..<8 {
            r = (r << 1) | (x & 1)
            x >>= 1
        }
        return r
    }
}
