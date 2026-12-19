import Observation
import SwiftUI
import Translation

struct SettingsView: View {
    @Bindable var store: HypergravityStore
    @State private var globalRulesEditor = GlobalRulesEditor()

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettingsTab(store: store)
            }

            Tab("Agent", systemImage: "sparkles") {
                AgentSettingsTab(store: store)
            }

            Tab("Rules", systemImage: "doc.text") {
                GlobalRulesTab(editor: globalRulesEditor)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .task(id: store.isConnected) {
            if store.isConnected {
                await store.loadModelConfigOptionsIfNeeded()
            }
        }
    }
}

private struct GeneralSettingsTab: View {
    @Bindable var store: HypergravityStore

    var body: some View {
        Form {
            Section {
                Picker("Send Prompt", selection: $store.sendKeyBehavior) {
                    Text(verbatim: "Return").tag(SendKeyBehavior.returnKey)
                    Text(verbatim: "⌘Return").tag(SendKeyBehavior.commandReturn)
                }
                .pickerStyle(.radioGroup)

                Text(
                    store.sendKeyBehavior == .returnKey
                        ? "Press Return to send, Shift+Return for a new line"
                        : "Press ⌘Return to send, Return for a new line"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } header: {
                Text("Composer")
            }

            ThoughtTranslationSection(strategy: $store.thoughtTranslationStrategy)

            Section {
                Toggle(isOn: $store.preventSleepWhileRunning) {
                    Text("Prevent Sleep While Running")
                }

                Text("Prevents idle system sleep while Hypergravity is running. The display can still sleep.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Power")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct AgentSettingsTab: View {
    @Bindable var store: HypergravityStore

    var body: some View {
        Form {
            Section {
                Picker("Default Model", selection: $store.defaultModel) {
                    Text("Agent Default").tag(String?.none)
                    if let modelOption = store.availableModelConfigOption {
                        Divider()
                        ForEach(configOptionChoices(for: modelOption, selectedValue: store.defaultModel)) { choice in
                            Text(choice.name).tag(Optional(choice.value))
                        }
                    } else if let savedModel = store.defaultModel {
                        Divider()
                        Text(savedModel).tag(Optional(savedModel))
                    }
                }
                .disabled(store.availableModelConfigOption == nil)

                Picker("Default Thinking Level", selection: $store.defaultThoughtLevel) {
                    Text("Agent Default").tag(String?.none)
                    if let thoughtOption = store.availableThoughtLevelConfigOption {
                        Divider()
                        ForEach(configOptionChoices(for: thoughtOption, selectedValue: store.defaultThoughtLevel)) { choice in
                            Text(choice.name).tag(Optional(choice.value))
                        }
                    } else if let savedThoughtLevel = store.defaultThoughtLevel {
                        Divider()
                        Text(savedThoughtLevel).tag(Optional(savedThoughtLevel))
                    }
                }
                .disabled(store.availableThoughtLevelConfigOption == nil)

                if store.availableModelConfigOption == nil && store.availableThoughtLevelConfigOption == nil {
                    Text("Open or start a session to load available options from agy")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Applied when starting a new session")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("New Session Defaults")
            }

            Section {
                Toggle(isOn: $store.skipPermissionPrompts) {
                    Text("Skip Permission Prompts")
                }
                .disabled(store.hasRunningTurn)

                Text("Restart agy with --dangerously-skip-permissions to auto-approve all tool calls")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if store.hasRunningTurn {
                    Text("Cannot be changed while a turn is running")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Permissions")
            }

            BundledSkillsSection()
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// `~/.gemini/GEMINI.md` を直接編集するための下書き状態。
/// タブ切り替えによる `GlobalRulesTab` の再生成で未保存の下書きが消えないよう `SettingsView` が保持し、
/// 入力ごとの再描画は `GlobalRulesTab` のみに限定する。
@Observable
private final class GlobalRulesEditor {
    static let fileURL = globalRulesFileURL()

    var savedText = ""
    var draft = ""
    var errorMessage: String?

    var hasChanges: Bool { draft != savedText }

    /// 設定ウインドウやタブを開き直すたびに読み直す。ただし未保存の下書きは消さない。
    func load() {
        guard !hasChanges else { return }
        do {
            let loaded = try loadGlobalRules(at: Self.fileURL)
            if savedText != loaded {
                savedText = loaded
                draft = loaded
            }
            if errorMessage != nil {
                errorMessage = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func discard() {
        draft = savedText
    }

    func save() {
        do {
            try saveGlobalRules(draft, to: Self.fileURL)
            savedText = draft
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct GlobalRulesTab: View {
    @Bindable var editor: GlobalRulesEditor

    var body: some View {
        Form {
            Section {
                Text("Instructions agy follows in every session, saved to \(abbreviateHomePath(GlobalRulesEditor.fileURL.path))")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextEditor(text: $editor.draft)
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 280)

                HStack {
                    if let errorMessage = editor.errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    Spacer()
                    Group {
                        Button("Discard", action: editor.discard)
                        Button("Save Changes", action: editor.save)
                            .keyboardShortcut("s", modifiers: .command)
                    }
                    .disabled(!editor.hasChanges)
                }
            } header: {
                Text("Global Rules")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: editor.load)
    }
}

/// Hypergravity が任意で提供するスキルを `~/.gemini/config/skills/` に配置・削除する。
/// Source of Truth はファイルシステム上の存在有無のみ。
private struct BundledSkillsSection: View {
    private static let skillsDirPath = abbreviateHomePath(globalSkillsDirectoryURL().path)
    @State private var enabledSkillIds: Set<String> = []
    @State private var errorMessage: String?

    var body: some View {
        Section {
            Text("Optional Hypergravity skills saved to \(Self.skillsDirPath). Enabled skills apply to new sessions.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(hypergravityBundledSkills) { skill in
                Toggle(isOn: binding(for: skill)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(skill.title)
                        Text(skill.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Skills")
        }
        .onAppear(perform: reload)
    }

    private func binding(for skill: BundledSkill) -> Binding<Bool> {
        Binding(
            get: { enabledSkillIds.contains(skill.id) },
            set: { setEnabled($0, for: skill) }
        )
    }

    private func reload() {
        enabledSkillIds = Set(
            hypergravityBundledSkills
                .filter { isBundledSkillEnabled($0) }
                .map(\.id)
        )
    }

    private func setEnabled(_ enabled: Bool, for skill: BundledSkill) {
        do {
            try setBundledSkillEnabled(enabled, for: skill)
            if enabled {
                enabledSkillIds.insert(skill.id)
            } else {
                enabledSkillIds.remove(skill.id)
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            reload()
        }
    }
}

/// 思考ブロックの翻訳方式と、その方式で使う言語データ。言語データの状態は Translation が持ち、ここでは表示とダウンロードの依頼だけを行う。
private struct ThoughtTranslationSection: View {
    /// agy の Thinking は英語で届くため、英語からシステム言語への言語データを扱う。
    private static let source = Locale.Language(identifier: "en")
    private static let target = systemLanguage()
    private static let needsTranslation = source.languageCode != target.languageCode

    @Binding var strategy: ThoughtTranslationStrategy
    @State private var status: LanguageAvailability.Status?
    @State private var downloadConfiguration: TranslationSession.Configuration?
    @State private var lastDownloadConfiguration: TranslationSession.Configuration?
    @State private var isAttached = false

    var body: some View {
        Section {
            Picker("Translation Quality", selection: $strategy) {
                Text("High Fidelity").tag(ThoughtTranslationStrategy.highFidelity)
                Text("Low Latency").tag(ThoughtTranslationStrategy.lowLatency)
            }

            Text("High Fidelity uses Apple Intelligence for more natural translations. Low Latency is faster.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if Self.needsTranslation {
                LabeledContent {
                    languageDataStatus
                } label: {
                    Text(verbatim: "\(languageName(Self.source)) → \(languageName(Self.target))")
                }
            }
        } header: {
            Text("Thinking Translation")
        }
        .task(id: strategy) { await refreshStatus() }
        .onAppear { isAttached = true }
        .onDisappear {
            isAttached = false
            downloadConfiguration = nil
        }
        .translationTask(downloadConfiguration) { session in
            guard isAttached, !Task.isCancelled else { return }
            // ダウンロードの確認と進行状況は Translation が表示する。
            try? await session.prepareTranslation()
            guard isAttached else { return }
            await refreshStatus()
            downloadConfiguration = nil
        }
    }

    @ViewBuilder private var languageDataStatus: some View {
        switch status {
        case .installed:
            Label("Downloaded", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
        case .supported:
            Button("Download", action: download)
        case .unsupported:
            Text("Not Supported")
                .foregroundStyle(.secondary)
        default:
            ProgressView()
                .controlSize(.small)
        }
    }

    /// 選択中の方式の言語データを取得済みか確かめる（副作用: 言語データの状態取得）。
    private func refreshStatus() async {
        guard Self.needsTranslation else { return }
        status = await LanguageAvailability(preferredStrategy: strategy.sessionStrategy)
            .status(from: Self.source, to: Self.target)
    }

    /// `.translationTask` を実行させ、Translation にダウンロードの確認を出させる。
    private func download() {
        let key = ThoughtTranslationSessionKey(source: Self.source, target: Self.target, strategy: strategy)
        let next = nextTranslationConfiguration(for: key, previous: lastDownloadConfiguration)
        lastDownloadConfiguration = next
        downloadConfiguration = next
    }

    private func languageName(_ language: Locale.Language) -> String {
        Locale.current.localizedString(forIdentifier: language.minimalIdentifier) ?? language.minimalIdentifier
    }
}
