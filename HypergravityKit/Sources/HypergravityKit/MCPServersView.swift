import AppKit
import SwiftUI

struct MCPServersView: View {
    private let configURL: URL
    private let shouldAutoReload: Bool
    @Environment(\.appearsActive) private var appearsActive
    /// 読み込み前は nil。グローバル設定のセクションが先頭、続いてプラグインのセクションが並ぶ
    @State private var sections: [MCPConfigSection]?
    @State private var pluginsErrorMessage: String?
    @State private var actionErrorMessage: String?
    @State private var busyServerNames: Set<String> = []
    @State private var isShowingAddSheet = false
    @State private var serverPendingRemove: MCPServerEntry?
    /// 変えると `.task(id:)` が前回の読み込みを取り消して読み込み直す
    @State private var reloadToken = 0
    @State private var searchText = ""
    @State private var selectedFilter: MCPServerFilter = .all

    init(configURL: URL = mcpConfigFileURL(), initialSections: [MCPConfigSection]? = nil) {
        self.configURL = configURL
        self.shouldAutoReload = initialSections == nil
        _sections = State(initialValue: initialSections)
    }

    private var globalServerNames: Set<String> {
        Set(sections?.first(where: { $0.plugin == nil })?.servers.map(\.name) ?? [])
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    searchAndFilters
                    if let sections {
                        content(sections: sections)
                    }
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                // Fill at least the viewport so empty states can center vertically.
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
        }
        .task(id: reloadToken) {
            guard shouldAutoReload else { return }
            await reload()
        }
        .onChange(of: appearsActive) { _, isActive in
            guard isActive, shouldAutoReload, busyServerNames.isEmpty else { return }
            reloadToken += 1
        }
        .sheet(isPresented: $isShowingAddSheet) {
            AddMCPServerSheet(
                configURL: configURL,
                existingServerNames: globalServerNames
            ) { name, transport in
                try await addServer(name: name, transport: transport)
            }
        }
        .confirmationDialog(
            serverPendingRemove.map { Text("Remove \"\($0.name)\"?") } ?? Text(verbatim: ""),
            item: $serverPendingRemove
        ) { server in
            Button("Remove", role: .destructive) {
                Task { await removeServer(server) }
            }
        } message: { _ in
            Text("Removes the MCP server from \(abbreviateHomePath(configURL.path)).")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("MCP Servers")
                .font(.largeTitle.weight(.bold))

            Spacer()

            Button {
                isShowingAddSheet = true
            } label: {
                Label("Add", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)

            Button {
                reloadToken += 1
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Reload MCP Servers")

            Menu {
                Button {
                    openConfigFile(configURL)
                } label: {
                    Label("Open mcp_config.json", systemImage: "doc.text")
                }

                Button {
                    revealConfigFile(configURL)
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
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
                ForEach(MCPServerFilter.allCases) { filter in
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
    private func content(sections: [MCPConfigSection]) -> some View {
        let hasConfiguredServers = sections.contains { !$0.servers.isEmpty || $0.loadError != nil }
        let visibleSections = filterMCPConfigSections(sections, filter: selectedFilter, query: searchText)

        if let actionErrorMessage {
            MCPErrorBanner(title: "Failed to remove MCP server", message: actionErrorMessage)
        }

        if let pluginsErrorMessage {
            MCPErrorBanner(title: "Failed to load plugins", message: pluginsErrorMessage)
        }

        if !hasConfiguredServers {
            ContentUnavailableView {
                Label("No MCP Servers Configured", systemImage: "powerplug")
            } description: {
                Text("Add MCP servers with `agy mcp add` or edit \(abbreviateHomePath(configURL.path)).")
            } actions: {
                Button("Add MCP Server") {
                    isShowingAddSheet = true
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleSections.isEmpty {
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "No Matching MCP Servers",
                    systemImage: "powerplug"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ForEach(visibleSections) { section in
                MCPConfigSectionView(
                    section: section,
                    busyServerNames: section.plugin == nil ? busyServerNames : [],
                    onOpenConfig: { openConfigFile(section.configURL) },
                    onRemoveServer: section.plugin == nil ? { serverPendingRemove = $0 } : nil
                )
            }
        }
    }

    private func filterLabel(for filter: MCPServerFilter) -> LocalizedStringKey {
        switch filter {
        case .all: "All"
        case .local: "Local"
        case .remote: "Remote"
        }
    }

    /// 副作用: グローバル設定と、agy が認識しているプラグインの設定を読み込む
    private func reload() async {
        let globalSection = loadMCPConfigSection(configURL: configURL, plugin: nil)
        do {
            let plugins = try await loadAgyPlugins(agyPath: resolveDefaultAgyExecutablePath())
            guard !Task.isCancelled else { return }
            sections = [globalSection] + plugins.map { loadMCPConfigSection(configURL: $0.mcpConfigURL, plugin: $0) }
            pluginsErrorMessage = nil
        } catch {
            guard !Task.isCancelled else { return }
            sections = [globalSection]
            pluginsErrorMessage = error.localizedDescription
        }
    }

    /// 副作用: `agy mcp add` でグローバル設定にサーバーを追加し、グローバルセクションを読み直す。
    private func addServer(name: String, transport: MCPTransport) async throws {
        try await addAgyMCPServer(
            name: name,
            transport: transport,
            agyPath: resolveDefaultAgyExecutablePath()
        )
        if !selectedFilter.matches(transport) {
            selectedFilter = .all
        }
        actionErrorMessage = nil
        let globalSection = loadMCPConfigSection(configURL: configURL, plugin: nil)
        if var current = sections {
            if let index = current.firstIndex(where: { $0.plugin == nil }) {
                current[index] = globalSection
            } else {
                current.insert(globalSection, at: 0)
            }
            sections = current
        } else {
            await reload()
        }
    }

    /// 副作用: `agy mcp remove <name>` でグローバル設定からサーバーを削除し、一覧を読み直す。
    private func removeServer(_ server: MCPServerEntry) async {
        guard !busyServerNames.contains(server.name) else { return }
        busyServerNames.insert(server.name)
        defer { busyServerNames.remove(server.name) }

        do {
            try await removeAgyMCPServer(name: server.name, agyPath: resolveDefaultAgyExecutablePath())
            actionErrorMessage = nil
            await reload()
        } catch {
            actionErrorMessage = error.localizedDescription
        }
    }

    private func openConfigFile(_ url: URL) {
        let target = url.resolvingSymlinksInPath()
        if FileManager.default.fileExists(atPath: target.path) {
            NSWorkspace.shared.open(target)
        } else {
            revealConfigFile(url)
        }
    }

    private func revealConfigFile(_ url: URL) {
        let target = url.resolvingSymlinksInPath()
        if FileManager.default.fileExists(atPath: target.path) {
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } else {
            NSWorkspace.shared.open(target.deletingLastPathComponent())
        }
    }
}

private struct MCPConfigSectionView: View {
    let section: MCPConfigSection
    let busyServerNames: Set<String>
    let onOpenConfig: () -> Void
    let onRemoveServer: ((MCPServerEntry) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let plugin = section.plugin {
                    Text(plugin.name)
                        .font(.title3.weight(.semibold))
                    MCPTag(title: "Plugin")
                    if !plugin.enabled {
                        MCPTag(title: "Disabled")
                    }
                } else {
                    Text("Global")
                        .font(.title3.weight(.semibold))
                }
                Spacer()
                Text(abbreviateHomePath(section.configURL.path))
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(section.configURL.path)
            }

            if let loadError = section.loadError {
                MCPErrorBanner(title: "Failed to load MCP configuration", message: loadError)
            }

            VStack(spacing: 0) {
                ForEach(Array(section.servers.enumerated()), id: \.element.id) { index, server in
                    MCPServerRowView(
                        server: server,
                        isActive: server.isEnabled && section.isEnabled,
                        isBusy: busyServerNames.contains(server.name),
                        onOpenConfig: onOpenConfig,
                        onRemove: onRemoveServer.map { handler in { handler(server) } }
                    )
                    if index < section.servers.count - 1 {
                        Divider()
                            .padding(.leading, 48)
                    }
                }
            }
        }
    }
}

private struct MCPTag: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.08), in: Capsule())
    }
}

private struct MCPErrorBanner: View {
    let title: LocalizedStringKey
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.red)
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.red.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }
}

private struct MCPServerRowView: View {
    let server: MCPServerEntry
    /// サーバー自体とその設定元（プラグイン）がともに有効か
    let isActive: Bool
    let isBusy: Bool
    let onOpenConfig: () -> Void
    let onRemove: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: server.isLocal ? "terminal" : "globe")
                .font(.title3)
                .foregroundStyle(isActive ? .primary : .secondary)
                .frame(width: 36, height: 36)
                .background(
                    Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(server.name)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(isActive ? .primary : .secondary)
                        .lineLimit(1)

                    if server.isDisabled {
                        MCPTag(title: "Disabled")
                    } else if isActive {
                        Circle()
                            .fill(.green)
                            .frame(width: 6, height: 6)
                            .help("Enabled")
                    }
                }

