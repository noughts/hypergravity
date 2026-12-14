import Foundation
import NaturalLanguage
import Observation
import SwiftUI
import Translation

/// 思考ブロックの翻訳方式。設定画面で選ぶ。
enum ThoughtTranslationStrategy: String {
    /// Apple Intelligence による、より自然な翻訳。
    case highFidelity
    /// 従来の翻訳モデルによる、速い翻訳。
    case lowLatency

    nonisolated var sessionStrategy: TranslationSession.Strategy {
        switch self {
        case .highFidelity: .highFidelity
        case .lowLatency: .lowLatency
        }
    }
}

/// ユーザーのシステム言語（優先言語の先頭）。
nonisolated func systemLanguage() -> Locale.Language {
    Locale.Language(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
}

/// テキストの主言語が `language` と異なれば、その主言語（翻訳元）。言語を判定できないか同じ言語なら nil。
/// 全文から判定した翻訳元を渡すことで、Translation が短い行の言語を判定できずに利用者へ選ばせることも防ぐ。
nonisolated func thoughtSourceLanguage(_ text: String, differentFrom language: Locale.Language) -> Locale.Language? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    guard let detected = recognizer.dominantLanguage, detected != .undetermined else { return nil }
    let source = Locale.Language(identifier: detected.rawValue)
    return source.languageCode == language.languageCode ? nil : source
}

