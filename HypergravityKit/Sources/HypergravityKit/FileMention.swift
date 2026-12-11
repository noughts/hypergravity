import Foundation

nonisolated struct ActiveFileMention: Equatable, Sendable {
    let query: String
    let range: Range<String.Index>
}

nonisolated struct FileMentionCandidate: Identifiable, Equatable, Sendable {
    let relativePath: String
    let fileName: String
    let directoryPath: String
    let fileNameMatchedIndices: [Int]
    let directoryMatchedIndices: [Int]
    let score: Int

    var id: String { relativePath }
}

nonisolated struct FileMentionReplacement: Equatable, Sendable {
    let text: String
    let cursorOffset: Int
}

// MARK: - Pure Parsing & Replacement

/// 外部（`TextSelection` 等）から渡された `String.Index` を、`text` の現在のストレージ・エンコーディングで
/// 安全に利用できる文字境界の `String.Index` へ正規化する。
///
/// macOS の `TextField(..., selection:)` は AppKit (`NSTextView`) の UTF-16 ストレージ由来の
/// `String.Index` を返すことがあり、ネイティブ UTF-8 の `String` と直接比較・スライスすると、
/// エンコーディング不一致による `String index is out of bounds` や
/// `Range requires lowerBound <= upperBound` でクラッシュする。
nonisolated func normalizedStringIndex(
    _ index: String.Index,
    in text: String
) -> String.Index? {
    if index == text.startIndex {
        return text.startIndex
    }
    guard !text.isEmpty, index > text.startIndex else {
        return nil
    }

    let utf8Count = text.utf8.count
    let utf16Count = text.utf16.count

    if utf8Count == utf16Count {
        // ASCII のみ: UTF-8 長と UTF-16 長が一致するため、endIndex との比較だけで範囲内が保証される。
        guard index <= text.endIndex else { return nil }
        return index.samePosition(in: text.unicodeScalars)?.samePosition(in: text)
    }

    // 非 ASCII を含む場合: text のストレージが UTF-8 / UTF-16 のどちらであっても、
    // ネイティブ UTF-8 表現での endIndex（最大オフセット utf8Count）と比較する。
    let isNativeUTF8 = text.utf8.withContiguousStorageIfAvailable { _ in true } == true
    var contiguous = text
    if !isNativeUTF8 {
        contiguous.makeContiguousUTF8()
    }
    guard index <= contiguous.endIndex else {
        return nil
    }

    // raw offset が utf16Count を超えている場合、UTF-16 エンコードのインデックスなら範囲外になる。
    // 全文字が 2-byte UTF-8 / 1-unit UTF-16 の probe（長さ utf8Count）は
    // UTF-8 / UTF-16 どちらの解釈でも index を安全に受け入れられるため、ここでエンコーディングを判別する。
    let utf16Bound = contiguous.utf8.index(contiguous.utf8.startIndex, offsetBy: utf16Count)
    if index > utf16Bound {
        let probe = String(repeating: "\u{00A0}", count: utf8Count)
        let utf16Offset = index.utf16Offset(in: probe)
        let isUTF16Encoded = probe.utf8.index(probe.startIndex, offsetBy: utf16Offset) == index
        if isUTF16Encoded {
            return nil
        }
    }

    guard let scalarInContiguous = index.samePosition(in: contiguous.unicodeScalars),
          let charInContiguous = scalarInContiguous.samePosition(in: contiguous) else {
        return nil
    }

    if isNativeUTF8 {
        return charInContiguous
    }
    let offsetInUTF16 = charInContiguous.utf16Offset(in: contiguous)
    return text.utf16.index(text.utf16.startIndex, offsetBy: offsetInUTF16).samePosition(in: text)
}

/// 入力テキストのカーソル位置（省略時は末尾）直前にアクティブな `@` メンションがあれば抽出する。
/// `@` の直前が空白または先頭である場合のみ反応し、`user@example.com` 等は誤検知しない。
nonisolated func activeFileMention(
    in text: String,
    cursor: String.Index? = nil
) -> ActiveFileMention? {
    let endIndex = cursor.flatMap { normalizedStringIndex($0, in: text) } ?? text.endIndex
    var index = endIndex

    while index > text.startIndex {
        let prev = text.index(before: index)
        let ch = text[prev]
        if ch.isWhitespace {
            return nil
        }
        if ch == "@" {
            if prev == text.startIndex || text[text.index(before: prev)].isWhitespace {
                let queryStart = text.index(after: prev)
                let query = String(text[queryStart..<endIndex])
                return ActiveFileMention(query: query, range: prev..<endIndex)
            }
            return nil
        }
        index = prev
    }

    return nil
}

