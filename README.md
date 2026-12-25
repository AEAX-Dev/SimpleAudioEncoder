# SimpleAudioEncoder

日本語 | [English](README.en.md)

A lightweight app for lossless audio encoding and metadata editing, currently available for macOS. The macOS version is built with Swift and SwiftUI, with no third-party dependencies.

WAV を ALAC や FLAC に変換したり、DSF を WavPack に圧縮したり、音声ファイルのメタデータを編集したりできるアプリです。

AI によるメタデータ取得、JSON による編集、独自の FLAC エンコードも使えます。

`ffmpeg` や `flac` のような外部コマンドも、サードパーティ製ライブラリも使っていません。OS 標準の機能と、独自に実装したエンコーダだけで動きます。

---

## 主な機能 / Features

- **ロスレスエンコード（WAV → ALAC / FLAC）**
  - WAV ファイルを ALAC（`.m4a`）または FLAC（`.flac`）に変換します。変換のときに、メタデータも一緒に埋め込めます。
  - 通常の FLAC では、32bit 整数の WAV は 24bit の FLAC として書き出されます。32bit 整数の WAV を 32bit のまま圧縮したい場合は、ALAC か、後述の FLAC for Audio を使ってください。

- **メタデータ編集**
  - WAV / FLAC / ALAC / DSF / WavPack ファイルのメタデータ（タイトル、アーティストなど）を、一覧でまとめて編集できます。
  - 変更が小さい場合など、可能なときはファイル全体を作り直さず、その場で書き換えるインプレース更新を行うので、大きなファイルでも高速に処理できます。
  - メタデータは JSON 形式で書き出したり、読み込んだりもできます。JSON を直接編集して反映することも可能です。

- **音楽データベースと AI によるメタデータ自動取得**
  - 曲数と各曲の長さ、それにすでに入力されている最小限の情報から、アルバム全体のメタデータをまとめて補完します。曲名の言語や番号の表記などは、設定で選べます。
  - アルバムによっては、うまく特定できない場合もあります。
  - この機能には Gemini の API キーが必要です。Google アカウントがあれば取得できます。利用料金は、選択したモデルや Google 側のプランによって異なります。

## 便利な独自機能 / Unique Features

- **AI 依頼用 JSON の生成**
  - 外部の AI にメタデータの補完を頼むための JSON を生成します。Gemini や ChatGPT などに貼り付けて空欄を埋めてもらい、返ってきた結果をこのアプリに貼り付ければ、アルバムのメタデータを仕上げられます。

- **FLAC for Audio**
  - 再生機側の処理をできるだけ軽く、単純にすることを狙った FLAC のエンコードモードです。
  - LPC（線形予測）やステレオ相関を使わないため、再生時の演算負荷や処理の揺らぎを抑えられます。
  - 出力は標準の FLAC ファイルです。その代わり、ファイルサイズは通常の FLAC より少し大きくなります。
  - 32bit 整数の WAV ファイルにも対応し、32bit のまま FLAC へ変換します。

- **DSF ファイルの圧縮**
  - DSF（DSD）ファイルを、WavPack 5 形式（`.wv`）へ可逆圧縮します。メタデータも一緒に埋め込めます。

---

## 動作環境 / Requirements

- **macOS 14.0 (Sonoma)** 以降（Apple Silicon / Intel）

---

## インストール / Installation

1. GitHub の [Releases ページ](https://github.com/AEAX-Dev/SimpleAudioEncoder/releases/latest) から、最新のアプリ（`.dmg` または `.zip`）をダウンロードします。
2. `SimpleAudioEncoder.app` を `アプリケーション` フォルダへコピーして起動します。

---

## 使い方 / Usage

1. 音声ファイル（`.wav` / `.flac` / `.m4a` / `.dsf` / `.wv`）をウィンドウへドラッグ＆ドロップします。
2. 「ファイル情報」タブでメタデータを編集します。右クリックメニューから「全トラックに適用」や、トラック番号の自動連番も使えます。
   - 「メタデータを自動取得 (AIを利用)」を使うと、ディスクの特定から空欄の補完までを自動で行います。あらかじめ設定画面で Gemini API キーを保存しておいてください。
   - ディスクが見つからない場合や、別の AI を使いたい場合は、「AI依頼用JSONをコピー」で JSON をコピーし、AI に空欄を埋めてもらいます。返ってきた JSON は「メタデータ (JSON)」タブに貼り付けて適用できます。
3. 目的に合わせて実行します。
   - **「ファイルに適用」**: 読み込んだファイルへ、編集したメタデータを書き戻します。音声データは劣化しません。
   - **エンコード**: 出力形式と出力先フォルダを選んで変換します。WAV は ALAC / FLAC / FLAC for Audio へ、DSF は WavPack へ変換できます。

---

## ソースからのビルド / Building from Source

### Xcode を使う場合

1. `SimpleAudioEncoder.xcodeproj` を Xcode で開きます。
2. スキーム `SimpleAudioEncoder` を選択して、ビルド・実行（`⌘R`）します。

### コマンドラインからビルドする場合

```bash
xcodebuild -project SimpleAudioEncoder.xcodeproj -scheme SimpleAudioEncoder -configuration Release build
```

### テスト / Tests

```bash
swift test
```

> **開発向けメモ**: 下部の実行ログ表示エリアは、通常は非表示です。表示してビルドする場合は、`SimpleAudioEncoderApp.swift` の `AppFeatures.isLogDisplayEnabled` を `true` にしてください。

---

## 注意・免責事項 / Disclaimer

- メタデータを自動取得する際は、音楽データベース（MusicBrainz）と AI サービス（Gemini）に、音楽ファイルのメタデータを送信します。音声データ自体は送信しません。
- メタデータの自動取得で AI を利用する際は、利用者が設定した API キーを使用するため、トークンの消費や料金の発生は利用者側の負担となります。通常は1回あたり5,000トークン程度の想定ですが、想定を超えるトークン消費や、それにより料金が発生した場合も、作者は責任を負いません。無料枠でのご利用をお勧めします。
- 「ファイルに適用」では、既存の音声ファイルを直接書き換えます（インプレース更新、またはファイルの再構成）。
- 万一に備え、大切な音源ファイルは事前にバックアップを取ってからご利用ください。
- 本アプリの利用によって生じたメタデータの消失・変更や、音声ファイルの破損などの損害について、作者は責任を負いません。本ソフトウェアは MIT License のもと、無保証（"AS IS"）で提供されます。

---

## ライセンス / License

This project is licensed under the [MIT License](LICENSE).
