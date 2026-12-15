import Foundation
import SwiftUI

struct NewSessionView: View {
    @Bindable var store: HypergravityStore
    @Binding var isComposerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if store.isCreatingSession {
                ProgressView("Starting session...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Spacer()

                    VStack(alignment: .leading, spacing: 0) {
                        VerticalFittingScrollView {
                            workspaceListContent
                        }

                        Divider()
                            .padding(.vertical, 6)

                        Button {
                            store.chooseWorkspaceFolder()
                            isComposerFocused = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.badge.plus")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16)
                                Text("Choose Folder...")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(6)
                    .frame(maxWidth: 340)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                    )

                    NewSessionOptionsCard(
                        useWorktree: $store.useWorktreeForNewSession,
                        canCreateWorktree: store.canCreateWorktreeForSelectedWorkspace,
                        selectedWorktreeBaseRef: $store.selectedWorktreeBaseRef,
                        fetchRemoteForWorktree: $store.fetchRemoteForWorktree,
                        worktreeBaseBranches: store.selectedWorkspaceBranches,
                        configOptions: visibleConfigOptions(
                            store.draftConfigOptions,
                            skipPermissionPrompts: store.skipPermissionPrompts
                        )
                    ) { configId, value in
                        store.setConfigOption(configId: configId, value: value)
                    }
                    .frame(maxWidth: 340)
                    .fixedSize(horizontal: false, vertical: true)

                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            ComposerAreaView(
                store: store,
                workspacePath: store.selectedWorkspacePath,
                isRunning: false,
                errorMessage: store.activeErrorMessage,
                replySuggestionSource: nil,
                isFocused: $isComposerFocused
            )
            .zIndex(10)
        }
        .task(id: store.isConnected) {
            if store.isConnected {
                await store.loadModelConfigOptionsIfNeeded()
            }
        }
    }

    private var workspaceListContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !store.favoriteWorkspaces.isEmpty {
                Text("Favorites")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 4)

                ForEach(store.favoriteWorkspaces, id: \.self) { path in
                    workspaceRow(path: path, isFavorite: true)
                }

                if !store.recentWorkspaces.isEmpty {
                    Divider()
                        .padding(.vertical, 6)

                    Text("Recent")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 4)
                }
            }

            ForEach(store.recentWorkspaces, id: \.self) { path in
                workspaceRow(path: path, isFavorite: false)
            }
        }
    }

    private func workspaceRow(path: String, isFavorite: Bool) -> some View {
        let isSelected = normalizeWorkspacePath(path) == normalizeWorkspacePath(store.selectedWorkspacePath)
        return HStack(spacing: 4) {
            Button {
                store.selectWorkspaceDirectory(path)
                isComposerFocused = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(URL(fileURLWithPath: path).lastPathComponent)
                            .font(.title3.weight(isSelected ? .medium : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(abbreviateHomePath(path))
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(path)

            Button {
                store.toggleFavoriteWorkspace(path)
            } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.body)
                    .foregroundStyle(isFavorite ? Color.yellow : Color.secondary.opacity(0.6))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFavorite ? Text("Remove from Favorites") : Text("Add to Favorites"))
            .help(isFavorite ? LocalizedStringKey("Remove from Favorites") : LocalizedStringKey("Add to Favorites"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .background(
            isSelected ? Color.primary.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }
}

/// 収まるときはコンテンツの高さに縮み、収まらないときだけ縦スクロールするコンテナ。
/// `ViewThatFits` は親 `VStack` のレイアウト計測ごとに子サブツリーを再構築・再計測して
/// 入力遅延の原因になるため、単一の `ScrollView` と計測済み `maxHeight` で実現する。
private struct VerticalFittingScrollView<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    if abs(contentHeight - newHeight) > 0.5 {
                        contentHeight = newHeight
                    }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: contentHeight > 0 ? contentHeight : nil)
    }
}

private struct NewSessionOptionsCard: View {
    @Binding var useWorktree: Bool
    let canCreateWorktree: Bool
    @Binding var selectedWorktreeBaseRef: String?
    @Binding var fetchRemoteForWorktree: Bool
    let worktreeBaseBranches: GitWorktreeBaseBranches
    let configOptions: [ACPConfigOption]
    let onSelectConfigOption: (String, String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(canCreateWorktree ? .secondary : .tertiary)
                    .frame(width: 16, alignment: .center)
                Text("Worktree")
                    .foregroundStyle(canCreateWorktree ? .secondary : .tertiary)
                Spacer(minLength: 8)
                Toggle("Worktree", isOn: $useWorktree)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!canCreateWorktree)
            }
            .help(
                canCreateWorktree
                    ? LocalizedStringKey("Create an isolated Git worktree for this session")
                    : LocalizedStringKey("Select a Git repository to create a worktree")
            )

            if useWorktree && canCreateWorktree {
                WorktreeBaseBranchRow(
                    selectedBaseRef: $selectedWorktreeBaseRef,
                    branches: worktreeBaseBranches
                )

                HStack(spacing: 8) {
                    Image(systemName: "arrow.clockwise")
                        .foregroundStyle(.secondary)
                        .frame(width: 16, alignment: .center)
                    Text("Fetch Remote")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Toggle("Fetch Remote", isOn: $fetchRemoteForWorktree)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .help(LocalizedStringKey("Fetch the latest state from the remote before creating the worktree"))
            }

            ForEach(configOptions) { option in
                ConfigOptionRow(option: option) { value in
                    onSelectConfigOption(option.id, value)
                }
            }
        }
        .font(.body)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }
}

