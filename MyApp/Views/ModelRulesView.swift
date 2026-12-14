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
                let hasOverride = controller.modelOverrides[model.modelIdentifier] != nil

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
                            Text(hasOverride ? "Override: \(matched.fileName)" : "Auto: \(matched.fileName)")
                                .font(.caption)
                                .foregroundStyle(hasOverride ? .blue : .green)
                        } else {
                            Text("Missing image in imgs/")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    Menu {
                        Button("Auto-Match Latest Supported OS") {
                            Task { await controller.setOverride(imageName: nil, forModelID: model.modelIdentifier) }
                        }
                        Divider()
                        ForEach(controller.images) { img in
                            Button("\(img.fileName) (\(img.displayOS))") {
                                Task { await controller.setOverride(imageName: img.fileName, forModelID: model.modelIdentifier) }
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
