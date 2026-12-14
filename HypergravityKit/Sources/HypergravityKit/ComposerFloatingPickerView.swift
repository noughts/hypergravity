import SwiftUI

nonisolated func clampedPickerIndex(_ index: Int, count: Int) -> Int {
    guard count > 0 else { return 0 }
    return min(max(index, 0), count - 1)
}

nonisolated func steppedPickerIndex(_ index: Int, delta: Int, count: Int) -> Int {
    guard count > 0 else { return 0 }
    let clamped = clampedPickerIndex(index, count: count)
    return (clamped + delta + count) % count
}

/// 入力欄の上に浮かぶ候補ピッカー共通のカード装飾。
struct ComposerFloatingPickerChrome<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        let containerShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content()
            .background(.regularMaterial, in: containerShape)
            .overlay(
                containerShape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 12, x: 0, y: 4)
    }
}

/// 入力欄のフローティングピッカー共通の縦スクロールリスト。
struct ComposerFloatingPickerList<Item: Identifiable, RowContent: View>: View {
    let items: [Item]
    let selectedIndex: Int
    let onSelect: (Item) -> Void
    let onHover: (Int) -> Void
    @ViewBuilder let rowContent: (Item) -> RowContent

    @State private var contentHeight: CGFloat = 0
    private let maxListHeight: CGFloat = 316

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Button {
                            onSelect(item)
                        } label: {
                            rowContent(item)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    index == selectedIndex ? Color.primary.opacity(0.09) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { isHovering in
                            if isHovering, index != selectedIndex {
                                onHover(index)
                            }
                        }
                        .id(item.id)
                    }
                }
                .padding(6)
                .onGeometryChange(for: CGFloat.self) { geo in
                    geo.size.height
                } action: { newHeight in
                    if abs(contentHeight - newHeight) > 0.5 {
                        contentHeight = newHeight
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: contentHeight > 0 ? min(contentHeight, maxListHeight) : min(CGFloat(items.count) * 32 + 12, maxListHeight))
            .onChange(of: selectedIndex) { _, newIndex in
                guard items.indices.contains(newIndex) else { return }
                proxy.scrollTo(items[newIndex].id)
            }
        }
    }
}
