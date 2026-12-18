import Foundation

/// Hypergravity が任意で提供する agy スキルの定義。
/// Source of Truth は `~/.gemini/config/skills/<id>/SKILL.md` の存在有無のみ。
nonisolated struct BundledSkill: Identifiable, Equatable, Sendable {
    let id: String
    let title: LocalizedStringResource
    let summary: LocalizedStringResource
    let skillMarkdown: String
}

nonisolated let hypergravityBundledSkills: [BundledSkill] = [
    BundledSkill(
        id: "hypergravity",
        title: "Hypergravity Session Control",
        summary: "Let agy launch a separate session in a new Git worktree or archive sessions via Hypergravity.",
        skillMarkdown: """
        ---
        name: hypergravity
        description: >-
          Use this skill when the user asks to control Hypergravity sessions from
          within an agent turn: spinning off an unrelated bug fix or parallel task
          into a separate Hypergravity session and Git worktree, or archiving a
          Hypergravity session.
        ---

        # Hypergravity Session Control

        Control the running Hypergravity app via its `hypergravity://` URL scheme.
        Always run `open -g` so the app stays in the background without stealing focus.

        ## 1. Launch a New Session (`hypergravity://new-session`)

        Creates a new independent session (by default in a fresh Git worktree from
        the repository's default branch) and immediately sends it a prompt, while
        keeping focus on the current session.

        1. Resolve the workspace path (Git repository root if inside a repo, otherwise `$PWD`):

           ```bash
           WORKSPACE="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
           ```

        2. Write a self-contained prompt. Because the new session starts fresh with
           no access to the current conversation, include relevant file paths,
           reproduction steps, root cause clues, and expected behavior.

        3. Launch in the background (URL-encode all query values):

           ```bash
           python3 - "$WORKSPACE" "$PROMPT" <<'PY'
           import subprocess, sys, urllib.parse
           workspace, prompt = sys.argv[1], sys.argv[2]
           query = urllib.parse.urlencode({
               "workspace": workspace,
               "worktree": "1",
               "prompt": prompt,
           })
           subprocess.run(["open", "-g", f"hypergravity://new-session?{query}"], check=True)
           PY
           ```

        Optional query parameters:

        - `workspace`: Path to the repository or folder. Defaults to Hypergravity's selected workspace.
        - `worktree`: `1` (default) creates a new Git worktree; `0` reuses `workspace` directly.
        - `baseBranch`: Base branch ref for the new worktree (e.g. `origin/main`). Defaults to the repository's default branch.
        - `prompt`: Initial prompt sent to the new session.
        - `focus`: `0` (default) keeps focus on the current session; `1` switches to the new session.

        ## 2. Archive a Session (`hypergravity://archive-session`)

        Archives a session in Hypergravity and closes its active worker.

        - Archive the current session (use `$ANTIGRAVITY_CONVERSATION_ID`):

          ```bash
          open -g "hypergravity://archive-session?sessionId=$ANTIGRAVITY_CONVERSATION_ID"
          ```

        - Archive a specific session by ID:

          ```bash
          open -g "hypergravity://archive-session?sessionId=<session-id>"
          ```

        Optional query parameters:

        - `sessionId`: Target session ID. If omitted, archives the currently active session in Hypergravity.

        > [!IMPORTANT]
        > Only archive a session when explicitly requested by the user. Archiving the
        > current session closes it immediately, so run this as the very last step
        > after finishing any other work.
        """
    ),
]

/// agy が自動探索するグローバルスキルディレクトリ（`~/.gemini/config/skills`）。
nonisolated func globalSkillsDirectoryURL(
    homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
) -> URL {
    URL(fileURLWithPath: homeDirectory, isDirectory: true)
        .appendingPathComponent(".gemini", isDirectory: true)
        .appendingPathComponent("config", isDirectory: true)
        .appendingPathComponent("skills", isDirectory: true)
}

nonisolated func bundledSkillDirectoryURL(
    for skill: BundledSkill,
    homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
) -> URL {
    globalSkillsDirectoryURL(homeDirectory: homeDirectory)
        .appendingPathComponent(skill.id, isDirectory: true)
}

nonisolated func bundledSkillFileURL(
    for skill: BundledSkill,
    homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
) -> URL {
    bundledSkillDirectoryURL(for: skill, homeDirectory: homeDirectory)
        .appendingPathComponent("SKILL.md")
}

/// 副作用: ファイルシステム上の `SKILL.md` の存在を確認する。
nonisolated func isBundledSkillEnabled(
    _ skill: BundledSkill,
    homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
) -> Bool {
    FileManager.default.fileExists(
        atPath: bundledSkillFileURL(for: skill, homeDirectory: homeDirectory).path
    )
}

/// 副作用: スキルを有効化するときは `SKILL.md` を書き出し、無効化するときはディレクトリを削除する。
nonisolated func setBundledSkillEnabled(
    _ enabled: Bool,
    for skill: BundledSkill,
    homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
) throws {
    let dirURL = bundledSkillDirectoryURL(for: skill, homeDirectory: homeDirectory)
    let fileURL = bundledSkillFileURL(for: skill, homeDirectory: homeDirectory)
    let fileManager = FileManager.default

    if enabled {
        try fileManager.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try skill.skillMarkdown.write(to: fileURL, atomically: true, encoding: .utf8)
    } else if fileManager.fileExists(atPath: dirURL.path) {
        try fileManager.removeItem(at: dirURL)
    }
}
