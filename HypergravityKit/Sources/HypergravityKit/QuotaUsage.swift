import Foundation

/// `agy usage --json` が返すアカウントクオータの 1 バケット（5 時間上限・週間上限など）。
nonisolated struct QuotaBucket: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let window: String
    /// 残り割合（0.0〜1.0）。
    let remainingFraction: Double
    let resetTime: Date?

    init(
        id: String,
        name: String,
        window: String,
        remainingFraction: Double,
        resetTime: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.window = window
        self.remainingFraction = min(max(remainingFraction, 0), 1)
        self.resetTime = resetTime
    }

    /// 消費済み割合（0.0〜1.0）。
    var usedFraction: Double {
        min(max(1.0 - remainingFraction, 0), 1)
    }

    /// 消費済みパーセンテージ（0〜100）。
    var usedPercent: Int {
        Int((usedFraction * 100.0).rounded())
    }
}

/// モデルグループ単位のクオータ情報（例: "Gemini Models", "Claude and GPT models"）。
nonisolated struct QuotaGroup: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let description: String?
    let buckets: [QuotaBucket]
}

/// アカウント全体のクオータ情報。
nonisolated struct QuotaUsage: Equatable, Sendable {
    let groups: [QuotaGroup]

    var allBuckets: [QuotaBucket] {
        groups.flatMap(\.buckets)
    }
}

/// 全バケットのうち最も逼迫している（残り割合が最小＝消費率が最大）バケットを返す。
nonisolated func mostConstrainedQuotaBucket(in usage: QuotaUsage) -> QuotaBucket? {
    usage.allBuckets.min { lhs, rhs in
        lhs.remainingFraction < rhs.remainingFraction
    }
}

/// 表示用にバケットを並び替える（5 時間上限 → 週間上限 → その他は元の順）。
nonisolated func orderedQuotaBuckets(_ buckets: [QuotaBucket]) -> [QuotaBucket] {
    buckets.enumerated().sorted { lhs, rhs in
        let lRank = quotaWindowSortRank(lhs.element.window)
        let rRank = quotaWindowSortRank(rhs.element.window)
        if lRank != rRank { return lRank < rRank }
        return lhs.offset < rhs.offset
    }.map(\.element)
}

private nonisolated func quotaWindowSortRank(_ window: String) -> Int {
    switch window {
    case "5h": return 0
    case "weekly": return 1
    default: return 2
    }
}

/// `agy usage --json` の標準出力をパースする。
nonisolated func parseAgyQuotaUsage(from stdout: String) -> QuotaUsage? {
    guard let data = stdout.data(using: .utf8),
          let decoded = try? JSONDecoder().decode(AgyUsageResponsePayload.self, from: data),
          let rawGroups = decoded.command?.data?.groups else {
        return nil
    }

    let groups: [QuotaGroup] = rawGroups.compactMap { rawGroup in
        let buckets: [QuotaBucket] = rawGroup.buckets.map { rawBucket in
            QuotaBucket(
                id: rawBucket.id,
                name: rawBucket.name,
                window: rawBucket.window,
                remainingFraction: rawBucket.remainingFraction,
                resetTime: rawBucket.resetTime.flatMap(parseQuotaISO8601Date)
            )
        }
        guard !buckets.isEmpty else { return nil }
        return QuotaGroup(
            name: rawGroup.name,
            description: rawGroup.description,
            buckets: buckets
        )
    }

    guard !groups.isEmpty else { return nil }
    return QuotaUsage(groups: groups)
}

nonisolated func parseQuotaISO8601Date(_ string: String) -> Date? {
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: trimmed) {
        return date
    }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: trimmed)
}

/// リセット時刻を短く表示するためのフォーマット（24 時間以内は時刻のみ、それ以降は時刻＋曜日）。
nonisolated func formatQuotaResetTime(
    _ resetTime: Date,
    now: Date = Date(),
    calendar: Calendar = .current,
    locale: Locale = .current
) -> String {
    let timeStyle = Date.FormatStyle(
        date: .omitted,
        time: .shortened,
        locale: locale,
        calendar: calendar,
        timeZone: calendar.timeZone
    )
    let timeText = resetTime.formatted(timeStyle)

    let remainingSeconds = resetTime.timeIntervalSince(now)
    if remainingSeconds < 24 * 60 * 60 {
        return timeText
    }

    let weekdayStyle = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        .weekday(.abbreviated)
    let weekdayText = resetTime.formatted(weekdayStyle)
    return "\(timeText) (\(weekdayText))"
}

/// 副作用: `agy usage --json` を実行して最新のクオータ情報を取得する。
nonisolated func fetchAgyQuotaUsage(executablePath: String) async -> QuotaUsage? {
    guard let output = try? await runProcess(
        executablePath: executablePath,
        arguments: ["usage", "--json"]
    ), output.status == 0 else {
        return nil
    }
    return parseAgyQuotaUsage(from: output.stdout)
}

// MARK: - Private JSON Decodable Payloads

private nonisolated struct AgyUsageResponsePayload: Decodable {
    let command: AgyUsageCommandPayload?
}

private nonisolated struct AgyUsageCommandPayload: Decodable {
    let name: String?
    let data: AgyUsageDataPayload?
}

private nonisolated struct AgyUsageDataPayload: Decodable {
    let groups: [AgyUsageGroupPayload]?
}

private nonisolated struct AgyUsageGroupPayload: Decodable {
    let name: String
    let description: String?
    let buckets: [AgyUsageBucketPayload]
}

private nonisolated struct AgyUsageBucketPayload: Decodable {
    let id: String
    let name: String
    let window: String
    let remainingFraction: Double
    let resetTime: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case window
        case remainingFraction = "remaining_fraction"
        case resetTime = "reset_time"
    }
}