/// アクティブな `@query` を選択されたファイルパスで置換し、新しいテキストとカーソル文字位置を返す。
nonisolated func applyingFileMention(
    _ relativePath: String,
    replacing mention: ActiveFileMention,
    in text: String
) -> FileMentionReplacement {
    let needsQuotes = relativePath.contains(where: \.isWhitespace)
    let mentionToken = needsQuotes ? "@\"\(relativePath)\"" : "@\(relativePath)"
    let hasTrailingWhitespace = mention.range.upperBound < text.endIndex
        && text[mention.range.upperBound].isWhitespace
    let insertion = hasTrailingWhitespace ? mentionToken : "\(mentionToken) "

    var updated = text
    let prefixCount = text.distance(from: text.startIndex, to: mention.range.lowerBound)
    updated.replaceSubrange(mention.range, with: insertion)
    let cursorOffset = prefixCount + insertion.count
    return FileMentionReplacement(text: updated, cursorOffset: cursorOffset)
}

// MARK: - Precomputed Search Index

/// ワークスペースのファイル一覧から事前構築する検索用インデックス。
/// パス分割・ASCII バイト列・境界ボーナス・文字ビットマスク・空クエリ用候補を事前計算し、
/// キー入力ごとの検索コストを最小化する。
nonisolated struct FileMentionIndex: Sendable {
    static let empty = FileMentionIndex(paths: [])

    let id: UUID
    let isEmpty: Bool

    private let entries: [IndexedEntry]
    private let lowerPathBytes: [UInt8]
    private let bonusBytes: [UInt8]
    private let defaultCandidates: [FileMentionCandidate]

    private struct IndexedEntry: Sendable {
        let relativePath: String
        let pathLength: Int
        let fileNameLength: Int
        let pathOffset: Int
        let fileNameByteOffset: Int
        let pathCharMask: UInt64
        let fileNameCharMask: UInt64
        let isASCII: Bool
    }

    init(paths: [String], defaultLimit: Int = 64) {
        self.id = UUID()
        self.isEmpty = paths.isEmpty
        guard !paths.isEmpty else {
            self.entries = []
            self.lowerPathBytes = []
            self.bonusBytes = []
            self.defaultCandidates = []
            return
        }

        var entries: [IndexedEntry] = []
        entries.reserveCapacity(paths.count)

        var totalASCIIBytes = 0
        for path in paths {
            totalASCIIBytes += path.utf8.count
        }
        var lowerPathBytes: [UInt8] = []
        lowerPathBytes.reserveCapacity(totalASCIIBytes)
        var bonusBytes: [UInt8] = []
        bonusBytes.reserveCapacity(totalASCIIBytes)

        var depthBuckets: [[Int]] = []

        for (index, path) in paths.enumerated() {
            var isASCII = true
            var depth = 0
            var lastSlashByteOffset = -1
            var bytePos = 0
            for byte in path.utf8 {
                if byte >= 0x80 {
                    isASCII = false
                } else if byte == 0x2F { // '/'
                    depth += 1
                    lastSlashByteOffset = bytePos
                }
                bytePos &+= 1
            }

            if depth >= depthBuckets.count {
                depthBuckets.append(contentsOf: repeatElement([], count: depth - depthBuckets.count + 1))
            }
            depthBuckets[depth].append(index)

            if isASCII {
                let pathOffset = lowerPathBytes.count
                let pathLength = bytePos
                let fileNameByteOffset = lastSlashByteOffset >= 0 ? (lastSlashByteOffset + 1) : 0
                let fileNameLength = pathLength - fileNameByteOffset

                var pathMask: UInt64 = 0
                var fileNameMask: UInt64 = 0
                var prevByte: UInt8 = 0
                var pos = 0

                for byte in path.utf8 {
                    let lower = asciiLowercase(byte)
                    lowerPathBytes.append(lower)

                    let bonus: UInt8
                    if pos == 0 {
                        bonus = 24
                    } else if prevByte == 0x2F { // '/'
                        bonus = 22
                    } else if prevByte == 0x2D || prevByte == 0x5F || prevByte == 0x2E || prevByte == 0x20 {
                        // '-', '_', '.', ' '
                        bonus = 16
                    } else if isASCIILowercase(prevByte) && isASCIIUppercase(byte) {
                        bonus = 16
                    } else {
                        bonus = 0
                    }
                    bonusBytes.append(bonus)

                    let bit = asciiCharBit(lower)
                    pathMask |= bit
                    if pos >= fileNameByteOffset {
                        fileNameMask |= bit
                    }

                    prevByte = byte
                    pos &+= 1
                }

                entries.append(
                    IndexedEntry(
                        relativePath: path,
                        pathLength: pathLength,
                        fileNameLength: fileNameLength,
                        pathOffset: pathOffset,
                        fileNameByteOffset: fileNameByteOffset,
                        pathCharMask: pathMask,
                        fileNameCharMask: fileNameMask,
                        isASCII: true
                    )
                )
            } else {
                let (_, fileName) = splitRelativePath(path)
                entries.append(
                    IndexedEntry(
                        relativePath: path,
                        pathLength: path.count,
                        fileNameLength: fileName.count,
                        pathOffset: -1,
                        fileNameByteOffset: 0,
                        pathCharMask: 0,
                        fileNameCharMask: 0,
                        isASCII: false
                    )
                )
            }
        }

        // 空クエリ表示用の上位候補を浅い階層から順に構築（全件ソートを回避）
        var defaultCandidates: [FileMentionCandidate] = []
        defaultCandidates.reserveCapacity(min(defaultLimit, entries.count))
        for bucket in depthBuckets where !bucket.isEmpty {
            let sortedIndices = bucket.sorted { lhs, rhs in
                entries[lhs].relativePath.localizedStandardCompare(entries[rhs].relativePath) == .orderedAscending
            }
            for entryIndex in sortedIndices {
                let path = entries[entryIndex].relativePath
                let (dir, name) = splitRelativePath(path)
                defaultCandidates.append(
                    FileMentionCandidate(
                        relativePath: path,
                        fileName: name,
                        directoryPath: dir,
                        fileNameMatchedIndices: [],
                        directoryMatchedIndices: [],
                        score: 0
                    )
                )
                if defaultCandidates.count >= defaultLimit {
                    break
                }
            }
            if defaultCandidates.count >= defaultLimit {
                break
            }
        }

        self.entries = entries
        self.lowerPathBytes = lowerPathBytes
        self.bonusBytes = bonusBytes
        self.defaultCandidates = defaultCandidates
    }

    /// 空クエリ時のデフォルト候補を O(limit) で返す。
    private func initialCandidates(limit: Int) -> [FileMentionCandidate] {
        guard limit > 0, !entries.isEmpty else { return [] }
        if limit <= defaultCandidates.count || entries.count <= defaultCandidates.count {
            return Array(defaultCandidates.prefix(limit))
        }
        return entries
            .sorted { lhs, rhs in
                let lhsDepth = lhs.relativePath.count { $0 == "/" }
                let rhsDepth = rhs.relativePath.count { $0 == "/" }
                if lhsDepth != rhsDepth { return lhsDepth < rhsDepth }
                return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
            }
            .prefix(limit)
            .map { entry in
                let (dir, name) = splitRelativePath(entry.relativePath)
                return FileMentionCandidate(
                    relativePath: entry.relativePath,
                    fileName: name,
                    directoryPath: dir,
                    fileNameMatchedIndices: [],
                    directoryMatchedIndices: [],
                    score: 0
                )
            }
    }

    /// インデックスに対してクエリをファジー検索し、上位 `limit` 件をスコア順で返す。
    func matchCandidates(query: String, limit: Int = 30) -> [FileMentionCandidate] {
        guard limit > 0, !entries.isEmpty else { return [] }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedQuery.isEmpty {
            return initialCandidates(limit: limit)
        }

        let isQueryASCII = trimmedQuery.utf8.allSatisfy { $0 < 0x80 }
        let queryBytes: [UInt8]
        let queryMask: UInt64
        let queryHasSlash: Bool

        if isQueryASCII {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(trimmedQuery.utf8.count)
            var mask: UInt64 = 0
            var hasSlash = false
            for byte in trimmedQuery.utf8 {
                let lower = asciiLowercase(byte)
                bytes.append(lower)
                mask |= asciiCharBit(lower)
                if lower == 0x2F { hasSlash = true }
            }
            queryBytes = bytes
            queryMask = mask
            queryHasSlash = hasSlash
        } else {
            queryBytes = []
            queryMask = 0
            queryHasSlash = trimmedQuery.contains("/")
        }

        var lazyQueryChars: [Character]?
        func getQueryChars() -> [Character] {
            if let existing = lazyQueryChars { return existing }
            let chars = Array(trimmedQuery.lowercased())
            lazyQueryChars = chars
            return chars
        }

        struct RankedMatch {
            let entryIndex: Int
            let score: Int
            let matchedFileNameOnly: Bool
        }

        var topMatches: [RankedMatch] = []
        topMatches.reserveCapacity(min(limit, entries.count))

        func isBetter(_ lhs: RankedMatch, than rhs: RankedMatch) -> Bool {
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let lhsEntry = entries[lhs.entryIndex]
            let rhsEntry = entries[rhs.entryIndex]
            if lhsEntry.fileNameLength != rhsEntry.fileNameLength {
                return lhsEntry.fileNameLength < rhsEntry.fileNameLength
            }
            if lhsEntry.pathLength != rhsEntry.pathLength {
                return lhsEntry.pathLength < rhsEntry.pathLength
            }
            return lhsEntry.relativePath.localizedStandardCompare(rhsEntry.relativePath) == .orderedAscending
        }

        func insertTopMatch(_ candidate: RankedMatch) {
            if topMatches.count == limit, let worst = topMatches.last {
                if candidate.score < worst.score {
                    return
                }
                if !isBetter(candidate, than: worst) {
                    return
                }
                topMatches.removeLast()
            }
            var insertIdx = topMatches.count
            while insertIdx > 0 && isBetter(candidate, than: topMatches[insertIdx - 1]) {
                insertIdx -= 1
            }
            topMatches.insert(candidate, at: insertIdx)
        }

        // 再利用する DP 2行バッファ（ヒープアロケーションを全件スキャン通じて最小化）
        var dpPrev = [Int](repeating: 0, count: 256)
        var dpCurr = [Int](repeating: 0, count: 256)

        let queryLen = isQueryASCII ? queryBytes.count : getQueryChars().count
        let pathMaxPossibleScore = 44 + max(0, queryLen - 1) * 50

        lowerPathBytes.withUnsafeBufferPointer { pathBuf in
            bonusBytes.withUnsafeBufferPointer { bonusBuf in
                queryBytes.withUnsafeBufferPointer { queryBuf in
                    let pathBase = pathBuf.baseAddress
                    let bonusBase = bonusBuf.baseAddress
                    let queryBase = queryBuf.baseAddress

                    // Pass 1: `!queryHasSlash` のときはファイル名一致を優先スキャン（+200 ボーナス）
                    // ファイル名一致だけで上位 limit 件が埋まり、path 一致の理論上限スコアを上回れば Pass 2 を完全に省略できる。
                    var pendingPathEntries: [Int] = []
                    if !queryHasSlash {
                        pendingPathEntries.reserveCapacity(entries.count)
                        for entryIndex in entries.indices {
                            let entry = entries[entryIndex]
                            if isQueryASCII && entry.isASCII, let pathBase, let bonusBase, let queryBase {
                                if (entry.pathCharMask & queryMask) != queryMask {
                                    continue
                                }
                                if (entry.fileNameCharMask & queryMask) == queryMask,
                                   let nameResult = bestASCIIFuzzyScore(
                                       query: queryBase,
                                       queryLength: queryLen,
                                       target: pathBase.advanced(by: entry.pathOffset + entry.fileNameByteOffset),
                                       bonus: bonusBase.advanced(by: entry.pathOffset + entry.fileNameByteOffset),
                                       length: entry.fileNameLength,
                                       dpPrev: &dpPrev,
                                       dpCurr: &dpCurr
                                   ) {
                                    let score = nameResult.score + 200 - min(entry.pathLength, 100) / 4
                                    insertTopMatch(
                                        RankedMatch(
                                            entryIndex: entryIndex,
                                            score: score,
                                            matchedFileNameOnly: true
                                        )
                                    )
                                    continue
                                }
                                pendingPathEntries.append(entryIndex)
                            } else {
                                let queryChars = getQueryChars()
                                let (_, fileName) = splitRelativePath(entry.relativePath)
                                if let nameMatch = bestFuzzyMatch(queryChars: queryChars, target: fileName) {
                                    let score = nameMatch.score + 200 - min(entry.pathLength, 100) / 4
                                    insertTopMatch(
                                        RankedMatch(
                                            entryIndex: entryIndex,
                                            score: score,
                                            matchedFileNameOnly: true
                                        )
                                    )
                                    continue
                                }
                                pendingPathEntries.append(entryIndex)
                            }
                        }
                    }

                    // Pass 2: フルパス一致（理論上限スコアが現在の最下位スコア未満なら完全スキップ）
                    let shouldSkipPathPass = !queryHasSlash
                        && topMatches.count == limit
                        && (topMatches.last?.score ?? Int.min) > pathMaxPossibleScore

                    if !shouldSkipPathPass {
                        func scanPathEntries<S: Sequence>(_ indices: S) where S.Element == Int {
                            for entryIndex in indices {
                                let entry = entries[entryIndex]
                                if isQueryASCII && entry.isASCII, let pathBase, let bonusBase, let queryBase {
                                    if queryHasSlash && (entry.pathCharMask & queryMask) != queryMask {
                                        continue
                                    }
                                    if let pathResult = bestASCIIFuzzyScore(
                                           query: queryBase,
                                           queryLength: queryLen,
                                           target: pathBase.advanced(by: entry.pathOffset),
                                           bonus: bonusBase.advanced(by: entry.pathOffset),
                                           length: entry.pathLength,
                                           dpPrev: &dpPrev,
                                           dpCurr: &dpCurr
                                       ) {
                                        let hasFileNameMatch = pathResult.bestEndIdx >= entry.fileNameByteOffset
                                        let score = pathResult.score + (hasFileNameMatch ? 20 : 0)
                                        insertTopMatch(
                                            RankedMatch(
                                                entryIndex: entryIndex,
                                                score: score,
                                                matchedFileNameOnly: false
                                            )
                                        )
                                    }
                                } else {
                                    let queryChars = getQueryChars()
                                    if let pathMatch = bestFuzzyMatch(queryChars: queryChars, target: entry.relativePath) {
                                        let (dir, _) = splitRelativePath(entry.relativePath)
                                        let fileNameOffset = dir.isEmpty ? 0 : dir.count + 1
                                        let hasFileNameMatch = (pathMatch.indices.last ?? -1) >= fileNameOffset
                                        let score = pathMatch.score + (hasFileNameMatch ? 20 : 0)
                                        insertTopMatch(
                                            RankedMatch(
                                                entryIndex: entryIndex,
                                                score: score,
                                                matchedFileNameOnly: false
                                            )
                                        )
                                    }
                                }
                            }
                        }

                        if queryHasSlash {
                            scanPathEntries(entries.indices)
                        } else {
                            scanPathEntries(pendingPathEntries)
                        }
                    }
                }
            }
        }

        // 上位 limit 件（最大 30 件）だけ既存の bestFuzzyMatch でハイライト用インデックスを復元する
        let queryChars = getQueryChars()
        var candidates: [FileMentionCandidate] = []
        candidates.reserveCapacity(topMatches.count)

        for match in topMatches {
            let path = entries[match.entryIndex].relativePath
            let (directoryPath, fileName) = splitRelativePath(path)

            let fileNameIndices: [Int]
            let directoryIndices: [Int]
            if match.matchedFileNameOnly {
                fileNameIndices = bestFuzzyMatch(queryChars: queryChars, target: fileName)?.indices ?? []
                directoryIndices = []
            } else {
                let pathIndices = bestFuzzyMatch(queryChars: queryChars, target: path)?.indices ?? []
                let dirCount = directoryPath.count
                let fileNameOffset = directoryPath.isEmpty ? 0 : dirCount + 1
                var dirIdx: [Int] = []
                var nameIdx: [Int] = []
                for idx in pathIndices {
                    if !directoryPath.isEmpty && idx < dirCount {
                        dirIdx.append(idx)
                    } else if idx >= fileNameOffset {
                        nameIdx.append(idx - fileNameOffset)
                    }
                }
                fileNameIndices = nameIdx
                directoryIndices = dirIdx
            }

            candidates.append(
                FileMentionCandidate(
                    relativePath: path,
                    fileName: fileName,
                    directoryPath: directoryPath,
                    fileNameMatchedIndices: fileNameIndices,
                    directoryMatchedIndices: directoryIndices,
                    score: match.score
                )
            )
        }

        return candidates
    }
}

