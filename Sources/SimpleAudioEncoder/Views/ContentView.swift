//
//  ContentView.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import SwiftUI
import AppKit

enum EditorAreaTab: String, CaseIterable, Identifiable {
    case metadata = "metadata"
    case metadataJSON = "metadataJSON"
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .metadata:
            return L10n.tr("ファイル情報", "File Info")
        case .metadataJSON:
            return L10n.tr("メタデータ (JSON)", "Metadata (JSON)")
        }
    }
    
    var systemImage: String {
        switch self {
        case .metadata:
            return "doc.text"
        case .metadataJSON:
            return "curlybraces"
        }
    }
}

struct ContentView: View {
    @ObservedObject var store: AudioEncoderStore
    @ObservedObject private var localization = LocalizationManager.shared
    @State private var selectedTab: EditorAreaTab = .metadata
    @State private var hoveredTab: EditorAreaTab? = nil
    @Namespace private var tabUnderlineNamespace
    @State private var errorMessage: String? = nil
    @State private var showErrorAlert = false
    @State private var pendingEncodeConflict: PendingEncodeConflict? = nil
    
    var body: some View {
        VStack(spacing: 0) {
            // ヘッダー領域
            headerView
                .padding(.horizontal)
                .padding(.vertical, 12)
                .background(Color(NSColor.windowBackgroundColor))
            
            Divider()
            
            // メインコンテンツ領域
            mainContentView
        }
        .font(.system(size: 16))
        .frame(minWidth: 1080, minHeight: AppFeatures.isLogDisplayEnabled ? 700 : 500)
        .background(InitialFocusClearer())
        .alert(L10n.tr("エラー", "Error"), isPresented: $showErrorAlert, presenting: errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .alert(
            L10n.tr("エラー", "Error"),
            isPresented: Binding(
                get: { store.aiFetchFailure != nil },
                set: { if !$0 { store.aiFetchFailure = nil } }
            ),
            presenting: store.aiFetchFailure
        ) { failure in
            if failure.canRetry {
                Button(L10n.tr("再試行", "Retry")) { store.fetchMetadataWithAI(isRetry: true) }
                    .keyboardShortcut(.defaultAction)
                Button(L10n.tr("閉じる", "Close"), role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { failure in
            Text(failure.message)
        }
        .sheet(item: $pendingEncodeConflict) { conflict in
            EncodeConflictSheetView(
                conflict: conflict,
                onOverwrite: {
                    pendingEncodeConflict = nil
                    store.encodeTracks(to: conflict.outputDirectory, conflictPolicy: .overwrite)
                },
                onSkip: {
                    pendingEncodeConflict = nil
                    store.encodeTracks(to: conflict.outputDirectory, conflictPolicy: .skipExisting)
                },
                onCancel: {
                    pendingEncodeConflict = nil
                }
            )
        }
        .sheet(item: Binding(
            get: { store.releaseChoice },
            set: { if $0 == nil { store.finishReleaseChoice(with: nil) } }
        )) { choice in
            ReleaseCandidatesView(releases: choice.releases, onFinish: store.finishReleaseChoice)
        }
        .onChange(of: store.lastErrorMessage) { _, newValue in
            if let errorMsg = newValue {
                self.errorMessage = errorMsg
                self.showErrorAlert = true
                // 同じ内容のエラーが続けて起きても再度表示されるように戻しておく
                store.lastErrorMessage = nil
            }
        }
        // 他のアプリで tracks.json を追加・削除して戻ってきたときに、存在確認をバックグラウンドで更新する
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refreshTracksJSONExists()
        }
    }
    
    // ヘッダーUI
    private var headerView: some View {
        HStack(spacing: 8) {
            if let appIcon = NSImage(named: NSImage.applicationIconName) ?? NSApp.applicationIconImage {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 30, height: 30)
            }
            Text("SimpleAudioEncoder")
                .font(.system(size: 22, weight: .bold))
            
            Spacer()
        }
    }
    
    // メインコンテンツUI
    private var mainContentView: some View {
        VStack(spacing: 0) {
            // 出力設定領域
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Spacer()
                    
                    Toggle(L10n.classicalDisplayMode, isOn: Binding(
                        get: { store.isClassicalDisplayEnabled },
                        set: { store.setClassicalDisplayEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 14))
                    .disabled(store.isProcessing || store.isClassicalDisplayLocked)
                    .help(
                        store.isClassicalDisplayLocked
                            ? L10n.tr(
                                "作曲家・指揮者・オーケストラが設定されているためオフにできません",
                                "Cannot turn off while Composer, Conductor, or Orchestra is set"
                            )
                            : L10n.tr(
                                "有効にすると作曲家・指揮者・オーケストラの列を表示・編集できます",
                                "Show and edit Composer, Conductor, and Orchestra columns"
                            )
                    )
                    .padding(.trailing, 16)
                    
                    Picker("", selection: $store.losslessFormat) {
                        ForEach(LosslessFormat.allCases) { format in
                            Text(format.rawValue).tag(format)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .font(.system(size: 16))
                    .frame(width: 150)
                    .disabled(store.isProcessing)
                    
                    // エンコード実行ボタン（選択中の出力形式の対象ファイルがある場合のみ有効）
                    Button(action: {
                        selectOutputDirectoryAndEncode()
                    }) {
                        Label(L10n.tr("エンコード", "Encode"), systemImage: "play.fill")
                            .font(.system(size: 15))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isProcessing || !store.hasEncodableTracks)
                    .help(encodeButtonHelp)
                }
            }
            .padding()
            .background(Color(NSColor.controlBackgroundColor))
            
            Divider()
            
            // タブ切り替えバー（ファイル情報 / メタデータ (JSON)）
            editorTabBar
            
            switch selectedTab {
            case .metadata:
                FileInfoTabView(store: store)
            case .metadataJSON:
                MetadataJSONTabView(store: store)
            }
            
            if AppFeatures.isLogDisplayEnabled {
                Divider()
                executionLogView
            }
        }
    }
    
    // 実行ログ出力エリア
    private var executionLogView: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                Label(L10n.tr("実行ログ", "Log"), systemImage: "terminal.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.secondary)
                
                Spacer()
                
                Button(L10n.tr("ログをコピー", "Copy Log")) { store.copyLogsToPasteboard() }
                Button(L10n.tr("ログクリア", "Clear Log")) { store.clearLogs() }
            }
            .buttonStyle(.borderless)
            .font(.system(size: 13))
            .disabled(store.logEntries.isEmpty)
            
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(store.logEntries.joined(separator: "\n"))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        
                        Color.clear
                            .frame(height: 1)
                            .id("log_bottom")
                    }
                }
                .frame(height: 180)
                .padding(6)
                .background(Color(NSColor.textBackgroundColor))
                .cornerRadius(4)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                )
                .onChange(of: store.logEntries.last) {
                    proxy.scrollTo("log_bottom", anchor: .bottom)
                }
            }
        }
        .padding(.horizontal)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }
    
    // タブ切り替えバー（下線インジケーター付き）
    private var editorTabBar: some View {
        HStack(spacing: 4) {
            ForEach(EditorAreaTab.allCases) { tab in
                let isSelected = selectedTab == tab
                let isHovered = hoveredTab == tab
                
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        selectedTab = tab
                    }
                }) {
                    HStack(spacing: 8) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                        Text(tab.title)
                            .font(.system(size: 17, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .foregroundColor(isSelected ? .accentColor : (isHovered ? .primary : .secondary))
                    .padding(.horizontal, 18)
                    .padding(.top, 11)
                    .padding(.bottom, 11)
                    .frame(minWidth: 140, maxWidth: 300)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(isHovered && !isSelected ? Color.primary.opacity(0.05) : Color.clear)
                            .padding(.horizontal, 2)
                            .padding(.vertical, 3)
                    )
                    .overlay(alignment: .bottom) {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(Color.accentColor)
                                .frame(height: 3)
                                .matchedGeometryEffect(id: "editorTabUnderline", in: tabUnderlineNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredTab = hovering ? tab : (hoveredTab == tab ? nil : hoveredTab)
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            
            Spacer()
        }
        .padding(.horizontal, 12)
        .background(Color(NSColor.windowBackgroundColor))
        .background(alignment: .bottom) {
            Divider()
        }
    }
    
    private var encodeButtonHelp: String {
        if store.losslessFormat.takesDSDInput {
            let count = store.encodableDSFTracks.count
            return count == 0
                ? L10n.tr(
                    "WavPack へエンコードするには DSF ファイルをファイル情報タブにドロップしてください",
                    "Drop DSF files onto the File Info tab to encode to WavPack"
                )
                : L10n.tr(
                    "読み込まれた DSF ファイル（\(count) 曲）を WavPack (DSD) に可逆圧縮します",
                    "Losslessly compress \(count) loaded DSF track(s) to WavPack (DSD)"
                )
        }
        if store.hasEncodableWAVTracks {
            return L10n.tr(
                "読み込まれた WAV ファイル（\(store.encodableWAVTracks.count) 曲）を \(store.losslessFormat.rawValue) にエンコードします（float 形式の WAV はスキップします）",
                "Encode \(store.encodableWAVTracks.count) loaded WAV track(s) to \(store.losslessFormat.rawValue) (float WAV files are skipped)"
            )
        }
        return store.hasWAVTracks
            ? L10n.tr(
                "float 形式の WAV ファイルはエンコード対象外です",
                "Float WAV files are not supported for encoding"
            )
            : L10n.tr(
                "エンコードするには WAV ファイルをファイル情報タブにドロップしてください",
                "Drop WAV files onto the File Info tab to encode"
            )
    }
    
    private func selectOutputDirectoryAndEncode() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard !store.isProcessing, store.hasEncodableTracks else { return }
        
        let panel = NSOpenPanel()
        panel.title = L10n.tr("出力先フォルダを選択", "Select Output Folder")
        panel.prompt = L10n.tr("ここにエンコード", "Encode Here")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let firstSourceDir = store.encodableTracks.first?.sourceURL?.deletingLastPathComponent() {
            panel.directoryURL = firstSourceDir
        }
        
        if panel.runModal() == .OK, let outputDirectory = panel.url {
            let conflicts = store.conflictingOutputFileNames(in: outputDirectory)
            if conflicts.isEmpty {
                store.encodeTracks(to: outputDirectory, conflictPolicy: .overwrite)
            } else {
                pendingEncodeConflict = PendingEncodeConflict(
                    outputDirectory: outputDirectory,
                    fileNames: conflicts
                )
            }
        }
    }
}

