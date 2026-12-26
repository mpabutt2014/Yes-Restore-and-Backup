//
//  ModelRulesView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

private enum ModelRulesPlatformTab: String, CaseIterable, Identifiable {
    case intel = "Intel Macs (x86_64)"
    case intelT2DFU = "Intel T2 DFU (BridgeOS)"
    case appleSilicon = "Apple Silicon (M-Series)"

    var id: String { rawValue }

    var draftKey: String {
        switch self {
        case .intel: return "Intel"
        case .intelT2DFU: return "IntelT2DFU"
        case .appleSilicon: return "AppleSilicon"
        }
    }

    static func fromDraftKey(_ key: String) -> ModelRulesPlatformTab {
        switch key {
        case "IntelT2DFU", ModelRulesPlatformTab.intelT2DFU.rawValue:
            return .intelT2DFU
        case "AppleSilicon", ModelRulesPlatformTab.appleSilicon.rawValue:
            return .appleSilicon
        default:
            return .intel
        }
    }
}

struct ModelRulesView: View {
    @Bindable var controller: AppController
    @State private var cachedIntelFamilies: [String] = ["All"]
    @State private var cachedT2Families: [String] = ["All"]
    @State private var cachedMSeriesFamilies: [String] = ["All"]
    @State private var showResetOverridesConfirm: Bool = false

    private var selectedPlatform: ModelRulesPlatformTab {
        ModelRulesPlatformTab.fromDraftKey(controller.modelRulesDraft.selectedPlatform)
    }

    private var platformBinding: Binding<ModelRulesPlatformTab> {
        Binding(
            get: { ModelRulesPlatformTab.fromDraftKey(controller.modelRulesDraft.selectedPlatform) },
            set: { newTab in
                if controller.modelRulesDraft.selectedPlatform != newTab.draftKey {
                    controller.modelRulesDraft.selectedPlatform = newTab.draftKey
                    controller.modelRulesDraft.selectedFamily = "All"
                }
            }
        )
    }

    private var searchTextBinding: Binding<String> {
        Binding(
            get: { controller.modelRulesDraft.searchText },
            set: { controller.modelRulesDraft.searchText = $0 }
        )
    }

    private var selectedFamilyBinding: Binding<String> {
        Binding(
            get: { controller.modelRulesDraft.selectedFamily },
            set: { controller.modelRulesDraft.selectedFamily = $0 }
        )
    }

    private var searchText: String { controller.modelRulesDraft.searchText }
    private var selectedFamily: String { controller.modelRulesDraft.selectedFamily }

    private var activeFamilies: [String] {
        switch selectedPlatform {
        case .intel: return cachedIntelFamilies
        case .intelT2DFU: return cachedT2Families
        case .appleSilicon: return cachedMSeriesFamilies
        }
    }

    private func rebuildFamilyCaches() {
        cachedIntelFamilies = ["All"] + Array(Set(controller.intelModels.map(\.family))).sorted()
        cachedT2Families = ["All"] + Array(Set(controller.intelT2DFU.models.map(\.family))).sorted()
        cachedMSeriesFamilies = ["All"] + Array(Set(controller.appleSilicon.models.map(\.family))).sorted()
    }

    private var filteredIntelModels: [IntelMacModel] {
        controller.intelModels.filter { model in
            let matchesFamily = (selectedFamily == "All") || (model.family == selectedFamily)
            let aNum = IntelTDMModelDetector.aNumber(forModelIdentifier: model.modelIdentifier) ?? ""
            let matchesSearch = searchText.isEmpty
                || model.modelIdentifier.localizedCaseInsensitiveContains(searchText)
                || model.marketingName.localizedCaseInsensitiveContains(searchText)
                || model.latestOSName.localizedCaseInsensitiveContains(searchText)
                || aNum.localizedCaseInsensitiveContains(searchText)
            return matchesFamily && matchesSearch
        }
    }