// MARK: - Pure Fuzzy Matching

/// ワークスペース内の相対パス一覧をクエリでファジー検索・スコア順に並べて返す。
nonisolated func matchFileMentionCandidates(
    query: String,
    paths: [String],
    limit: Int = 30
) -> [FileMentionCandidate] {
    guard limit > 0, !paths.isEmpty else { return [] }
    return FileMentionIndex(paths: paths, defaultLimit: max(limit, 64))
        .matchCandidates(query: query, limit: limit)
}

@inline(__always)
private nonisolated func asciiLowercase(_ byte: UInt8) -> UInt8 {
    (byte >= 0x41 && byte <= 0x5A) ? (byte &+ 32) : byte
}

@inline(__always)
private nonisolated func isASCIILowercase(_ byte: UInt8) -> Bool {
    byte >= 0x61 && byte <= 0x7A
}

@inline(__always)
private nonisolated func isASCIIUppercase(_ byte: UInt8) -> Bool {
    byte >= 0x41 && byte <= 0x5A
}

@inline(__always)
private nonisolated func asciiCharBit(_ lowerByte: UInt8) -> UInt64 {
    if lowerByte >= 0x61 && lowerByte <= 0x7A {
        return UInt64(1) &<< UInt64(lowerByte &- 0x61)
    }
    if lowerByte >= 0x30 && lowerByte <= 0x39 {
        return UInt64(1) &<< UInt64(26 &+ (lowerByte &- 0x30))
    }
    switch lowerByte {
    case 0x2F: return UInt64(1) &<< 36 // '/'
    case 0x2E: return UInt64(1) &<< 37 // '.'
    case 0x2D: return UInt64(1) &<< 38 // '-'
    case 0x5F: return UInt64(1) &<< 39 // '_'
    case 0x20: return UInt64(1) &<< 40 // ' '
    default:
        return UInt64(1) &<< UInt64(41 &+ (lowerByte & 15))
    }
}

