//
//  AudioEncoderStore.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import Foundation
import AppKit

@MainActor
class AudioEncoderStore: ObservableObject {
    private static let classicalDisplayStorageKey = "SimpleAudioEncoder.ClassicalDisplayMode"
    
    private let aiSettings: AISettingsStore
    
    init(aiSettings: AISettingsStore) {
        self.aiSettings = aiSettings
    }
    
    // 出力フォーマット・タグ設定
    @Published var losslessFormat: LosslessFormat = .alac {
        didSet {
            if losslessFormat != oldValue {
                dismissCompletionBanner()
            }
        }
    }
    @Published var id3TagVersion: ID3TagVersion = .v2_3
    /// クラシック音楽用表示（有効時のみ作曲家・指揮者・オーケストラを表示・編集・AI 依頼用 JSON 空欄出力）
    @Published var isClassicalDisplayEnabled: Bool = UserDefaults.standard.bool(forKey: "SimpleAudioEncoder.ClassicalDisplayMode")
    
    /// 作曲家・指揮者・オーケストラのいずれかに値が設定されている間は、誤操作防止のためクラシック音楽用表示をオフにできない
    var isClassicalDisplayLocked: Bool {
        metadataState.hasClassicalMetadata
    }
    
    /// クラシック音楽用表示スイッチを切り替える（ロック中はオフにできない）
    func setClassicalDisplayEnabled(_ enabled: Bool) {
        if !enabled && isClassicalDisplayLocked {
            return
        }
        guard isClassicalDisplayEnabled != enabled else { return }
        isClassicalDisplayEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.classicalDisplayStorageKey)
    }
    
    /// 現在のメタデータに作曲家・指揮者・オーケストラのいずれかが含まれていれば、クラシック音楽用表示を自動的に有効にする
    private func enableClassicalDisplayIfNeeded() {
        guard metadataState.hasClassicalMetadata, !isClassicalDisplayEnabled else { return }
        isClassicalDisplayEnabled = true
        UserDefaults.standard.set(true, forKey: Self.classicalDisplayStorageKey)
    }
    
    // ファイル情報（読み込み済みトラックとメタデータ）。変更はすべて FileMetadataModel のメソッドで行う
    @Published private(set) var metadataState = FileMetadataModel()
    
    var tracks: [AudioTrackItem] { metadataState.tracks }
    var albumMetadata: AlbumMetadata? { metadataState.albumMetadata }
    
    /// 読み込まれた WAV トラック一覧
    var wavTracks: [AudioTrackItem] {
        tracks.filter { $0.isWAV }
    }
    
    /// エンコード可能な WAV トラック一覧（float 形式の WAV を除外）
    var encodableWAVTracks: [AudioTrackItem] {
        tracks.filter { $0.isEncodableWAV }
    }
    
    /// WAV ファイルが 1 つ以上含まれているか
    var hasWAVTracks: Bool {
        tracks.contains { $0.isWAV }
    }
    
    /// エンコード可能な（非 float の）WAV ファイルが 1 つ以上含まれているか
    var hasEncodableWAVTracks: Bool {
        tracks.contains { $0.isEncodableWAV }
    }
    
    /// 読み込まれた DSF トラック一覧（WavPack 出力時のエンコード対象）
    var encodableDSFTracks: [AudioTrackItem] {
        tracks.filter { $0.isDSF }
    }
    
    /// 指定トラックが選択中の出力形式のエンコード対象か
    func isEncodeTarget(_ track: AudioTrackItem) -> Bool {
        losslessFormat.takesDSDInput ? track.isDSF : track.isEncodableWAV
    }
    
    /// 選択中の出力形式でエンコード対象となるトラック一覧
    var encodableTracks: [AudioTrackItem] {
        tracks.filter { isEncodeTarget($0) }
    }
    
    /// 選択中の出力形式でエンコード可能なトラックが 1 つ以上あるか
    var hasEncodableTracks: Bool {
        tracks.contains { isEncodeTarget($0) }
    }
    
    /// ファイルが 1 つ以上読み込まれているか
    var hasLoadedFiles: Bool {
        !tracks.isEmpty
    }
    
    var hasMetadata: Bool { metadataState.hasMetadata }
    
    var shouldShowDiscNumberColumn: Bool { metadataState.shouldShowDiscNumberColumn }
    
    /// リストクリアで消去できる内容（読み込み済みファイル・メタデータ・JSON）があるか
    var canClearList: Bool {
        !metadataState.isEmpty
            || !metadataJSONInput.isEmpty
            || metadataParseError != nil
    }
    
    /// メタデータに変更があり「ファイルに適用」の対象となるトラック一覧
    var pendingMetadataTracks: [AudioTrackItem] {
        metadataState.pendingMetadataTracks(id3TagVersion: id3TagVersion)
    }
    
    /// 読み込まれたファイルへメタデータを適用可能か（変更のあるトラックが 1 曲以上あるか）
    var canApplyMetadataToFiles: Bool {
        !pendingMetadataTracks.isEmpty
    }
    
    /// 最初に読み込まれたファイルのディレクトリ URL
    var firstLoadedFileDirectory: URL? { metadataState.firstLoadedFileDirectory }
    
    /// 読み込み済みファイルがすべて同じフォルダにあり、そこに tracks.json が存在するか（バックグラウンドで更新）
    @Published private(set) var tracksJSONExists: Bool = false
    private var tracksJSONCheckGeneration: Int = 0
    
    /// 読み込み済みファイルがすべて同じフォルダにある場合の tracks.json の URL（存在確認は行わない）
    private var tracksJSONURLInCommonDirectory: URL? {
        let sourceURLs = tracks.compactMap(\.sourceURL)
        guard sourceURLs.count == tracks.count else { return nil }
        return TracksJSONService.commonTracksJSONURL(for: sourceURLs)
    }
    
    /// 読み込みフォルダ内の tracks.json の存在をバックグラウンドで再確認し、tracksJSONExists を更新する
    func refreshTracksJSONExists() {
        tracksJSONCheckGeneration &+= 1
        let generation = tracksJSONCheckGeneration
        guard let jsonURL = tracksJSONURLInCommonDirectory else {
            if tracksJSONExists { tracksJSONExists = false }
            return
        }
        Task {
            let exists = await TracksJSONService.exists(at: jsonURL)
            guard self.tracksJSONCheckGeneration == generation else { return }
            if self.tracksJSONExists != exists {
                self.tracksJSONExists = exists
            }
        }
    }
    
    /// JSON を tracks.json としてファイルへ書き出し可能か
    var canWriteJSONToFile: Bool {
        firstLoadedFileDirectory != nil
            && !metadataJSONInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    
    /// 読み込み済みファイルの内訳サマリー
    var loadedFilesSummary: String {
        guard !tracks.isEmpty else { return "" }
        let parts: [String] = AudioSourceFormat.allCases.compactMap { format in
            let count = tracks.filter { $0.format == format }.count
            return count > 0 ? "\(format.rawValue): \(count)" : nil
        }
        return L10n.tr(
            "読み込み済み: \(tracks.count) 曲（\(parts.joined(separator: " / "))）",
            "Loaded: \(tracks.count) track(s) (\(parts.joined(separator: " / ")))"
        )
    }
    
    /// メタデータテーブルに表示するトラック一覧
    var displayTracks: [AudioTrackItem] { metadataState.displayTracks }
    
    // 入力欄のプレースホルダ
    var labelFieldPlaceholder: String { metadataState.labelFieldPlaceholder }
    var catalogNumberFieldPlaceholder: String { metadataState.catalogNumberFieldPlaceholder }
    var albumFieldPlaceholder: String { metadataState.albumFieldPlaceholder }
    var albumArtistFieldPlaceholder: String { metadataState.albumArtistFieldPlaceholder }
    var trackTotalFieldPlaceholder: String { metadataState.trackTotalFieldPlaceholder }
    var commentFieldPlaceholder: String { metadataState.commentFieldPlaceholder }
    
    // JSON タブの入力
    @Published var metadataJSONInput: String = ""
    @Published var metadataParseError: String? = nil
    @Published var metadataApplyWarning: String? = nil
    
    enum ProcessingAction: Equatable {
        case none
        case loadingFiles
        case encoding
        case applyingMetadata
        case fetchingAIMetadata
    }
    
    enum CompletionBanner: Equatable {
        case encodingCompleted(successCount: Int, totalCount: Int, skippedCount: Int, format: LosslessFormat, outputDirectory: URL)
        case metadataApplied(successCount: Int, totalCount: Int, skippedCount: Int)
        /// 「キャンセル」で途中終了した適用
        case metadataApplyCancelled(successCount: Int, totalCount: Int)
        
        var message: String {
            switch self {
            case let .encodingCompleted(successCount, totalCount, skippedCount, format, _):
                if skippedCount > 0 {
                    return L10n.tr(
                        "エンコードが完了しました（\(successCount) 曲・スキップ \(skippedCount) 曲・\(format.rawValue)）",
                        "Encoding completed (\(successCount) track(s), \(skippedCount) skipped · \(format.rawValue))"
                    )
                } else {
                    return L10n.tr(
                        "エンコードが完了しました（\(successCount) / \(totalCount) 曲・\(format.rawValue)）",
                        "Encoding completed (\(successCount) / \(totalCount) track(s) · \(format.rawValue))"
                    )
                }
            case let .metadataApplied(successCount, totalCount, skippedCount):
                if skippedCount > 0 {
                    return L10n.tr(
                        "メタデータを適用しました（更新: \(successCount) 曲 / スキップ: \(skippedCount) 曲）",
                        "Metadata applied (Updated: \(successCount) / Skipped: \(skippedCount))"
                    )
                } else {
                    return L10n.tr(
                        "メタデータを適用しました（\(successCount) / \(totalCount) 曲）",
                        "Metadata applied (\(successCount) / \(totalCount) track(s))"
                    )
                }
            case let .metadataApplyCancelled(successCount, totalCount):
                return L10n.tr(
                    "メタデータの適用をキャンセルしました（適用済み: \(successCount) / \(totalCount) 曲）",
                    "Metadata apply cancelled (Applied: \(successCount) / \(totalCount) track(s))"
                )
            }
        }
        
        var isCancelled: Bool {
            if case .metadataApplyCancelled = self { return true }
            return false
        }
        
        var outputDirectoryURL: URL? {
            switch self {
            case let .encodingCompleted(_, _, _, _, outputDirectory):
                return outputDirectory
            case .metadataApplied, .metadataApplyCancelled:
                return nil
            }
        }
    }
    
    // 処理状態・エラー管理
    @Published var isProcessing: Bool = false
    @Published var processingAction: ProcessingAction = .none
    @Published var currentProcessingRowIndex: Int = 0
    /// エンコード中ファイルの進捗（0.0〜1.0）。進捗を報告しないエンコーダでは nil
    @Published var currentFileProgress: Double? = nil
    @Published var applyingTargetRowIndices: Set<Int> = []
    @Published var skippedProcessingRowIndices: Set<Int> = []
    @Published var loadingCompletedCount: Int = 0
    @Published var loadingTotalCount: Int = 0
    @Published var lastErrorMessage: String? = nil
    @Published var completionBanner: CompletionBanner? = nil
    /// 「ファイルに適用」中にキャンセルが押された。処理中のファイルは最後まで書き込み、次のファイルへ進まずに止める
    @Published var isApplyCancelRequested: Bool = false
    
    /// 「ファイルに適用」のキャンセルを要求する（処理中のファイルの書き込みが終わった時点で止まる）
    func requestCancelApplyingMetadata() {
        guard processingAction == .applyingMetadata, !isApplyCancelRequested else { return }
        isApplyCancelRequested = true
        addLog(L10n.tr(
            "キャンセルを受け付けました。処理中のファイルの書き込みが終わり次第、適用を中止します。",
            "Cancel requested. Applying will stop after the current file is written."
        ))
    }
    
    func dismissCompletionBanner() {
        if completionBanner != nil {
            completionBanner = nil
        }
    }
    
    private func notifyCompletionIfInactive() {
        if !NSApp.isActive {
            NSApp.requestUserAttention(.informationalRequest)
        }
    }
    
    // 実行ログ管理（内部記録用）
    @Published private(set) var logEntries: [String] = []
    
    typealias TrackMetadataField = SimpleAudioEncoder.TrackMetadataField
    
    /// トラック番号欄の右クリックメニューに出す操作（処理中はメニューを出さない）
    var trackNumberingAction: TrackNumberingAction? {
        isProcessing ? nil : metadataState.trackNumberingAction
    }
    
    /// リストの並び順で、全トラックのトラック番号を振り直す
    func assignTrackNumbersInListOrder() {
        guard !isProcessing, let outcome = metadataState.assignTrackNumbersInListOrder() else { return }
        dismissCompletionBanner()
        let title = outcome.action.menuTitle
        if outcome.isPerDisc {
            addLog(L10n.tr(
                "\(title): 全 \(outcome.trackCount) トラックにディスクごとの連番をセットしました。",
                "\(title): Assigned per-disc track numbers to all \(outcome.trackCount) track(s)."
            ))
        } else {
            addLog(L10n.tr(
                "\(title): 全 \(outcome.trackCount) トラックに 1〜\(outcome.trackCount) をセットしました。",
                "\(title): Assigned 1–\(outcome.trackCount) to all \(outcome.trackCount) track(s)."
            ))
        }
    }
    
    func applyMetadataJSON(_ jsonString: String) {
        dismissCompletionBanner()
        self.metadataJSONInput = jsonString
        do {
            let outcome = try metadataState.applyJSONMetadata(jsonString)
            self.metadataParseError = nil
            self.metadataApplyWarning = makeJSONMatchWarning(outcome.match)
            enableClassicalDisplayIfNeeded()
            
            let albumLabel = outcome.albumTitle ?? L10n.tr("(アルバム名なし)", "(No Album Title)")
            if let match = outcome.match {
                addLog(L10n.tr(
                    "メタデータ JSON を適用しました: \(albumLabel) (一致: \(match.matchedCount) / \(tracks.count) 曲)",
                    "Applied metadata JSON: \(albumLabel) (Matched: \(match.matchedCount) / \(tracks.count) track(s))"
                ))
                logUnmatchedJSONTracks(match)
            } else {
                addLog(L10n.tr(
                    "メタデータ JSON を読み込みました: \(albumLabel) (全 \(outcome.trackCount) トラック)",
                    "Loaded metadata JSON: \(albumLabel) (\(outcome.trackCount) track(s))"
                ))
            }
            
            // 1 未満の番号や空の曲名があっても読み込みは続行し、ログでのみ知らせる
            if !outcome.ignoredValues.isEmpty {
                let list = outcome.ignoredValues.joined(separator: ", ")
                addLog(L10n.tr("  └ 1 未満のため無視した値: \(list)", "  └ Ignored values less than 1: \(list)"))
            }
            if !outcome.untitledTrackLabels.isEmpty {
                let list = outcome.untitledTrackLabels.joined(separator: ", ")
                addLog(L10n.tr("  └ 曲名が空のトラック: \(list)", "  └ Tracks with empty title: \(list)"))
            }
        } catch {
            self.metadataParseError = error.localizedDescription
            self.metadataApplyWarning = nil
            addLog(L10n.tr(
                "メタデータ JSON の読み込みエラー: \(error.localizedDescription)",
                "Failed to parse metadata JSON: \(error.localizedDescription)"
            ))
        }
    }
    
    private func makeJSONMatchWarning(_ match: JSONMatchResult?) -> String? {
        guard let match else { return nil }
        if match.matchedCount == tracks.count && match.unmatchedTrackLabels.isEmpty {
            return nil
        }
        var parts: [String] = []
        if match.matchedCount < tracks.count {
            parts.append(L10n.tr(
                "JSON のトラック照合が一部一致しませんでした（一致: \(match.matchedCount) / \(tracks.count) 曲）",
                "Some tracks did not match the JSON (Matched: \(match.matchedCount) / \(tracks.count) track(s))"
            ))
        }
        if !match.unmatchedTrackLabels.isEmpty {
            let list = match.unmatchedTrackLabels.joined(separator: ", ")
            parts.append(L10n.tr(
                "未適用の JSON トラック: \(list)",
                "Unapplied JSON track(s): \(list)"
            ))
        }
        return parts.joined(separator: " / ")
    }
    
    private func logUnmatchedJSONTracks(_ match: JSONMatchResult) {
        guard !match.unmatchedTrackLabels.isEmpty else { return }
        let list = match.unmatchedTrackLabels.joined(separator: ", ")
        addLog(L10n.tr(
            "  └ [注意] JSON のトラック \(list) は対応するファイルがないため適用されませんでした。",
            "  └ [Notice] JSON track(s) \(list) had no matching file and were not applied."
        ))
    }
    
    // メタデータの編集
    func updateAlbumTitle(_ value: String) {
        dismissCompletionBanner()
        metadataState.updateAlbumTitle(value)
    }
    func updateAlbumArtist(_ value: String) {
        dismissCompletionBanner()
        metadataState.updateAlbumArtist(value)
    }
    func updateLabel(_ value: String) {
        dismissCompletionBanner()
        metadataState.updateLabel(value)
    }
    func updateCatalogNumber(_ value: String) {
        dismissCompletionBanner()
        metadataState.updateCatalogNumber(value)
    }
    func updateTrackTotal(_ value: String) {
        dismissCompletionBanner()
        metadataState.updateTrackTotal(value)
    }
    func updateComment(_ value: String) {
        dismissCompletionBanner()
        metadataState.updateComment(value)
    }
    
    func updateTrackMetadata(rowIndex: Int, field: TrackMetadataField, value: String) {
        dismissCompletionBanner()
        metadataState.updateTrackMetadata(rowIndex: rowIndex, field: field, value: value)
    }
    
    func trackFieldValue(rowIndex: Int, field: TrackMetadataField) -> String {
        metadataState.trackFieldValue(rowIndex: rowIndex, field: field)
    }
    
    /// 指定トラックで元ファイルから変更されている項目名一覧を返す
    func changedMetadataFields(for track: AudioTrackItem) -> [String] {
        metadataState.changedMetadataFields(for: track)
    }
    
    /// 各トラックのメタデータ適用状態（変更なし / 適用前 / 再構成が必要）を返す
    func trackMetadataApplyStatus(for track: AudioTrackItem) -> TrackMetadataApplyStatus {
        metadataState.trackMetadataApplyStatus(for: track, id3TagVersion: id3TagVersion)
    }
    
    /// 「ファイルの情報に戻す」が実行できるか（編集されていて、ファイルの値と違うときだけ true）
    func canRevertTrackFieldToFile(rowIndex: Int, field: TrackMetadataField) -> Bool {
        !isProcessing && metadataState.canRevertTrackFieldToFile(rowIndex: rowIndex, field: field)
    }
    
    /// 指定トラックの項目を、ファイルに入っている値へ戻す
    func revertTrackFieldToFile(rowIndex: Int, field: TrackMetadataField) {
        guard !isProcessing,
              let track = metadataState.revertTrackFieldToFile(rowIndex: rowIndex, field: field) else { return }
        dismissCompletionBanner()
        let name = track.fileName ?? L10n.tr("\(rowIndex) 行目", "Row \(rowIndex)")
        addLog(L10n.tr(
            "\(name): \(field.displayName) をファイルの情報に戻しました",
            "\(name): Reverted \(field.displayName) to the file's value"
        ))
    }
    
    /// 指定フィールドの値を全トラックへ一括適用する（空文字の場合は何もしない）
    func applyTrackMetadataToAllTracks(field: TrackMetadataField, value: String) {
        guard !isProcessing,
              let appliedValue = metadataState.applyTrackMetadataToAllTracks(field: field, value: value) else { return }
        dismissCompletionBanner()
        let targetCount = metadataState.metadataTrackCount
        addLog(L10n.tr(
            "全 \(targetCount) トラックの\(field.displayName)に「\(appliedValue)」を適用しました。",
            "Applied \"\(appliedValue)\" to \(field.displayName) for all \(targetCount) track(s)."
        ))
    }
    
    func clearMetadataJSON() {
        self.metadataJSONInput = ""
        self.metadataParseError = nil
        self.metadataApplyWarning = nil
    }
    
    /// 現在の JSON テキストを最初の読み込みファイルと同じフォルダへ tracks.json として書き出す（既存ファイルは上書き）
    func writeJSONToFile() {
        guard !isProcessing else { return }
        guard let directory = firstLoadedFileDirectory else {
            let message = L10n.tr(
                "書き出し先となる読み込み済みファイルがありません。",
                "No loaded files to determine the output folder."
            )
            self.metadataParseError = message
            addLog(L10n.tr("JSON ファイル書き出しエラー: \(message)", "Failed to save JSON file: \(message)"))
            return
        }
        do {
            let result = try TracksJSONService.write(metadataJSONInput, toDirectory: directory)
            self.metadataParseError = nil
            refreshTracksJSONExists()
            let suffix = result.overwritten ? L10n.tr("（上書き）", " (overwritten)") : ""
            addLog(L10n.tr(
                "JSON をファイルに書き出しました\(suffix): \(result.url.path)",
                "Saved JSON to file\(suffix): \(result.url.path)"
            ))
        } catch let error as TracksJSONServiceError {
            let message = error.localizedDescription
            self.metadataParseError = message
            addLog(L10n.tr("JSON ファイル書き出しエラー: \(message)", "Failed to save JSON file: \(message)"))
        } catch {
            let message = L10n.tr(
                "tracks.json の書き出しに失敗しました: \(error.localizedDescription)",
                "Failed to save tracks.json: \(error.localizedDescription)"
            )
            self.metadataParseError = message
            self.lastErrorMessage = message
            addLog(L10n.tr("JSON ファイル書き出しエラー: \(message)", "Failed to save JSON file: \(message)"))
        }
    }
    
    /// 読み込み済みファイルと同じフォルダの tracks.json を読み込み、JSON タブの「適用」と同じ処理でメタデータに反映する
    func loadTracksJSONFromFolder() {
        guard !isProcessing, tracksJSONExists, let url = tracksJSONURLInCommonDirectory else { return }
        do {
            let content = try TracksJSONService.read(from: url)
            addLog(L10n.tr("tracks.json を読み込みました: \(url.path)", "Loaded tracks.json: \(url.path)"))
            applyMetadataJSON(content)
            // 解析エラーはタブ内の表示に加えてアラートでも知らせる
            if let parseError = metadataParseError {
                self.lastErrorMessage = L10n.tr(
                    "tracks.json を適用できませんでした: \(parseError)",
                    "Could not apply tracks.json: \(parseError)"
                )
            }
        } catch {
            refreshTracksJSONExists()
            let message = L10n.tr(
                "tracks.json の読み込みに失敗しました: \(error.localizedDescription)",
                "Failed to load tracks.json: \(error.localizedDescription)"
            )
            self.metadataParseError = message
            self.lastErrorMessage = message
            addLog(message)
        }
    }
    
    /// 今のメタデータを、値のある項目だけ JSON タブへ書き出す（ファイルが読み込まれていない場合やメタデータが空の場合は何もしない）
    func exportMetadataToJSON() {
        guard hasLoadedFiles, hasMetadata, let meta = metadataState.makeExportMetadata() else { return }
        writeMetadataJSONToTab(meta)
    }
    
    /// AI 依頼用 JSON を作れるか
    var canCopyAIRequestJSON: Bool { metadataState.canCopyAIRequestJSON }
    
    /// AI に空欄を埋めてもらうための JSON をクリップボードへコピーする（JSON タブには反映しない）。成功したら true。
    @discardableResult
    func copyAIRequestJSONToPasteboard() -> Bool {
        do {
            guard let jsonString = try metadataState.makeAIRequestJSONString(
                includeClassicalFields: isClassicalDisplayEnabled
            ) else { return false }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(jsonString, forType: .string)
            addLog(L10n.tr(
                "AI 依頼用 JSON をクリップボードにコピーしました（\(metadataState.metadataTrackCount) トラック、空欄の項目も含む）",
                "Copied AI request JSON to clipboard (\(metadataState.metadataTrackCount) track(s), including empty fields)"
            ))
            return true
        } catch {
            addLog(L10n.tr(
                "AI 依頼用 JSON の生成に失敗しました: \(error.localizedDescription)",
                "Failed to generate AI request JSON: \(error.localizedDescription)"
            ))
            return false
        }
    }
    
    // MARK: - メタデータの自動取得（AI を利用）
    
    /// 利用者に選んでもらう盤の一覧
    struct ReleaseChoice: Identifiable {
        let id = UUID()
        let releases: [IdentifiedRelease]
    }
    
    private let musicBrainz = MusicBrainzService()
    private var aiFetchTask: Task<Void, Never>?
    private var releaseChoiceContinuation: CheckedContinuation<IdentifiedRelease?, Never>?
    /// 盤の選択画面に出す内容（nil なら画面を閉じる）
    @Published private(set) var releaseChoice: ReleaseChoice? = nil
    /// 取得に失敗したときに、エラー画面へ出す内容
    struct AIFetchFailure: Equatable {
        let message: String
        /// 設定を変えずにやり直して、直る見込みがあるか
        let canRetry: Bool
    }
    @Published var aiFetchFailure: AIFetchFailure? = nil
    
    /// 特定した盤と、特定に使ったファイル・手がかり
    private struct IdentifiedFiles {
        let fileURLs: [URL?]
        let clue: ReleaseClue
        let release: IdentifiedRelease
    }
    /// 盤の特定まで済んで、整形が終わらなかったときの結果。「再試行」で使う
    private var unfinishedIdentification: IdentifiedFiles? = nil
    
    var isFetchingAIMetadata: Bool { processingAction == .fetchingAIMetadata }
    
    /// 盤を特定するのに必要な、全曲の長さが分かっているか
    var canFetchMetadataWithAI: Bool { metadataState.canFetchMetadataWithAI }
    
    /// 前回特定した盤（ファイルか手がかりが変わっていれば nil）
    private var reusableRelease: IdentifiedRelease? {
        guard let unfinishedIdentification,
              unfinishedIdentification.fileURLs == tracks.map(\.sourceURL),
              unfinishedIdentification.clue == metadataState.makeReleaseClue() else { return nil }
        return unfinishedIdentification.release
    }
    
    /// 盤の候補を集め（取得）、手元のファイルと照合して 1 つに決め（同定）、AI に部品へ分けてもらい（整形）、
    /// 部品を確かめてから（検査）、好みの設定どおりに組み立てて画面へ反映する。途中で失敗したときは今の内容を変えない
    /// - Parameter isRetry: エラー画面の「再試行」なら true。盤の特定まで済んでいれば、その盤を使って整形からやり直す
    func fetchMetadataWithAI(isRetry: Bool = false) {
        guard !isProcessing, aiSettings.isAIFetchAvailable, canFetchMetadataWithAI else { return }
        let model = aiSettings.model
        let preferences = aiSettings.preferences
        let includeClassicalFields = isClassicalDisplayEnabled
        
        isProcessing = true
        processingAction = .fetchingAIMetadata
        lastErrorMessage = nil
        aiFetchFailure = nil
        dismissCompletionBanner()
        addLog(isRetry
            ? L10n.tr("メタデータの自動取得を再試行します", "Retrying getting metadata automatically")
            : L10n.tr("メタデータを自動取得します", "Getting metadata automatically"))
        
        aiFetchTask = Task {
            defer {
                self.isProcessing = false
                self.processingAction = .none
                self.aiFetchTask = nil
            }
            do {
                // キーがないまま検索だけ進めないよう、先に確かめる
                let keyGeneration = aiSettings.keyGeneration
                let apiKey = try await aiSettings.loadAPIKey()
                let clue = metadataState.makeReleaseClue()
                let release: IdentifiedRelease
                if isRetry, let reusable = reusableRelease {
                    release = reusable
                    addLog(L10n.tr(
                        "  └ 前回特定したディスクを使います: \(release.release.title)（\(release.durationText)）",
                        "  └ Using the release identified last time: \(release.release.title) (\(release.durationText))"
                    ))
                } else {
                    unfinishedIdentification = nil
                    release = try await identifyRelease(for: clue)
                    try Task.checkCancellation()
                    // 盤が決まったときだけ数える。整形からの再試行はここを通らないので、二重には数えない
                    aiSettings.recordFetchButtonPress(keyGeneration: keyGeneration)
                    unfinishedIdentification = IdentifiedFiles(
                        fileURLs: tracks.map(\.sourceURL),
                        clue: clue,
                        release: release
                    )
                }
                try Task.checkCancellation()
                let current = metadataState.albumMetadata ?? AlbumMetadata.empty(trackCount: tracks.count)
                let request = MetadataFormattingRequest(
                    current: current,
                    release: release,
                    includesClassicalFields: includeClassicalFields
                )
                
                let response = try await aiSettings.api.formatMetadata(
                    apiKey: apiKey,
                    model: model,
                    preferences: preferences,
                    request: request,
                    onRetry: { [weak self] attempt, total, delay in
                        await self?.reportFormattingRetry(attempt: attempt, total: total, delay: delay)
                    },
                    log: { [weak self] message in
                        await self?.addLog("  └ \(message)")
                    }
                )
                // 応答が届いた時点でベンダー側では消費されているので、中身を読めるかどうかに関係なく加算する
                let usage = response.usage
                aiSettings.recordUsage(usage, keyGeneration: keyGeneration)
                addLog(L10n.tr(
                    "  └ 整形の応答を受信しました（入力 \(usage.inputTokens) / 出力 \(usage.outputTokens) トークン）",
                    "  └ Formatting response received (Input \(usage.inputTokens) / Output \(usage.outputTokens) tokens)"
                ))
                try Task.checkCancellation()
                
                let result: FormattedMetadataValidator.Result
                do {
                    result = try FormattedMetadataValidator.validate(
                        AIFormattingService.extractParts(from: aiSettings.api.requireText(of: response)),
                        for: request
                    )
                } catch {
                    addLog(L10n.tr(
                        "  └ 使えなかった応答（終了理由: \(response.finishReason ?? "-")）: \(response.text.prefix(3000))",
                        "  └ Unusable response (finish reason: \(response.finishReason ?? "-")): \(response.text.prefix(3000))"
                    ))
                    throw error
                }
                let metadata = MetadataAssembler(preferences: preferences).assemble(result.parts, for: request)
                let json = try metadata.toJSONString()
                metadataState.applyIdentifiedMetadata(metadata)
                unfinishedIdentification = nil
                metadataJSONInput = json
                metadataParseError = nil
                metadataApplyWarning = nil
                enableClassicalDisplayIfNeeded()
                for note in result.revertedNotes {
                    addLog("  └ \(note)")
                }
                addLog(L10n.tr("  └ メタデータを反映しました", "  └ Applied the metadata"))
            } catch is CancellationError {
                addLog(L10n.tr("メタデータの自動取得をキャンセルしました。", "Getting metadata automatically was cancelled."))
                return
            } catch {
                var message = L10n.tr(
                    "メタデータを自動取得できませんでした。入力済みの内容は変更していません。\n\(error.localizedDescription)",
                    "Could not get metadata automatically. Your existing entries were not changed.\n\(error.localizedDescription)"
                )
                let canRetry: Bool
                switch error {
                case let error as AIServiceError: canRetry = error.isWorthRetrying
                case is KeychainError, ReleaseIdentificationError.notFound: canRetry = false
                default: canRetry = true
                }
                addLog(L10n.tr("  └ [エラー] \(message)", "  └ [Error] \(message)"))
                if canRetry, let release = reusableRelease {
                    message += L10n.tr(
                        "\n\nディスクは特定済みです。「再試行」を押すと、「\(release.release.title)」を使って整形からやり直します。",
                        "\n\nThe release has been identified. Retry starts from formatting with \"\(release.release.title)\"."
                    )
                }
                aiFetchFailure = AIFetchFailure(message: message, canRetry: canRetry)
            }
            notifyCompletionIfInactive()
        }
    }
    
    /// 盤を特定し、かかった通信の回数をログに残す
    private func identifyRelease(for clue: ReleaseClue) async throws -> IdentifiedRelease {
        await musicBrainz.setFailureLog { [weak self] message in
            await self?.addLog("  └ \(message)")
        }
        let before = await musicBrainz.requestCount
        let result: Result<IdentifiedRelease, Error>
        do {
            result = .success(try await findRelease(for: clue))
        } catch {
            result = .failure(error)
        }
        let after = await musicBrainz.requestCount
        let total = after.total - before.total
        let failed = after.failed - before.failed
        addLog(L10n.tr(
            "  └ MusicBrainz への通信: \(total) 回（うち混雑などで応答なし: \(failed) 回）",
            "  └ Requests to MusicBrainz: \(total) (\(failed) without a response, e.g. busy)"
        ))
        return try result.get()
    }
    
    /// 候補を集めて照合し、1 つに決まらなければ利用者に選んでもらって、詳細まで取得した盤を返す
    private func findRelease(for clue: ReleaseClue) async throws -> IdentifiedRelease {
        let lengths = clue.durations.map { String(format: "%.0f", $0) }.joined(separator: ", ")
        addLog(L10n.tr(
            "  └ 手がかり: アーティスト [\(clue.artistNames.joined(separator: "; "))]・アルバム [\(clue.albumTitle ?? "")]・レーベル [\(clue.label ?? "")]・品番 [\(clue.catalogNumber ?? "")]・\(clue.durations.count) 曲・長さ（秒）\(lengths)",
            "  └ Clues: Artist [\(clue.artistNames.joined(separator: "; "))], Album [\(clue.albumTitle ?? "")], Label [\(clue.label ?? "")], Catalog No. [\(clue.catalogNumber ?? "")], \(clue.durations.count) track(s), Lengths (sec) \(lengths)"
        ))
        let found = try await musicBrainz.searchCandidates(
            for: clue,
            log: { [weak self] message in
                await self?.addLog("  └ \(message)")
            }
        )
        try Task.checkCancellation()
        for release in found.candidates {
            addLog("  └ \(ReleaseMatcher.matchReport(release, clue: clue)): \(release.logLabel)")
        }
        let matches = ReleaseMatcher.identify(found.candidates, clue: clue)
        addLog(L10n.tr(
            "  └ MusicBrainz の候補 \(found.candidates.count) 件のうち、使えるディスク: \(matches.count) 件",
            "  └ \(matches.count) of \(found.candidates.count) MusicBrainz candidate(s) can be used"
        ))
        let leftOutCount = found.candidates.filter { candidate in
            ReleaseMatcher.identify(candidate, clue: clue) != nil && !matches.contains { $0.id == candidate.id }
        }.count
        if leftOutCount > 0 {
            addLog(L10n.tr(
                "  └ より合うディスクがあるため、\(leftOutCount) 件は候補から外しました",
                "  └ Left out \(leftOutCount) release(s), because a better match was found"
            ))
        }
        if found.isIncomplete {
            addLog(L10n.tr(
                "  └ [注意] MusicBrainz の応答が得られず、一部の候補は調べられませんでした。",
                "  └ [Notice] Some candidates could not be checked because MusicBrainz did not respond."
            ))
        }
        guard !matches.isEmpty else {
            throw found.isIncomplete ? MusicBrainzError.busy : ReleaseIdentificationError.notFound
        }
        
        let chosen: IdentifiedRelease
        if let choice = ReleaseMatcher.automaticChoice(from: matches, clue: clue) {
            chosen = choice.match
            if let reason = choice.reason {
                addLog(L10n.tr(
                    "  └ 題名・品番・曲の長さが同じディスクが \(matches.count) 件あるため、自動で選びました（理由: \(reason.text)）: \(chosen.release.choiceLabel)",
                    "  └ \(matches.count) releases have the same title, catalog number and lengths. Chose one automatically (\(reason.text)): \(chosen.release.choiceLabel)"
                ))
                for other in choice.others {
                    addLog(L10n.tr(
                        "  └ 選ばなかった同じ内容のディスク: \(other.release.choiceLabel)",
                        "  └ Same content, not chosen: \(other.release.choiceLabel)"
                    ))
                }
            }
        } else {
            notifyCompletionIfInactive()
            guard let selected = await chooseRelease(from: matches) else { throw CancellationError() }
            chosen = selected
        }
        
        let details = try await musicBrainz.fetchDetails(id: chosen.id)
        guard let release = ReleaseMatcher.identify(details, clue: clue) else {
            throw ReleaseIdentificationError.notFound
        }
        addLog(L10n.tr(
            "  └ 特定したディスク: \(release.release.title)（\(release.durationText)）",
            "  └ Identified release: \(release.release.title) (\(release.durationText))"
        ))
        return release
    }
    
    private func reportFormattingRetry(attempt: Int, total: Int, delay: Duration) {
        let seconds = delay.components.seconds
        let name = aiSettings.provider.name
        addLog(L10n.tr(
            "  └ \(name) が一時的に使えないため、\(seconds) 秒後に再試行します（\(attempt)/\(total)）",
            "  └ \(name) is temporarily unavailable. Retrying in \(seconds) sec (\(attempt)/\(total))"
        ))
    }
    
    private func chooseRelease(from releases: [IdentifiedRelease]) async -> IdentifiedRelease? {
        await withCheckedContinuation { continuation in
            releaseChoiceContinuation = continuation
            releaseChoice = ReleaseChoice(releases: releases)
        }
    }
    
    /// 盤の選択画面の結果を受け取る（nil ならキャンセル）
    func finishReleaseChoice(with release: IdentifiedRelease?) {
        releaseChoice = nil
        releaseChoiceContinuation?.resume(returning: release)
        releaseChoiceContinuation = nil
    }
    
    /// メタデータの自動取得を中止する
    func cancelAIFetch() {
        aiFetchTask?.cancel()
        finishReleaseChoice(with: nil)
    }
    
    private func writeMetadataJSONToTab(_ meta: AlbumMetadata) {
        metadataJSONInput = ""
        metadataParseError = nil
        do {
            let jsonString = try meta.toJSONString()
            self.metadataJSONInput = jsonString
            let albumLabel = meta.normalizedAlbum ?? L10n.tr("(アルバム名なし)", "(No Album Title)")
            addLog(L10n.tr(
                "メタデータを JSON タブへ書き出しました: \(albumLabel) (全 \(meta.tracks.count) トラック)",
                "Exported metadata to JSON tab: \(albumLabel) (\(meta.tracks.count) track(s))"
            ))
        } catch {
            self.metadataParseError = L10n.tr(
                "JSON の生成に失敗しました: \(error.localizedDescription)",
                "Failed to generate JSON: \(error.localizedDescription)"
            )
            addLog(L10n.tr(
                "メタデータ JSON の書き出しエラー: \(error.localizedDescription)",
                "Failed to export metadata JSON: \(error.localizedDescription)"
            ))
        }
    }
    
    func clearAppliedMetadata() {
        dismissCompletionBanner()
        let hadData = (albumMetadata != nil)
        metadataState.clearAppliedMetadata()
        if hadData {
            addLog(L10n.tr("メタデータをクリアしました。", "Cleared metadata."))
        }
    }
    
    func clearMetadata() {
        dismissCompletionBanner()
        let hadData = (albumMetadata != nil) || !self.metadataJSONInput.isEmpty || (self.metadataParseError != nil)
        metadataState.clearAppliedMetadata()
        self.metadataJSONInput = ""
        self.metadataParseError = nil
        self.metadataApplyWarning = nil
        if hadData {
            addLog(L10n.tr("メタデータをクリアしました。", "Cleared metadata."))
        }
    }
    
    func clearLoadedFiles() {
        guard canClearList else { return }
        dismissCompletionBanner()
        metadataState.clearAll()
        metadataJSONInput = ""
        metadataParseError = nil
        metadataApplyWarning = nil
        refreshTracksJSONExists()
        addLog(L10n.tr(
            "読み込んだファイル・メタデータ・JSON をクリアしました。",
            "Cleared loaded files, metadata, and JSON."
        ))
    }
    
    /// ドロップされた URL 群を読み込み、まずファイル名を即座に表示してからメタデータと再生時間を順次読み込む
    func handleDroppedURLs(_ urls: [URL]) {
        guard !isProcessing, !urls.isEmpty else { return }
        dismissCompletionBanner()
        
        isProcessing = true
        processingAction = .loadingFiles
        currentProcessingRowIndex = 0
        loadingCompletedCount = 0
        loadingTotalCount = 0
        
        Task {
            defer {
                self.isProcessing = false
                self.processingAction = .none
                self.currentProcessingRowIndex = 0
                self.loadingCompletedCount = 0
                self.loadingTotalCount = 0
                self.refreshTracksJSONExists()
            }
            
            let discovery = await Task.detached(priority: .userInitiated) {
                AudioFileLoader.discoverCandidates(from: urls)
            }.value
            
            for skipped in discovery.skippedFiles {
                addLog(L10n.tr(
                    "[スキップ] \(skipped.url.lastPathComponent): \(skipped.reason)",
                    "[Skipped] \(skipped.url.lastPathComponent): \(skipped.reason)"
                ))
            }
            
            guard !discovery.candidates.isEmpty else {
                addLog(L10n.tr(
                    "対応する音声ファイル（ALAC / FLAC / WAV / DSF / WavPack）が見つかりませんでした。",
                    "No supported audio files (ALAC / FLAC / WAV / DSF / WavPack) found."
                ))
                return
            }
            
            self.loadingTotalCount = discovery.candidates.count
            self.loadingCompletedCount = 0
            
            // ファイル名を先に一覧へ表示する
            let carryOver = self.metadataState.beginLoading(candidates: discovery.candidates)
            
            var loadedFiles: [LoadedAudioFile] = []
            for (index, candidate) in discovery.candidates.enumerated() {
                self.currentProcessingRowIndex = index + 1
                let singleResult = await AudioFileLoader.loadSingleFile(from: candidate.url)
                self.loadingCompletedCount = index + 1
                
                switch singleResult {
                case .loaded(let loadedFile):
                    loadedFiles.append(loadedFile)
                    self.metadataState.updateLoadingTrack(with: loadedFile)
                case .skipped(let skippedURL, let reason):
                    addLog(L10n.tr(
                        "[スキップ] \(skippedURL.lastPathComponent): \(reason)",
                        "[Skipped] \(skippedURL.lastPathComponent): \(reason)"
                    ))
                    self.metadataState.removeLoadingTrack(url: skippedURL)
                }
            }
            
            guard !loadedFiles.isEmpty else {
                self.metadataState.cancelLoadingAsEmpty()
                addLog(L10n.tr(
                    "対応する音声ファイル（ALAC / FLAC / WAV / DSF / WavPack）が見つかりませんでした。",
                    "No supported audio files (ALAC / FLAC / WAV / DSF / WavPack) found."
                ))
                return
            }
            
            let outcome = self.metadataState.finishLoading(loadedFiles: loadedFiles, carryOver: carryOver)
            switch outcome.metadataSource {
            case .appliedJSON(let match):
                self.metadataApplyWarning = makeJSONMatchWarning(match)
                addLog(L10n.tr(
                    "\(loadedFilesSummary) — 適用済み JSON と照合しました（一致: \(match.matchedCount) / \(self.tracks.count) 曲）",
                    "\(loadedFilesSummary) — Matched with applied JSON (\(match.matchedCount) / \(self.tracks.count) track(s))"
                ))
                logUnmatchedJSONTracks(match)
            case .files(let albumTitle?):
                self.metadataApplyWarning = nil
                addLog(L10n.tr(
                    "\(loadedFilesSummary) — メタデータを読み込みました: \(albumTitle)",
                    "\(loadedFilesSummary) — Loaded metadata: \(albumTitle)"
                ))
            case .files(nil):
                self.metadataApplyWarning = nil
                addLog(loadedFilesSummary)
            }
            logMetadataSourceSummary(for: outcome.orderedFiles)
            
            enableClassicalDisplayIfNeeded()
            
            if losslessFormat.takesDSDInput {
                if encodableDSFTracks.isEmpty {
                    addLog(L10n.tr(
                        "DSF ファイルが含まれていないため、WavPack へのエンコードは無効です。",
                        "Encoding to WavPack is disabled because no DSF files are loaded."
                    ))
                }
            } else if !hasEncodableWAVTracks {
                if hasWAVTracks {
                    addLog(L10n.tr(
                        "float 形式の WAV ファイルのみのため、エンコードは無効です。",
                        "Encoding is disabled because only float WAV files are loaded."
                    ))
                } else {
                    addLog(L10n.tr(
                        "WAV ファイルが含まれていないため、エンコードは無効です。",
                        "Encoding is disabled because no WAV files are loaded."
                    ))
                }
            }
        }
    }
    
    /// 指定出力先フォルダにすでに存在する出力予定ファイル名一覧を返す
    func conflictingOutputFileNames(in outputDirectory: URL) -> [String] {
        AudioEncodeService.existingOutputFileNames(
            for: encodableTracks.compactMap(\.sourceURL),
            in: outputDirectory,
            format: losslessFormat
        )
    }
    
    /// 選択中の出力形式に応じて、WAV（PCM）または DSF（DSD）トラックをエンコードする
    func encodeTracks(to outputDirectory: URL, conflictPolicy: EncodeConflictPolicy = .overwrite) {
        if losslessFormat.takesDSDInput {
            encodeDSFTracks(to: outputDirectory, conflictPolicy: conflictPolicy)
        } else {
            encodeWAVTracks(to: outputDirectory, conflictPolicy: conflictPolicy)
        }
    }
    
    /// 読み込まれている DSF トラックを WavPack (DSD) へエンコードして書き出す
    private func encodeDSFTracks(to outputDirectory: URL, conflictPolicy: EncodeConflictPolicy) {
        guard !isProcessing else { return }
        let outputFormat = losslessFormat
        guard let encoder = outputFormat.makeDSDEncoder() else { return }
        let targets = encodableDSFTracks
        guard !targets.isEmpty else {
            addLog(L10n.tr("エンコード対象の DSF ファイルがありません。", "No encodable DSF files found."))
            return
        }
        
        let metadataSnapshot = metadataState
        let totalTracks = tracks.count
        
        isProcessing = true
        processingAction = .encoding
        currentProcessingRowIndex = 0
        skippedProcessingRowIndices = []
        lastErrorMessage = nil
        dismissCompletionBanner()
        
        addLog(L10n.tr(
            "エンコードを開始します（対象: DSF \(targets.count) 曲 / 出力形式: \(outputFormat.rawValue) / 出力先: \(outputDirectory.path)）",
            "Starting encoding (Targets: \(targets.count) DSF track(s) / Format: \(outputFormat.rawValue) / Output: \(outputDirectory.path))"
        ))
        
        Task {
            defer {
                self.isProcessing = false
                self.processingAction = .none
                self.currentProcessingRowIndex = 0
                self.currentFileProgress = nil
                self.skippedProcessingRowIndices = []
            }
            
            var successCount = 0
            var skippedExistingCount = 0
            var usedOutputKeys = Set<String>()
            
            for track in targets {
                guard let sourceURL = track.sourceURL else { continue }
                
                let outputURL = AudioEncodeService.resolveOutputURL(
                    for: sourceURL,
                    in: outputDirectory,
                    format: outputFormat,
                    usedOutputKeys: &usedOutputKeys
                )
                
                if conflictPolicy == .skipExisting && FileManager.default.fileExists(atPath: outputURL.path) {
                    skippedExistingCount += 1
                    self.skippedProcessingRowIndices.insert(track.rowIndex)
                    addLog(L10n.tr(
                        "[\(track.rowIndex)/\(totalTracks)] \(sourceURL.lastPathComponent) — [スキップ] 同名のファイルがすでに存在します (\(outputURL.lastPathComponent))",
                        "[\(track.rowIndex)/\(totalTracks)] \(sourceURL.lastPathComponent) — [Skipped] File already exists (\(outputURL.lastPathComponent))"
                    ))
                    continue
                }
                
                self.currentProcessingRowIndex = track.rowIndex
                addLog("[\(track.rowIndex)/\(totalTracks)] \(sourceURL.lastPathComponent) -> \(outputURL.lastPathComponent)")
                
                do {
                    self.currentFileProgress = 0
                    let result = try await AudioEncodeService.encodeDSFTrack(
                        from: sourceURL,
                        to: outputURL,
                        encoder: encoder,
                        metadata: metadataSnapshot.resolvedMetadata(for: track),
                        albumLabel: metadataSnapshot.albumMetadata?.normalizedLabel,
                        albumCatalogNumber: metadataSnapshot.albumMetadata?.normalizedCatalogNumber,
                        progress: { value in
                            Task { @MainActor in
                                // 遅れて届いた更新で値が巻き戻らないようにする
                                guard let current = self.currentFileProgress, value > current else { return }
                                self.currentFileProgress = value
                            }
                        }
                    )
                    self.currentFileProgress = nil
                    successCount += 1
                    if result.wroteMetadata {
                        addLog(L10n.tr("  └ 完了（APEv2 タグ埋め込み済み）", "  └ Done (APEv2 tag embedded)"))
                    } else {
                        addLog(L10n.tr("  └ 完了", "  └ Done"))
                    }
                } catch {
                    let message = L10n.tr(
                        "\(sourceURL.lastPathComponent) のエンコードに失敗しました: \(error.localizedDescription)",
                        "Failed to encode \(sourceURL.lastPathComponent): \(error.localizedDescription)"
                    )
                    addLog(L10n.tr("  └ [エラー] \(message)", "  └ [Error] \(message)"))
                    self.lastErrorMessage = message
                    return
                }
            }
            
            if skippedExistingCount > 0 {
                addLog(L10n.tr(
                    "エンコードが完了しました（\(successCount) 曲 / スキップ: \(skippedExistingCount) 曲）",
                    "Encoding completed (\(successCount) track(s) / Skipped: \(skippedExistingCount))"
                ))
            } else {
                addLog(L10n.tr(
                    "エンコードが完了しました（\(successCount) / \(targets.count) 曲）",
                    "Encoding completed (\(successCount) / \(targets.count) track(s))"
                ))
            }
            self.completionBanner = .encodingCompleted(
                successCount: successCount,
                totalCount: targets.count,
                skippedCount: skippedExistingCount,
                format: outputFormat,
                outputDirectory: outputDirectory
            )
            self.notifyCompletionIfInactive()
        }
    }
    
    /// 読み込まれている非 float の WAV トラックを指定フォルダへエンコードして書き出す（float WAV はスキップ）
    func encodeWAVTracks(to outputDirectory: URL, conflictPolicy: EncodeConflictPolicy = .overwrite) {
        guard !isProcessing else { return }
        let targets = encodableWAVTracks
        guard !targets.isEmpty else {
            addLog(L10n.tr(
                "エンコード対象の WAV ファイル（整数 PCM）がありません。",
                "No encodable integer PCM WAV files found."
            ))
            return
        }
        
        let skippedFloatWAVs = tracks.filter { $0.isWAV && $0.isFloatPCM }
        for skipped in skippedFloatWAVs {
            let name = skipped.fileName ?? L10n.tr("\(skipped.rowIndex) 行目", "Row \(skipped.rowIndex)")
            addLog(L10n.tr(
                "[スキップ] \(name): float 形式の WAV のためエンコード対象外です",
                "[Skipped] \(name): Float WAV files are not supported for encoding"
            ))
        }
        
        let outputFormat = losslessFormat
        let metadataSnapshot = metadataState
        let totalTracks = tracks.count
        
        isProcessing = true
        processingAction = .encoding
        currentProcessingRowIndex = 0
        skippedProcessingRowIndices = []
        lastErrorMessage = nil
        dismissCompletionBanner()
        
        addLog(L10n.tr(
            "エンコードを開始します（対象: WAV \(targets.count) 曲 / 出力形式: \(outputFormat.rawValue) / 出力先: \(outputDirectory.path)）",
            "Starting encoding (Targets: \(targets.count) WAV track(s) / Format: \(outputFormat.rawValue) / Output: \(outputDirectory.path))"
        ))
        
        Task {
            defer {
                self.isProcessing = false
                self.processingAction = .none
                self.currentProcessingRowIndex = 0
                self.skippedProcessingRowIndices = []
            }
            
            var successCount = 0
            var skippedExistingCount = 0
            var usedOutputKeys = Set<String>()
            
            for track in targets {
                guard let sourceURL = track.sourceURL else { continue }
                
                let outputURL = AudioEncodeService.resolveOutputURL(
                    for: sourceURL,
                    in: outputDirectory,
                    format: outputFormat,
                    usedOutputKeys: &usedOutputKeys
                )
                
                if conflictPolicy == .skipExisting && FileManager.default.fileExists(atPath: outputURL.path) {
                    skippedExistingCount += 1
                    self.skippedProcessingRowIndices.insert(track.rowIndex)
                    addLog(L10n.tr(
                        "[\(track.rowIndex)/\(totalTracks)] \(sourceURL.lastPathComponent) — [スキップ] 同名のファイルがすでに存在します (\(outputURL.lastPathComponent))",
                        "[\(track.rowIndex)/\(totalTracks)] \(sourceURL.lastPathComponent) — [Skipped] File already exists (\(outputURL.lastPathComponent))"
                    ))
                    continue
                }
                
                self.currentProcessingRowIndex = track.rowIndex
                addLog("[\(track.rowIndex)/\(totalTracks)] \(sourceURL.lastPathComponent) -> \(outputURL.lastPathComponent)")
                
                do {
                    let result = try await AudioEncodeService.encodeTrack(
                        from: sourceURL,
                        to: outputURL,
                        format: outputFormat,
                        metadata: metadataSnapshot.resolvedMetadata(for: track),
                        albumLabel: metadataSnapshot.albumMetadata?.normalizedLabel,
                        albumCatalogNumber: metadataSnapshot.albumMetadata?.normalizedCatalogNumber
                    )
                    successCount += 1
                    if result.wroteMetadata {
                        addLog(L10n.tr("  └ 完了（メタデータ埋め込み済み）", "  └ Done (metadata embedded)"))
                    } else {
                        addLog(L10n.tr("  └ 完了", "  └ Done"))
                    }
                } catch {
                    let message = L10n.tr(
                        "\(sourceURL.lastPathComponent) のエンコードに失敗しました: \(error.localizedDescription)",
                        "Failed to encode \(sourceURL.lastPathComponent): \(error.localizedDescription)"
                    )
                    addLog(L10n.tr("  └ [エラー] \(message)", "  └ [Error] \(message)"))
                    self.lastErrorMessage = message
                    return
                }
            }
            
            if skippedExistingCount > 0 {
                addLog(L10n.tr(
                    "エンコードが完了しました（\(successCount) 曲 / スキップ: \(skippedExistingCount) 曲）",
                    "Encoding completed (\(successCount) track(s) / Skipped: \(skippedExistingCount))"
                ))
            } else {
                addLog(L10n.tr(
                    "エンコードが完了しました（\(successCount) / \(targets.count) 曲）",
                    "Encoding completed (\(successCount) / \(targets.count) track(s))"
                ))
            }
            self.completionBanner = .encodingCompleted(
                successCount: successCount,
                totalCount: targets.count,
                skippedCount: skippedExistingCount,
                format: outputFormat,
                outputDirectory: outputDirectory
            )
            self.notifyCompletionIfInactive()
        }
    }
    
    /// 変更のあるファイル（WAV / ALAC / FLAC / DSF / WavPack）のみへ現在のメタデータを直接書き込む
    /// 変更のないトラックはスキップする
    func applyMetadataToLoadedFiles() {
        guard !isProcessing else { return }
        let targets = pendingMetadataTracks
        guard !targets.isEmpty else {
            addLog(L10n.tr("メタデータに変更のあるファイルがありません。", "No files have modified metadata."))
            return
        }
        guard albumMetadata != nil else {
            addLog(L10n.tr("適用するメタデータがありません。", "No metadata to apply."))
            return
        }
        
        let totalTracks = tracks.count
        let options = MetadataWriteOptions(id3Version: self.id3TagVersion)
        // 適用中にスナップショットが更新されても判定が変わらないよう、書き込む内容を先に確定させる
        var resolvedByRow: [Int: ResolvedTrackMetadata] = [:]
        for track in targets {
            if let resolved = metadataState.resolvedMetadata(for: track) {
                resolvedByRow[track.rowIndex] = resolved
            }
        }
        
        isProcessing = true
        processingAction = .applyingMetadata
        currentProcessingRowIndex = 0
        applyingTargetRowIndices = Set(targets.map(\.rowIndex))
        isApplyCancelRequested = false
        lastErrorMessage = nil
        dismissCompletionBanner()
        
        var tagFormats: [String] = []
        for track in targets {
            guard let format = track.format else { continue }
            let tagName = AudioMetadataWriter.tagFormatDisplayName(for: format, options: options)
            if !tagFormats.contains(tagName) {
                tagFormats.append(tagName)
            }
        }
        let tagFormatSummary = tagFormats.joined(separator: ", ")
        
        addLog(L10n.tr(
            "変更のあるファイルへメタデータを適用します（対象: \(targets.count) / \(totalTracks) 曲 / タグ形式: \(tagFormatSummary)）",
            "Applying metadata to modified files (Targets: \(targets.count) / \(totalTracks) track(s) / Tag Format: \(tagFormatSummary))"
        ))
        
        Task {
            defer {
                self.isProcessing = false
                self.processingAction = .none
                self.currentProcessingRowIndex = 0
                self.applyingTargetRowIndices = []
                self.isApplyCancelRequested = false
            }
            
            var successCount = 0
            var skippedCount = 0
            
            for (index, track) in targets.enumerated() {
                // キャンセル要求は次のファイルへ進む前に見る（書き込み中のファイルは途中で止めない）
                if self.isApplyCancelRequested {
                    let remaining = targets.count - index
                    addLog(L10n.tr(
                        "メタデータの適用をキャンセルしました（適用済み: \(successCount) 曲 / 未処理: \(remaining) 曲）",
                        "Metadata apply cancelled (Applied: \(successCount) / Not processed: \(remaining))"
                    ))
                    self.completionBanner = .metadataApplyCancelled(
                        successCount: successCount,
                        totalCount: targets.count
                    )
                    self.notifyCompletionIfInactive()
                    return
                }
                guard let sourceURL = track.sourceURL, let format = track.format else { continue }
                self.currentProcessingRowIndex = track.rowIndex
                
                guard let resolved = resolvedByRow[track.rowIndex] else {
                    skippedCount += 1
                    addLog(L10n.tr(
                        "[\(track.rowIndex)/\(totalTracks)] \(sourceURL.lastPathComponent) — [スキップ] 対応するメタデータがありません",
                        "[\(track.rowIndex)/\(totalTracks)] \(sourceURL.lastPathComponent) — [Skipped] No matching metadata"
                    ))
                    continue
                }
                
                addLog("[\(track.rowIndex)/\(totalTracks)] \(sourceURL.lastPathComponent) (\(format.rawValue))")
                
                do {
                    let result = try await AudioMetadataWriter.apply(
                        metadata: resolved,
                        to: sourceURL,
                        format: format,
                        options: options
                    )
                    let updatedInfo = await AudioMetadataWriter.inspectInPlace(for: format, at: sourceURL)
                    self.metadataState.markTrackApplied(
                        rowIndex: track.rowIndex,
                        resolved: resolved,
                        inPlaceInfo: updatedInfo,
                        isFLACForAudio: result.isFLACForAudio
                    )
                    successCount += 1
                    addLog(L10n.tr("  └ 完了（\(result.detailMessage)）", "  └ Done (\(result.detailMessage))"))
                } catch {
                    let message = L10n.tr(
                        "\(sourceURL.lastPathComponent) へのメタデータ適用に失敗しました: \(error.localizedDescription)",
                        "Failed to apply metadata to \(sourceURL.lastPathComponent): \(error.localizedDescription)"
                    )
                    addLog(L10n.tr("  └ [エラー] \(message)", "  └ [Error] \(message)"))
                    self.lastErrorMessage = message
                    return
                }
            }
            
            if skippedCount > 0 {
                addLog(L10n.tr(
                    "メタデータの適用が完了しました（更新: \(successCount) 曲 / スキップ: \(skippedCount) 曲）",
                    "Metadata applied (Updated: \(successCount) / Skipped: \(skippedCount))"
                ))
            } else {
                addLog(L10n.tr(
                    "メタデータの適用が完了しました（\(successCount) / \(targets.count) 曲）",
                    "Metadata applied (\(successCount) / \(targets.count) track(s))"
                ))
            }
            self.completionBanner = .metadataApplied(
                successCount: successCount,
                totalCount: targets.count,
                skippedCount: skippedCount
            )
            self.notifyCompletionIfInactive()
        }
    }
    
    private func logMetadataSourceSummary(for ordered: [(rowIndex: Int, file: LoadedAudioFile)]) {
        struct SourceKey: Hashable {
            let detected: [String]
            let applied: String?
        }
        
        var orderedKeys: [SourceKey] = []
        var groupedRows: [SourceKey: [Int]] = [:]
        
        for item in ordered {
            let key = SourceKey(
                detected: item.file.detectedMetadataSources,
                applied: item.file.appliedMetadataSource
            )
            if groupedRows[key] == nil {
                orderedKeys.append(key)
                groupedRows[key] = []
            }
            groupedRows[key]?.append(item.rowIndex)
        }
        
        // 全曲でメタデータチャンクが全く検出されなかった場合はログを省略
        if orderedKeys.count == 1, let only = orderedKeys.first, only.detected.isEmpty, only.applied == nil {
            return
        }
        
        let isUniform = (orderedKeys.count == 1)
        for key in orderedKeys {
            guard let rowIndices = groupedRows[key] else { continue }
            let detectedText = key.detected.isEmpty ? L10n.tr("なし", "None") : key.detected.joined(separator: ", ")
            let appliedText = key.applied ?? L10n.tr("なし", "None")
            if isUniform {
                addLog(L10n.tr(
                    "  └ [メタデータ参照元] 全 \(rowIndices.count) 曲: 検出 [\(detectedText)] -> UI 反映 [\(appliedText)]",
                    "  └ [Metadata Source] All \(rowIndices.count) track(s): Detected [\(detectedText)] -> Applied [\(appliedText)]"
                ))
            } else {
                let rowList = rowIndices.map(String.init).joined(separator: ", ")
                addLog(L10n.tr(
                    "  └ [メタデータ参照元] \(rowList) 行目 (\(rowIndices.count) 曲): 検出 [\(detectedText)] -> UI 反映 [\(appliedText)]",
                    "  └ [Metadata Source] Row(s) \(rowList) (\(rowIndices.count) track(s)): Detected [\(detectedText)] -> Applied [\(appliedText)]"
                ))
            }
        }
    }
    
    func addLog(_ message: @autoclosure () -> String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let timeStr = formatter.string(from: Date())
        let logLine = "[\(timeStr)] \(message())"
        
        self.logEntries.append(logLine)
        if self.logEntries.count > 1000 {
            self.logEntries.removeFirst()
        }
    }
    
    /// ログ全体をクリップボードへコピーする
    func copyLogsToPasteboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(logEntries.joined(separator: "\n"), forType: .string)
    }
    
    func clearLogs() {
        self.logEntries.removeAll()
    }
}
