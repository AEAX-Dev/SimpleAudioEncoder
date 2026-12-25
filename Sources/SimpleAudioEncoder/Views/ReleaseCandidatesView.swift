//
//  ReleaseCandidatesView.swift
//  SimpleAudioEncoder
//
//  Copyright (c) 2026 AEAX
//  https://github.com/AEAX-Dev
//

import SwiftUI

/// 使えそうな盤が複数あるとき（または名前か曲の長さを確認できないとき）に、使う盤を選ぶ画面
struct ReleaseCandidatesView: View {
    let releases: [IdentifiedRelease]
    /// 選ばれた盤を返す（キャンセルなら nil）
    let onFinish: (IdentifiedRelease?) -> Void
    
    @State private var selectedID: IdentifiedRelease.ID?
    
    init(releases: [IdentifiedRelease], onFinish: @escaping (IdentifiedRelease?) -> Void) {
        self.releases = releases
        self.onFinish = onFinish
        _selectedID = State(initialValue: releases.first?.id)
    }
    
    private var selectedRelease: IdentifiedRelease? {
        releases.first { $0.id == selectedID }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("ディスクを選択", "Choose a Release"))
                    .font(.system(size: 20, weight: .semibold))
                Text(L10n.tr(
                    "使えそうなディスクが \(releases.count) 件見つかりました。手元のディスクの情報に近いものを選んでください。",
                    "Found \(releases.count) possible release(s). Choose the one closest to yours."
                ))
                .font(.system(size: 15))
                .foregroundColor(.secondary)
            }
            
            List(releases, selection: $selectedID) { item in
                row(item)
            }
            .listStyle(.bordered)
            .frame(height: 340)
            
            HStack {
                Spacer()
                Button { onFinish(nil) } label: {
                    Text(L10n.tr("キャンセル", "Cancel")).font(.system(size: 15))
                }
                    .keyboardShortcut(.cancelAction)
                Button { onFinish(selectedRelease) } label: {
                    Text(L10n.tr("この情報を使う", "Use This Release")).font(.system(size: 15))
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedRelease == nil)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 780)
    }
    
    private func row(_ item: IdentifiedRelease) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(item.release.title)
                    .font(.system(size: 17, weight: .medium))
                if item.isCatalogNumberMatched {
                    badge(L10n.tr("品番が一致", "Catalog No. Matches"), "checkmark.circle.fill", .green)
                }
                if item.maxDurationDifference == nil {
                    badge(L10n.tr("長さは未確認", "Lengths Not Confirmed"), "exclamationmark.triangle.fill", .orange)
                }
                if !item.isArtistMatched {
                    badge(L10n.tr("名前は未確認", "Name Not Confirmed"), "exclamationmark.triangle.fill", .orange)
                }
            }
            Text(item.release.artistNames.joined(separator: ", "))
                .font(.system(size: 15))
            Text(details(of: item))
                .font(.system(size: 15))
                .foregroundColor(.secondary)
        }
        .lineLimit(1)
        .padding(.vertical, 6)
    }
    
    private func badge(_ text: String, _ systemImage: String, _ color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.system(size: 15))
            .foregroundColor(color)
    }
    
    /// 発売年・レーベルと品番・枚数を 1 行にまとめる
    private func details(of item: IdentifiedRelease) -> String {
        let release = item.release
        let year = release.releaseYear.map(String.init) ?? L10n.tr("発売年不明", "Year unknown")
        let labels = release.labels
            .map { [$0.name, $0.catalogNumber].compactMap { $0 }.joined(separator: " ") }
            .filter { !$0.isEmpty }
        let discs = L10n.tr("\(release.media.count) 枚組", "\(release.media.count) disc(s)")
        return ([year] + labels.prefix(1) + [discs]).joined(separator: "  ·  ")
    }
}
