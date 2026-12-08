import Foundation

/// agy が全セッションに適用するグローバルルール（Claude Code の `~/.claude/CLAUDE.md` に相当）のパス。
nonisolated func globalRulesFileURL(
    homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
) -> URL {
    URL(fileURLWithPath: homeDirectory)
        .appendingPathComponent(".gemini", isDirectory: true)
        .appendingPathComponent("GEMINI.md")
}

/// 副作用: ファイルを読む。ファイルがまだ無ければ空文字列を返す。
nonisolated func loadGlobalRules(at url: URL) throws -> String {
    do {
        return try String(contentsOf: url, encoding: .utf8)
    } catch CocoaError.fileReadNoSuchFile {
        return ""
    }
}

/// 副作用: ファイルを書く。symlink（例: `~/.claude/CLAUDE.md` への共有）は置き換えずにリンク先へ書き込む。
nonisolated func saveGlobalRules(_ text: String, to url: URL) throws {
    let target = url.resolvingSymlinksInPath()
    try FileManager.default.createDirectory(
        at: target.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try text.write(to: target, atomically: true, encoding: .utf8)
}
