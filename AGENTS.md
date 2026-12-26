# Hypergravity - Agent Guidelines

## 最重要原則: agy に特化した、可能な限り薄いラッパーであること

このプロジェクトは、**ACP (Agent Client Protocol) に準拠しつつ agy (Antigravity CLI) に特化した、可能な限り薄いラッパー**であることを目指しています。
アプリ側に**最小限の状態**と**最小限のロジック**しか持たず、**agy 本来の力をそのまま引き出す**ことを厳守してください。

- **ACP 優先を基本方針とする（最重要）**: **agy プロセス（CLI サブコマンドの直接実行など）を使っても ACP を使っても同じことが実現できる場合は、必ず ACP を優先して使う**。`agy` のアップデートによって CLI の引数・出力形式・内部挙動が変わっても、プロトコルとして定義された ACP を使うことで互換性を保ちやすくするためである。基本的な通信プロトコルやセッション管理なども ACP の仕様に従う。
- **agy 独自機能は ACP で実現できない範囲で積極的に活用する**: 汎用 ACP クライアントとしての互換性のために遠慮せず、ACP 標準だけでは実現できない agy 独自の拡張・機能（ACP 上の独自メソッド／イベント／通知・拡張フィールド、あるいは ACP に手段がない CLI 機能等）は積極的に取り入れて活用する。ただし、クライアント側で独自ロジックを作り込むのではなく、あくまで agy の機能への薄い橋渡しとして実装する。

### 1. 状態の最小化

- **Source of Truth は常に agy（ACP）側に置く**。セッション情報、会話履歴、設定オプション、利用可能なコマンド、agy 独自の状態などは agy / ACP から受け取った内容をそのまま反映する。
- アプリ独自のデータ永続化、複雑なローカルキャッシュ、agy / ACP の状態と乖離しうる独自の状態管理を追加しない。
- ACP や agy のイベント・既存の値から導出できる情報を、別の状態として保持しない。

### 2. ロジックの最小化（agy への委譲）

- プロンプトの独自加工・システム指示の勝手な注入・複数ターンの独自オーケストレーション・ツール実行の肩代わりなど、agy（Agent）本来の責務に踏み込むロジックをクライアント側に書かない。
- ユーザーの操作（プロンプト送信、キャンセル、設定変更、権限応答、セッションの作成・切り替え、agy 独自機能の呼び出し等）は、可能な限りそのまま ACP / agy のリクエスト・通知・機能へ透過的に橋渡しする。
- agy の振る舞いをクライアント側で推測・補完・上書きするワークアラウンドを避ける。

### 3. クライアントの責務

クライアントの責務は以下の 2 点に限定する。

1. **ACP および agy 独自機能との通信・連携の橋渡し**（リクエスト送信・イベント受信）
2. **受け取った状態・イベントのシンプルな UI 表示とユーザー操作の受付**

### 4. 実装前の必須事項: ACP 仕様書および agy 仕様の確認

- 実装を開始する前には、**必ず関連する ACP (Agent Client Protocol) の仕様書や、agy の仕様・実挙動（ドキュメント・CLI ヘルプ・実際の入出力等）を参照してから実装する**こと。
- メソッド名・パラメータ・通知形式・イベント構造・agy 独自拡張の振る舞いなどを推測で実装せず、一次情報に基づいて正確に対応する。

### 5. 変更時のチェック基準

コードを追加・変更する際は、常に次を確認すること。

- 関連する ACP 仕様書や agy の一次情報を事前に確認したか？
- agy プロセス（CLI）の直接実行と ACP の両方で実現できる処理について、ACP を優先して選択しているか？
- agy が提供する独自機能をそのまま活かせないか？（汎用 ACP 互換を理由に過度な制約をかけていないか？）
- この状態は本当にクライアント側で持つ必要があるか？
- この処理はクライアントのロジックとして書かず、agy / ACP にそのまま任せられないか？
- より薄い実装にできないか？

## 実装方針: macOS 27 対応のモダンな Swift / SwiftUI

- **macOS 27 に対応したモダンな SwiftUI・Swift のテクノロジーを積極的に活用する**。旧 OS 向けの後方互換コードやレガシーな API・パターンの使用を避け、最新の標準 API を素直に使う。
- **最小限で効率的なコードを書く**。宣言的で簡潔な実装を心がけ、不要なボイラープレートや過剰な抽象化を避ける。

