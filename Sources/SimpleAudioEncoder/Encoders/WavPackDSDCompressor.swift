//
//  WavPackDSDCompressor.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation

/// libwavpack (pack_dsd.c, BSD License, Copyright (c) 2013 - 2024 David Bryant) の DSD 圧縮器（"fast" モード）の Swift 移植
///
/// 1 ブロック分の DSD バイト列（MSB-first・チャンネルインターリーブ）を受け取り、
/// ID_DSD_BLOCK のペイロード（先頭の dsd_power バイトを除く）と CRC を返す。
/// "fast" モードは各ブロックのバイト値ヒストグラムから確率テーブルを作る静的な算術符号化で、
/// ブロック間で状態を持たない（そのためブロックごとに独立して並列に圧縮できる）。
/// デコードも表引き中心で軽く、"high" モード（ビット単位の適応フィルタ）の約 1/5 の CPU 負荷で済む。
enum WavPackDSDCompressor {
    // MARK: - Constants (pack_dsd.c / wavpack_local.h)
    
    private static let maxProbability = 0xa0
    private static let maxHistoryBits = 5
    private static let maxHistoryBins = 1 << maxHistoryBits
    private static let maxBytesPerBin = 1280
    
    /// 1 シンボル分のレンジコーダ確率エントリ（計 4 バイト、L1 キャッシュ収容サイズ 32 KB）
    struct SymbolRange {
        /// このシンボルより前の累積確率（`sym == 0` なら 0、それ以外は `summed[sym - 1]`）
        var cumLow: UInt16
        /// このシンボルの確率幅（`probabilities[sym]`）
        var probability: UInt16
    }

    /// ブロック間で使い回せる作業バッファ（ワーカーごとに 1 つ保持して malloc/free を避ける）
    final class Scratch {
        let histogram: UnsafeMutablePointer<Int32>
        let probabilities: UnsafeMutablePointer<UInt8>
        let summed: UnsafeMutablePointer<UInt16>
        let encodeTable: UnsafeMutablePointer<SymbolRange>
        /// 各ビンの総和 d に対する逆数乗算定数（通常は ceil(2^64 / d)、総和が 1 のビンを含む場合のみ ceil(2^63 / d)）
        let invTotals: UnsafeMutablePointer<UInt64>
        private(set) var destination: UnsafeMutablePointer<UInt8>
        private(set) var destinationCapacity: Int
        
        init(initialDestinationCapacity: Int = 128 * 1024) {
            let tableSize = WavPackDSDCompressor.maxHistoryBins * 256
            histogram = .allocate(capacity: tableSize)
            probabilities = .allocate(capacity: tableSize)
            summed = .allocate(capacity: tableSize)
            encodeTable = .allocate(capacity: tableSize)
            invTotals = .allocate(capacity: WavPackDSDCompressor.maxHistoryBins)
            destinationCapacity = max(initialDestinationCapacity, 32 * 1024)
            destination = .allocate(capacity: destinationCapacity)
        }
        
        deinit {
            histogram.deallocate()
            probabilities.deallocate()
            summed.deallocate()
            encodeTable.deallocate()
            invTotals.deallocate()
            destination.deallocate()
        }
        
        func ensureDestinationCapacity(_ required: Int) -> UnsafeMutablePointer<UInt8> {
            if required > destinationCapacity {
                destination.deallocate()
                destinationCapacity = required
                destination = .allocate(capacity: destinationCapacity)
            }
            return destination
        }
    }
    
    /// 1 ブロック分の DSD バイト列を再利用可能な `Scratch` へ圧縮する
    /// - Parameters:
    ///   - samples: MSB-first の DSD バイト列（`monoData` でなければ L/R インターリーブ）
    ///   - monoData: モノラル（MONO_FLAG / FALSE_STEREO）データか
    ///   - scratch: ブロック間で使い回す作業バッファ
    /// - Returns: 圧縮成功時は `scratch.destination` の先頭ポインタとバイト数、失敗時（無圧縮フォールバック要）は `nil` と CRC
    static func encodeBlockIntoScratch(
        _ samples: UnsafeBufferPointer<UInt8>,
        monoData: Bool,
        scratch: Scratch
    ) -> (payload: UnsafePointer<UInt8>?, count: Int, crc: UInt32) {
        let numSamples = samples.count
        let crc = computeCRC(samples)
        // 出力先は「入力バイト数 - 10」を超えたら失敗扱い（pack_dsd.c と同じ）。テーブル等のはみ出し分の余裕を確保する
        let capacity = numSamples + 16 * 1024
        if let length = encodeFast(samples, monoData: monoData, capacity: capacity, scratch: scratch) {
            return (UnsafePointer(scratch.destination), length, crc)
        }
        return (nil, 0, crc)
    }

