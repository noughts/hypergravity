import Foundation

// `transcript.jsonl` の最初のメッセージから最後のメッセージまでの経過時間を算出する。
// パースとフォーマットは純粋関数に分離し、ファイル I/O は境界関数に限定する。

// MARK: - Models

nonisolated struct SessionDurationSummary: Equatable, Sendable {
    let firstMessageAt: Date
    let lastMessageAt: Date

    var duration: TimeInterval {
        duration(isRunning: false, now: lastMessageAt)
    }

    func duration(isRunning: Bool, now: Date) -> TimeInterval {
        let end = isRunning ? max(lastMessageAt, now) : lastMessageAt
        return max(0, end.timeIntervalSince(firstMessageAt))
    }
}

// MARK: - Private Decodable Records

private nonisolated struct DurationTranscriptLineRecord: Decodable {
    let type: String?
    let createdAt: String?

    private enum CodingKeys: String, CodingKey {
        case type
        case createdAt = "created_at"
    }
}

// MARK: - Pure Functions

/// `transcript.jsonl` のテキストから、最初のメッセージ（`USER_INPUT` / `PLANNER_RESPONSE`）と
/// 最後のメッセージのタイムスタンプを抽出する。
nonisolated func parseSessionDuration(from text: String) -> SessionDurationSummary? {
    let decoder = JSONDecoder()
    let fractionalISO = ISO8601DateFormatter()
    fractionalISO.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let standardISO = ISO8601DateFormatter()
    standardISO.formatOptions = [.withInternetDateTime]

    var firstMessageAt: Date?
    var lastMessageAt: Date?

    text.enumerateLines { line, _ in
        guard line.contains("USER_INPUT") || line.contains("PLANNER_RESPONSE") else {
            return
        }

        guard let record = try? decoder.decode(DurationTranscriptLineRecord.self, from: Data(line.utf8)),
              record.type == "USER_INPUT" || record.type == "PLANNER_RESPONSE",
              let rawCreatedAt = record.createdAt,
              let date = parseTranscriptISO8601Date(
                  rawCreatedAt,
                  standard: standardISO,
                  fractional: fractionalISO
              ) else {
            return
        }

        firstMessageAt = min(firstMessageAt ?? date, date)
        lastMessageAt = max(lastMessageAt ?? date, date)
    }

    guard let firstMessageAt, let lastMessageAt else {
        return nil
    }
    return SessionDurationSummary(
        firstMessageAt: firstMessageAt,
        lastMessageAt: lastMessageAt
    )
}

private nonisolated func parseTranscriptISO8601Date(
    _ value: String,
    standard: ISO8601DateFormatter,
    fractional: ISO8601DateFormatter
) -> Date? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return fractional.date(from: trimmed) ?? standard.date(from: trimmed)
}

/// セッション全体の所要時間を簡潔な文字列にフォーマットする（例: `45s`, `12m 30s`, `1h 15m`, `1d 3h`）。
nonisolated func formatSessionDuration(_ seconds: TimeInterval) -> String {
    let totalSeconds = max(0, Int(seconds.rounded()))
    if totalSeconds < 60 {
        return "\(totalSeconds)s"
    }
    if totalSeconds < 3_600 {
        let minutes = totalSeconds / 60
        let remainingSeconds = totalSeconds % 60
        return remainingSeconds == 0 ? "\(minutes)m" : "\(minutes)m \(remainingSeconds)s"
    }
    if totalSeconds < 86_400 {
        let hours = totalSeconds / 3_600
        let remainingMinutes = (totalSeconds % 3_600) / 60
        return remainingMinutes == 0 ? "\(hours)h" : "\(hours)h \(remainingMinutes)m"
    }
    let days = totalSeconds / 86_400
    let remainingHours = (totalSeconds % 86_400) / 3_600
    return remainingHours == 0 ? "\(days)d" : "\(days)d \(remainingHours)h"
}

/// ツールチップ用に開始〜終了時刻の範囲テキストを生成する。
nonisolated func formatSessionDurationRange(
    firstMessageAt: Date,
    lastMessageAt: Date,
    isRunning: Bool,
    calendar: Calendar = .current,
    locale: Locale = .autoupdatingCurrent
) -> String {
    let dateTimeStyle = Date.FormatStyle(
        date: .abbreviated,
        time: .shortened,
        locale: locale,
        calendar: calendar,
        timeZone: calendar.timeZone
    )
    let startText = firstMessageAt.formatted(dateTimeStyle)

    if isRunning {
        return "\(startText) – …"
    }

    if calendar.isDate(firstMessageAt, inSameDayAs: lastMessageAt) {
        let timeOnlyStyle = Date.FormatStyle(
            date: .omitted,
            time: .shortened,
            locale: locale,
            calendar: calendar,
            timeZone: calendar.timeZone
        )
        return "\(startText) – \(lastMessageAt.formatted(timeOnlyStyle))"
    }

    return "\(startText) – \(lastMessageAt.formatted(dateTimeStyle))"
}

// MARK: - File System I/O Boundary

/// 副作用: 指定セッションの `transcript.jsonl` を読み込み、
/// 最初のメッセージから最後のメッセージまでの経過時間情報を返す。
nonisolated func loadSessionDuration(
    sessionId: String,
    brainDirectoryURL: URL = defaultAgyBrainDirectoryURL()
) -> SessionDurationSummary? {
    let trimmedId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedId.isEmpty else { return nil }

    let transcriptURL = agyTranscriptFileURL(
        sessionId: trimmedId,
        brainDirectoryURL: brainDirectoryURL
    )
    guard let text = try? String(contentsOf: transcriptURL, encoding: .utf8) else {
        return nil
    }
    return parseSessionDuration(from: text)
}
