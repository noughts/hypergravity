import AppKit
import SwiftUI

struct MCPServersView: View {
    private let configURL: URL
    @State private var servers: [MCPServerEntry] = []
    @State private var searchText = ""
    @State private var selectedFilter: MCPServerFilter = .all
    @State private var errorMessage: String?

    init(configURL: URL = mcpConfigFileURL()) {
        self.configURL = configURL
    }

    private var filteredServers: [MCPServerEntry] {
        filterMCPServers(servers, filter: selectedFilter, query: searchText)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    searchAndFilters
                    content
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                // Fill at least the viewport so empty states can center vertically.
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reload()
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("MCP Servers")
                .font(.title.weight(.bold))

            Spacer()

            Button {
                reload()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Reload MCP Servers")

            Menu {
                Button {
                    openConfigFile()
                } label: {
                    Label("Open mcp_config.json", systemImage: "doc.text")
                }

                Button {
                    revealConfigFile()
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
                    .font(.body)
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
                            .font(.callout.weight(isSelected ? .medium : .regular))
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
    private var content: some View {
        if let errorMessage {
            VStack(alignment: .leading, spacing: 6) {
                Label("Failed to load MCP configuration", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.red.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
        } else if servers.isEmpty {
            ContentUnavailableView {
                Label("No MCP Servers Configured", systemImage: "powerplug")
            } description: {
                Text("Add MCP servers with `agy mcp add` or edit \(abbreviateHomePath(configURL.path)).")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Configured Servers")
                        .font(.headline)
                    Spacer()
                    Text(abbreviateHomePath(configURL.path))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if filteredServers.isEmpty {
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
                    VStack(spacing: 0) {
                        ForEach(Array(filteredServers.enumerated()), id: \.element.id) { index, server in
                            MCPServerRowView(
                                server: server,
                                onOpenConfig: openConfigFile
                            )
                            if index < filteredServers.count - 1 {
                                Divider()
                                    .padding(.leading, 48)
                            }
                        }
                    }
                }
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

    private func reload() {
        do {
            servers = try loadMCPServers(at: configURL)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openConfigFile() {
        let target = configURL.resolvingSymlinksInPath()
        if FileManager.default.fileExists(atPath: target.path) {
            NSWorkspace.shared.open(target)
        } else {
            revealConfigFile()
        }
    }

    private func revealConfigFile() {
        let target = configURL.resolvingSymlinksInPath()
        if FileManager.default.fileExists(atPath: target.path) {
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } else {
            NSWorkspace.shared.open(target.deletingLastPathComponent())
        }
    }
}

private struct MCPServerRowView: View {
    let server: MCPServerEntry
    let onOpenConfig: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: server.isLocal ? "terminal" : "globe")
                .font(.body)
                .foregroundStyle(server.isEnabled ? .primary : .secondary)
                .frame(width: 36, height: 36)
                .background(
                    Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(server.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(server.isEnabled ? .primary : .secondary)
                        .lineLimit(1)

                    if server.isDisabled {
                        Text("Disabled")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Color.primary.opacity(0.08),
                                in: Capsule()
                            )
                    } else {
                        Circle()
                            .fill(.green)
                            .frame(width: 6, height: 6)
                            .help("Enabled")
                    }
                }

                HStack(spacing: 6) {
                    Text(server.isLocal ? "Local MCP Server" : "Remote MCP Server")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )

                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)

                    Text(server.summaryText)
                        .font(.system(.callout, design: .monospaced))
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
        .opacity(server.isEnabled ? 1 : 0.7)
    }

    private func copySummary() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(server.summaryText, forType: .string)
    }
}