private nonisolated struct ASCIIFuzzyScoreResult {
    let score: Int
    let bestEndIdx: Int
}

/// ASCII バイト列に対して最適部分列マッチのスコアと終端位置のみを計算する（ゼロアロケーション）。
private nonisolated func bestASCIIFuzzyScore(
    query: UnsafePointer<UInt8>,
    queryLength m: Int,
    target: UnsafePointer<UInt8>,
    bonus: UnsafePointer<UInt8>,
    length n: Int,
    dpPrev: inout [Int],
    dpCurr: inout [Int]
) -> ASCIIFuzzyScoreResult? {
    guard m > 0, n >= m else { return nil }

    // 1文字クエリの高速パス（DP 不要）
    if m == 1 {
        let q0 = query[0]
        var bestScore = Int.min
        var bestIdx = -1
        var j = 0
        while j < n {
            if target[j] == q0 {
                let posBonus = j == 0 ? 24 : Int(bonus[j])
                let s = posBonus &- j
                if s > bestScore {
                    bestScore = s
                    bestIdx = j
                }
            }
            j &+= 1
        }
        guard bestIdx >= 0 else { return nil }
        return ASCIIFuzzyScoreResult(score: bestScore &- (n &- 1) / 3, bestEndIdx: bestIdx)
    }

    // ゼロアロケーション部分列チェック＋最初の出現位置を同時に記録
    var qIdx = 0
    var qByte = query[0]
    var firstMatchPos = -1
    var jScan = 0
    while jScan < n {
        if target[jScan] == qByte {
            if qIdx == 0 {
                firstMatchPos = jScan
            }
            qIdx &+= 1
            if qIdx == m { break }
            qByte = query[qIdx]
        }
        jScan &+= 1
    }
    guard qIdx == m else { return nil }

    // 最後の文字の最終出現位置（DP の終端を絞り込む）
    let qLast = query[m &- 1]
    var lastMatchPos = n &- 1
    while lastMatchPos >= jScan && target[lastMatchPos] != qLast {
        lastMatchPos &-= 1
    }

    if dpPrev.count < n {
        let newCap = max(n, 256)
        dpPrev = [Int](repeating: 0, count: newCap)
        dpCurr = [Int](repeating: 0, count: newCap)
    }

    let negInf = Int.min / 4
    let windowEnd = lastMatchPos &+ 1

    let result: ASCIIFuzzyScoreResult? = dpPrev.withUnsafeMutableBufferPointer { prevBuf in
        dpCurr.withUnsafeMutableBufferPointer { currBuf in
            guard var prevPtr = prevBuf.baseAddress,
                  var currPtr = currBuf.baseAddress else {
                return nil
            }

            let q0 = query[0]
            var j = firstMatchPos
            while j < windowEnd {
                if target[j] == q0 {
                    let posBonus = j == 0 ? 24 : Int(bonus[j])
                    prevPtr[j] = posBonus &- j
                } else {
                    prevPtr[j] = negInf
                }
                j &+= 1
            }

            var rowStart = firstMatchPos
            var i = 1
            while i < m {
                let qc = query[i]
                let nextRowStart = rowStart &+ 1
                var bestPrevNonAdjScore = negInf

                // nextRowStart の手前（rowStart）までは参照されないので初期化不要だが、
                // j == nextRowStart で prevPtr[j - 1] (== prevPtr[rowStart]) を読む。
                // currPtr[nextRowStart..<windowEnd] を計算する。
                var firstHitInRow = -1
                var col = nextRowStart
                while col < windowEnd {
                    if col >= rowStart &+ 2 {
                        let candidateIdx = col &- 2
                        let candidateScore = prevPtr[candidateIdx]
                        if candidateScore > negInf {
                            let adjusted = candidateScore &+ candidateIdx
                            if adjusted > bestPrevNonAdjScore {
                                bestPrevNonAdjScore = adjusted
                            }
                        }
                    }

                    if target[col] != qc {
                        currPtr[col] = negInf
                        col &+= 1
                        continue
                    }

                    let posBonus = Int(bonus[col])
                    var bestScore = negInf

                    let adjScore = prevPtr[col &- 1]
                    if adjScore > negInf {
                        bestScore = adjScore &+ 28 &+ posBonus
                    }

                    if bestPrevNonAdjScore > negInf {
                        let nonAdj = bestPrevNonAdjScore &- col &+ posBonus
                        if nonAdj > bestScore {
                            bestScore = nonAdj
                        }
                    }

                    currPtr[col] = bestScore
                    if firstHitInRow < 0 && bestScore > negInf {
                        firstHitInRow = col
                    }
                    col &+= 1
                }

                guard firstHitInRow >= 0 else { return nil }
                rowStart = firstHitInRow
                swap(&prevPtr, &currPtr)
                i &+= 1
            }

            var bestEndIdx = -1
            var bestFinalScore = negInf
            var endJ = rowStart
            while endJ < windowEnd {
                let s = prevPtr[endJ]
                if s > bestFinalScore {
                    bestFinalScore = s
                    bestEndIdx = endJ
                }
                endJ &+= 1
            }

            guard bestEndIdx >= 0 else { return nil }
            let finalScore = bestFinalScore &- (n &- m) / 3
            return ASCIIFuzzyScoreResult(score: finalScore, bestEndIdx: bestEndIdx)
        }
    }

    return result
}