    private var filteredT2Models: [IntelT2MacModel] {
        controller.intelT2DFU.models.filter { model in
            let matchesFamily = (selectedFamily == "All") || (model.family == selectedFamily)
            let matchesSearch = searchText.isEmpty
                || model.macModelIdentifier.localizedCaseInsensitiveContains(searchText)
                || model.iBridgeIdentifier.localizedCaseInsensitiveContains(searchText)
                || model.marketingName.localizedCaseInsensitiveContains(searchText)
                || model.aNumber.localizedCaseInsensitiveContains(searchText)
                || model.bdidHex.localizedCaseInsensitiveContains(searchText)
                || model.dfuPortLocation.localizedCaseInsensitiveContains(searchText)
            return matchesFamily && matchesSearch
        }
    }

    private var filteredMSeriesModels: [AppleSiliconMacModel] {
        controller.appleSilicon.models.filter { model in
            let matchesFamily = (selectedFamily == "All") || (model.family == selectedFamily)
            let matchesSearch = searchText.isEmpty
                || model.modelIdentifier.localizedCaseInsensitiveContains(searchText)
                || model.marketingName.localizedCaseInsensitiveContains(searchText)
                || model.chipFamily.localizedCaseInsensitiveContains(searchText)
                || model.dfuPortLocation.localizedCaseInsensitiveContains(searchText)
            return matchesFamily && matchesSearch
        }
    }

