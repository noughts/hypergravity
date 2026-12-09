import SwiftUI

struct QuotaIndicatorView: View {
    let usage: QuotaUsage
    var onOpenPopover: (() -> Void)? = nil

    @State private var isShowingPopover = false

    var body: some View {
        if let constrained = mostConstrainedQuotaBucket(in: usage) {
            Button {
                isShowingPopover.toggle()
            } label: {
                QuotaRingView(usedFraction: constrained.usedFraction)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Account Quota (\(constrained.usedPercent)% used)")
            .accessibilityLabel(Text("Account Quota"))
            .accessibilityValue(Text("\(constrained.usedPercent)% used"))
            .popover(isPresented: $isShowingPopover, arrowEdge: .top) {
                QuotaPopoverView(usage: usage)
            }
            .onChange(of: isShowingPopover) { _, isPresented in
                if isPresented {
                    onOpenPopover?()
                }
            }
        }
    }
}

struct QuotaRingView: View {
    let usedFraction: Double

    private var clampedFraction: Double {
        min(max(usedFraction, 0), 1)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.16), lineWidth: 2.5)
            if clampedFraction > 0 {
                Circle()
                    .trim(from: 0, to: clampedFraction)
                    .stroke(
                        quotaUsageColor(for: clampedFraction),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
    }
}

struct QuotaPopoverView: View {
    let usage: QuotaUsage
    var now: Date = Date()

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    private var showsGroupHeaders: Bool {
        usage.groups.count > 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(usage.groups.enumerated()), id: \.element.id) { index, group in
                if index > 0 {
                    Divider()
                }
                VStack(alignment: .leading, spacing: 10) {
                    if showsGroupHeaders {
                        Text(group.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(orderedQuotaBuckets(group.buckets)) { bucket in
                        QuotaBucketRow(
                            bucket: bucket,
                            now: now,
                            calendar: calendar,
                            locale: locale
                        )
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
    }
}

private struct QuotaBucketRow: View {
    let bucket: QuotaBucket
    let now: Date
    let calendar: Calendar
    let locale: Locale

    private var title: Text {
        switch bucket.window {
        case "5h":
            Text("5-Hour Limit")
        case "weekly":
            Text("Weekly Limit")
        default:
            Text(verbatim: bucket.name)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                title
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let resetTime = bucket.resetTime {
                        let formatted = formatQuotaResetTime(
                            resetTime,
                            now: now,
                            calendar: calendar,
                            locale: locale
                        )
                        Text("Resets \(formatted)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Text("\(bucket.usedPercent)%")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            QuotaProgressBar(usedFraction: bucket.usedFraction)
        }
    }
}

private struct QuotaProgressBar: View {
    let usedFraction: Double

    var body: some View {
        let clamped = min(max(usedFraction, 0), 1)
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.primary.opacity(0.14))
            GeometryReader { proxy in
                Capsule()
                    .fill(quotaUsageColor(for: clamped))
                    .frame(width: clamped > 0 ? max(proxy.size.width * clamped, 5) : 0)
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

private func quotaUsageColor(for usedFraction: Double) -> Color {
    if usedFraction >= 0.9 { return .red }
    if usedFraction >= 0.75 { return .orange }
    return .accentColor
}

// MARK: - Previews

#Preview("Quota Popover") {
    let now = ISO8601DateFormatter().date(from: "2026-12-10T05:15:00Z")!
    let usage = QuotaUsage(
        groups: [
            QuotaGroup(
                name: "Gemini Models",
                description: "Gemini 4 Neon, Gemini 4 Carbon",
                buckets: [
                    QuotaBucket(
                        id: "gemini-weekly",
                        name: "Weekly Limit Remaining",
                        window: "weekly",
                        remainingFraction: 0.58,
                        resetTime: ISO8601DateFormatter().date(from: "2026-12-15T14:35:41Z")
                    ),
                    QuotaBucket(
                        id: "gemini-5h",
                        name: "Five Hour Limit Remaining",
                        window: "5h",
                        remainingFraction: 0.95,
                        resetTime: ISO8601DateFormatter().date(from: "2026-12-10T09:20:00Z")
                    )
                ]
            ),
            QuotaGroup(
                name: "Claude and GPT models",
                description: "Claude Opus 5.5, Claude Sonnet 5.5",
                buckets: [
                    QuotaBucket(
                        id: "3p-weekly",
                        name: "Weekly Limit Remaining",
                        window: "weekly",
                        remainingFraction: 1.0,
                        resetTime: nil
                    ),
                    QuotaBucket(
                        id: "3p-5h",
                        name: "Five Hour Limit Remaining",
                        window: "5h",
                        remainingFraction: 1.0,
                        resetTime: nil
                    )
                ]
            )
        ]
    )
    QuotaPopoverView(usage: usage, now: now)
}

#Preview("Quota Rings") {
    HStack(spacing: 16) {
        QuotaRingView(usedFraction: 0.0)
        QuotaRingView(usedFraction: 0.27)
        QuotaRingView(usedFraction: 0.80)
        QuotaRingView(usedFraction: 0.95)
    }
    .padding(20)
}