private nonisolated struct FuzzyMatchResult {
    let score: Int
    let indices: [Int]
}

private nonisolated func splitRelativePath(_ relativePath: String) -> (directory: String, fileName: String) {
    guard let slashIndex = relativePath.lastIndex(of: "/") else {
        return ("", relativePath)
    }
    let dir = String(relativePath[..<slashIndex])
    let name = String(relativePath[relativePath.index(after: slashIndex)...])
    return (dir, name)
}

/// ターゲット文字列に対するクエリの最適部分列マッチ（境界・連続一致優先）を計算する。
private nonisolated func bestFuzzyMatch(queryChars: [Character], target: String) -> FuzzyMatchResult? {
    let m = queryChars.count
    guard m > 0 else { return nil }

    // ゼロアロケーションの事前チェック: 部分列として一致しなければ即座に弾く
    var qIdx = 0
    for ch in target {
        let lower = ch.isASCII ? Character(ch.lowercased()) : (ch.lowercased().first ?? ch)
        if lower == queryChars[qIdx] {
            qIdx += 1
            if qIdx == m { break }
        }
    }
    guard qIdx == m else { return nil }

    let origChars = Array(target)
    let n = origChars.count
    guard n >= m else { return nil }

    let lowerChars = origChars.map { $0.lowercased().first ?? $0 }

    // 各文字位置の境界ボーナスを事前計算
    var positionBonus = [Int](repeating: 0, count: n)
    for j in 0..<n {
        if j == 0 {
            positionBonus[j] = 24
        } else {
            let prev = origChars[j - 1]
            let curr = origChars[j]
            if prev == "/" {
                positionBonus[j] = 22
            } else if prev == "-" || prev == "_" || prev == "." || prev == " " {
                positionBonus[j] = 16
            } else if prev.isLowercase && curr.isUppercase {
                positionBonus[j] = 16
            }
        }
    }

    let negInf = Int.min / 4
    // dp[i * n + j]: queryChars[0...i] を lowerChars[0...j] で lowerChars[j] を末尾として一致させた最大スコア
    var dp = [Int](repeating: negInf, count: m * n)
    var parent = [Int](repeating: -1, count: m * n)

    for j in 0..<n where lowerChars[j] == queryChars[0] {
        dp[j] = positionBonus[j] - j
    }

    if m > 1 {
        for i in 1..<m {
            let prevRowOffset = (i - 1) * n
            let currRowOffset = i * n
            let qc = queryChars[i]

            var bestPrevNonAdjScore = negInf
            var bestPrevNonAdjIdx = -1

            for j in i..<n {
                // j - 2 以前からの遷移候補を更新
                if j >= 2 {
                    let candidateIdx = j - 2
                    let candidateScore = dp[prevRowOffset + candidateIdx]
                    if candidateScore > negInf {
                        // 距離ペナルティを考慮しつつベストを更新
                        let adjusted = candidateScore + candidateIdx
                        if adjusted > bestPrevNonAdjScore {
                            bestPrevNonAdjScore = adjusted
                            bestPrevNonAdjIdx = candidateIdx
                        }
                    }
                }

                guard lowerChars[j] == qc else { continue }

                var bestScore = negInf
                var bestParent = -1

                // 連続一致 (j - 1 -> j)
                let adjScore = dp[prevRowOffset + (j - 1)]
                if adjScore > negInf {
                    let score = adjScore + 28 + positionBonus[j]
                    bestScore = score
                    bestParent = j - 1
                }

                // 非連続一致 (k <= j - 2 -> j)
                if bestPrevNonAdjIdx >= 0 {
                    let score = bestPrevNonAdjScore - j + positionBonus[j]
                    if score > bestScore {
                        bestScore = score
                        bestParent = bestPrevNonAdjIdx
                    }
                }

                if bestParent >= 0 {
                    dp[currRowOffset + j] = bestScore
                    parent[currRowOffset + j] = bestParent
                }
            }
        }
    }

    let lastRowOffset = (m - 1) * n
    var bestEndIdx = -1
    var bestFinalScore = negInf
    for j in (m - 1)..<n {
        let s = dp[lastRowOffset + j]
        if s > bestFinalScore {
            bestFinalScore = s
            bestEndIdx = j
        }
    }

    guard bestEndIdx >= 0 else { return nil }

    var indices = [Int](repeating: 0, count: m)
    var curr = bestEndIdx
    for i in stride(from: m - 1, through: 0, by: -1) {
        indices[i] = curr
        curr = parent[i * n + curr]
    }

    // ターゲットが短いほどわずかに優遇
    let finalScore = bestFinalScore - (n - m) / 3
    return FuzzyMatchResult(score: finalScore, indices: indices)
}

