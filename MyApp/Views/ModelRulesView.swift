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
}

struct ModelRulesView: View {
    @Bindable var controller: AppController
    @State private var selectedPlatform: ModelRulesPlatformTab = .intel
    @State private var searchText = ""
    @State private var selectedFamily = "All"

    private var intelFamilies: [String] {
        ["All"] + Array(Set(controller.intelModels.map(\.family))).sorted()
    }

    private var t2Families: [String] {
        ["All"] + Array(Set(controller.intelT2DFU.models.map(\.family))).sorted()
    }

    private var mSeriesFamilies: [String] {
        ["All"] + Array(Set(controller.appleSilicon.models.map(\.family))).sorted()
    }

    private var activeFamilies: [String] {
        switch selectedPlatform {
        case .intel: return intelFamilies
        case .intelT2DFU: return t2Families
        case .appleSilicon: return mSeriesFamilies
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Architecture", selection: $selectedPlatform) {
                Text("Intel Macs (\(controller.intelModels.count))").tag(ModelRulesPlatformTab.intel)
                Text("Intel T2 DFU (\(controller.intelT2DFU.models.count))").tag(ModelRulesPlatformTab.intelT2DFU)
                Text("Apple Silicon (\(controller.appleSilicon.models.count))").tag(ModelRulesPlatformTab.appleSilicon)
            }
            .pickerStyle(.segmented)
            .padding([.horizontal, .top], 20)
            .onChange(of: selectedPlatform) { _, _ in
                selectedFamily = "All"
            }

            HStack(spacing: 12) {
                TextField(searchPlaceholder, text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Picker("Family", selection: $selectedFamily) {
                    ForEach(activeFamilies, id: \.self) { fam in
                        Text(fam).tag(fam)
                    }
                }
                .frame(width: 170)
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
        .navigationTitle(navigationTitleText)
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

    private var navigationTitleText: String {
        switch selectedPlatform {
        case .intel:
            return "Model Rules — Intel (\(filteredIntelModels.count))"
        case .intelT2DFU:
            return "Model Rules — Intel T2 DFU (\(filteredT2Models.count))"
        case .appleSilicon:
            return "Model Rules — Apple Silicon (\(filteredMSeriesModels.count))"
        }
    }

    // MARK: - Intel Macs Rules List

    private var intelRulesList: some View {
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
                            Text(aNum)
                                .font(.caption2.monospaced().bold())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.blue.opacity(0.14))
                                .foregroundStyle(.blue)
                                .clipShape(Capsule())
                        }
                        if model.hasT2 {
                            Text("T2")
                                .font(.caption2.bold())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.18))
                                .foregroundStyle(.orange)
                                .clipShape(Capsule())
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
            }
            .padding(.vertical, 4)
        }
        .listStyle(.inset)
    }

    // MARK: - Intel T2 DFU (16 Official T2 Models)

    private var intelT2RulesList: some View {
        List(filteredT2Models) { model in
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.macModelIdentifier)
                            .font(.system(.subheadline, design: .monospaced).bold())
                        Text(model.iBridgeIdentifier)
                            .font(.caption2.monospaced().bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.18))
                            .foregroundStyle(.orange)
                            .clipShape(Capsule())
                        Text(model.aNumber)
                            .font(.caption2.monospaced().bold())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.14))
                            .foregroundStyle(.blue)
                            .clipShape(Capsule())
                        Text("BDID \(model.bdidHex)")
                            .font(.caption2.monospaced())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.14))
                            .foregroundStyle(.secondary)
                            .clipShape(Capsule())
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

    // MARK: - Apple Silicon (M-Series) Rules & Apple 120694 DFU Port Catalog

    private var appleSiliconRulesList: some View {
        List(filteredMSeriesModels) { model in
            let compatibleIPSWs = controller.appleSilicon.localIPSWs.filter {
                $0.supports(deviceType: model.modelIdentifier) == true
            }

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.modelIdentifier)
                            .font(.system(.subheadline, design: .monospaced).bold())
                        Text(model.chipFamily)
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.indigo.opacity(0.18))
                            .foregroundStyle(.indigo)
                            .clipShape(Capsule())
                        Text(model.isLaptop ? "Laptop" : "Desktop")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.14))
                            .foregroundStyle(.secondary)
                            .clipShape(Capsule())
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
                    } else {
                        Text("Download Newer Signed IPSW")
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