### フォントサイズ: Dynamic Type 必須

- **テキストラベルのフォントサイズは、すべて Dynamic Type のテキストスタイルで指定する**（例: `.font(.body)`、`.font(.caption)`、`.font(.headline)`、`.font(.system(.body, design: .monospaced))`）。
- **実数によるフォントサイズ指定は禁止**。`.font(.system(size: 13))`、`Font.custom("…", size: 13)`、`Font.custom("…", fixedSize: 13)`、`NSFont.systemFont(ofSize: 13)` などのポイント数指定を使わない。
- 書体の違いは `.system(_:design:weight:)` の `design:`（`.monospaced`・`.rounded`・`.serif`）で表現する。
- 太さや字形の調整は `.fontWeight(_:)`・`.bold()`・`.monospacedDigit()` などの修飾子で行い、サイズを数値で上書きしない。

## テスト方針

- **UITest は書かないし実行しない**: macOS の UITest（XCUITest）はテスト実行時にアプリを前面起動し、ユーザーの開発操作をブロックしてしまうため、UITest ターゲットは追加せず、UITest も書かない・実行しない。テストは `HypergravityKit` パッケージの `HypergravityKitTests`（ユニットテスト／統合テスト）で行う。
- **構成**: アプリ本体のコード（ロジック・Store・View）はローカル Swift Package `HypergravityKit/` に置き、Xcode のアプリターゲット `Hypergravity` は `@main` のエントリポイントだけを持つ。テストはアプリを起動せずに `./scripts/test.sh`（固定パス差分同期＋`SwiftTerm.xcframework` キャッシュにより新規 worktree 初回でも高速、引数はそのまま `swift test` へ透過）または `cd HypergravityKit && swift test` で実行する（Xcode で実行する場合は `HypergravityKit/Package.swift` を開く）。
- **ローカライズ**: 文字列カタログはアプリターゲットの `Hypergravity/Localizable.xcstrings` にあり、実行時は `Bundle.main` から引かれる。パッケージ内のコードからは Xcode が文字列を自動抽出しないので、新しい文字列はカタログに手で追加する。訳文を検証するテストは書かない。

### UI・実機動作確認（Xcode MCP / agent-desktop）

UI を変更したときは、ユニットテストに加えて以下の方法で実際の描画と操作を確認する。

- **Xcode MCP**:
  - `DeviceInteraction*` 系ツールは iOS / watchOS / tvOS シミュレータ専用であり、macOS アプリには使えない。
  - macOS アプリのビルド確認には `./scripts/build.sh`（Compilation Cache＋Prefix Mapping により別 worktree 初回でも高速、引数はそのまま `xcodebuild` へ透過）を使う。Xcode GUI から確認する場合は `XcodeOpenWorkspace` → `BuildProject` も利用できる。
  - SwiftUI ビュー単体の描画確認には `#Preview` に対する `RenderPreview`（日本語確認は `previewLocalizationOverride: "ja"`）を利用する。作業後は `XcodeCloseWorkspace` でワークスペースを閉じる。
- **`agent-desktop`（実アプリの操作・スクリーンショット確認）**:
  - 事前に `agent-desktop status` で `accessibility` と `screen_recording` が `granted` であることを確認する。未許可の場合はユーザーへ `agent-desktop permissions --guide` での許可を依頼する。
  - ユーザーが操作中の既存 Hypergravity を妨げないよう、Debug ビルドした `Hypergravity.app` を `open -n -g <path/to/Hypergravity.app>` で別インスタンス・バックグラウンド起動する。
  - `agent-desktop list-windows --app Hypergravity` で検証用ウインドウの `--window-id`（と PID）を特定し、以降の操作は必ず `--window-id <id>` を指定して既存ウインドウに触れないようにする。
  - `agent-desktop snapshot --window-id <id> -i --compact` で `@ref` を取得し、`agent-desktop click <@ref>` で操作、`agent-desktop screenshot --window-id <id> <output.png>` で実際の画面を目視確認する。
  - 検証後は、テストで変更した `UserDefaults` などの状態を元に戻し、検証用に起動したプロセスを終了する。

## 用語

- **agy**: Antigravity CLI を指す。
