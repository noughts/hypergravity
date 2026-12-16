import Foundation

/// `.git` ファイルの内容から git worktree 名を抽出する純粋関数。
/// 通常の linked worktree は `gitdir: /path/to/repo/.git/worktrees/<name>` 形式になる。
/// submodule 等（`/.git/modules/...`）は worktree ではないため `nil` を返す。
func worktreeName(fromGitFileContents contents: String, relativeTo directoryPath: String = "/") -> String? {
    guard let gitDirPath = parseGitDirPointer(contents, relativeTo: directoryPath) else {
        return nil
    }
    let components = URL(fileURLWithPath: gitDirPath).standardized.pathComponents
    guard let worktreesIndex = components.lastIndex(of: "worktrees"),
          worktreesIndex > 0,
          components[worktreesIndex - 1] == ".git",
          worktreesIndex + 1 < components.count else {
        return nil
    }
    let name = components[worktreesIndex + 1]
    return name.isEmpty ? nil : name
}

/// ソースファイルパス文字列から worktree 名を推測する純粋関数（`.git` ファイルを参照できない場合のフォールバック）。
/// `.../.hypergravity/worktrees/<repo>/<name>/...` 形式を認識する。
func worktreeName(fromSourceFilePath sourceFilePath: String) -> String? {
    let components = URL(fileURLWithPath: sourceFilePath).standardized.pathComponents
    guard let hypergravityIndex = components.firstIndex(of: ".hypergravity"),
          hypergravityIndex + 3 < components.count,
          components[hypergravityIndex + 1] == "worktrees" else {
        return nil
    }
    let name = components[hypergravityIndex + 3]
    return name.isEmpty ? nil : name
}

/// ビルド元のソースファイルパスから、このバイナリが git worktree からビルドされたかを判定し、
/// worktree 由来の場合は worktree 名を返す。メインリポジトリ由来なら `nil` を返す。
public func detectBuildWorktreeName(
    sourceFilePath: String = #filePath,
    fileManager: FileManager = .default
) -> String? {
    var directoryURL = URL(fileURLWithPath: sourceFilePath).standardized.deletingLastPathComponent()

    while true {
        let dotGitURL = directoryURL.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: dotGitURL.path, isDirectory: &isDirectory) {
            guard !isDirectory.boolValue else { return nil }
            if let contents = try? String(contentsOf: dotGitURL, encoding: .utf8),
               let name = worktreeName(fromGitFileContents: contents, relativeTo: directoryURL.path) {
                return name
            }
        }

        let parentURL = directoryURL.deletingLastPathComponent()
        guard parentURL.path != directoryURL.path else { break }
        directoryURL = parentURL
    }

    return worktreeName(fromSourceFilePath: sourceFilePath)
}
