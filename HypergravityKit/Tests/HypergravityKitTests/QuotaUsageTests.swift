import Foundation
import Testing
@testable import HypergravityKit

struct QuotaUsageTests {
    @Test func parsesAgyUsageJSONWithMultipleGroups() {
        let json = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "description": "Models within this group: Gemini 4 Neon",
                  "buckets": [
                    {
                      "id": "gemini-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 0.5796917080879211,
                      "reset_time": "2026-12-15T14:35:41Z"
                    },
                    {
                      "id": "gemini-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 0.9543480277061462,
                      "reset_time": "2026-12-10T01:06:26Z"
                    }
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    {
                      "id": "3p-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 1
                    },
                    {
                      "id": "3p-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 1
                    }
                  ]
                }
              ]
            }
          }
        }
        """

        let parsed = parseAgyQuotaUsage(from: json)
        #expect(parsed != nil)
        #expect(parsed?.groups.count == 2)

        let gemini = parsed?.groups[0]
        #expect(gemini?.name == "Gemini Models")
        #expect(gemini?.buckets.count == 2)
        #expect(gemini?.buckets[0].id == "gemini-weekly")
        #expect(gemini?.buckets[0].usedPercent == 42)
        #expect(gemini?.buckets[0].resetTime != nil)
        #expect(gemini?.buckets[1].id == "gemini-5h")
        #expect(gemini?.buckets[1].usedPercent == 5)

        let thirdParty = parsed?.groups[1]
        #expect(thirdParty?.name == "Claude and GPT models")
        #expect(thirdParty?.buckets[0].usedPercent == 0)
        #expect(thirdParty?.buckets[0].resetTime == nil)
    }

    @Test func returnsNilForInvalidOrEmptyAgyUsageJSON() {
        #expect(parseAgyQuotaUsage(from: "") == nil)
        #expect(parseAgyQuotaUsage(from: "not json") == nil)
        #expect(parseAgyQuotaUsage(from: #"{"command":{"name":"usage","data":{"groups":[]}}}"#) == nil)
        #expect(parseAgyQuotaUsage(from: #"{"command":{"name":"usage","data":{"groups":[{"name":"Empty","buckets":[]}]}}}"#) == nil)
    }

    @Test func clampsRemainingFractionBounds() {
        let over = QuotaBucket(id: "a", name: "A", window: "5h", remainingFraction: 1.5)
        #expect(over.remainingFraction == 1.0)
        #expect(over.usedFraction == 0.0)
        #expect(over.usedPercent == 0)

        let under = QuotaBucket(id: "b", name: "B", window: "weekly", remainingFraction: -0.2)
        #expect(under.remainingFraction == 0.0)
        #expect(under.usedFraction == 1.0)
        #expect(under.usedPercent == 100)
    }

    @Test func picksMostConstrainedBucketAcrossGroups() {
        let usage = QuotaUsage(groups: [
            QuotaGroup(name: "Gemini Models", description: nil, buckets: [
                QuotaBucket(id: "gemini-weekly", name: "Weekly", window: "weekly", remainingFraction: 0.73),
                QuotaBucket(id: "gemini-5h", name: "5h", window: "5h", remainingFraction: 0.95)
            ]),
            QuotaGroup(name: "Claude and GPT models", description: nil, buckets: [
                QuotaBucket(id: "3p-weekly", name: "Weekly", window: "weekly", remainingFraction: 0.40),
                QuotaBucket(id: "3p-5h", name: "5h", window: "5h", remainingFraction: 0.85)
            ])
        ])

        let constrained = mostConstrainedQuotaBucket(in: usage)
        #expect(constrained?.id == "3p-weekly")
        #expect(constrained?.usedPercent == 60)
    }

    @Test func ordersBucketsWithFiveHourBeforeWeekly() {
        let buckets = [
            QuotaBucket(id: "weekly", name: "Weekly", window: "weekly", remainingFraction: 0.6),
            QuotaBucket(id: "custom", name: "Custom", window: "monthly", remainingFraction: 0.8),
            QuotaBucket(id: "5h", name: "5h", window: "5h", remainingFraction: 0.9)
        ]

        let ordered = orderedQuotaBuckets(buckets)
        #expect(ordered.map(\.id) == ["5h", "weekly", "custom"])
    }

    @Test func formatsResetTimeWithin24HoursAsTimeOnly() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!

        let now = parseQuotaISO8601Date("2026-12-10T00:00:00Z")! // 09:00 JST
        let resetSoon = parseQuotaISO8601Date("2026-12-10T01:06:00Z")! // 10:06 JST

        let formatted = formatQuotaResetTime(
            resetSoon,
            now: now,
            calendar: calendar,
            locale: Locale(identifier: "ja_JP")
        )
        #expect(formatted == "10:06")
    }

    @Test func formatsResetTimeBeyond24HoursWithWeekday() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!

        let now = parseQuotaISO8601Date("2026-12-10T00:00:00Z")! // Thu 09:00 JST
        let resetLater = parseQuotaISO8601Date("2026-12-15T14:35:00Z")! // Tue 23:35 JST

        let jaFormatted = formatQuotaResetTime(
            resetLater,
            now: now,
            calendar: calendar,
            locale: Locale(identifier: "ja_JP")
        )
        #expect(jaFormatted == "23:35 (火)")

        let enFormatted = formatQuotaResetTime(
            resetLater,
            now: now,
            calendar: calendar,
            locale: Locale(identifier: "en_US")
        )
        #expect(enFormatted.contains("11:35"))
        #expect(enFormatted.contains("PM"))
        #expect(enFormatted.hasSuffix("(Tue)"))
    }
}
