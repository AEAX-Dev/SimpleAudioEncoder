//
//  SettingsView.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import SwiftUI

/// 設定ウィンドウ（⌘,）
struct SettingsView: View {
    let settings: AISettingsStore
    @ObservedObject private var localization = LocalizationManager.shared
    
    var body: some View {
        TabView {
            AISettingsView(settings: settings)
                .tabItem { Label("AI", systemImage: "sparkles") }
            FormattingSettingsView(settings: settings)
                .tabItem { Label(L10n.tr("表記", "Style"), systemImage: "textformat") }
        }
        .frame(width: 760, height: 820)
    }
}

/// 設定ウィンドウの「AI」タブ
private struct AISettingsView: View {
    @ObservedObject var settings: AISettingsStore
    @ObservedObject private var localization = LocalizationManager.shared
    
    @State private var apiKeyInput = ""
    @State private var keyMessage: StatusMessage? = nil
    @State private var isDeleteKeyConfirmationPresented = false
    @State private var isResetStatsConfirmationPresented = false
    
    private struct StatusMessage: Equatable {
        let text: String
        let isError: Bool
    }
    
    private var trimmedKeyInput: String {
        apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    var body: some View {
        Form {
            enableSection
            apiKeySection
            usageSection
        }
        .formStyle(.grouped)
        .font(.system(size: 15))
        // メッセージは表示した時点の言語の文章なので、言語を切り替えたら消す
        .onChange(of: localization.language) {
            keyMessage = nil
        }
    }
    
    // MARK: - 有効 / 無効
    
    private var enableSection: some View {
        Section {
            Toggle(L10n.tr("AI 機能を有効にする", "Enable AI Features"), isOn: $settings.isEnabled)
        } footer: {
            footnote(L10n.tr(
                "有効にして API キーを保存すると、「メタデータを自動取得 (AIを利用)」ボタンが表示されます。",
                "When enabled with a saved API key, the \"Get Metadata Automatically (Uses AI)\" button appears."
            ))
        }
    }
    
    // MARK: - API キーとモデル
    
    private var apiKeySection: some View {
        Section {
            LabeledContent(L10n.tr("状態", "Status")) {
                if settings.hasAPIKey {
                    Label(L10n.tr("設定済み", "Saved"), systemImage: "checkmark.circle.fill")
                        .foregroundColor(.green)
                } else {
                    Text(L10n.tr("未設定", "Not set"))
                        .foregroundColor(.secondary)
                }
            }
            
            SecureField(
                settings.hasAPIKey
                    ? L10n.tr("新しい API キー", "New API Key")
                    : L10n.tr("API キー", "API Key"),
                text: $apiKeyInput
            )
            .onSubmit(saveKey)
            .disabled(settings.activity != nil)
            
            HStack(spacing: 8) {
                Link(
                    L10n.tr("API キーを取得", "Get an API Key"),
                    destination: settings.provider.apiKeyURL
                )
                Spacer()
                if settings.activity == .savingKey {
                    ProgressView().controlSize(.small)
                }
                Button(role: .destructive) {
                    isDeleteKeyConfirmationPresented = true
                } label: {
                    buttonLabel(L10n.tr("キーを削除", "Delete Key"))
                }
                .disabled(!settings.hasAPIKey || settings.activity != nil)
                Button(action: saveKey) { buttonLabel(L10n.tr("確認して保存", "Verify and Save")) }
                    .disabled(trimmedKeyInput.isEmpty || settings.activity != nil)
            }
            
            if let keyMessage {
                messageView(keyMessage)
            }
            
            SettingsMenuPicker(
                title: L10n.tr("モデル", "Model"),
                selection: $settings.model,
                options: settings.provider.models.map { ($0, $0.displayName) }
            )
            // 選択中の項目名は言語を切り替えても更新されないため、作り直す
            .id(localization.language)
        } header: {
            Text(L10n.tr("\(settings.provider.name) API キー", "\(settings.provider.name) API Key")).font(.system(size: 15, weight: .semibold))
        } footer: {
            footnote(L10n.tr(
                "キーは macOS のキーチェーンに保存されます。",
                "The key is stored in the macOS Keychain."
            ))
        }
        .confirmationDialog(
            L10n.tr("API キーを削除しますか？", "Delete the API key?"),
            isPresented: $isDeleteKeyConfirmationPresented
        ) {
            Button(L10n.tr("削除", "Delete"), role: .destructive, action: deleteKey)
            Button(L10n.tr("キャンセル", "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("累積利用状況も消去されます。", "The usage statistics will also be cleared."))
        }
    }
    
    // MARK: - 累積利用状況
    
    private var usageSection: some View {
        Section {
            LabeledContent(L10n.tr("統計開始日", "Counting Since"), value: startDateText)
            LabeledContent {
                Text(countText(settings.stats.fetchButtonPresses))
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("自動取得ボタンを押した回数", "Automatic Metadata Button Presses"))
                    Text(L10n.tr("アルバムが検出された場合のみカウントされます", "Counted only when an album is found"))
                        .font(.system(size: 14))
                        .foregroundColor(.secondary)
                }
            }
            LabeledContent(L10n.tr("入力トークン数", "Input Tokens"), value: countText(settings.stats.inputTokens))
            LabeledContent(L10n.tr("出力トークン数", "Output Tokens"), value: countText(settings.stats.outputTokens))
            LabeledContent(L10n.tr("合計トークン数", "Total Tokens"), value: countText(settings.stats.totalTokens))
            
            Link(
                L10n.tr(
                    "\(settings.provider.consoleName) で使用状況を確認",
                    "Check Usage in \(settings.provider.consoleName)"
                ),
                destination: settings.provider.usageURL
            )
        } header: {
            HStack(spacing: 6) {
                Text(L10n.tr("累積利用状況", "Usage")).font(.system(size: 15, weight: .semibold))
                Button(action: settings.refresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(L10n.tr("リフレッシュ", "Refresh"))
                .accessibilityLabel(L10n.tr("リフレッシュ", "Refresh"))
                Spacer()
                Button(role: .destructive) {
                    isResetStatsConfirmationPresented = true
                } label: {
                    buttonLabel(L10n.tr("リセット", "Reset"))
                }
                .disabled(!settings.hasAPIKey)
            }
        }
        .confirmationDialog(
            L10n.tr("累積利用状況をリセットしますか？", "Reset the usage statistics?"),
            isPresented: $isResetStatsConfirmationPresented
        ) {
            Button(L10n.tr("リセット", "Reset"), role: .destructive) {
                settings.resetStats()
            }
            Button(L10n.tr("キャンセル", "Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr(
                "すべてのカウントを 0 に戻し、統計開始日を現在の日時にします。",
                "All counts return to 0 and counting restarts from now."
            ))
        }
    }
    
    private var startDateText: String {
        guard let date = settings.stats.startDate else { return "-" }
        return date.formatted(
            Date.FormatStyle(date: .long, time: .shortened, locale: localization.resolvedLanguage.locale)
        )
    }
    
    private func countText(_ value: Int) -> String {
        value.formatted(.number.locale(localization.resolvedLanguage.locale))
    }
    
    // MARK: - 部品・操作
    
    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    /// ボタンの文字は画面全体の指定が効かないため、個別に大きさを決める
    private func buttonLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 15))
    }
    
    private func messageView(_ message: StatusMessage) -> some View {
        Label(
            message.text,
            systemImage: message.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
        )
        .font(.system(size: 15))
        .foregroundColor(message.isError ? .red : .green)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
    
    private func saveKey() {
        guard !trimmedKeyInput.isEmpty, settings.activity == nil else { return }
        keyMessage = nil
        Task {
            do {
                try await settings.validateAndSaveAPIKey(apiKeyInput)
                apiKeyInput = ""
                keyMessage = StatusMessage(
                    text: L10n.tr("API キーを確認して保存しました。", "The API key was verified and saved."),
                    isError: false
                )
            } catch {
                keyMessage = StatusMessage(text: error.localizedDescription, isError: true)
            }
        }
    }
    
    private func deleteKey() {
        keyMessage = nil
        Task {
            do {
                try await settings.deleteAPIKey()
                keyMessage = StatusMessage(
                    text: L10n.tr("API キーを削除しました。", "The API key was deleted."),
                    isError: false
                )
            } catch {
                keyMessage = StatusMessage(text: error.localizedDescription, isError: true)
            }
        }
    }
}
