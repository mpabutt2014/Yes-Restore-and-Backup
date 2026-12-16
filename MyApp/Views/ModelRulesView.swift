//
//  ModelRulesView.swift
//  Yes Restore & Backup
//
//  Developed by Muhammad Muzammal Ashraf
//

import SwiftUI

struct ModelRulesView: View {
    @Bindable var controller: AppController
    @State private var searchText = ""
    @State private var selectedFamily = "All"

    private var families: [String] {
        ["All"] + Array(Set(controller.intelModels.map(\.family))).sorted()
    }

    private var filteredModels: [IntelMacModel] {
        controller.intelModels.filter { model in
            let matchesFamily = (selectedFamily == "All") || (model.family == selectedFamily)
            let matchesSearch = searchText.isEmpty
                || model.modelIdentifier.localizedCaseInsensitiveContains(searchText)
                || model.marketingName.localizedCaseInsensitiveContains(searchText)
                || model.latestOSName.localizedCaseInsensitiveContains(searchText)
            return matchesFamily && matchesSearch
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                TextField("Search Intel model ID, name, or macOS version…", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Picker("Family", selection: $selectedFamily) {
                    ForEach(families, id: \.self) { fam in
                        Text(fam).tag(fam)
                    }
                }
                .frame(width: 170)
            }
            .padding([.horizontal, .top], 20)

            List(filteredModels) { model in
                let matched = controller.bestImage(for: model)
                let overrideName = controller.modelOverrides[model.modelIdentifier]
                let isUsingOverride = (overrideName != nil && matched?.fileName == overrideName)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(model.modelIdentifier)
                                .font(.system(.subheadline, design: .monospaced).bold())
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
                                Button {
                                    Task { await controller.setOverride(imageName: img.fileName, forModelID: model.modelIdentifier) }
                                } label: {
                                    if overrideName == img.fileName {
                                        Label("\(img.fileName) (\(img.displayOS))", systemImage: "checkmark")
                                    } else {
                                        Text("\(img.fileName) (\(img.displayOS))")
                                    }
                                }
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
        .navigationTitle("Intel Model Rules (\(filteredModels.count))")
    }
}