    // MARK: - CRC

    /// バイト列の WavPack DSD CRC（`crc = crc * 3 + b`）を 8 バイト並列木で計算する
    ///
    /// 漸化式 `c_{k+1} = 3 c_k + b_k` を 8 ステップ展開した恒等式
    /// `c_{k+8} = 3^8 c_k + 3^4 (3^2 (3 b_0 + b_1) + (3 b_2 + b_3)) + (3^2 (3 b_4 + b_5) + (3 b_6 + b_7))`
    /// （3^2 = 9, 3^4 = 81, 3^8 = 6561）で乗算の依存チェインを短縮する。
    private static func computeCRC(_ samples: UnsafeBufferPointer<UInt8>) -> UInt32 {
        let numSamples = samples.count
        var crc: UInt32 = 0xffffffff
        guard let base = samples.baseAddress else { return crc }
        var i = 0
        let limit = numSamples &- 7
        while i < limit {
            let t01 = UInt32(base[i]) &* 3 &+ UInt32(base[i &+ 1])
            let t23 = UInt32(base[i &+ 2]) &* 3 &+ UInt32(base[i &+ 3])
            let t45 = UInt32(base[i &+ 4]) &* 3 &+ UInt32(base[i &+ 5])
            let t67 = UInt32(base[i &+ 6]) &* 3 &+ UInt32(base[i &+ 7])
            let a = t01 &* 9 &+ t23
            let b = t45 &* 9 &+ t67
            crc = crc &* 6561 &+ (a &* 81 &+ b)
            i &+= 8
        }
        while i < numSamples {
            crc = crc &* 3 &+ UInt32(base[i])
            i &+= 1
        }
        return crc
    }

    // MARK: - Range coder helper

    @inline(__always)
    private static func writeUInt32BE(_ value: UInt32, to dp: UnsafeMutablePointer<UInt8>) {
        dp[0] = UInt8(truncatingIfNeeded: value &>> 24)
        dp[1] = UInt8(truncatingIfNeeded: value &>> 16)
        dp[2] = UInt8(truncatingIfNeeded: value &>> 8)
        dp[3] = UInt8(truncatingIfNeeded: value)
    }

    /// 1 シンボル分のレンジ更新と上位バイトのフラッシュを行う
    ///
    /// `high = low + range` を直接持たずに `range` を追跡することで、`range >= 0x0100_0000`
    /// （上位バイトが一致し得ない場合）に `low` の計算を待たず次のサンプルへ進める。
    @inline(__always)
    private static func updateRangeAndFlush(
        entry: SymbolRange,
        mult: UInt32,
        low: inout UInt32,
        range: inout UInt32,
        dp: inout UnsafeMutablePointer<UInt8>
    ) {
        low = low &+ UInt32(entry.cumLow) &* mult
        range = UInt32(entry.probability) &* mult &- 1
        if range < 0x0100_0000 {
            // `low` と `high (= low + range)` の最上位 1 バイトが一致している間、上位バイトを確定出力する
            while (low ^ (low &+ range)) < 0x0100_0000 {
                dp.pointee = UInt8(truncatingIfNeeded: low &>> 24)
                dp += 1
                low &<<= 8
                range = (range &<< 8) | 0xff
            }
        }
    }

    /// 通常パス（すべてのビンの総和が 2 以上）で 1 シンボルを符号化する
    @inline(__always)
    private static func encodeSymbol(
        entry: SymbolRange,
        inv: UInt64,
        low: inout UInt32,
        range: inout UInt32,
        dp: inout UnsafeMutablePointer<UInt8>
    ) {
        var mult = UInt32(truncatingIfNeeded: UInt64(range).multipliedFullWidth(by: inv).high)
        if mult == 0 {
            // レンジ幅がビンの総和未満になった場合は現在の `low` を 4 バイト吐き出してレンジをリセットする
            writeUInt32BE(low, to: dp)
            dp += 4
            low = 0
            range = 0xffffffff
            mult = UInt32(truncatingIfNeeded: UInt64(range).multipliedFullWidth(by: inv).high)
        }
        updateRangeAndFlush(entry: entry, mult: mult, low: &low, range: &range, dp: &dp)
    }

