import AppKit
import SwiftUI

struct PluginsView: View {
    private let shouldAutoReload: Bool
    /// 読み込み前は nil。Source of Truth は `agy plugin list --json`。
    @Environment(\.appearsActive) private var appearsActive
    @State private var plugins: [AgyPlugin]?
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var busyPluginNames: Set<String> = []
    @State private var isRunningGlobalAction = false
    /// 変えると `.task(id:)` が前回の読み込みを取り消して読み込み直す
    @State private var reloadToken = 0
    @State private var searchText = ""
    @State private var selectedFilter: AgyPluginFilter = .all
    @State private var isShowingInstallSheet = false
    @State private var pluginPendingUninstall: AgyPlugin?
    @State private var hooksByPluginName: [String: [AgyPluginHookEntry]]
    @State private var hooksReviewContext: PluginHooksReviewContext?

    init(
        initialPlugins: [AgyPlugin]? = nil,
        initialHooksByPluginName: [String: [AgyPluginHookEntry]] = [:]
    ) {
        self.shouldAutoReload = initialPlugins == nil
        _plugins = State(initialValue: initialPlugins)
        _hooksByPluginName = State(initialValue: initialHooksByPluginName)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    searchAndFilters
                    banners
                    if let plugins {
                        content(plugins: plugins)
                    } else if errorMessage == nil {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
        }
        .task(id: reloadToken) {
            guard shouldAutoReload else { return }
            await reload()
        }
        .onChange(of: appearsActive) { _, isActive in
            guard isActive, shouldAutoReload, !isRunningGlobalAction, busyPluginNames.isEmpty else { return }
            reloadToken += 1
        }
        .sheet(isPresented: $isShowingInstallSheet) {
            InstallPluginSheet { target in
                try await installPlugin(target: target)
            }
        }
        .sheet(item: $hooksReviewContext) { context in
            PluginHooksSheet(
                plugin: context.plugin,
                hooks: hooksByPluginName[context.plugin.name] ?? [],
                requiresConfirmation: context.requiresEnableConfirmation,
                onConfirmEnable: {
                    Task { await setPluginEnabled(context.plugin, enabled: true) }
                }
            )
        }
        .confirmationDialog(
            pluginPendingUninstall.map { Text("Uninstall \"\($0.name)\"?") } ?? Text("Uninstall Plugin?"),
            item: $pluginPendingUninstall
        ) { plugin in
            Button("Uninstall", role: .destructive) {
                Task { await uninstallPlugin(plugin) }
            }
        } message: { plugin in
            Text("Removes the plugin from \(abbreviateHomePath(plugin.path)).")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("Plugins")
                .font(.largeTitle.weight(.bold))

            Spacer()

            if isRunningGlobalAction {
                ProgressView()
                    .controlSize(.small)
            }

            Button {
                isShowingInstallSheet = true
            } label: {
                Label("Install", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(isRunningGlobalAction)

            Menu {
                Button {
                    Task { await importPlugins(source: .all) }
                } label: {
                    Label("Import from All", systemImage: "square.and.arrow.down")
                }

                Divider()

                Button {
                    Task { await importPlugins(source: .gemini) }
                } label: {
                    Text("Import from Gemini CLI")
                }

                Button {
                    Task { await importPlugins(source: .claude) }
                } label: {
                    Text("Import from Claude Code")
                }
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .disabled(isRunningGlobalAction)

            Button {
                reloadToken += 1
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Reload Plugins")
            .disabled(isRunningGlobalAction)
        }
    }

    private var searchAndFilters: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.title3)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                Color.primary.opacity(0.05),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            )

            HStack(spacing: 6) {
                ForEach(AgyPluginFilter.allCases) { filter in
                    let isSelected = selectedFilter == filter
                    Button {
                        selectedFilter = filter
                    } label: {
                        Text(filterLabel(for: filter))
                            .font(.body.weight(isSelected ? .medium : .regular))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? Color.primary.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var banners: some View {
        if let errorMessage {
            PluginBanner(
                title: "Plugin Command Failed",
                message: errorMessage,
                systemImage: "exclamationmark.triangle.fill",
                tint: .red,
                onDismiss: { self.errorMessage = nil }
            )
        }

        if let statusMessage {
            PluginBanner(
                title: "Plugin Output",
                message: statusMessage,
                systemImage: "info.circle.fill",
                tint: .secondary,
                onDismiss: { self.statusMessage = nil }
            )
        }
    }

    @ViewBuilder
    private func content(plugins: [AgyPlugin]) -> some View {
        let visiblePlugins = filterAgyPlugins(plugins, filter: selectedFilter, query: searchText)

        if plugins.isEmpty {
            ContentUnavailableView {
                Label("No Plugins Installed", systemImage: "puzzlepiece.extension")
            } description: {
                Text("Install a plugin with `agy plugin install` or import existing extensions from Gemini CLI or Claude Code.")
            } actions: {
                Button("Install Plugin") {
                    isShowingInstallSheet = true
                }
                .buttonStyle(.borderedProminent)

                Button("Import from All") {
                    Task { await importPlugins(source: .all) }
                }
                .disabled(isRunningGlobalAction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visiblePlugins.isEmpty {
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "No Matching Plugins",
                    systemImage: "puzzlepiece.extension"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            VStack(spacing: 0) {
                ForEach(visiblePlugins) { plugin in
                    let hooks = hooksByPluginName[plugin.name] ?? []
                    PluginRowView(
                        plugin: plugin,
                        hooks: hooks,
                        isBusy: busyPluginNames.contains(plugin.name),
                        onToggleEnabled: { shouldEnable in
                            if shouldEnable, hooks.contains(where: \.enabled) {
                                hooksReviewContext = PluginHooksReviewContext(
                                    plugin: plugin,
                                    requiresEnableConfirmation: true
                                )
                            } else {
                                Task { await setPluginEnabled(plugin, enabled: shouldEnable) }
                            }
                        },
                        onInspectHooks: {
                            hooksReviewContext = PluginHooksReviewContext(
                                plugin: plugin,
                                requiresEnableConfirmation: false
                            )
                        },
                        onRevealInFinder: { revealPlugin(plugin) },
                        onUninstall: { pluginPendingUninstall = plugin }
                    )
                    if plugin.id != visiblePlugins.last?.id {
                        Divider()
                            .padding(.leading, 48)
                    }
                }
            }
        }
    }

    private func filterLabel(for filter: AgyPluginFilter) -> LocalizedStringKey {
        switch filter {
        case .all: "All"
        case .enabled: "Enabled"
        case .disabled: "Disabled"
        }
    }

    /// 副作用: `agy plugin list --json` から一覧を読み直す。
    private func reload(agyPath: String? = nil) async {
        do {
            let executablePath = try agyPath ?? resolveDefaultAgyExecutablePath()
            let loaded = try await loadAgyPlugins(agyPath: executablePath)
            guard !Task.isCancelled else { return }
            let loadedHooks = await Task.detached(priority: .userInitiated) {
                var result: [String: [AgyPluginHookEntry]] = [:]
                for plugin in loaded {
                    let hooks = loadAgyPluginHooks(for: plugin)
                    if !hooks.isEmpty {
                        result[plugin.name] = hooks
                    }
                }
                return result
            }.value
            guard !Task.isCancelled else { return }
            plugins = loaded
            hooksByPluginName = loadedHooks
            errorMessage = nil
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// 副作用: コマンドを実行し、必要に応じて出力を反映して一覧を再取得する。
    private func executeAndReload(_ command: AgyPluginCommand, showOutput: Bool) async throws {
        let agyPath = try resolveDefaultAgyExecutablePath()
        let output = try await runAgyPluginCommand(command, agyPath: agyPath)
        if showOutput {
            statusMessage = output.isEmpty ? nil : output
        }
        errorMessage = nil
        await reload(agyPath: agyPath)
    }

    /// 副作用: `agy plugin enable/disable <name>` を実行し、agy 側の最新状態で一覧を更新する。
    private func setPluginEnabled(_ plugin: AgyPlugin, enabled: Bool) async {
        await runPerPluginAction(plugin.name, command: enabled ? .enable(name: plugin.name) : .disable(name: plugin.name), showOutput: false)
    }

    /// 副作用: `agy plugin install <target>` を実行し、一覧を再取得する。
    private func installPlugin(target: String) async throws {
        isRunningGlobalAction = true
        defer { isRunningGlobalAction = false }

        try await executeAndReload(.install(target: target), showOutput: true)
    }

    /// 副作用: `agy plugin uninstall <name>` を実行し、一覧を再取得する。
    private func uninstallPlugin(_ plugin: AgyPlugin) async {
        await runPerPluginAction(plugin.name, command: .uninstall(name: plugin.name), showOutput: true)
    }

    /// 副作用: `agy plugin import [source]` を実行し、一覧を再取得する。
    private func importPlugins(source: AgyPluginImportSource) async {
        guard !isRunningGlobalAction else { return }
        isRunningGlobalAction = true
        defer { isRunningGlobalAction = false }

        do {
            try await executeAndReload(.importPlugins(source: source), showOutput: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runPerPluginAction(_ pluginName: String, command: AgyPluginCommand, showOutput: Bool) async {
        guard !busyPluginNames.contains(pluginName) else { return }
        busyPluginNames.insert(pluginName)
        defer { busyPluginNames.remove(pluginName) }

        do {
            try await executeAndReload(command, showOutput: showOutput)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func revealPlugin(_ plugin: AgyPlugin) {
        let target = URL(fileURLWithPath: plugin.path).resolvingSymlinksInPath()
        if FileManager.default.fileExists(atPath: target.path) {
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } else {
            NSWorkspace.shared.open(target.deletingLastPathComponent())
        }
    }
}

private struct PluginRowView: View {
    let plugin: AgyPlugin
    let hooks: [AgyPluginHookEntry]
    let isBusy: Bool
    let onToggleEnabled: (Bool) -> Void
    let onInspectHooks: () -> Void
    let onRevealInFinder: () -> Void
    let onUninstall: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "puzzlepiece.extension")
                .font(.title3)
                .foregroundStyle(plugin.enabled ? .primary : .secondary)
                .frame(width: 36, height: 36)
                .background(
                    Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(plugin.name)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(plugin.enabled ? .primary : .secondary)
                        .lineLimit(1)

                    if let version = plugin.version, !version.isEmpty {
                        PluginTag(text: version)
                    }

                    if let source = plugin.source, !source.isEmpty {
                        PluginTag(text: source)
                    }

                    if !hooks.isEmpty {
                        Button(action: onInspectHooks) {
                            Label(
                                hooks.count == 1
                                    ? String(localized: "1 hook")
                                    : String(localized: "\(hooks.count) hooks"),
                                systemImage: "shield.lefthalf.filled"
                            )
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Review Plugin Hooks")
                    }

                    if !plugin.enabled {
                        PluginTag(text: String(localized: "Disabled"))
                    }
                }

                Text(abbreviateHomePath(plugin.path))
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(plugin.path)
            }

            Spacer(minLength: 8)

            if isBusy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Toggle(
                    isOn: Binding(
                        get: { plugin.enabled },
                        set: { onToggleEnabled($0) }
                    )
                ) {
                    Text("Enabled")
                }
                .toggleStyle(.switch)
                .labelsHidden()
                .help(plugin.enabled ? LocalizedStringKey("Disable Plugin") : LocalizedStringKey("Enable Plugin"))
            }

            Menu {
                Button {
                    onRevealInFinder()
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }

                Button {
                    copyPath()
                } label: {
                    Label("Copy Path", systemImage: "doc.on.doc")
                }

                Divider()

                Button(role: .destructive) {
                    onUninstall()
                } label: {
                    Label("Uninstall", systemImage: "trash")
                }
                .disabled(isBusy)
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 12)
        .opacity(plugin.enabled ? 1 : 0.7)
    }

    private func copyPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(plugin.path, forType: .string)
    }
}

private struct PluginTag: View {
    let text: String
    var font: Font = .subheadline
    var tint: Color? = nil

    var body: some View {
        Text(verbatim: text)
            .font(font)
            .foregroundStyle(tint ?? .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((tint ?? .primary).opacity(tint == nil ? 0.08 : 0.14), in: Capsule())
    }
}

private struct PluginBanner: View {
    let title: LocalizedStringKey
    let message: String
    let systemImage: String
    let tint: Color
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Label(title, systemImage: systemImage)
                    .font(.headline)
                    .foregroundStyle(tint)
                Text(verbatim: message)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            tint.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }
}

struct InstallPluginSheet: View {
    let onInstall: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var targetInput = ""
    @State private var isInstalling = false
    @State private var errorMessage: String?

    private var normalizedTarget: String? {
        normalizedPluginInstallTarget(targetInput)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Install Plugin")
                .font(.title2.weight(.semibold))

            Text("Enter a plugin target (`plugin[@marketplace]`), URL, or local plugin directory path.")
                .font(.body)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                TextField("plugin[@marketplace] or /path/to/plugin", text: $targetInput)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isInstalling)
                    .onSubmit {
                        submit()
                    }

                Button("Choose Folder...") {
                    chooseFolder()
                }
                .disabled(isInstalling)
            }

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                if isInstalling {
                    ProgressView()
                        .controlSize(.small)
                    Text("Installing plugin...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isInstalling)

                Button("Install") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(normalizedTarget == nil || isInstalling)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        if panel.runModal() == .OK, let url = panel.url {
            targetInput = url.path
        }
    }

    private func submit() {
        guard let target = normalizedTarget, !isInstalling else { return }
        isInstalling = true
        errorMessage = nil
        Task {
            do {
                try await onInstall(target)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isInstalling = false
            }
        }
    }
}

private struct PluginHooksReviewContext: Identifiable {
    let id = UUID()
    let plugin: AgyPlugin
    let requiresEnableConfirmation: Bool
}

private struct PluginHooksSheet: View {
    let plugin: AgyPlugin
    let hooks: [AgyPluginHookEntry]
    let requiresConfirmation: Bool
    let onConfirmEnable: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(requiresConfirmation ? "Review Hooks Before Enabling" : "Plugin Hooks")
                    .font(.title2.weight(.semibold))
                Text(
                    requiresConfirmation
                        ? "Enabling \"\(plugin.name)\" will allow these commands to run automatically on agent events."
                        : "Hooks declared by \"\(plugin.name)\" in hooks.json."
                )
                .font(.body)
                .foregroundStyle(.secondary)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(hooks) { hook in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                PluginTag(
                                    text: hook.event,
                                    font: .caption.weight(.semibold),
                                    tint: .orange
                                )

                                if let matcher = hook.matcher, !matcher.isEmpty {
                                    PluginTag(text: matcher)
                                }

                                if let name = hook.name, !name.isEmpty {
                                    Text(verbatim: name)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer(minLength: 4)

                                if !hook.enabled {
                                    PluginTag(text: String(localized: "Disabled"))
                                }
                            }

                            Text(verbatim: hook.command)
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(hook.enabled ? .primary : .secondary)
                                .textSelection(.enabled)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                    }
                }
            }
            .frame(maxHeight: 280)

            HStack {
                Spacer()
                if requiresConfirmation {
                    Button("Cancel") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)

                    Button("Enable Plugin") {
                        dismiss()
                        onConfirmEnable()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Done") {
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

#Preview("Plugins List") {
    PluginsView(
        initialPlugins: [
            AgyPlugin(
                name: "swift-dev-kit",
                enabled: true,
                path: "/Users/noughts/.gemini/config/plugins/swift-dev-kit",
                version: "1.2.0",
                source: "antigravity"
            ),
            AgyPlugin(
                name: "team-workflows",
                enabled: false,
                path: "/Users/noughts/.gemini/config/plugins/team-workflows",
                version: "0.4.1",
                source: "claude"
            ),
        ],
        initialHooksByPluginName: [
            "team-workflows": [
                AgyPluginHookEntry(
                    id: "native:safety:PreToolUse:0:0",
                    event: "PreToolUse",
                    name: "safety-gate",
                    matcher: "run_command",
                    command: "./scripts/safety-check.sh"
                ),
                AgyPluginHookEntry(
                    id: "portable:UserPromptSubmit:0",
                    event: "UserPromptSubmit",
                    command: "node ${PLUGIN_ROOT}/scripts/check-prompt.mjs"
                ),
            ],
        ]
    )
    .frame(width: 720, height: 520)
}

#Preview("Plugins Empty") {
    PluginsView(initialPlugins: [])
        .frame(width: 720, height: 480)
}

#Preview("Install Plugin Sheet") {
    InstallPluginSheet { _ in }
}