                HStack(spacing: 6) {
                    Text(server.isLocal ? "Local MCP Server" : "Remote MCP Server")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )

                    Text("·")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)

                    Text(server.summaryText)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(server.summaryText)
                }
            }

            Spacer(minLength: 8)

            if isBusy {
                ProgressView()
                    .controlSize(.small)
            }

            Menu {
                Button {
                    copySummary()
                } label: {
                    Label(
                        server.isLocal ? "Copy Command" : "Copy URL",
                        systemImage: "doc.on.doc"
                    )
                }

                Button {
                    onOpenConfig()
                } label: {
                    Label("Open mcp_config.json", systemImage: "doc.text")
                }

                if let onRemove {
                    Divider()

                    Button(role: .destructive) {
                        onRemove()
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                    .disabled(isBusy)
                }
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
        .opacity(isActive ? 1 : 0.7)
    }

    private func copySummary() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(server.summaryText, forType: .string)
    }
}

struct AddMCPServerSheet: View {
    enum TransportKind {
        case stdio
        case http
    }

    let configURL: URL
    let existingServerNames: Set<String>
    let onAdd: (String, MCPTransport) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var transportKind: TransportKind
    @State private var name = ""
    @State private var command = ""
    @State private var argumentsText = ""
    @State private var envPairs: [MCPServerKeyValue] = []
    @State private var url = ""
    @State private var headerPairs: [MCPServerKeyValue] = []
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    init(
        configURL: URL = mcpConfigFileURL(),
        existingServerNames: Set<String> = [],
        initialKind: TransportKind = .stdio,
        onAdd: @escaping (String, MCPTransport) async throws -> Void
    ) {
        self.configURL = configURL
        self.existingServerNames = existingServerNames
        self.onAdd = onAdd
        _transportKind = State(initialValue: initialKind)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isOverwritingExisting: Bool {
        !trimmedName.isEmpty && existingServerNames.contains(trimmedName)
    }

    private var hasRequiredTarget: Bool {
        switch transportKind {
        case .stdio:
            !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .http:
            !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var canSubmit: Bool {
        !trimmedName.isEmpty && hasRequiredTarget && !isSubmitting
    }

    private func buildTransport() -> MCPTransport? {
        switch transportKind {
        case .stdio:
            let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedCommand.isEmpty else { return nil }
            return .stdio(
                command: trimmedCommand,
                args: parseMCPCommandArguments(argumentsText),
                env: mcpKeyValueDictionary(from: envPairs)
            )
        case .http:
            let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedURL.isEmpty else { return nil }
            return .http(
                url: trimmedURL,
                headers: mcpKeyValueDictionary(from: headerPairs)
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add MCP Server")
                    .font(.title2.weight(.semibold))
                Text("Saved to \(abbreviateHomePath(configURL.path)) via `agy mcp add`.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 16) {
                Picker("Server Type", selection: $transportKind) {
                    Text("Local (stdio)").tag(TransportKind.stdio)
                    Text("Remote (HTTP)").tag(TransportKind.http)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        formField("Name", prompt: Text("e.g. filesystem"), text: $name)
                        if isOverwritingExisting {
                            Text("An existing server with this name will be updated.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    switch transportKind {
                    case .stdio:
                        formField("Command", prompt: Text("e.g. npx"), text: $command)
                        formField(
                            "Arguments",
                            prompt: Text("e.g. -y @modelcontextprotocol/server-filesystem /path"),
                            text: $argumentsText
                        )

                        MCPKeyValueListEditor(
                            title: "Environment Variables",
                            keyPlaceholder: "Key",
                            valuePlaceholder: "Value",
                            pairs: $envPairs
                        )

                    case .http:
                        formField("URL", prompt: Text(verbatim: "https://example.com/mcp"), text: $url)

                        MCPKeyValueListEditor(
                            title: "HTTP Headers",
                            keyPlaceholder: "Header-Name",
                            valuePlaceholder: "Value",
                            pairs: $headerPairs
                        )
                    }
                }
            }
            .disabled(isSubmitting)

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                if isSubmitting {
                    ProgressView()
                        .controlSize(.small)
                    Text("Adding MCP server...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isSubmitting)

                Button(isOverwritingExisting ? "Update" : "Add") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func formField(
        _ title: LocalizedStringKey,
        prompt: Text,
        text: Binding<String>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.medium))
            TextField(title, text: text, prompt: prompt)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .onSubmit { submit() }
        }
    }

    private func submit() {
        guard let transport = buildTransport(), !trimmedName.isEmpty, !isSubmitting else { return }
        let serverName = trimmedName
        isSubmitting = true
        errorMessage = nil
        Task {
            do {
                try await onAdd(serverName, transport)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSubmitting = false
            }
        }
    }
}

private struct MCPKeyValueListEditor: View {
    let title: LocalizedStringKey
    let keyPlaceholder: LocalizedStringKey
    let valuePlaceholder: LocalizedStringKey
    @Binding var pairs: [MCPServerKeyValue]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button {
                    pairs.append(MCPServerKeyValue())
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
            }

            if !pairs.isEmpty {
                VStack(spacing: 6) {
                    ForEach($pairs) { $pair in
                        HStack(spacing: 8) {
                            TextField(keyPlaceholder, text: $pair.key)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))

                            TextField(valuePlaceholder, text: $pair.value)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))

                            Button {
                                pairs.removeAll { $0.id == pair.id }
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Remove")
                        }
                    }
                }
            }
        }
    }
}

#Preview("MCP Servers List") {
    MCPServersView(
        initialSections: [
            MCPConfigSection(
                plugin: nil,
                configURL: URL(fileURLWithPath: "/Users/noughts/.gemini/config/mcp_config.json"),
                servers: [
                    MCPServerEntry(
                        id: "mcp-platform-slack",
                        transport: .http(url: "https://example.com/slack/mcp", headers: [:]),
                        isDisabled: false
                    ),
                ],
                loadError: nil
            ),
            MCPConfigSection(
                plugin: AgyPlugin(name: "xcode-integration", enabled: true, path: "/Users/noughts/.gemini/config/plugins/xcode-integration"),
                configURL: URL(fileURLWithPath: "/Users/noughts/.gemini/config/plugins/xcode-integration/mcp_config.json"),
                servers: [
                    MCPServerEntry(
                        id: "xcode-integration_xcode",
                        transport: .stdio(command: "xcrun", args: ["mcpbridge"], env: [:]),
                        isDisabled: false
                    ),
                ],
                loadError: nil
            ),
        ]
    )
    .frame(width: 760, height: 520)
}

#Preview("Add MCP Server (Local)") {
    AddMCPServerSheet(initialKind: .stdio) { _, _ in }
}

#Preview("Add MCP Server (Remote)") {
    AddMCPServerSheet(initialKind: .http) { _, _ in }
}