// MARK: - Git / Filesystem Listing

/// `git ls-files --cached --others --exclude-standard -z` の出力を相対パス配列にパースする。
nonisolated func parseGitLsFilesZ(_ output: String) -> [String] {
    guard !output.isEmpty else { return [] }
    var seen: Set<String> = []
    var result: [String] = []
    for token in output.split(separator: "\0", omittingEmptySubsequences: true) {
        let path = String(token)
        if seen.insert(path).inserted {
            result.append(path)
        }
    }
    return result
}

private nonisolated let excludedWalkDirectoryNames: Set<String> = [
    ".git", ".build", ".swiftpm", "node_modules", "DerivedData", "Pods", "build", ".next", "dist"
]

/// 副作用: ワークスペース配下のファイル一覧（相対パス）を取得する。
/// Git リポジトリなら `.gitignore` を尊重する `git ls-files` を使い、そうでなければディレクトリを走査する。
nonisolated func listWorkspaceFiles(in directoryPath: String, maxFiles: Int = 20_000) async -> [String] {
    guard !directoryPath.isEmpty else { return [] }

    if let gitOutput = try? await runProcess(
        executablePath: "/usr/bin/git",
        arguments: ["-C", directoryPath, "ls-files", "--cached", "--others", "--exclude-standard", "-z"]
    ), gitOutput.status == 0 {
        let files = parseGitLsFilesZ(gitOutput.stdout)
        if files.count > maxFiles {
            return Array(files.prefix(maxFiles))
        }
        return files
    }

    return await Task.detached(priority: .userInitiated) {
        walkWorkspaceFiles(in: directoryPath, maxFiles: maxFiles)
    }.value
}

private nonisolated func walkWorkspaceFiles(in directoryPath: String, maxFiles: Int) -> [String] {
    let rootURL = URL(fileURLWithPath: directoryPath).standardizedFileURL
    let rootPath = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
    guard let enumerator = FileManager.default.enumerator(
        at: rootURL,
        includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else {
        return []
    }

    var files: [String] = []
    for case let fileURL as URL in enumerator {
        if files.count >= maxFiles { break }
        let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        if values?.isDirectory == true {
            if excludedWalkDirectoryNames.contains(fileURL.lastPathComponent) {
                enumerator.skipDescendants()
            }
            continue
        }
        guard values?.isRegularFile == true else { continue }
        let fullPath = fileURL.standardizedFileURL.path
        guard fullPath.hasPrefix(rootPath) else { continue }
        let relative = String(fullPath.dropFirst(rootPath.count))
        if !relative.isEmpty {
            files.append(relative)
        }
    }
    return files
}