    // MARK: - "fast" mode (encode_buffer_fast)

    private static func calculateProbabilities(
        hist: UnsafeMutablePointer<Int32>,
        probs: UnsafeMutablePointer<UInt8>,
        probSums: UnsafeMutablePointer<UInt16>
    ) {
        var maxHits = 0
        var i = 0
        while i < 256 {
            defer { i += 1 }
            guard Int(hist[i]) > maxHits else { continue }
            maxHits = Int(hist[i])
        }
        if maxHits == 0 {
            probs.update(repeating: 0, count: 256)
            probSums.update(repeating: 0, count: 256)
            return
        }

        var divisor: Int
        if maxHits > maxProbability {
            divisor = ((maxHits &<< 8) + (maxProbability &>> 1)) / maxProbability
        } else {
            divisor = 0
        }

        while true {
            var maxValue = 0
            var sumValues = 0
            var i = 0
            while i < 256 {
                defer { i += 1 }
                var value = 0
                let h = Int(hist[i])
                if h != 0 {
                    if divisor != 0 {
                        value = ((h &<< 8) + (divisor &>> 1)) / divisor
                        if value == 0 { value = 1 }
                    } else {
                        value = h
                    }
                    if value > maxValue { maxValue = value }
                }
                sumValues += value
                probSums[i] = UInt16(truncatingIfNeeded: sumValues)
                probs[i] = UInt8(truncatingIfNeeded: value)
            }
            if maxValue > maxProbability {
                divisor += 1
                continue
            }
            break
        }
    }

    private static func rleEncode(_ src: UnsafeMutablePointer<UInt8>, count: Int, to destination: UnsafeMutablePointer<UInt8>) -> Int {
        let maxRLEZeros = 0xff - maxProbability
        var dp = destination
        var zcount = 0

        func emitZeros() {
            while zcount > 0 {
                let n = min(zcount, maxRLEZeros)
                dp.pointee = UInt8(maxProbability + n)
                dp += 1
                zcount -= n
            }
        }

        var i = 0
        while i < count {
            if src[i] != 0 {
                emitZeros()
                dp.pointee = src[i]
                dp += 1
            } else {
                zcount += 1
            }
            i += 1
        }
        emitZeros()
        dp.pointee = 0
        dp += 1
        return dp - destination
    }

