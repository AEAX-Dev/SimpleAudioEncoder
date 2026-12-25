//
//  FormattingSettingsView.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import SwiftUI

/// 設定ウィンドウの「表記」タブ。書き方と値の選び方の好みを選ぶ
struct FormattingSettingsView: View {
    @ObservedObject var settings: AISettingsStore
    /// macOS の言語のコード（例: "ja"）
    var systemLanguageCode = AppLanguage.systemLanguageCode
    @ObservedObject private var localization = LocalizationManager.shared
    
    var body: some View {
        Form {
            titleSection
            performerSection
            valueSection
        }
        .formStyle(.grouped)
        // 選択中の項目名は言語を切り替えても更新されないため、作り直す
        .id(localization.language)
        .font(.system(size: 15))
    }
    
    // MARK: - 設定項目
    
    private var titleSection: some View {
        Section {
            languagePicker(L10n.tr("曲名の言語", "Title Language"), \.titleLanguage, [
                (.english, L10n.tr("英語優先", "English")),
                (.original, L10n.tr("原語優先", "Original Language")),
                (.system, L10n.tr("\(systemLanguageName)優先", systemLanguageName))
            ], system: .system, english: .english)
            if settings.preferences.titleLanguage == .original {
                note(L10n.tr(
                    "交響曲や協奏曲のような曲名は、原語の表記が見つからなければ英語で書きます。",
                    "Generic titles such as symphonies and concertos stay in English when no original-language title is found."
                ))
            }
            picker(L10n.tr("作品名と楽章の区切り", "Between Work and Movement"), \.separator, [
                (.colon, L10n.tr("コロン（: ）", "Colon (: )")),
                (.slash, L10n.tr("スラッシュ（ / ）", "Slash ( / )")),
                (.hyphen, L10n.tr("ハイフン（ - ）", "Hyphen ( - )"))
            ])
            picker(L10n.tr("楽章番号", "Movement Number"), \.movementNumber, [
                (.roman, "I."),
                (.arabic, "1."),
                (.words, "1st Movement"),
                (.none, L10n.tr("付けない", "None"))
            ])
            picker(L10n.tr("「No.」と数字の間", "Between \"No.\" and Number"), \.spacesAfterAbbreviations, [
                (false, L10n.tr("空けない（No.1）", "No Space (No.1)")),
                (true, L10n.tr("空ける（No. 1）", "Space (No. 1)"))
            ])
            picker(L10n.tr("アルバム名の作曲家", "Composer in Album Title"), \.includesComposerInAlbum, [
                (true, L10n.tr("入れる", "Include")),
                (false, L10n.tr("入れない", "Leave Out"))
            ])
        } header: {
            header(L10n.tr("曲名とアルバム名", "Titles"))
        }
    }
    
    private var performerSection: some View {
        let selections: [(FormattingPreferences.PerformerSelection, String)] = [
            (.one, L10n.tr("指揮者または独奏者（1名）", "Conductor or Soloist (One Name)")),
            (.soloistsAndConductor, L10n.tr("指揮者と独奏者", "Conductor and Soloists")),
            (.withEnsembles, L10n.tr("楽団も併記", "Include Ensembles"))
        ]
        return Section {
            picker(L10n.fieldAlbumArtist, \.albumArtist, selections)
            picker(L10n.fieldArtist, \.artist, selections)
            languagePicker(L10n.tr("人名・楽団名の言語", "Language of Names"), \.nameLanguage, [
                (.latin, L10n.tr("ラテン文字", "Latin Script")),
                (.system, systemLanguageName)
            ], system: .system, english: .latin)
        } header: {
            header(L10n.tr("演奏者", "Performers"))
        }
    }
    
    private var valueSection: some View {
        Section {
            picker(L10n.fieldYear, \.year, [
                (.recording, L10n.tr("録音年", "Recording Year")),
                (.release, L10n.tr("発売年", "Release Year"))
            ])
            languagePicker(L10n.tr("ジャンルの言語", "Genre Language"), \.genreLanguage, [
                (.english, L10n.tr("英語", "English")),
                (.system, systemLanguageName)
            ], system: .system, english: .english)
            picker(L10n.tr("空欄の規格番号", "Empty Catalog Number"), \.fillsCatalogNumber, [
                (false, L10n.tr("空欄のまま", "Leave Empty")),
                (true, L10n.tr("特定したディスクの規格番号を入れる", "Use the Identified Release"))
            ])
            picker(L10n.tr("入力済みの値", "Existing Values"), \.replacesExistingValues, [
                (false, L10n.tr("残す", "Keep")),
                (true, L10n.tr("取得した値で置き換える", "Replace"))
            ])
            if settings.preferences.replacesExistingValues {
                note(L10n.tr(
                    "入力済みの規格番号は、お手元のディスクのものなので置き換えません。",
                    "An existing catalog number is kept because it identifies your own copy."
                ))
            }
            picker(L10n.tr("2枚組の曲番号", "Track Numbers of Multi-Disc Sets"), \.discNumbering, [
                (.perDisc, L10n.tr("ディスクごとに1から", "Restart on Each Disc")),
                (.continuous, L10n.tr("通し番号", "Continuous"))
            ])
        } header: {
            header(L10n.tr("値の選び方", "Values"))
        }
    }
    
    // MARK: - 部品
    
    /// macOS の言語の名前（例: 「日本語」）。アプリの表示言語で書く
    private var systemLanguageName: String {
        localization.resolvedLanguage.locale.localizedString(forLanguageCode: systemLanguageCode)
            ?? L10n.tr("システムの言語", "System Language")
    }
    
    /// macOS の言語に従う選択肢（system）を含む選択欄。
    /// macOS が英語なら結果が同じ選択肢（english）と重なるので、system を隠して english が選ばれているように見せる
    private func languagePicker<Value: Hashable>(
        _ title: String,
        _ keyPath: WritableKeyPath<FormattingPreferences, Value>,
        _ options: [(Value, String)],
        system: Value,
        english: Value
    ) -> some View {
        let isEnglish = systemLanguageCode == "en"
        let selection = $settings.preferences[dynamicMember: keyPath]
        return SettingsMenuPicker(
            title: title,
            selection: isEnglish ? selection.showing(system, as: english) : selection,
            options: isEnglish ? options.filter { $0.0 != system } : options
        )
    }
    
    private func picker<Value: Hashable>(
        _ title: String,
        _ keyPath: WritableKeyPath<FormattingPreferences, Value>,
        _ options: [(Value, String)]
    ) -> some View {
        SettingsMenuPicker(title: title, selection: $settings.preferences[dynamicMember: keyPath], options: options)
    }
    
    private func header(_ text: String) -> some View {
        Text(text).font(.system(size: 15, weight: .semibold))
    }
    
    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Binding where Value: Equatable {
    /// 値が hidden のときに shown と見せる。見えている値を選び直しただけなら、元の値を書き換えない
    func showing(_ hidden: Value, as shown: Value) -> Binding<Value> {
        let displayed = { wrappedValue == hidden ? shown : wrappedValue }
        return Binding(get: displayed, set: { if $0 != displayed() { wrappedValue = $0 } })
    }
}

/// 設定ウィンドウで使う選択欄。標準のポップアップは文字の大きさを変えられないため、メニューで作る
struct SettingsMenuPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    
    var body: some View {
        LabeledContent(title) {
            Menu {
                Picker(title, selection: $selection) {
                    ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(options.first { $0.0 == selection }?.1 ?? "").font(.system(size: 15))
            }
            .fixedSize()
            .accessibilityLabel(title)
        }
    }
}
