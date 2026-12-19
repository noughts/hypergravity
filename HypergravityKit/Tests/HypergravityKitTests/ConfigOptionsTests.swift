import Foundation
import Testing
@testable import HypergravityKit

@Suite
struct ConfigOptionsTests {
    @Test func configOptionMatchingCategoryMatchesCategoryOrId() {
        let modelByCategory = ACPConfigOption(
            id: "selected_model",
            name: "Model",
            category: "model",
            type: "select",
            currentValue: "m1",
            options: []
        )
        let thoughtById = ACPConfigOption(
            id: "thought_level",
            name: "Thinking",
            category: nil,
            type: "select",
            currentValue: "medium",
            options: []
        )

        #expect(configOption(matchingCategory: "model", in: [modelByCategory, thoughtById]) == modelByCategory)
        #expect(configOption(matchingCategory: "thought_level", in: [modelByCategory, thoughtById]) == thoughtById)
        #expect(configOption(matchingCategory: "mode", in: [modelByCategory, thoughtById]) == nil)
    }

    @Test func configOptionChoicesAppendsUnknownSelectedValue() {
        let option = ACPConfigOption(
            id: "thought_level",
            name: "Thinking",
            category: "thought_level",
            type: "select",
            currentValue: "medium",
            options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "medium", name: "Medium", description: nil)
            ]
        )

        #expect(configOptionChoices(for: option, selectedValue: nil).map(\.value) == ["low", "medium"])
        #expect(configOptionChoices(for: option, selectedValue: "low").map(\.value) == ["low", "medium"])
        #expect(configOptionChoices(for: option, selectedValue: "xhigh").map(\.value) == ["low", "medium", "xhigh"])
    }

    @Test func resolvedDraftConfigOptionsAppliesDefaultsAndPrioritizesPendingOverrides() {
        let base = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "m1", options: []),
            ACPConfigOption(id: "thought_level", name: "Thinking", category: "thought_level", type: "select", currentValue: "medium", options: []),
            ACPConfigOption(id: "mode", name: "Mode", category: "mode", type: "select", currentValue: "default", options: [])
        ]

        let withDefaults = resolvedDraftConfigOptions(
            base,
            defaultModel: "m2",
            defaultThoughtLevel: "high",
            pendingOverrides: [:]
        )
        #expect(configValues(of: withDefaults) == ["model": "m2", "thought_level": "high", "mode": "default"])

        let withPending = resolvedDraftConfigOptions(
            base,
            defaultModel: "m2",
            defaultThoughtLevel: "high",
            pendingOverrides: ["thought_level": "low"]
        )
        #expect(configValues(of: withPending) == ["model": "m2", "thought_level": "low", "mode": "default"])

        let withoutDefaults = resolvedDraftConfigOptions(
            base,
            defaultModel: nil,
            defaultThoughtLevel: "",
            pendingOverrides: [:]
        )
        #expect(configValues(of: withoutDefaults) == ["model": "m1", "thought_level": "medium", "mode": "default"])
    }

    @Test @MainActor func defaultModelAndThoughtLevelPersistInUserDefaults() {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = HypergravityStore(userDefaults: defaults)
        #expect(first.defaultModel == nil)
        #expect(first.defaultThoughtLevel == nil)

        first.defaultModel = "gemini-4-neon"
        first.defaultThoughtLevel = "high"

        let second = HypergravityStore(userDefaults: defaults)
        #expect(second.defaultModel == "gemini-4-neon")
        #expect(second.defaultThoughtLevel == "high")

        second.defaultModel = nil
        second.defaultThoughtLevel = ""

        let third = HypergravityStore(userDefaults: defaults)
        #expect(third.defaultModel == nil)
        #expect(third.defaultThoughtLevel == nil)
    }

    @Test @MainActor func thoughtTranslationStrategyDefaultsToHighFidelityAndPersists() {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = HypergravityStore(userDefaults: defaults)
        #expect(first.thoughtTranslationStrategy == .highFidelity)

        first.thoughtTranslationStrategy = .lowLatency
        #expect(HypergravityStore(userDefaults: defaults).thoughtTranslationStrategy == .lowLatency)

        defaults.set("unknown", forKey: "Hypergravity.thoughtTranslationStrategy")
        #expect(HypergravityStore(userDefaults: defaults).thoughtTranslationStrategy == .highFidelity)
    }

    @Test @MainActor func preventSleepWhileRunningPersistsAndControlsSystemAssertion() async throws {
        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let pidPrefix = "pid \(ProcessInfo.processInfo.processIdentifier)("
        let hasAssertion = { () async throws -> Bool in
            let output = try await runProcess(
                executablePath: "/usr/bin/pmset",
                arguments: ["-g", "assertions"]
            )
            #expect(output.status == 0)
            return output.stdout.split(separator: "\n").contains { line in
                line.contains(pidPrefix)
                    && line.contains("PreventUserIdleSystemSleep")
                    && line.contains(HypergravityStore.sleepPreventionReason)
            }
        }

        let first = HypergravityStore(userDefaults: defaults)
        defer { first.preventSleepWhileRunning = false }
        #expect(first.preventSleepWhileRunning == false)
        #expect(try await hasAssertion() == false)

        first.preventSleepWhileRunning = true
        #expect(try await hasAssertion() == true)

        first.disconnect()
        #expect(try await hasAssertion() == true)

        let second = HypergravityStore(userDefaults: defaults)
        defer { second.preventSleepWhileRunning = false }
        #expect(second.preventSleepWhileRunning == true)

        first.preventSleepWhileRunning = false
        #expect(try await hasAssertion() == true)

        second.preventSleepWhileRunning = false
        #expect(try await hasAssertion() == false)
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func newSessionAppliesConfiguredDefaultModelAndThoughtLevel() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        defer { store.disconnect() }

        store.defaultModel = "gemini-4-neon"
        store.defaultThoughtLevel = "xhigh"

        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }

        store.startNewSessionDraft()
        guard let sessionId = await store.createNewSession(cwd: "/tmp") else {
            Issue.record("Expected session to be created")
            return
        }

        let values = configValues(of: store.loadedSessions[sessionId]?.configOptions ?? [])
        #expect(values["model"] == "gemini-4-neon")
        #expect(values["thought_level"] == "xhigh")

        if let summary = store.sessions.first(where: { $0.sessionId == sessionId }) {
            await store.deleteSession(summary)
        } else {
            await store.deleteSession(ACPSessionSummary(sessionId: sessionId, cwd: "/tmp", title: "", updatedAt: nil))
        }
    }

    @Test func configOptionsForModelSelectsModelSpecificOrAgentDefault() {
        let proOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "gemini-3.1-pro", options: []),
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil)
            ])
        ]
        let neonOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "gemini-4-neon", options: []),
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "medium", name: "Medium", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil),
                ACPConfigChoice(value: "xhigh", name: "Extra", description: nil)
            ])
        ]
        let byModel = [
            "gemini-3.1-pro": proOptions,
            "gemini-4-neon": neonOptions
        ]

        #expect(configOptionsForModel("gemini-4-neon", agentDefaultConfigOptions: proOptions, configOptionsByModel: byModel) == neonOptions)
        #expect(configOptionsForModel("unknown-model", agentDefaultConfigOptions: proOptions, configOptionsByModel: byModel) == nil)
        #expect(configOptionsForModel(nil, agentDefaultConfigOptions: proOptions, configOptionsByModel: byModel) == proOptions)
        #expect(configOptionsForModel("", agentDefaultConfigOptions: proOptions, configOptionsByModel: byModel) == proOptions)
        #expect(configOptionsForModel(nil, agentDefaultConfigOptions: [], configOptionsByModel: byModel) == nil)
    }

    @Test func reconciledThoughtLevelClearsIncompatibleAndPreservesValidOrUnknown() {
        let proOptions = [
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil)
            ])
        ]
        let noThoughtOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "m1", options: [])
        ]

        #expect(reconciledThoughtLevel("xhigh", forModelConfigOptions: proOptions) == nil)
        #expect(reconciledThoughtLevel("medium", forModelConfigOptions: proOptions) == nil)
        #expect(reconciledThoughtLevel("high", forModelConfigOptions: proOptions) == "high")
        #expect(reconciledThoughtLevel("low", forModelConfigOptions: noThoughtOptions) == nil)
        #expect(reconciledThoughtLevel("xhigh", forModelConfigOptions: nil) == "xhigh")
        #expect(reconciledThoughtLevel(nil, forModelConfigOptions: proOptions) == nil)
        #expect(reconciledThoughtLevel("", forModelConfigOptions: proOptions) == nil)
    }

    @Test func pruneIncompatibleOverridesDropsUnsupportedChoicesAndKeepsValidOnes() {
        let proOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "gemini-3.1-pro", options: [
                ACPConfigChoice(value: "gemini-3.1-pro", name: "Gemini 3.1 Pro", description: nil),
                ACPConfigChoice(value: "gemini-4-neon", name: "Gemini 4 Neon", description: nil)
            ]),
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil)
            ]),
            ACPConfigOption(id: "mode", name: "Mode", category: "mode", type: "select", currentValue: "default", options: [
                ACPConfigChoice(value: "default", name: "Default", description: nil),
                ACPConfigChoice(value: "plan", name: "Plan", description: nil)
            ])
        ]

        let prunedIncompatible = pruneIncompatibleOverrides(
            ["model": "gemini-3.1-pro", "thought_level": "xhigh", "mode": "plan"],
            for: proOptions
        )
        #expect(prunedIncompatible == ["model": "gemini-3.1-pro", "mode": "plan"])

        let keptCompatible = pruneIncompatibleOverrides(
            ["model": "gemini-3.1-pro", "thought_level": "high", "mode": "plan"],
            for: proOptions
        )
        #expect(keptCompatible == ["model": "gemini-3.1-pro", "thought_level": "high", "mode": "plan"])
    }

    @Test func resolvedDraftConfigOptionsUsesModelSpecificThoughtChoicesAndClampsIncompatibleValues() {
        let modelChoices = [
            ACPConfigChoice(value: "gemini-3.1-pro", name: "Gemini 3.1 Pro", description: nil),
            ACPConfigChoice(value: "gemini-4-neon", name: "Gemini 4 Neon", description: nil)
        ]
        let modeChoices = [
            ACPConfigChoice(value: "default", name: "Default", description: nil),
            ACPConfigChoice(value: "accept-edits", name: "Accept edits", description: nil)
        ]
        let proOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "gemini-3.1-pro", options: modelChoices),
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil)
            ]),
            ACPConfigOption(id: "mode", name: "Mode", category: "mode", type: "select", currentValue: "accept-edits", options: modeChoices)
        ]
        let neonOptions = [
            ACPConfigOption(id: "model", name: "Model", category: "model", type: "select", currentValue: "gemini-4-neon", options: modelChoices),
            ACPConfigOption(id: "thought_level", name: "Thinking Level", category: "thought_level", type: "select", currentValue: "low", options: [
                ACPConfigChoice(value: "low", name: "Low", description: nil),
                ACPConfigChoice(value: "medium", name: "Medium", description: nil),
                ACPConfigChoice(value: "high", name: "High", description: nil),
                ACPConfigChoice(value: "xhigh", name: "Extra", description: nil)
            ]),
            ACPConfigOption(id: "mode", name: "Mode", category: "mode", type: "select", currentValue: "default", options: modeChoices)
        ]
        let byModel = [
            "gemini-3.1-pro": proOptions,
            "gemini-4-neon": neonOptions
        ]

        // Default model = neon while cached base is pro -> gets neon's thought_level choices, keeps inherited mode
        let neonDraft = resolvedDraftConfigOptions(
            proOptions,
            configOptionsByModel: byModel,
            defaultModel: "gemini-4-neon",
            defaultThoughtLevel: "xhigh",
            pendingOverrides: [:]
        )
        #expect(configValues(of: neonDraft) == ["model": "gemini-4-neon", "thought_level": "xhigh", "mode": "accept-edits"])
        #expect(configOption(matchingCategory: "thought_level", in: neonDraft)?.options.map(\.value) == ["low", "medium", "high", "xhigh"])

        // Pending override switches to pro while defaultThoughtLevel is xhigh -> clamps to pro's valid default ("low")
        let switchedToPro = resolvedDraftConfigOptions(
            neonOptions,
            configOptionsByModel: byModel,
            defaultModel: "gemini-4-neon",
            defaultThoughtLevel: "xhigh",
            pendingOverrides: ["model": "gemini-3.1-pro"]
        )
        #expect(configValues(of: switchedToPro) == ["model": "gemini-3.1-pro", "thought_level": "low", "mode": "default"])
        #expect(configOption(matchingCategory: "thought_level", in: switchedToPro)?.options.map(\.value) == ["low", "high"])

        // Without model catalog loaded yet, preserves defaultThoughtLevel so createNewSession can apply model then thought_level
        let withoutCatalog = resolvedDraftConfigOptions(
            proOptions,
            configOptionsByModel: [:],
            defaultModel: "gemini-4-neon",
            defaultThoughtLevel: "xhigh",
            pendingOverrides: [:]
        )
        #expect(configValues(of: withoutCatalog) == ["model": "gemini-4-neon", "thought_level": "xhigh", "mode": "accept-edits"])
    }

    @Test(.enabled(if: liveAgyTestsEnabled))
    @MainActor func loadModelConfigOptionsProvidesModelSpecificThoughtLevelsAndReconcilesDefaults() async throws {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard resolveAgyExecutablePath(
            environment: env,
            homeDirectory: home,
            isExecutable: { FileManager.default.isExecutableFile(atPath: $0) }
        ) != nil else {
            return
        }

        let suiteName = "HypergravityKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HypergravityStore(userDefaults: defaults)
        defer { store.disconnect() }

        await store.connect()
        guard case .ready = store.connectionState else {
            Issue.record("Failed to connect to agy")
            return
        }

        await store.loadModelConfigOptionsIfNeeded()

        let modelChoices = store.availableModelConfigOption?.options.map(\.value) ?? []
        #expect(!modelChoices.isEmpty)

        var thoughtChoicesByModel: [String: [String]] = [:]
        for modelId in modelChoices {
            store.defaultModel = modelId
            thoughtChoicesByModel[modelId] = store.availableThoughtLevelConfigOption?.options.map(\.value) ?? []
        }

        // Find a pair of models where widerModel supports a thought_level value that narrowerModel does not
        var pair: (wider: String, narrower: String, incompatible: String, shared: String?)?
        for wider in modelChoices {
            let widerChoices = thoughtChoicesByModel[wider] ?? []
            guard !widerChoices.isEmpty else { continue }
            for narrower in modelChoices where narrower != wider {
                let narrowerChoices = thoughtChoicesByModel[narrower] ?? []
                guard !narrowerChoices.isEmpty else { continue }
                let narrowerSet = Set(narrowerChoices)
                if let incompatible = widerChoices.first(where: { !narrowerSet.contains($0) }) {
                    let shared = widerChoices.first(where: { narrowerSet.contains($0) })
                    pair = (wider: wider, narrower: narrower, incompatible: incompatible, shared: shared)
                    break
                }
            }
            if pair != nil { break }
        }

        let matched = try #require(pair, "Expected agy to expose models with differing thought_level choices")
        let widerChoices = try #require(thoughtChoicesByModel[matched.wider])
        let narrowerChoices = try #require(thoughtChoicesByModel[matched.narrower])

        store.defaultModel = matched.wider
        #expect(store.availableThoughtLevelConfigOption?.options.map(\.value) == widerChoices)

        store.defaultThoughtLevel = matched.incompatible
        store.defaultModel = matched.narrower
        #expect(store.availableThoughtLevelConfigOption?.options.map(\.value) == narrowerChoices)
        #expect(store.defaultThoughtLevel == nil)

        if let shared = matched.shared {
            store.defaultThoughtLevel = shared
            store.defaultModel = matched.wider
            #expect(store.defaultThoughtLevel == shared)
            #expect(store.availableThoughtLevelConfigOption?.options.map(\.value) == widerChoices)
        } else {
            store.defaultModel = matched.wider
        }

        // New session draft also reflects per-model thought_level options and updates on model switch
        store.startNewSessionDraft()
        #expect(configOption(matchingCategory: "thought_level", in: store.draftConfigOptions)?.options.map(\.value) == widerChoices)
        store.setConfigOption(configId: "thought_level", value: matched.incompatible)
        #expect(configValues(of: store.draftConfigOptions)["thought_level"] == matched.incompatible)

        store.setConfigOption(configId: "model", value: matched.narrower)
        let draftThought = configOption(matchingCategory: "thought_level", in: store.draftConfigOptions)
        #expect(draftThought?.options.map(\.value) == narrowerChoices)
        #expect(draftThought?.currentValue != matched.incompatible)
    }
}
