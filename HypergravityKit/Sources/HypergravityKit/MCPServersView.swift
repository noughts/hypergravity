import AppKit
import SwiftUI

struct MCPServersView: View {
    private let configURL: URL
    private let shouldAutoReload: Bool
    @Environment(\.appearsActive) private var appearsActive
    /// 読み込み前は nil。グローバル設定のセクションが先頭、続いてプラグインのセクションが並ぶ
    @State private var sections: [MCPConfigSection]?
    @State private var pluginsErrorMessage: String?
    /// 変えると `.task(id:)` が前回の読み込みを取り消して読み込み直す
    @State private var reloadToken = 0
    @State private var searchText = ""
    @State private var selectedFilter: MCPServerFilter = .all

    init(configURL: URL = mcpConfigFileURL(), initialSections: [MCPConfigSection]? = nil) {
        self.configURL = configURL
        self.shouldAutoReload = initialSections == nil
        _sections = State(initialValue: initialSections)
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
            guard isActive, shouldAutoReload else { return }
            reloadToken += 1
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                Text("MCP Servers")
                    .font(.largeTitle.weight(.bold))

                Spacer()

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

            Text("Manage, authenticate, and check MCP server status with `agy mcp` or `/mcp` in `agy`.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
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

        if let pluginsErrorMessage {
            MCPErrorBanner(title: "Failed to load plugins", message: pluginsErrorMessage)
        }

        if !hasConfiguredServers {
            ContentUnavailableView {
                Label("No MCP Servers Configured", systemImage: "powerplug")
            } description: {
                Text("Add MCP servers with `agy mcp add` or edit \(abbreviateHomePath(configURL.path)).")
            } actions: {
                Button("Open mcp_config.json") {
                    openConfigFile(configURL)
                }
                .buttonStyle(.bordered)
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
                    onOpenConfig: { openConfigFile(section.configURL) }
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
    let onOpenConfig: () -> Void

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
                        onOpenConfig: onOpenConfig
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
    let onOpenConfig: () -> Void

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

#Preview("MCP Servers List") {
    MCPServersView(
        initialSections: [
            MCPConfigSection(
                plugin: nil,
                configURL: URL(fileURLWithPath: "/Users/noughts/.gemini/config/mcp_config.json"),
                servers: [
                    MCPServerEntry(
                        id: "mcp-platform-slack",
                        transport: .http(url: "https://example.com/slack/mcp"),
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
                        transport: .stdio(command: "xcrun", args: ["mcpbridge"]),
                        isDisabled: false
                    ),
                ],
                loadError: nil
            ),
        ]
    )
    .frame(width: 760, height: 520)
}
