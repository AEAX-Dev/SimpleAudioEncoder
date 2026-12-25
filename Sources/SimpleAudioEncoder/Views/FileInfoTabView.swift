//
//  FileInfoTabView.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct FileInfoTabView: View {
    @ObservedObject var store: AudioEncoderStore
    @ObservedObject private var localization = LocalizationManager.shared
    @ObservedObject private var aiSettings = AISettingsStore.shared
    @State private var isDropTargeted = false
    @State private var didCopyAIRequestJSON = false
    
    /// メタデータ上部エリアの1行の高さ（左右の列で行をそろえるため共通にする）
    private let headerRowHeight: CGFloat = 30
    /// 中央列と右列のボタンの間隔
    private let buttonColumnSpacing: CGFloat = 20
    
    var body: some View {
        VStack(spacing: 0) {
            // アルバム共通情報 ＋ レーベル・規格番号 ＋ アクションボタン
            HStack(alignment: .top, spacing: 16) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                    metadataEditableFieldRow(
                        label: L10n.fieldAlbumTitle,
                        placeholder: store.albumFieldPlaceholder,
                        text: Binding(
                            get: { store.albumMetadata?.album ?? "" },
                            set: { store.updateAlbumTitle($0) }
                        )
                    )
                    metadataEditableFieldRow(
                        label: L10n.fieldAlbumArtist,
                        placeholder: store.albumArtistFieldPlaceholder,
                        text: Binding(
                            get: { store.albumMetadata?.albumArtist ?? "" },
                            set: { store.updateAlbumArtist($0) }
                        )
                    )
                    metadataEditableFieldRow(
                        label: L10n.fieldTrackTotal,
                        placeholder: store.trackTotalFieldPlaceholder,
                        text: Binding(
                            get: { store.albumMetadata?.trackTotal.map(String.init) ?? "" },
                            set: { store.updateTrackTotal($0) }
                        )
                    )
                }
                .frame(maxWidth: 480)
                // 幅が足りないときは、2 列目の入力欄から先に縮める
                .layoutPriority(0.5)
                
                // 2 列目: レーベル ／ 規格番号 ／ コメント
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
                    metadataEditableFieldRow(
                        label: L10n.fieldLabel,
                        placeholder: store.labelFieldPlaceholder,
                        text: Binding(
                            get: { store.albumMetadata?.label ?? "" },
                            set: { store.updateLabel($0) }
                        ),
                        maxFieldWidth: 264
                    )
                    metadataEditableFieldRow(
                        label: L10n.fieldCatalogNumber,
                        placeholder: store.catalogNumberFieldPlaceholder,
                        text: Binding(
                            get: { store.albumMetadata?.catalogNumber ?? "" },
                            set: { store.updateCatalogNumber($0) }
                        ),
                        maxFieldWidth: 264
                    )
                    metadataEditableFieldRow(
                        label: L10n.fieldComment,
                        placeholder: store.commentFieldPlaceholder,
                        text: Binding(
                            get: { store.albumMetadata?.comment ?? "" },
                            set: { store.updateComment($0) }
                        ),
                        maxFieldWidth: 264
                    )
                }
                .padding(.leading, 16)
                
                // ウインドウを縮めたときは、入力欄より先にこの余白が縮む
                Spacer(minLength: 0)
                    .layoutPriority(-1)
                
                // 中央列と右列。幅が足りないときは、ボタンの文字を切らずに入力欄を縮める
                HStack(alignment: .top, spacing: buttonColumnSpacing) {
                    metadataSourceButtons
                    metadataOutputButtons
                }
                .layoutPriority(1)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
            
            // トラックリスト操作バー
            HStack(spacing: 8) {
                Button(action: {
                    store.clearLoadedFiles()
                }) {
                    Label(L10n.tr("リストクリア", "Clear List"), systemImage: "trash")
                        .font(.system(size: 15))
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .disabled(store.isProcessing || !store.canClearList)
                .help(L10n.tr(
                    "読み込んだトラック一覧・メタデータ・JSON をクリアします",
                    "Clear loaded tracks, metadata, and JSON"
                ))
                
                if store.processingAction == .loadingFiles {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        if store.loadingTotalCount > 0 {
                            Text(L10n.tr(
                                "メタデータを読み込み中... (\(store.loadingCompletedCount) / \(store.loadingTotalCount))",
                                "Loading metadata... (\(store.loadingCompletedCount) / \(store.loadingTotalCount))"
                            ))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        } else {
                            Text(L10n.tr("ファイルを読み込み中...", "Loading files..."))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.leading, 4)
                }
                
                Spacer()
                
                Button(action: {
                    store.clearAppliedMetadata()
                }) {
                    Label(L10n.tr("メタデータクリア", "Clear Metadata"), systemImage: "eraser")
                        .font(.system(size: 15))
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .disabled(store.isProcessing || !store.hasMetadata)
            }
            .padding(.horizontal)
            .padding(.top, 12)
            .padding(.bottom, 6)
            .background(Color(NSColor.controlBackgroundColor).opacity(0.4))
            
            Divider()
            
            // トラック別メタデータ一覧（列幅リサイズ・インライン編集対応）
            ZStack {
                trackMetadataTableView
                    .tableStyle(.inset(alternatesRowBackgrounds: true))
                
                // トラック未読み込み時のドロップ案内
                if store.displayTracks.isEmpty && !isDropTargeted {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 28))
                            .foregroundColor(.secondary)
                        Text(L10n.tr(
                            "ALAC (.m4a) / FLAC (.flac) / WAV (.wav) / DSF (.dsf) / WavPack (.wv) ファイルをここにドロップ",
                            "Drop ALAC (.m4a) / FLAC (.flac) / WAV (.wav) / DSF (.dsf) / WavPack (.wv) files here"
                        ))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.secondary)
                        Text(L10n.tr(
                            "WAV（ALAC / FLAC）または DSF（WavPack）ファイルが含まれる場合のみエンコードできます",
                            "Encoding is available only when WAV (to ALAC / FLAC) or DSF (to WavPack) files are loaded"
                        ))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary.opacity(0.8))
                    }
                    .padding(20)
                    .allowsHitTesting(false)
                }
                
                // ドラッグ中のハイライトオーバーレイ
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.accentColor.opacity(0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
                        )
                        .overlay(
                            VStack(spacing: 8) {
                                Image(systemName: "tray.and.arrow.down.fill")
                                    .font(.system(size: 32))
                                    .foregroundColor(.accentColor)
                                Text(L10n.tr(
                                    "ALAC / FLAC / WAV / DSF / WavPack ファイルをドロップして読み込み",
                                    "Drop ALAC / FLAC / WAV / DSF / WavPack files to load"
                                ))
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(.accentColor)
                            }
                        )
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let banner = store.completionBanner, !isDropTargeted {
                    completionBannerView(for: banner)
                        .padding(16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: store.completionBanner)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }
    
    // MARK: - メタデータ上部エリアのボタン
    
    /// 中央列: メタデータを自動取得（AI 機能が有効なときだけ）／ AI 依頼用 JSON のコピー
    private var metadataSourceButtons: some View {
        VStack(spacing: 6) {
            if aiSettings.isAIFetchAvailable || store.isFetchingAIMetadata {
                aiFetchButton
                    .frame(height: headerRowHeight)
            }
            
            copyAIRequestJSONButton
                .frame(height: headerRowHeight)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
    
    /// 右列: ファイルに適用 ／ JSON に書き出す ／ キャンセル（自動取得中と適用中だけ）
    /// 3 段目は入力欄の 3 段目と同じ高さなので、キャンセルが出入りしてもほかの部品は動かない
    private var metadataOutputButtons: some View {
        VStack(spacing: 6) {
            applyToFilesButton
                .frame(height: headerRowHeight)
            
            exportToJSONButton
                .frame(height: headerRowHeight)
            
            if store.isFetchingAIMetadata {
                cancelAIFetchButton
                    .frame(height: headerRowHeight)
            } else if store.processingAction == .applyingMetadata {
                cancelApplyButton
                    .frame(height: headerRowHeight)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
    
    /// 列の幅いっぱいに広がるボタンのラベル
    /// 表示が入れ替わっても列の幅が変わらないよう、通常時の文字 `usualTitle` の幅を確保する
    private func columnButtonLabel<Content: View>(
        usualTitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        ZStack {
            Label(usualTitle, systemImage: "square.and.arrow.down")
                .hidden()
            content()
        }
        .font(.system(size: 15))
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }
    
    /// 処理中は、文字と幅を変えずにアイコンだけを回る印に替えるラベル
    private func busyLabel(_ title: String, systemImage: String, isBusy: Bool) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .opacity(isBusy ? 0 : 1)
                .overlay {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
        }
    }
    
    private var aiFetchTitle: String {
        L10n.tr("メタデータを自動取得 (AIを利用)", "Get Metadata Automatically (Uses AI)")
    }
    
    private var copyAIRequestJSONTitle: String {
        L10n.tr("AI依頼用JSONをコピー", "Copy JSON for AI")
    }
    
    private var applyToFilesTitle: String {
        L10n.tr("ファイルに適用", "Apply to Files")
    }
    
    private var exportToJSONTitle: String {
        L10n.tr("JSONに書き出す", "Export to JSON")
    }
    
    private var aiFetchButton: some View {
        Button(action: {
            store.fetchMetadataWithAI()
        }) {
            columnButtonLabel(usualTitle: aiFetchTitle) {
                busyLabel(aiFetchTitle, systemImage: "wand.and.stars", isBusy: store.isFetchingAIMetadata)
            }
        }
        .buttonStyle(.bordered)
        .disabled(store.isProcessing || !store.canFetchMetadataWithAI)
        // 処理中も文字は同じなので、読み上げ用に状態を伝える
        .accessibilityLabel(
            store.isFetchingAIMetadata
                ? L10n.tr("メタデータを自動取得中", "Getting Metadata Automatically")
                : aiFetchTitle
        )
        .help(
            store.canFetchMetadataWithAI
                ? L10n.tr(
                    "アーティスト名・アルバム名と曲の長さから、音楽データベース MusicBrainz でディスクを特定し、\(aiSettings.provider.name) が整えた結果を JSON タブとファイル情報に反映します（ファイルにはまだ書き込みません）",
                    "Identifies the release in the MusicBrainz database from the artist, album title, and track lengths. \(aiSettings.provider.name) then formats the information, and the result is applied to the JSON tab and File Info (nothing is written to the files yet)"
                )
                : L10n.tr(
                    "長さの分かる音声ファイルを読み込むと使えます",
                    "Load audio files whose lengths can be read"
                )
        )
    }
    
    private var cancelAIFetchButton: some View {
        Button(action: {
            store.cancelAIFetch()
        }) {
            columnButtonLabel(usualTitle: exportToJSONTitle) {
                Label(L10n.tr("キャンセル", "Cancel"), systemImage: "stop.circle")
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(.orange)
        .help(L10n.tr(
            "メタデータの自動取得を中止します",
            "Stop getting metadata automatically"
        ))
    }
    
    private var copyAIRequestJSONButton: some View {
        Button(action: {
            if store.copyAIRequestJSONToPasteboard() {
                didCopyAIRequestJSON = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    didCopyAIRequestJSON = false
                }
            }
        }) {
            columnButtonLabel(usualTitle: copyAIRequestJSONTitle) {
                Label(
                    didCopyAIRequestJSON
                        ? L10n.tr("コピーしました", "Copied")
                        : copyAIRequestJSONTitle,
                    systemImage: didCopyAIRequestJSON ? "checkmark" : "sparkles"
                )
            }
        }
        .buttonStyle(.bordered)
        .disabled(store.isProcessing || !store.canCopyAIRequestJSON)
        .help(
            store.canCopyAIRequestJSON
                ? L10n.tr(
                    "空欄の項目（year・album・label・規格番号など）も含めた JSON をクリップボードにコピーします。トラック番号と長さはファイルから入れます。AI に貼り付けて空欄を埋めてもらえます",
                    "Copy JSON including empty fields (year, album, label, catalog number, etc.) to the clipboard. Track numbers and lengths come from the files. Paste it into an AI and ask it to fill in the blanks"
                )
                : L10n.tr(
                    "音声ファイルを読み込むとコピーできます",
                    "Load audio files to copy"
                )
        )
    }
    
    private var applyToFilesButton: some View {
        Button(action: {
            store.applyMetadataToLoadedFiles()
        }) {
            columnButtonLabel(usualTitle: applyToFilesTitle) {
                busyLabel(
                    applyToFilesTitle,
                    systemImage: "square.and.arrow.down",
                    isBusy: store.processingAction == .applyingMetadata
                )
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(store.isProcessing || !store.canApplyMetadataToFiles)
        .accessibilityLabel(
            store.processingAction == .applyingMetadata
                ? L10n.tr("ファイルに適用中", "Applying to Files")
                : applyToFilesTitle
        )
        .help(
            store.canApplyMetadataToFiles
                ? L10n.tr(
                    "変更のあるファイル（\(store.pendingMetadataTracks.count) 曲）にメタデータを書き込みます（変更のないファイルはスキップします）",
                    "Write metadata to \(store.pendingMetadataTracks.count) modified file(s) (unchanged files are skipped)"
                )
                : L10n.tr(
                    "音声ファイルを読み込み、メタデータを編集すると適用できます",
                    "Load audio files and edit metadata to enable applying"
                )
        )
    }
    
    private var cancelApplyButton: some View {
        Button(action: {
            store.requestCancelApplyingMetadata()
        }) {
            columnButtonLabel(usualTitle: exportToJSONTitle) {
                Label(
                    store.isApplyCancelRequested
                        ? L10n.tr("キャンセル中...", "Cancelling...")
                        : L10n.tr("キャンセル", "Cancel"),
                    systemImage: "stop.circle"
                )
            }
        }
        .buttonStyle(.borderedProminent)
        .tint(.orange)
        .disabled(store.isApplyCancelRequested)
        .help(L10n.tr(
            "処理中のファイルの書き込みが終わったところで、残りのファイルへの適用をやめます",
            "Stop applying to the remaining files once the current file has been written"
        ))
    }
    
    private var exportToJSONButton: some View {
        Button(action: {
            store.exportMetadataToJSON()
        }) {
            columnButtonLabel(usualTitle: exportToJSONTitle) {
                Label(exportToJSONTitle, systemImage: "square.and.arrow.up")
            }
        }
        .buttonStyle(.bordered)
        .disabled(store.isProcessing || !store.hasLoadedFiles || !store.hasMetadata)
        .help(L10n.tr(
            "ファイルのメタデータを、値のある項目だけ JSON タブへ書き出します",
            "Export the files' metadata to the JSON tab, including only fields that have values"
        ))
    }
    
    @TableColumnBuilder<AudioTrackItem, Never>
    private var trackTableLeadingColumns: some TableColumnContent<AudioTrackItem, Never> {
        TableColumn(L10n.tr("ファイル名", "File Name")) { (track: AudioTrackItem) in
            let isActive = isTrackCurrentlyProcessing(track)
            if let fileName = track.fileName {
                Text(fileName)
                    .font(.system(size: 14))
                    .foregroundColor(isActive ? .accentColor : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(fileName)
            } else {
                Text("-")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary.opacity(0.6))
            }
        }
        .width(min: 110, ideal: 190)
        
        TableColumn(L10n.tr("長さ", "Duration")) { (track: AudioTrackItem) in
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                if let formatted = track.formattedDuration {
                    Text(formatted)
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundColor(.secondary)
                } else {
                    Text(track.isLoadingMetadata ? "..." : "-")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary.opacity(0.6))
                }
            }
            .padding(.trailing, 4)
        }
        .width(min: 54, ideal: 64, max: 80)
        
        TableColumn(L10n.tr("形式", "Format")) { (track: AudioTrackItem) in
            if let format = track.format {
                HStack(spacing: 6) {
                    formatBadge(for: format, isFLACForAudio: track.isFLACForAudio)
                    if let spec = track.formattedAudioSpec {
                        Text(spec)
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                .help(
                    track.isFLACForAudio
                        ? "FLAC for Audio"
                        : [format.rawValue, track.formattedAudioSpec].compactMap { $0 }.joined(separator: " ")
                )
            } else {
                Text(track.isLoadingMetadata ? "..." : "-")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary.opacity(0.6))
            }
        }
        .width(min: 150, ideal: 180, max: 220)
        
        TableColumn(L10n.fieldTitle) { (track: AudioTrackItem) in
            metadataEditableCell(rowIndex: track.rowIndex, field: .title, fontSize: 14)
        }
        .width(min: 100, ideal: 240)
        
        TableColumn(L10n.fieldTrackNumber) { (track: AudioTrackItem) in
            metadataEditableCell(rowIndex: track.rowIndex, field: .trackNumber, fontSize: 14, design: .monospaced)
        }
        .width(min: 68, ideal: 84, max: 104)
    }
    
    @TableColumnBuilder<AudioTrackItem, Never>
    private var trackTableDiscNumberColumn: some TableColumnContent<AudioTrackItem, Never> {
        TableColumn(L10n.fieldDiscNumber) { (track: AudioTrackItem) in
            let resolved = store.albumMetadata?.resolvedTrack(atRow: track.rowIndex)
            if let discNumber = resolved?.discNumber {
                let displayText = if let discTotal = resolved?.discTotal, discTotal > 0 {
                    "\(discNumber)/\(discTotal)"
                } else {
                    "\(discNumber)"
                }
                Text(displayText)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundColor(.secondary)
                    .help(displayText)
            } else {
                Text("-")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary.opacity(0.6))
            }
        }
        .width(min: 68, ideal: 84, max: 104)
    }
    
    @ViewBuilder
    private var trackMetadataTableView: some View {
        let tableID = "\(localization.resolvedLanguage.rawValue)-disc:\(store.shouldShowDiscNumberColumn)-classical:\(store.isClassicalDisplayEnabled)"
        switch (store.shouldShowDiscNumberColumn, store.isClassicalDisplayEnabled) {
        case (true, true):
            Table(store.displayTracks) {
                trackTableLeadingColumns
                trackTableDiscNumberColumn
                trackTableArtistColumn
                trackTableClassicalColumns
                trackTableEndColumns
            }
            .id(tableID)
        case (true, false):
            Table(store.displayTracks) {
                trackTableLeadingColumns
                trackTableDiscNumberColumn
                trackTableArtistColumn
                trackTableEndColumns
            }
            .id(tableID)
        case (false, true):
            Table(store.displayTracks) {
                trackTableLeadingColumns
                trackTableArtistColumn
                trackTableClassicalColumns
                trackTableEndColumns
            }
            .id(tableID)
        case (false, false):
            Table(store.displayTracks) {
                trackTableLeadingColumns
                trackTableArtistColumn
                trackTableEndColumns
            }
            .id(tableID)
        }
    }
    
    @TableColumnBuilder<AudioTrackItem, Never>
    private var trackTableArtistColumn: some TableColumnContent<AudioTrackItem, Never> {
        TableColumn(L10n.fieldArtist) { (track: AudioTrackItem) in
            metadataEditableCell(rowIndex: track.rowIndex, field: .artist, fontSize: 14)
        }
        .width(min: 80, ideal: 145)
    }
    
    @TableColumnBuilder<AudioTrackItem, Never>
    private var trackTableClassicalColumns: some TableColumnContent<AudioTrackItem, Never> {
        TableColumn(L10n.fieldComposer) { (track: AudioTrackItem) in
            metadataEditableCell(rowIndex: track.rowIndex, field: .composer, fontSize: 14)
        }
        .width(min: 70, ideal: 125)
        
        TableColumn(L10n.fieldConductor) { (track: AudioTrackItem) in
            metadataEditableCell(rowIndex: track.rowIndex, field: .conductor, fontSize: 14)
        }
        .width(min: 70, ideal: 125)
        
        TableColumn(L10n.fieldOrchestra) { (track: AudioTrackItem) in
            metadataEditableCell(rowIndex: track.rowIndex, field: .orchestra, fontSize: 14)
        }
        .width(min: 80, ideal: 145)
    }
    
    @TableColumnBuilder<AudioTrackItem, Never>
    private var trackTableEndColumns: some TableColumnContent<AudioTrackItem, Never> {
        TableColumn(L10n.fieldGenre) { (track: AudioTrackItem) in
            metadataEditableCell(rowIndex: track.rowIndex, field: .genre, fontSize: 14)
        }
        .width(min: 60, ideal: 96)
        
        TableColumn(L10n.fieldYear) { (track: AudioTrackItem) in
            metadataEditableCell(rowIndex: track.rowIndex, field: .year, fontSize: 14)
        }
        .width(min: 44, ideal: 60, max: 90)
        
        TableColumn(L10n.tr("状態", "Status")) { (track: AudioTrackItem) in
            trackStatusCell(for: track)
        }
        .width(min: 104, ideal: 132, max: 168)
    }
    
    private func metadataEditableFieldRow(
        label: String,
        placeholder: String,
        text: Binding<String>,
        maxFieldWidth: CGFloat? = nil
    ) -> some View {
        GridRow {
            Text("\(label):")
                .font(.system(size: 15))
                .foregroundColor(.secondary)
                .fixedSize()
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 15))
                .frame(minWidth: maxFieldWidth == nil ? 140 : 160, maxWidth: maxFieldWidth ?? .infinity)
                .frame(height: headerRowHeight)
                .disabled(store.isProcessing)
                // 案内文のない欄でも、読み上げで欄の名前が分かるようにする
                .accessibilityLabel(label)
        }
    }
    
    @ViewBuilder
    private func metadataEditableCell(
        rowIndex: Int,
        field: AudioEncoderStore.TrackMetadataField,
        fontSize: CGFloat,
        design: Font.Design = .default
    ) -> some View {
        let currentValue = store.trackFieldValue(rowIndex: rowIndex, field: field)
        if field == .trackNumber {
            // 右クリックで「自動で番号をセットする」／「リストの順で番号をセットし直す」を出す
            // （全トラックに番号が入っているときは何も出さない）
            MetadataCellTextField(
                placeholder: "-",
                text: currentValue,
                fontSize: fontSize,
                design: design,
                textColor: NSColor.labelColor,
                isDisabled: store.isProcessing,
                canApplyToAll: false,
                onTextChange: { newValue in
                    store.updateTrackMetadata(rowIndex: rowIndex, field: field, value: newValue)
                },
                onApplyToAll: nil,
                extraMenuTitle: { store.trackNumberingAction?.menuTitle },
                onExtraMenuAction: { store.assignTrackNumbersInListOrder() },
                alignment: .right
            )
            // 「長さ」列の数字と同じ余白
            .padding(.trailing, 4)
        } else if field.supportsApplyToAll || field.supportsRevertToFile {
            MetadataCellTextField(
                placeholder: "-",
                text: currentValue,
                fontSize: fontSize,
                design: design,
                textColor: NSColor.labelColor,
                isDisabled: store.isProcessing,
                canApplyToAll: field.supportsApplyToAll && store.displayTracks.count > 1,
                onTextChange: { newValue in
                    store.updateTrackMetadata(rowIndex: rowIndex, field: field, value: newValue)
                },
                onApplyToAll: field.supportsApplyToAll
                    ? { value in store.applyTrackMetadataToAllTracks(field: field, value: value) }
                    : nil,
                canRevertToFile: field.supportsRevertToFile
                    ? { store.canRevertTrackFieldToFile(rowIndex: rowIndex, field: field) }
                    : nil,
                onRevertToFile: field.supportsRevertToFile
                    ? { store.revertTrackFieldToFile(rowIndex: rowIndex, field: field) }
                    : nil
            )
        } else {
            TextField(
                "-",
                text: Binding(
                    get: { store.trackFieldValue(rowIndex: rowIndex, field: field) },
                    set: { store.updateTrackMetadata(rowIndex: rowIndex, field: field, value: $0) }
                )
            )
            .textFieldStyle(.plain)
            .font(.system(size: fontSize, design: design))
            .foregroundColor(currentValue.isEmpty ? .secondary.opacity(0.6) : .primary)
            .help(currentValue)
            .disabled(store.isProcessing)
        }
    }
    
    private func formatBadge(for format: AudioSourceFormat, isFLACForAudio: Bool = false) -> some View {
        let color: Color
        switch format {
        case .wav:
            color = .blue
        case .alac:
            color = .purple
        case .flac:
            color = .green
        case .dsf:
            color = .teal
        case .wavPack:
            color = .orange
        }
        let label = (format == .flac && isFLACForAudio) ? "FLAC+" : format.rawValue
        return Text(label)
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14))
            .cornerRadius(4)
    }
    
    private func isTrackCurrentlyProcessing(_ track: AudioTrackItem) -> Bool {
        guard store.isProcessing, store.currentProcessingRowIndex == track.rowIndex else {
            return false
        }
        switch store.processingAction {
        case .encoding:
            return store.isEncodeTarget(track)
        case .applyingMetadata:
            return store.applyingTargetRowIndices.contains(track.rowIndex)
        case .loadingFiles:
            return track.isLoadingMetadata
        case .fetchingAIMetadata, .none:
            return false
        }
    }
    
    @ViewBuilder
    private func trackStatusCell(for track: AudioTrackItem) -> some View {
        if store.isProcessing {
            switch store.processingAction {
            case .encoding where store.isEncodeTarget(track):
                if track.rowIndex == store.currentProcessingRowIndex {
                    processingStatusView(text: activeEncodingStatusText, color: .accentColor)
                } else if store.skippedProcessingRowIndices.contains(track.rowIndex) {
                    skippedStatusView()
                } else if store.currentProcessingRowIndex > 0 && track.rowIndex < store.currentProcessingRowIndex {
                    completedStatusView()
                } else {
                    EmptyView()
                }
            case .applyingMetadata where store.applyingTargetRowIndices.contains(track.rowIndex):
                if track.rowIndex == store.currentProcessingRowIndex {
                    processingStatusView(text: L10n.tr("適用中", "Applying"), color: .accentColor)
                } else if store.currentProcessingRowIndex > 0 && track.rowIndex < store.currentProcessingRowIndex {
                    completedStatusView()
                } else {
                    metadataApplyStatusView(for: track)
                }
            case .loadingFiles where track.isLoadingMetadata && store.currentProcessingRowIndex == track.rowIndex:
                processingStatusView(text: L10n.tr("読込中", "Loading"), color: .secondary)
            default:
                metadataApplyStatusView(for: track)
            }
        } else {
            metadataApplyStatusView(for: track)
        }
    }
    
    private var activeEncodingStatusText: String {
        guard let progress = store.currentFileProgress else {
            return L10n.tr("エンコード中", "Encoding")
        }
        if progress >= 1.0 {
            return L10n.tr("保存中...", "Saving...")
        }
        let percent = Int(progress * 100)
        return L10n.tr("エンコード中 \(percent)%", "Encoding \(percent)%")
    }
    
    private func processingStatusView(text: String, color: Color) -> some View {
        HStack(spacing: 5) {
            ProgressView()
                .controlSize(.mini)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundColor(color)
                .lineLimit(1)
        }
    }
    
    private func completedStatusView() -> some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundColor(.green)
            Text(L10n.tr("完了", "Done"))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.green)
                .lineLimit(1)
        }
    }
    
    private func skippedStatusView() -> some View {
        HStack(spacing: 4) {
            Image(systemName: "forward.end.fill")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Text(L10n.tr("スキップ", "Skipped"))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }
    
    @ViewBuilder
    private func metadataApplyStatusView(for track: AudioTrackItem) -> some View {
        let changed = store.changedMetadataFields(for: track)
        let diffSuffix = changed.isEmpty
            ? ""
            : L10n.tr(
                "\n変更項目: \(changed.joined(separator: ", "))",
                "\nChanged: \(changed.joined(separator: ", "))"
            )
        switch store.trackMetadataApplyStatus(for: track) {
        case .unchanged:
            EmptyView()
        case .pendingInPlace:
            metadataStatusBadge(text: L10n.tr("適用前", "Pending"), color: .blue)
                .help(L10n.tr(
                    "ファイルを作り直さずにメタデータをそのまま適用できます\(diffSuffix)",
                    "Metadata can be applied in-place without rebuilding the file\(diffSuffix)"
                ))
        case .requiresRebuild:
            metadataStatusBadge(text: L10n.tr("再構成が必要", "Rebuild"), color: .orange)
                .help(L10n.tr(
                    "空きスペースが足りないか構造変更が必要なため、適用時にファイルの再構成を行います\(diffSuffix)",
                    "Insufficient padding or structural changes required; the file will be rebuilt when applied\(diffSuffix)"
                ))
        }
    }
    
    private func completionBannerView(for banner: AudioEncoderStore.CompletionBanner) -> some View {
        HStack(spacing: 10) {
            Image(systemName: banner.isCancelled ? "stop.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 17))
                .foregroundColor(banner.isCancelled ? .orange : .green)
            
            Text(banner.message)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
            
            if let outputDirectoryURL = banner.outputDirectoryURL {
                Button(action: {
                    NSWorkspace.shared.open(outputDirectoryURL)
                    withAnimation(.easeOut(duration: 0.15)) {
                        store.dismissCompletionBanner()
                    }
                }) {
                    Label(L10n.tr("Finder で開く", "Open in Finder"), systemImage: "folder")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            
            Button(action: {
                withAnimation(.easeOut(duration: 0.15)) {
                    store.dismissCompletionBanner()
                }
            }) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("閉じる", "Dismiss"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.green.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
    }
    
    private func metadataStatusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(color)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14))
            .cornerRadius(4)
    }
    
    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !store.isProcessing else { return false }
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        
        Task {
            var urls: [URL] = []
            for provider in fileProviders {
                if let url = await loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                await MainActor.run {
                    store.handleDroppedURLs(urls)
                }
            }
        }
        return true
    }
    
    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let nsurl = item as? NSURL, let url = nsurl as URL? {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

/// 編集中（Field Editor 表示中）および非フォーカス時の右クリックメニューに
/// 「全トラックに適用」などの項目を差し込むためのカスタム NSTextField
private final class MetadataCellNSTextField: NSTextField, NSTextViewDelegate, NSMenuItemValidation {
    var onApplyToAll: ((String) -> Void)?
    var canApplyToAll: Bool = false
    /// 追加のメニュー項目のタイトル（右クリックした時点の状態で決める。nil なら項目を出さない）
    var extraMenuTitle: (() -> String?)?
    var onExtraMenuAction: (() -> Void)?
    /// 「ファイルの情報に戻す」が実行できるか（右クリックした時点の状態で判定）
    var canRevertToFile: (() -> Bool)?
    var onRevertToFile: (() -> Void)?
    
    private var currentTextValue: String {
        if let editor = currentEditor() as? NSTextView {
            return editor.string
        }
        return stringValue
    }
    
    private var canExecuteApplyToAll: Bool {
        isEnabled
            && canApplyToAll
            && onApplyToAll != nil
            && !currentTextValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(applyToAllTracksAction(_:)) {
            return canExecuteApplyToAll
        }
        if menuItem.action == #selector(revertToFileAction(_:)) {
            return isEnabled && canRevertToFile?() == true
        }
        return true
    }
    
    @objc private func extraMenuItemAction(_ sender: Any?) {
        onExtraMenuAction?()
    }
    
    @objc private func revertToFileAction(_ sender: Any?) {
        guard canRevertToFile?() == true else { return }
        // 編集中の場合は Field Editor の入力を確定させずに破棄してから、ファイルの値へ戻す
        if currentEditor() != nil {
            abortEditing()
        }
        onRevertToFile?()
    }
    
    /// 右クリックメニューに差し込む項目（なければ空）
    private func makeCustomMenuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if onApplyToAll != nil {
            items.append(makeApplyToAllMenuItem())
        }
        if isEnabled, onExtraMenuAction != nil, let title = extraMenuTitle?() {
            let item = NSMenuItem(title: title, action: #selector(extraMenuItemAction(_:)), keyEquivalent: "")
            item.target = self
            items.append(item)
        }
        if onRevertToFile != nil {
            let item = NSMenuItem(
                title: L10n.tr("ファイルの情報に戻す", "Revert to File Value"),
                action: #selector(revertToFileAction(_:)),
                keyEquivalent: ""
            )
            item.target = self
            items.append(item)
        }
        return items
    }
    
    @objc private func applyToAllTracksAction(_ sender: Any?) {
        let value = currentTextValue
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        onApplyToAll?(value)
    }
    
    private func makeApplyToAllMenuItem() -> NSMenuItem {
        let trimmed = currentTextValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String
        if trimmed.isEmpty {
            title = L10n.tr("全トラックに適用", "Apply to All Tracks")
        } else {
            let maxDisplayLength = 24
            let displayValue = trimmed.count > maxDisplayLength
                ? String(trimmed.prefix(maxDisplayLength)) + "…"
                : trimmed
            title = L10n.tr(
                "\"\(displayValue)\" を全トラックに適用",
                "Apply \"\(displayValue)\" to All Tracks"
            )
        }
        let item = NSMenuItem(
            title: title,
            action: #selector(applyToAllTracksAction(_:)),
            keyEquivalent: ""
        )
        item.target = self
        return item
    }
    
    /// カーソル表示中（Field Editor 編集中）の右クリックメニューに項目を差し込む
    func textView(
        _ view: NSTextView,
        menu: NSMenu,
        for event: NSEvent,
        at charIndex: Int
    ) -> NSMenu? {
        let items = makeCustomMenuItems()
        guard !items.isEmpty else { return menu }
        menu.insertItem(.separator(), at: 0)
        for item in items.reversed() {
            menu.insertItem(item, at: 0)
        }
        return menu
    }
    
    /// 非フォーカス時の右クリックメニューにも同じ項目を表示する
    override func menu(for event: NSEvent) -> NSMenu? {
        let items = makeCustomMenuItems()
        guard !items.isEmpty else { return super.menu(for: event) }
        let menu = NSMenu()
        items.forEach { menu.addItem($0) }
        return menu
    }
}

/// テーブルセル用の AppKit ブリッジ入力欄
private struct MetadataCellTextField: NSViewRepresentable {
    let placeholder: String
    let text: String
    let fontSize: CGFloat
    let design: Font.Design
    let textColor: NSColor
    let isDisabled: Bool
    let canApplyToAll: Bool
    let onTextChange: (String) -> Void
    let onApplyToAll: ((String) -> Void)?
    var extraMenuTitle: (() -> String?)? = nil
    var onExtraMenuAction: (() -> Void)? = nil
    var canRevertToFile: (() -> Bool)? = nil
    var onRevertToFile: (() -> Void)? = nil
    var alignment: NSTextAlignment = .natural
    
    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }
    
    func makeNSView(context: Context) -> MetadataCellNSTextField {
        let textField = MetadataCellNSTextField()
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.usesSingleLineMode = true
        textField.lineBreakMode = .byTruncatingTail
        textField.cell?.isScrollable = true
        textField.cell?.wraps = false
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField.delegate = context.coordinator
        applyAppearance(to: textField)
        textField.stringValue = text
        return textField
    }
    
    func updateNSView(_ nsView: MetadataCellNSTextField, context: Context) {
        context.coordinator.parent = self
        applyAppearance(to: nsView)
        
        let isEditingWithMarkedText = (nsView.currentEditor() as? NSTextView)?.hasMarkedText() == true
        if !isEditingWithMarkedText && nsView.stringValue != text {
            nsView.stringValue = text
        }
    }
    
    private func applyAppearance(to textField: MetadataCellNSTextField) {
        let font = resolvedNSFont
        textField.font = font
        if textField.alignment != alignment {
            textField.alignment = alignment
        }
        textField.textColor = textColor
        textField.isEnabled = !isDisabled
        textField.canApplyToAll = canApplyToAll
        textField.onApplyToAll = onApplyToAll
        textField.extraMenuTitle = extraMenuTitle
        textField.onExtraMenuAction = onExtraMenuAction
        textField.canRevertToFile = canRevertToFile
        textField.onRevertToFile = onRevertToFile
        textField.toolTip = text.isEmpty ? nil : text
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = alignment
        textField.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: font,
                .paragraphStyle: paragraphStyle,
                .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(0.6)
            ]
        )
    }
    
    private var resolvedNSFont: NSFont {
        switch design {
        case .monospaced:
            return NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        default:
            return NSFont.systemFont(ofSize: fontSize)
        }
    }
    
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: MetadataCellTextField
        
        init(parent: MetadataCellTextField) {
            self.parent = parent
        }
        
        func controlTextDidChange(_ obj: Notification) {
            guard let textField = obj.object as? NSTextField else { return }
            if let editor = textField.currentEditor() as? NSTextView, editor.hasMarkedText() {
                return
            }
            parent.onTextChange(textField.stringValue)
        }
        
        func controlTextDidEndEditing(_ obj: Notification) {
            guard let textField = obj.object as? NSTextField else { return }
            if textField.stringValue != parent.text {
                parent.onTextChange(textField.stringValue)
            }
        }
    }
}