/// 翻訳単位となる行（空白のみの行は除く）。箇条書きなどの改行を訳文でも保つため、段落ではなく行ごとに訳す。
nonisolated func thoughtLines(_ text: String) -> [String] {
    text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Markdown のインライン書式を解釈した文字列。解釈できなければ素の文字列。
nonisolated func inlineMarkdown(_ source: String) -> AttributedString {
    let base: AttributedString
    if let parsed = try? AttributedString(
        markdown: source,
        options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) {
        base = applyingUnparsedStrongEmphasis(parsed)
    } else {
        base = AttributedString(source)
    }
    guard source.contains("://") else { return base }
    return applyingDetectedLinks(base)
}

/// 翻訳に渡す行。コード片（ファイルパスや識別子）は訳さないよう印を付ける。
nonisolated func translationSource(_ line: String) -> AttributedString {
    var source = inlineMarkdown(line)
    for run in source.runs where run.inlinePresentationIntent?.contains(.code) == true {
        source[run.range].translation.skipsTranslation = true
    }
    return source
}

/// 表示用にヘッダー見出しと本文へ分離した思考ブロック。
nonisolated struct RenderedThought: Equatable, Sendable {
    let title: AttributedString?
    let body: AttributedString?
}

/// 思考テキストの先頭行が 1 行の `**見出し**` であればヘッダー用のタイトルと本文に分離し、
/// 翻訳済みの行を訳文に差し替える。末尾の空白のみの行は除く。
nonisolated func translatedThoughtParts(
    _ text: String,
    translations: [String: AttributedString]
) -> RenderedThought {
    let isBlank: (String) -> Bool = { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    let trimmedLines = text.components(separatedBy: "\n")
        .drop(while: isBlank)
        .reversed()
        .drop(while: isBlank)
        .reversed()
    guard let firstLine = trimmedLines.first else {
        return RenderedThought(title: nil, body: nil)
    }

    if let headingInner = extractThinkingHeading(firstLine) {
        let rawTitle = translations[firstLine].map(normalizingTranslatedInlineCode)
            ?? inlineMarkdown(headingInner)
        let title = strippingStrongEmphasis(rawTitle)
        let bodyLines = trimmedLines.dropFirst().drop(while: isBlank)
        let body = bodyLines.isEmpty
            ? nil
            : joinedTranslatedThoughtLines(bodyLines, translations: translations)
        return RenderedThought(title: title, body: body)
    }

    return RenderedThought(
        title: nil,
        body: joinedTranslatedThoughtLines(trimmedLines, translations: translations)
    )
}

private nonisolated func joinedTranslatedThoughtLines(
    _ lines: some Collection<String>,
    translations: [String: AttributedString]
) -> AttributedString {
    var result = AttributedString()
    for (index, line) in lines.enumerated() {
        if index > 0 { result.append(AttributedString("\n")) }
        if let translated = translations[line] {
            result.append(normalizingTranslatedInlineCode(translated))
        } else {
            result.append(inlineMarkdown(line))
        }
    }
    return result
}

/// 行全体が単一の `**見出し**` であれば内側の文字列を返す。`**A** and **B**` のように途中に `**` を含む文は除外する。
nonisolated func extractThinkingHeading(_ line: String) -> String? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("**"),
          trimmed.hasSuffix("**"),
          trimmed.count > 4 else {
        return nil
    }
    let inner = String(trimmed.dropFirst(2).dropLast(2))
    guard !inner.contains("**") else { return nil }
    let trimmedInner = inner.trimmingCharacters(in: .whitespaces)
    return trimmedInner.isEmpty ? nil : trimmedInner
}

/// ヘッダー側で一律のウェイトを当てるため、タイトル文字列の `.stronglyEmphasized` 属性のみを外す（`.code` 等は維持）。
private nonisolated func strippingStrongEmphasis(_ attributed: AttributedString) -> AttributedString {
    var result = attributed
    for run in attributed.runs {
        guard var intent = run.inlinePresentationIntent, intent.contains(.stronglyEmphasized) else {
            continue
        }
        intent.remove(.stronglyEmphasized)
        result[run.range].inlinePresentationIntent = intent.isEmpty ? nil : intent
    }
    return result
}

/// 翻訳結果で `.code` ランの先頭・末尾に吸い込まれた空白から `.code` 属性を外し、
/// インラインコードの背景パディングが片側だけ広がるのを防ぐ。
nonisolated func normalizingTranslatedInlineCode(_ attributed: AttributedString) -> AttributedString {
    var result = attributed
    let codeRanges = attributed.runs.compactMap { run -> (Range<AttributedString.Index>, InlinePresentationIntent)? in
        guard let intent = run.inlinePresentationIntent, intent.contains(.code) else { return nil }
        return (run.range, intent)
    }

    for (range, intent) in codeRanges {
        let chars = result.characters
        var trimmedStart = range.lowerBound
        while trimmedStart < range.upperBound, chars[trimmedStart].isWhitespace {
            trimmedStart = chars.index(after: trimmedStart)
        }
        guard trimmedStart < range.upperBound else { continue }

        var trimmedEnd = range.upperBound
        while trimmedEnd > trimmedStart {
            let prev = chars.index(before: trimmedEnd)
            if chars[prev].isWhitespace {
                trimmedEnd = prev
            } else {
                break
            }
        }

        var withoutCode = intent
        withoutCode.remove(.code)
        let replacementIntent: InlinePresentationIntent? = withoutCode.isEmpty ? nil : withoutCode

        if trimmedStart > range.lowerBound {
            result[range.lowerBound..<trimmedStart].inlinePresentationIntent = replacementIntent
        }
        if trimmedEnd < range.upperBound {
            result[trimmedEnd..<range.upperBound].inlinePresentationIntent = replacementIntent
        }
    }
    return result
}

/// 思考ブロックの訳文をアプリ終了までメモリに保持するキャッシュ。
/// スクロールやセッション切り替えでビューが再生成されても、再翻訳とレイアウトシフトを防ぐ。
/// 各ブロックを個別の `@Observable` な `Entry` で管理することで、1 ブロックの翻訳完了時に
/// 他の無関係な `ThoughtBlockView` が再評価・Markdown 再パースされるのを防ぐ。
final class ThoughtTranslationCache {
    static let shared = ThoughtTranslationCache()

    @Observable
    final class Entry {
        private(set) var translations: [String: AttributedString] = [:]
        @ObservationIgnored private let text: String
        @ObservationIgnored private var cachedOriginal: RenderedThought?
        @ObservationIgnored private var cachedTranslated: RenderedThought?

        init(text: String) {
            self.text = text
        }

        var hasTranslations: Bool {
            !translations.isEmpty
        }

        func renderedThought(showsOriginal: Bool) -> RenderedThought {
            if showsOriginal || translations.isEmpty {
                if let cachedOriginal {
                    return cachedOriginal
                }
                let built = translatedThoughtParts(text, translations: [:])
                cachedOriginal = built
                return built
            }
            if let cachedTranslated {
                return cachedTranslated
            }
            let built = translatedThoughtParts(text, translations: translations)
            cachedTranslated = built
            return built
        }

        func updateTranslations(_ newTranslations: [String: AttributedString]) {
            guard newTranslations != translations else { return }
            cachedTranslated = nil
            translations = newTranslations
        }
    }

    private struct Key: Hashable {
        let text: String
        let strategy: ThoughtTranslationStrategy
        let targetLanguage: String
    }

    private var entries: [Key: Entry] = [:]

    func entry(
        for text: String,
        strategy: ThoughtTranslationStrategy,
        target: Locale.Language
    ) -> Entry {
        let key = Key(text: text, strategy: strategy, targetLanguage: target.minimalIdentifier)
        if let existing = entries[key] {
            return existing
        }
        let created = Entry(text: text)
        entries[key] = created
        return created
    }

    func translations(
        for text: String,
        strategy: ThoughtTranslationStrategy,
        target: Locale.Language
    ) -> [String: AttributedString]? {
        let key = Key(text: text, strategy: strategy, targetLanguage: target.minimalIdentifier)
        guard let existing = entries[key], !existing.translations.isEmpty else {
            return nil
        }
        return existing.translations
    }

    func store(
        _ translations: [String: AttributedString],
        for text: String,
        strategy: ThoughtTranslationStrategy,
        target: Locale.Language
    ) {
        guard !translations.isEmpty else { return }
        entry(for: text, strategy: strategy, target: target).updateTranslations(translations)
    }
}

/// 同じ `TranslationSession` を共有できる翻訳条件の組。
nonisolated struct ThoughtTranslationSessionKey: Hashable, Sendable {
    let source: Locale.Language
    let target: Locale.Language
    let strategy: ThoughtTranslationStrategy
}

/// 1 つの思考ブロックに対する翻訳リクエスト。
nonisolated struct ThoughtTranslationRequest: Hashable, Sendable {
    let text: String
    let source: Locale.Language
    let target: Locale.Language
    let strategy: ThoughtTranslationStrategy

    var sessionKey: ThoughtTranslationSessionKey {
        ThoughtTranslationSessionKey(source: source, target: target, strategy: strategy)
    }
}

/// 次の `.translationTask` 発火に使う `TranslationSession.Configuration` を返す。
/// SwiftUI の `.translationTask` は一度 `nil` にしても直前に実行した `Configuration` と等しい
/// （`version` まで同じ）値を渡すと再実行しないため、同条件の再実行では必ず `invalidate()` で `version` を進める。
nonisolated func nextTranslationConfiguration(
    for key: ThoughtTranslationSessionKey,
    previous: TranslationSession.Configuration?
) -> TranslationSession.Configuration {
    if var previous,
       previous.source == key.source,
       previous.target == key.target,
       previous.preferredStrategy == key.strategy.sessionStrategy {
        previous.invalidate()
        return previous
    }
    return TranslationSession.Configuration(
        source: key.source,
        target: key.target,
        preferredStrategy: key.strategy.sessionStrategy
    )
}

/// 思考ブロックの翻訳可否とリクエストの解決結果。
nonisolated enum ThoughtTranslationAvailability: Equatable, Sendable {
    case notNeeded
    case ready(ThoughtTranslationRequest)
    case downloadRequired(ThoughtTranslationRequest)
}

/// 思考ブロックの言語判定と言語データの利用可否を調べる（副作用: 言語データの状態取得）。
nonisolated func resolveThoughtTranslationAvailability(
    for text: String,
    strategy: ThoughtTranslationStrategy,
    target: Locale.Language = systemLanguage()
) async -> ThoughtTranslationAvailability {
    let source = await Task.detached(priority: .utility) {
        thoughtSourceLanguage(text, differentFrom: target)
    }.value
    guard !Task.isCancelled, let source else { return .notNeeded }
    let request = ThoughtTranslationRequest(
        text: text,
        source: source,
        target: target,
        strategy: strategy
    )
    let status = await LanguageAvailability(preferredStrategy: strategy.sessionStrategy)
        .status(from: source, to: target)
    guard !Task.isCancelled else { return .notNeeded }
    switch status {
    case .installed:
        return .ready(request)
    case .supported:
        return .downloadRequired(request)
    default:
        return .notNeeded
    }
}

/// ライブ受信したイベントバッチから、先読み翻訳の対象となる思考テキストを抽出する。
/// `session/load` の履歴リプレイ（`receivedAt == nil`）や未ロードセッションは除外する。
nonisolated struct ThoughtPretranslationTarget: Equatable, Sendable {
    let text: String
    let prioritize: Bool
}

nonisolated func liveThoughtPretranslationTargets(
    from batch: [ACPEventEnvelope],
    loadedSessionIds: Set<String>,
    activeSessionId: String?
) -> [ThoughtPretranslationTarget] {
    var targets: [ThoughtPretranslationTarget] = []
    var indexByText: [String: Int] = [:]
    for envelope in batch {
        guard case .sessionUpdate(let sessionId, let update, let receivedAt) = envelope.event,
              receivedAt != nil,
              loadedSessionIds.contains(sessionId),
              case .agentThoughtChunk(let chunk) = update,
              !chunk.isEmpty else {
            continue
        }
        let prioritize = sessionId == activeSessionId
        if let existingIndex = indexByText[chunk] {
            if prioritize && !targets[existingIndex].prioritize {
                targets[existingIndex] = ThoughtPretranslationTarget(text: chunk, prioritize: true)
            }
        } else {
            indexByText[chunk] = targets.count
            targets.append(ThoughtPretranslationTarget(text: chunk, prioritize: prioritize))
        }
    }
    return targets
}

/// `.translationTask` の実行を 1 セッションずつ直列化する純粋なキュー状態。
nonisolated struct ThoughtTranslationQueue: Equatable, Sendable {
    private(set) var pending: [ThoughtTranslationRequest] = []
    private(set) var activeKey: ThoughtTranslationSessionKey?
    private(set) var inFlight: ThoughtTranslationRequest?

    /// リクエストをキューへ積み、新たにセッションを開始すべきならそのキーを返す。
    /// `prioritize` が true の場合は先頭へ差し込む（既に待機中なら先頭へ繰り上げる）。
    mutating func enqueue(_ request: ThoughtTranslationRequest, prioritize: Bool = false) -> ThoughtTranslationSessionKey? {
        guard inFlight != request else { return nil }
        if let existingIndex = pending.firstIndex(of: request) {
            if prioritize && existingIndex > 0 {
                pending.remove(at: existingIndex)
                pending.insert(request, at: 0)
            }
            return nil
        }
        if prioritize {
            pending.insert(request, at: 0)
        } else {
            pending.append(request)
        }
        guard activeKey == nil else { return nil }
        activeKey = request.sessionKey
        return request.sessionKey
    }

    /// 実行中のセッションキーに一致する次のリクエストを取り出す。
    mutating func takeNext(for key: ThoughtTranslationSessionKey) -> ThoughtTranslationRequest? {
        guard activeKey == key else { return nil }
        guard let index = pending.firstIndex(where: { $0.sessionKey == key }) else {
            inFlight = nil
            return nil
        }
        let request = pending.remove(at: index)
        inFlight = request
        return request
    }

    /// 指定キーの未処理リクエストを取り除く（ダウンロード拒否などで連続失敗するのを防ぐ）。
    mutating func dropPending(for key: ThoughtTranslationSessionKey) {
        pending.removeAll { $0.sessionKey == key }
    }

    /// 現在のセッションを終了し、次に開始すべきセッションキーがあれば返す。
    mutating func finishSession(for key: ThoughtTranslationSessionKey) -> ThoughtTranslationSessionKey? {
        guard activeKey == key else { return nil }
        inFlight = nil
        guard let nextKey = pending.first?.sessionKey else {
            activeKey = nil
            return nil
        }
        activeKey = nextKey
        return nextKey
    }

    /// 指定条件のリクエストが実行中または待機中に存在するかを返す。
    /// `prioritize` が true で待機中に存在する場合は先頭へ繰り上げる。
    mutating func containsOrPromote(
        text: String,
        strategy: ThoughtTranslationStrategy,
        target: Locale.Language,
        prioritize: Bool
    ) -> Bool {
        if let inFlight,
           inFlight.text == text,
           inFlight.strategy == strategy,
           inFlight.target == target {
            return true
        }
        if let index = pending.firstIndex(where: {
            $0.text == text && $0.strategy == strategy && $0.target == target
        }) {
            if prioritize && index > 0 {
                let item = pending.remove(at: index)
                pending.insert(item, at: 0)
            }
            return true
        }
        return false
    }

    /// アタッチ先ビューが消えたときにキュー全体を初期化する。
    mutating func reset() {
        pending.removeAll()
        activeKey = nil
        inFlight = nil
    }
}

/// スクロールやセッション切替で消えない上位ビューに `.translationTask` を集約するためのコーディネータ。
/// `LazyVStack` 内のセルが disappear しても `TranslationSession` が無効化されないようにする。
@Observable
final class ThoughtTranslationCoordinator {
    let cache: ThoughtTranslationCache
    private(set) var configuration: TranslationSession.Configuration?

    private struct AvailabilityKey: Hashable {
        let text: String
        let strategy: ThoughtTranslationStrategy
        let targetLanguage: String
    }

    @ObservationIgnored private var queue = ThoughtTranslationQueue()
    @ObservationIgnored private var isAttached = false
    @ObservationIgnored private var lastConfiguration: TranslationSession.Configuration?
    @ObservationIgnored private var inFlightAvailabilityTasks: [AvailabilityKey: Task<ThoughtTranslationAvailability, Never>] = [:]

    init(cache: ThoughtTranslationCache = .shared) {
        self.cache = cache
    }

    /// `.translationTask` を付けた上位ビューの表示状態を反映する。
    func setAttached(_ attached: Bool) {
        isAttached = attached
        if !attached {
            queue.reset()
            configuration = nil
        } else if configuration == nil, let key = queue.activeKey {
            activateConfiguration(for: key)
        }
    }

    /// 未翻訳の思考ブロックを翻訳キューへ積む。
    func enqueue(_ request: ThoughtTranslationRequest, prioritize: Bool = false) {
        guard cache.translations(for: request.text, strategy: request.strategy, target: request.target) == nil else {
            return
        }
        guard let nextKey = queue.enqueue(request, prioritize: prioritize) else { return }
        if isAttached {
            activateConfiguration(for: nextKey)
        }
    }

    /// 思考ブロックの翻訳準備を行い、言語データが利用可能ならキューへ積む。
    /// ダウンロードが必要なときだけリクエストを返す（副作用: 言語データの状態取得）。
    func prepareTranslation(
        for text: String,
        strategy: ThoughtTranslationStrategy,
        target: Locale.Language = systemLanguage(),
        prioritize: Bool = true
    ) async -> ThoughtTranslationRequest? {
        guard !text.isEmpty,
              cache.translations(for: text, strategy: strategy, target: target) == nil else {
            return nil
        }
        if queue.containsOrPromote(text: text, strategy: strategy, target: target, prioritize: prioritize) {
            return nil
        }
        let availability = await sharedAvailability(for: text, strategy: strategy, target: target)
        guard !Task.isCancelled else { return nil }
        switch availability {
        case .ready(let request):
            enqueue(request, prioritize: prioritize)
            return nil
        case .downloadRequired(let request):
            return request
        case .notNeeded:
            return nil
        }
    }

    /// 言語データがインストール済みのときだけ、表示を待たずに思考ブロックを翻訳キューへ積む（副作用: 言語データの状態取得と非同期タスク起動）。
    func prefetchIfInstalled(
        text: String,
        strategy: ThoughtTranslationStrategy,
        target: Locale.Language = systemLanguage(),
        prioritize: Bool = false
    ) {
        guard !text.isEmpty,
              cache.translations(for: text, strategy: strategy, target: target) == nil else {
            return
        }
        if queue.containsOrPromote(text: text, strategy: strategy, target: target, prioritize: prioritize) {
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let availability = await self.sharedAvailability(for: text, strategy: strategy, target: target)
            guard case .ready(let request) = availability else { return }
            self.enqueue(request, prioritize: prioritize)
        }
    }

    private func sharedAvailability(
        for text: String,
        strategy: ThoughtTranslationStrategy,
        target: Locale.Language
    ) async -> ThoughtTranslationAvailability {
        let key = AvailabilityKey(text: text, strategy: strategy, targetLanguage: target.minimalIdentifier)
        if let existing = inFlightAvailabilityTasks[key] {
            return await existing.value
        }
        let task = Task {
            await resolveThoughtTranslationAvailability(for: text, strategy: strategy, target: target)
        }
        inFlightAvailabilityTasks[key] = task
        let result = await task.value
        inFlightAvailabilityTasks.removeValue(forKey: key)
        return result
    }

    /// 上位ビューの `.translationTask` から呼ばれ、同じ言語ペアの思考ブロックを順に翻訳する（副作用: 翻訳の実行）。
    /// `translate(batch:)` は書式付きの文字列を渡しても書式と `skipsTranslation` を無視するため、行ごとに訳す。
    func run(with session: TranslationSession) async {
        guard let activeKey = queue.activeKey else { return }
        while isAttached, !Task.isCancelled, let request = queue.takeNext(for: activeKey) {
            if cache.translations(for: request.text, strategy: request.strategy, target: request.target) != nil {
                continue
            }
            guard let translated = await translateLines(of: request.text, using: session) else {
                queue.dropPending(for: activeKey)
                break
            }
            cache.store(translated, for: request.text, strategy: request.strategy, target: request.target)
        }
        guard isAttached else {
            queue.reset()
            configuration = nil
            return
        }
        if let nextKey = queue.finishSession(for: activeKey) {
            activateConfiguration(for: nextKey)
        } else {
            configuration = nil
        }
    }

    private func translateLines(
        of text: String,
        using session: TranslationSession
    ) async -> [String: AttributedString]? {
        var translated: [String: AttributedString] = [:]
        var seen: Set<String> = []
        for line in thoughtLines(text) where seen.insert(line).inserted {
            guard isAttached, !Task.isCancelled else { return nil }
            do {
                translated[line] = try await session.translate(translationSource(line)).attributedTargetText
            } catch TranslationError.nothingToTranslate {
                continue
            } catch {
                return nil
            }
        }
        return translated
    }

    private func activateConfiguration(for key: ThoughtTranslationSessionKey) {
        let next = nextTranslationConfiguration(for: key, previous: lastConfiguration)
        lastConfiguration = next
        configuration = next
    }
}

/// `.translationTask` を独立したリーフビューに隔離し、`configuration` 変化で親ビュー全体が再評価されるのを防ぐ。
struct ThoughtTranslationHostView: View {
    let coordinator: ThoughtTranslationCoordinator

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { coordinator.setAttached(true) }
            .onDisappear { coordinator.setAttached(false) }
            .translationTask(coordinator.configuration) { session in
                await coordinator.run(with: session)
            }
    }
}

extension EnvironmentValues {
    @Entry var thoughtTranslationCoordinator: ThoughtTranslationCoordinator?
}