    private var hasActiveFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedFamily != "All"
    }

    private var canModifyModelOverrides: Bool {
        controller.auth.hasPermission(.backupAndImageLibrary)
    }

    private var shownCount: Int {
        switch selectedPlatform {
        case .intel: return filteredIntelModels.count
        case .intelT2DFU: return filteredT2Models.count
        case .appleSilicon: return filteredMSeriesModels.count
        }
    }

    private var totalCount: Int {
        switch selectedPlatform {
        case .intel: return controller.intelModels.count
        case .intelT2DFU: return controller.intelT2DFU.models.count
        case .appleSilicon: return controller.appleSilicon.models.count
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Architecture", selection: platformBinding) {
                Text("Intel Macs (\(controller.intelModels.count))").tag(ModelRulesPlatformTab.intel)
                Text("Intel T2 DFU (\(controller.intelT2DFU.models.count))").tag(ModelRulesPlatformTab.intelT2DFU)
                Text("Apple Silicon (\(controller.appleSilicon.models.count))").tag(ModelRulesPlatformTab.appleSilicon)
            }
            .pickerStyle(.segmented)
            .padding([.horizontal, .top], 20)

            HStack(spacing: 10) {
                TextField(searchPlaceholder, text: searchTextBinding)
                    .textFieldStyle(.roundedBorder)

                Picker("Family", selection: selectedFamilyBinding) {
                    ForEach(activeFamilies, id: \.self) { fam in
                        Text(fam).tag(fam)
                    }
                }
                .frame(width: 170)

                Text("Showing \(shownCount) of \(totalCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if hasActiveFilters {
                    Button("Clear") {
                        controller.modelRulesDraft.searchText = ""
                        controller.modelRulesDraft.selectedFamily = "All"
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 20)

            switch selectedPlatform {
            case .intel:
                intelRulesList
            case .intelT2DFU:
                intelT2RulesList
            case .appleSilicon:
                appleSiliconRulesList
            }
        }
        .navigationTitle("Model Rules")
        .toolbar {
            ToolbarItemGroup {
                if canModifyModelOverrides && selectedPlatform == .intel && !controller.modelOverrides.isEmpty {
                    Button {
                        showResetOverridesConfirm = true
                    } label: {
                        Label("Reset Overrides (\(controller.modelOverrides.count))", systemImage: "arrow.uturn.backward")
                    }
                }

                Button {
                    Task {
                        await controller.refreshImages()
                        await controller.appleSilicon.refreshLocalIPSWs(drivePath: controller.activeDrivePath)
                        await controller.intelT2DFU.refreshAll(drivePath: controller.activeDrivePath, checkRemoteFeed: false)
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        }
        .alert("Reset All Model Overrides?", isPresented: $showResetOverridesConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Reset All (\(controller.modelOverrides.count))", role: .destructive) {
                Task {
                    for key in Array(controller.modelOverrides.keys) {
                        await controller.setOverride(imageName: nil, forModelID: key)
                    }
                }
            }
        } message: {
            Text("This will clear all \(controller.modelOverrides.count) custom Intel Mac model-to-image override(s) and revert every model to automatic latest-OS matching.")
        }
        .onAppear {
            rebuildFamilyCaches()
            if !activeFamilies.contains(controller.modelRulesDraft.selectedFamily) {
                controller.modelRulesDraft.selectedFamily = "All"
            }
        }
        .onChange(of: controller.intelModels.count) { _, _ in rebuildFamilyCaches() }
        .onChange(of: controller.intelT2DFU.models.count) { _, _ in rebuildFamilyCaches() }
        .onChange(of: controller.appleSilicon.models.count) { _, _ in rebuildFamilyCaches() }
        .task {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                if controller.appleSilicon.localIPSWs.isEmpty {
                    await controller.appleSilicon.refreshLocalIPSWs(drivePath: controller.activeDrivePath)
                }
                if controller.intelT2DFU.localIPSWs.isEmpty {
                    await controller.intelT2DFU.refreshAll(drivePath: controller.activeDrivePath)
                }
            }
        }
    }

    private var searchPlaceholder: String {
        switch selectedPlatform {
        case .intel:
            return "Search Intel model ID, A-Number (A2179), name, or macOS version…"
        case .intelT2DFU:
            return "Search T2 model ID, iBridge2,*, A-Number, BDID (0x3F), or DFU port…"
        case .appleSilicon:
            return "Search M-Series model ID, name, chip (M1–M4), or DFU port…"
        }
    }

    private var emptySearchView: some View {
        ContentUnavailableView {
            Label("No Matching Models", systemImage: "magnifyingglass")
        } description: {
            Text("No \(selectedPlatform.rawValue) match your current search or family filter.")
        } actions: {
            Button("Clear Filters") {
                controller.modelRulesDraft.searchText = ""
                controller.modelRulesDraft.selectedFamily = "All"
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Intel Macs Rules List

    @ViewBuilder
    private var intelRulesList: some View {
        if filteredIntelModels.isEmpty {
            emptySearchView
        } else {
            List(filteredIntelModels) { model in
                let matched = controller.bestImage(for: model)
                let overrideName = controller.modelOverrides[model.modelIdentifier]
                let isUsingOverride = (overrideName != nil && matched?.fileName == overrideName)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(model.modelIdentifier)
                                .font(.system(.subheadline, design: .monospaced).bold())
                            if let aNum = IntelTDMModelDetector.aNumber(forModelIdentifier: model.modelIdentifier) {
                                StatusPill(text: aNum, color: .blue)
                            }
                            if model.hasT2 {
                                StatusPill(text: "T2", color: .orange)
                            }
                        }
                        Text(model.marketingName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(model.latestOSLabel)
                            .font(.subheadline.weight(.medium))
                        if let matched {
                            Text(isUsingOverride ? "Override: \(matched.fileName)" : "Auto: \(matched.fileName)")
                                .font(.caption)
                                .foregroundStyle(isUsingOverride ? .blue : .green)
                            if let overrideName, !isUsingOverride {
                                Text("Override missing (\(overrideName)) — falling back to Auto")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        } else if let overrideName {
                            Text("Override missing in imgs/: \(overrideName)")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Text("Missing image in imgs/")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    if canModifyModelOverrides {
                        Menu {
                            Button {
                                Task { await controller.setOverride(imageName: nil, forModelID: model.modelIdentifier) }
                            } label: {
                                if overrideName == nil {
                                    Label("Auto-Match Latest Supported OS", systemImage: "checkmark")
                                } else {
                                    Text("Auto-Match Latest Supported OS")
                                }
                            }
                            if !controller.images.isEmpty {
                                Divider()
                                ForEach(controller.images) { img in
                                    let compat = ModelImageCompatibilityStatus.evaluate(image: img, model: model)
                                    Button {
                                        Task { await controller.setOverride(imageName: img.fileName, forModelID: model.modelIdentifier) }
                                    } label: {
                                        if overrideName == img.fileName {
                                            Label("\(img.fileName) (\(img.displayOS))", systemImage: "checkmark")
                                        } else if compat.isIncompatible {
                                            Text("⊘ \(img.fileName) (\(img.displayOS) — Incompatible)")
                                        } else {
                                            Text("\(img.fileName) (\(img.displayOS))")
                                        }
                                    }
                                    .disabled(compat.isIncompatible)
                                }
                            }
                        } label: {
                            Label("Rule", systemImage: "slider.horizontal.3")
                        }
                        .menuStyle(.borderlessButton)
                        .frame(width: 72)
                        .accessibilityLabel("Image override rule for \(model.modelIdentifier)")
                    }
                }
                .padding(.vertical, 4)
            }
            .listStyle(.inset)
        }
    }

    // MARK: - Intel T2 DFU (16 Official T2 Models)

    @ViewBuilder
    private var intelT2RulesList: some View {
        if filteredT2Models.isEmpty {
            emptySearchView
        } else {
            List(filteredT2Models) { model in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(model.macModelIdentifier)
                                .font(.system(.subheadline, design: .monospaced).bold())
                            StatusPill(text: model.iBridgeIdentifier, color: .orange)
                            StatusPill(text: model.aNumber, color: .blue)
                            StatusPill(text: "BDID \(model.bdidHex)", color: .secondary)
                        }
                        Text(model.marketingName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Image(systemName: "cable.connector.horizontal")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                            Text("T2 DFU Port: \(model.dfuPortLocation)")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 3) {
                        Text("macOS \(model.latestMacOSName) (\(model.latestMacOSMajor))")
                            .font(.subheadline.weight(.medium))
                        if let t2IPSW = controller.intelT2DFU.selectedIPSW {
                            Text("BridgeOS: \(t2IPSW.displayLabel)")
                                .font(.caption)
                                .foregroundStyle(.green)
                        } else {
                            Text("Uses Latest Signed BridgeOS (Apple)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .listStyle(.inset)
        }
    }

    // MARK: - Apple Silicon (M-Series) Rules & Apple 120694 DFU Port Catalog

    @ViewBuilder
    private var appleSiliconRulesList: some View {
        if filteredMSeriesModels.isEmpty {
            emptySearchView
        } else {
            List(filteredMSeriesModels) { model in
                let compatibleIPSWs = controller.appleSilicon.localIPSWs.filter {
                    $0.supports(deviceType: model.modelIdentifier) == true
                }

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(model.modelIdentifier)
                                .font(.system(.subheadline, design: .monospaced).bold())
                            StatusPill(text: model.chipFamily, color: .indigo)
                            StatusPill(text: model.isLaptop ? "Laptop" : "Desktop", color: .secondary)
                        }
                        Text(model.marketingName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Image(systemName: "cable.connector.horizontal")
                                .font(.caption2)
                                .foregroundStyle(.indigo)
                            Text("DFU Port: \(model.dfuPortLocation)")
                                .font(.caption2)
                                .foregroundStyle(.indigo)
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 3) {
                        Text("Min macOS \(model.minOSMajor)+")
                            .font(.subheadline.weight(.medium))
                        if let firstMatch = compatibleIPSWs.first {
                            Text("Local IPSW: \(firstMatch.displayLabel)")
                                .font(.caption)
                                .foregroundStyle(.green)
                        } else if controller.appleSilicon.localIPSWs.isEmpty {
                            Text("Uses Latest Signed IPSW (Apple)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if controller.auth.canAccess(.appleSilicon) {
                            Button("Download Newer Signed IPSW →") {
                                controller.selectedSection = .appleSilicon
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                            .foregroundStyle(.orange)
                        } else {
                            Text("Newer Signed IPSW Required")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .listStyle(.inset)
        }
    }
}