/// 出力先に同名ファイルが存在する場合の確認ダイアログ用データ
private struct PendingEncodeConflict: Identifiable {
    let id = UUID()
    let outputDirectory: URL
    let fileNames: [String]
}

/// 出力先の同名ファイル重複を確認するシート（シェブロンで対象ファイル一覧を展開可能）
private struct EncodeConflictSheetView: View {
    let conflict: PendingEncodeConflict
    let onOverwrite: () -> Void
    let onSkip: () -> Void
    let onCancel: () -> Void
    
    @State private var isFileListExpanded = false
    
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 26))
                    .foregroundColor(.orange)
                    .padding(.top, 2)
                
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr(
                        "出力先に同名のファイルがすでに存在します",
                        "Files with the same name already exist in the output folder"
                    ))
                    .font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    
                    Text(L10n.tr(
                        "既存のファイルを上書きするか、スキップして続行するかを選択してください。",
                        "Choose whether to overwrite the existing files or skip them."
                    ))
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            
            DisclosureGroup(isExpanded: $isFileListExpanded) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(conflict.fileNames.enumerated()), id: \.offset) { _, name in
                            Text(name)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .help(name)
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: min(CGFloat(conflict.fileNames.count) * 22 + 16, 180))
                .background(Color(NSColor.textBackgroundColor))
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                )
                .padding(.top, 6)
            } label: {
                Text(L10n.tr(
                    "重複するファイル (\(conflict.fileNames.count) 件)",
                    "Conflicting files (\(conflict.fileNames.count))"
                ))
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
            }
            
            Divider()
            
            HStack(spacing: 8) {
                Button(L10n.tr("キャンセル", "Cancel"), role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                
                Spacer()
                
                Button(L10n.tr("既存をスキップ", "Skip Existing"), action: onSkip)
                    .buttonStyle(.bordered)
                
                Button(L10n.tr("すべて上書き", "Overwrite All"), action: onOverwrite)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// ウィンドウ初回表示時に自動付与される初期フォーカスを解除するヘルパー
private struct InitialFocusClearer: NSViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }
    
    func makeNSView(context: Context) -> NSView {
        let view = ObserverView()
        view.onAttachToWindow = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }
    
    func updateNSView(_ nsView: NSView, context: Context) {}
    
    private final class ObserverView: NSView {
        var onAttachToWindow: ((NSWindow) -> Void)?
        
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onAttachToWindow?(window)
            }
        }
    }
    
    final class Coordinator {
        private weak var observedWindow: NSWindow?
        private var observer: NSObjectProtocol?
        private var hasClearedInitialFocus = false
        
        func attach(to window: NSWindow) {
            guard !hasClearedInitialFocus, observedWindow !== window else { return }
            removeObserver()
            observedWindow = window
            
            if window.isKeyWindow {
                clearInitialFocus(in: window)
                return
            }
            
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                guard let self, let window else { return }
                self.clearInitialFocus(in: window)
            }
        }
        
        private func clearInitialFocus(in window: NSWindow) {
            guard !hasClearedInitialFocus else { return }
            hasClearedInitialFocus = true
            removeObserver()
            
            DispatchQueue.main.async { [weak window] in
                window?.makeFirstResponder(nil)
            }
        }
        
        private func removeObserver() {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
                self.observer = nil
            }
        }
        
        deinit {
            removeObserver()
        }
    }
}