private struct WorktreeBaseBranchRow: View {
    @Binding var selectedBaseRef: String?
    let branches: GitWorktreeBaseBranches

    // borderlessButton の Menu ラベルは環境のフォントを継承しないため、明示的に引き継ぐ。
    @Environment(\.font) private var font

    private var effectiveBaseRef: String? {
        selectedBaseRef ?? branches.defaultBranch?.refName
    }

    private var currentLabel: String {
        if let selectedBaseRef {
            return branches.option(for: selectedBaseRef)?.displayName
                ?? displayNameForGitRef(selectedBaseRef)
        }
        return branches.defaultBranch?.displayName ?? String(localized: "Default")
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.turn.down.right")
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .center)
            Text("Base Branch")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            if branches.isEmpty {
                Text(currentLabel)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Menu {
                    if !branches.remoteBranches.isEmpty {
                        Section("Remote") {
                            ForEach(branches.remoteBranches) { branch in
                                Button {
                                    selectedBaseRef = branch.refName
                                } label: {
                                    if effectiveBaseRef == branch.refName {
                                        Label(branch.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(branch.displayName)
                                    }
                                }
                            }
                        }
                    }

                    if !branches.localBranches.isEmpty {
                        Section("Local") {
                            ForEach(branches.localBranches) { branch in
                                Button {
                                    selectedBaseRef = branch.refName
                                } label: {
                                    if effectiveBaseRef == branch.refName {
                                        Label(branch.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(branch.displayName)
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Text(currentLabel)
                        .font(font)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .help(LocalizedStringKey("Choose the base branch for the new worktree"))
    }
}

#Preview("New Session Options (Worktree Base Branch)") {
    @Previewable @State var useWorktree = true
    @Previewable @State var selectedBaseRef: String? = nil
    @Previewable @State var selectedLongBaseRef: String? = "refs/remotes/origin/feat/worktree-base-branch-selector"
    @Previewable @State var fetchRemote = true

    let branches = GitWorktreeBaseBranches(
        defaultBranch: GitBranchOption(refName: "refs/remotes/origin/main", displayName: "origin/main", kind: .remote),
        localBranches: [
            GitBranchOption(refName: "refs/heads/main", displayName: "main", kind: .local),
            GitBranchOption(refName: "refs/heads/hypergravity/pine-harbor-0947", displayName: "hypergravity/pine-harbor-0947", kind: .local)
        ],
        remoteBranches: [
            GitBranchOption(refName: "refs/remotes/origin/main", displayName: "origin/main", kind: .remote),
            GitBranchOption(refName: "refs/remotes/origin/feat/worktree-base-branch-selector", displayName: "origin/feat/worktree-base-branch-selector", kind: .remote)
        ]
    )
    let configOptions = [
        ACPConfigOption(
            id: "model",
            name: "Model",
            category: "model",
            type: "select",
            currentValue: "gemini-4-neon",
            options: [ACPConfigChoice(value: "gemini-4-neon", name: "Gemini 4 Neon", description: nil)]
        ),
        ACPConfigOption(
            id: "thought_level",
            name: "Thinking Level",
            category: "thought_level",
            type: "select",
            currentValue: "medium",
            options: [ACPConfigChoice(value: "medium", name: "Medium", description: nil)]
        )
    ]

    return VStack(spacing: 16) {
        NewSessionOptionsCard(
            useWorktree: $useWorktree,
            canCreateWorktree: true,
            selectedWorktreeBaseRef: $selectedBaseRef,
            fetchRemoteForWorktree: $fetchRemote,
            worktreeBaseBranches: branches,
            configOptions: configOptions
        ) { _, _ in }
        .frame(width: 340)

        NewSessionOptionsCard(
            useWorktree: .constant(true),
            canCreateWorktree: true,
            selectedWorktreeBaseRef: $selectedLongBaseRef,
            fetchRemoteForWorktree: .constant(false),
            worktreeBaseBranches: branches,
            configOptions: configOptions
        ) { _, _ in }
        .frame(width: 340)
    }
    .padding(24)
}

#Preview("New Session Creating") {
    let defaults = UserDefaults(suiteName: "HypergravityPreview.\(UUID().uuidString)")!
    let store = HypergravityStore(userDefaults: defaults)
    store.connectionState = .ready(
        serverName: "Antigravity ACP Server",
        serverVersion: "1.5.27",
        promptCapabilities: ACPPromptCapabilities(image: true)
    )
    store.isCreatingSession = true

    return ContentView(store: store)
        .frame(width: 980, height: 640)
}
