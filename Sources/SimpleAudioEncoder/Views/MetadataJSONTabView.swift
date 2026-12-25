//
//  MetadataJSONTabView.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import SwiftUI
import AppKit

struct MetadataJSONTabView: View {
    @ObservedObject var store: AudioEncoderStore
    @ObservedObject private var localization = LocalizationManager.shared
    
    var body: some View {
        VStack(spacing: 0) {
            // パースエラー表示
            if let parseError = store.metadataParseError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.red)
                    Text(parseError)
                        .font(.system(size: 13))
                        .foregroundColor(.red)
                        .textSelection(.enabled)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.1))
                
                Divider()
            } else if let warning = store.metadataApplyWarning {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(warning)
                        .font(.system(size: 13))
                        .foregroundColor(.orange)
                        .textSelection(.enabled)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.1))
                
                Divider()
            }
            
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Spacer()
                    
                    Button(action: {
                        store.loadTracksJSONFromFolder()
                    }) {
                        Label(L10n.tr("tracks.json を読み込む", "Load tracks.json"), systemImage: "doc.text")
                            .font(.system(size: 15))
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isProcessing || !store.tracksJSONExists)
                    .help(
                        store.tracksJSONExists
                            ? L10n.tr(
                                "読み込み済みファイルと同じフォルダの tracks.json を読み込み、メタデータに反映します（入力済みの内容は JSON の内容で置き換わります）",
                                "Load tracks.json from the same folder as the loaded files and apply it to metadata (existing edits will be replaced)"
                            )
                            : L10n.tr(
                                "読み込み済みファイルがすべて同じフォルダにあり、そこに tracks.json がある場合に使えます",
                                "Available when all loaded files are in the same folder containing tracks.json"
                            )
                    )
                    
                    Button(action: {
                        store.writeJSONToFile()
                    }) {
                        Label(L10n.tr("tracks.json に書き出す", "Save to tracks.json"), systemImage: "arrow.down.doc")
                            .font(.system(size: 15))
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isProcessing || !store.canWriteJSONToFile)
                    .help(
                        store.firstLoadedFileDirectory.map {
                            let path = $0.appendingPathComponent("tracks.json").path
                            return L10n.tr(
                                "\(path) に書き出します（既存ファイルは上書き）",
                                "Write to \(path) (overwrites existing file)"
                            )
                        } ?? L10n.tr(
                            "書き出すには音声ファイルを読み込み、JSON を入力してください",
                            "Load audio files and enter JSON to save"
                        )
                    )
                    
                    Button(action: {
                        store.clearMetadataJSON()
                    }) {
                        Label(L10n.tr("JSON クリア", "Clear JSON"), systemImage: "trash")
                            .font(.system(size: 15))
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .disabled(store.isProcessing || (store.metadataJSONInput.isEmpty && store.metadataParseError == nil))
                    
                    Button(action: {
                        store.applyMetadataJSON(store.metadataJSONInput)
                    }) {
                        Text(L10n.tr("適用", "Apply"))
                            .font(.system(size: 15))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isProcessing || store.metadataJSONInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                
                TextEditor(text: $store.metadataJSONInput)
                    .font(.system(size: 14, design: .monospaced))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(4)
                    .background(Color(NSColor.textBackgroundColor))
                    .cornerRadius(4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                    )
                    .disabled(store.isProcessing)
            }
            .padding()
        }
    }
}