    private static func encodeFast(
        _ buffer: UnsafeBufferPointer<UInt8>,
        monoData: Bool,
        capacity: Int,
        scratch: Scratch
    ) -> Int? {
        let numSamples = buffer.count
        guard numSamples >= 280, let bp = buffer.baseAddress else { return nil }

        var historyBits: Int
        switch numSamples {
        case ..<560: historyBits = 0
        case ..<1725: historyBits = 1
        case ..<5000: historyBits = 2
        case ..<14000: historyBits = 3
        case ..<28000: historyBits = 4
        case ..<76000: historyBits = 5
        case ..<130000: historyBits = 6
        case ..<300000: historyBits = 7
        default: historyBits = 8
        }
        historyBits = min(historyBits, maxHistoryBits)

        let historyBins = 1 &<< historyBits
        let binMask = historyBins &- 1
        let tableCount = historyBins &<< 8

        let histogram = scratch.histogram
        let probabilities = scratch.probabilities
        let summed = scratch.summed
        let encodeTable = scratch.encodeTable
        let invTotals = scratch.invTotals
        histogram.initialize(repeating: 0, count: tableCount)

        var hi = 0
        if monoData {
            var prevBin = 0
            while hi < numSamples {
                let b = Int(bp[hi])
                histogram[(prevBin &<< 8) | b] &+= 1
                prevBin = b & binMask
                hi &+= 1
            }
        } else {
            // ステレオは L (偶数) と R (奇数) がそれぞれ独立した直前サンプル履歴を持つ
            var leftBin = 0
            var rightBin = 0
            let limit = numSamples &- 1
            while hi < limit {
                let leftSym = Int(bp[hi])
                let rightSym = Int(bp[hi &+ 1])
                histogram[(leftBin &<< 8) | leftSym] &+= 1
                histogram[(rightBin &<< 8) | rightSym] &+= 1
                leftBin = leftSym & binMask
                rightBin = rightSym & binMask
                hi &+= 2
            }
            if hi < numSamples {
                let leftSym = Int(bp[hi])
                histogram[(leftBin &<< 8) | leftSym] &+= 1
            }
        }

        var totalSummed = 0
        var bin = 0
        while bin < historyBins {
            let base = bin &<< 8
            calculateProbabilities(
                hist: histogram + base,
                probs: probabilities + base,
                probSums: summed + base
            )
            totalSummed &+= Int(summed[base &+ 255])
            bin &+= 1
        }

        // 復号テーブルが大きくなりすぎる場合は最大のビンの確率を半分にして抑える
        while totalSummed > historyBins * maxBytesPerBin {
            var maxSum = 0
            var largestBin = 0
            var bin = 0
            while bin < historyBins {
                let s = Int(summed[(bin &<< 8) &+ 255])
                if s > maxSum {
                    maxSum = s
                    largestBin = bin
                }
                bin &+= 1
            }
            totalSummed &-= maxSum
            var sumValues = 0
            let base = largestBin &<< 8
            var i = 0
            while i < 256 {
                let p = (Int(probabilities[base &+ i]) &+ 1) &>> 1
                probabilities[base &+ i] = UInt8(truncatingIfNeeded: p)
                sumValues &+= p
                summed[base &+ i] = UInt16(truncatingIfNeeded: sumValues)
                i &+= 1
            }
            totalSummed &+= Int(summed[base &+ 255])
        }

        // レンジコーダ用の統合テーブルと逆数乗算定数を事前計算する。
        // ビン総和 d は最大 40,960 (< 2^16) であり、任意の 32-bit 値 range に対して:
        // - d >= 2 のとき: inv = (UInt64.max / d) + 1 == ceil(2^64 / d) が UInt64 に収まり、
        //   UInt64(range).multipliedFullWidth(by: inv).high（ARM64 の UMULH 1 命令）が厳密に range / d と一致する。
        // - d == 1 のとき: ceil(2^64 / 1) = 2^64 は UInt64 に収まらないため、hasUnitBin を立てて
        //   ceil(2^63 / d) と (UInt64(range) << 1) を使うフォールバック経路へ回す。
        var hasUnitBin = false
        bin = 0
        while bin < historyBins {
            let base = bin &<< 8
            let total = UInt64(summed[base &+ 255])
            if total >= 2 {
                invTotals[bin] = (UInt64.max / total) &+ 1
            } else {
                invTotals[bin] = 0
                if total == 1 { hasUnitBin = true }
            }
            encodeTable[base] = SymbolRange(cumLow: 0, probability: UInt16(probabilities[base]))
            var i = 1
            while i < 256 {
                encodeTable[base &+ i] = SymbolRange(
                    cumLow: summed[base &+ i &- 1],
                    probability: UInt16(probabilities[base &+ i])
                )
                i &+= 1
            }
            bin &+= 1
        }

        let destination = scratch.ensureDestinationCapacity(capacity)
        var dp = destination
        let ep = destination + (numSamples &- 10)

        dp[0] = 1
        dp[1] = UInt8(historyBits)
        dp[2] = UInt8(maxProbability)
        dp += 3
        dp += rleEncode(probabilities, count: tableCount, to: dp)

        var low: UInt32 = 0
        var range: UInt32 = 0xffffffff
        var index = 0

        if hasUnitBin {
            // 稀なケース: 総和が 1 のビンを含む場合は ceil(2^63 / d) と (range << 1) で全ビン統一処理する
            bin = 0
            while bin < historyBins {
                let total = UInt64(summed[(bin &<< 8) &+ 255])
                invTotals[bin] = total > 0 ? ((UInt64(1) &<< 63) &+ total &- 1) / total : 0
                bin &+= 1
            }
            var curBin = 0
            var nextBin = 0
            while dp < ep && index < numSamples {
                let sym = Int(bp[index])
                index &+= 1
                let entry = encodeTable[(curBin &<< 8) | sym]
                let inv = invTotals[curBin]
                if monoData {
                    curBin = sym & binMask
                } else {
                    curBin = nextBin
                    nextBin = sym & binMask
                }
                var mult = UInt32(truncatingIfNeeded: (UInt64(range) &<< 1).multipliedFullWidth(by: inv).high)
                if mult == 0 {
                    writeUInt32BE(low, to: dp)
                    dp += 4
                    low = 0
                    range = 0xffffffff
                    mult = UInt32(truncatingIfNeeded: (UInt64(range) &<< 1).multipliedFullWidth(by: inv).high)
                }
                updateRangeAndFlush(entry: entry, mult: mult, low: &low, range: &range, dp: &dp)
            }
        } else if monoData {
            var prevBin = 0
            while dp < ep && index < numSamples {
                let sym = Int(bp[index])
                index &+= 1
                let entry = encodeTable[(prevBin &<< 8) | sym]
                let inv = invTotals[prevBin]
                prevBin = sym & binMask
                encodeSymbol(entry: entry, inv: inv, low: &low, range: &range, dp: &dp)
            }
        } else {
            var leftBin = 0
            var rightBin = 0
            let limit = numSamples &- 1
            // 最頻出のホットループ。-Onone の Debug ビルドでは @inline(__always) が効かず
            // encodeSymbol の呼び出しコストが支配的になるため、L / R の 2 回分だけここで手展開している
            // （中身は encodeSymbol + updateRangeAndFlush と同一。変更時は両方を揃えること）
            while dp < ep && index < limit {
                // L チャンネル
                let leftSym = Int(bp[index])
                let leftEntry = encodeTable[(leftBin &<< 8) | leftSym]
                let leftInv = invTotals[leftBin]
                leftBin = leftSym & binMask
                var leftMult = UInt32(truncatingIfNeeded: UInt64(range).multipliedFullWidth(by: leftInv).high)
                if leftMult == 0 {
                    writeUInt32BE(low, to: dp)
                    dp += 4
                    low = 0
                    range = 0xffffffff
                    leftMult = UInt32(truncatingIfNeeded: UInt64(range).multipliedFullWidth(by: leftInv).high)
                }
                low = low &+ UInt32(leftEntry.cumLow) &* leftMult
                range = UInt32(leftEntry.probability) &* leftMult &- 1
                if range < 0x0100_0000 {
                    while (low ^ (low &+ range)) < 0x0100_0000 {
                        dp.pointee = UInt8(truncatingIfNeeded: low &>> 24)
                        dp += 1
                        low &<<= 8
                        range = (range &<< 8) | 0xff
                    }
                }

                // R チャンネル
                let rightSym = Int(bp[index &+ 1])
                index &+= 2
                let rightEntry = encodeTable[(rightBin &<< 8) | rightSym]
                let rightInv = invTotals[rightBin]
                rightBin = rightSym & binMask
                var rightMult = UInt32(truncatingIfNeeded: UInt64(range).multipliedFullWidth(by: rightInv).high)
                if rightMult == 0 {
                    writeUInt32BE(low, to: dp)
                    dp += 4
                    low = 0
                    range = 0xffffffff
                    rightMult = UInt32(truncatingIfNeeded: UInt64(range).multipliedFullWidth(by: rightInv).high)
                }
                low = low &+ UInt32(rightEntry.cumLow) &* rightMult
                range = UInt32(rightEntry.probability) &* rightMult &- 1
                if range < 0x0100_0000 {
                    while (low ^ (low &+ range)) < 0x0100_0000 {
                        dp.pointee = UInt8(truncatingIfNeeded: low &>> 24)
                        dp += 1
                        low &<<= 8
                        range = (range &<< 8) | 0xff
                    }
                }
            }
            if dp < ep && index < numSamples {
                let leftSym = Int(bp[index])
                encodeSymbol(
                    entry: encodeTable[(leftBin &<< 8) | leftSym],
                    inv: invTotals[leftBin],
                    low: &low,
                    range: &range,
                    dp: &dp
                )
            }
        }

        // 終端フラッシュ（high = low として 4 バイトすべて出力）
        writeUInt32BE(low, to: dp)
        dp += 4

        guard dp < ep else { return nil }
        return dp - destination
    }
}
