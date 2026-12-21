import SwiftUI
import AntigravityCore

/// Touch-first model + reasoning effort sheet inspired by antigravity-android's touch_model_menu.
struct TouchModelMenuSheet: View {
    @Binding var selectedModel: AGModelOption
    @Binding var selectedEffort: AGReasoningEffort
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Reasoning Effort") {
                    Picker("Effort", selection: $selectedEffort) {
                        ForEach(AGReasoningEffort.allCases) { effort in
                            Text(effort.displayName).tag(effort)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.vertical, 4)
                }

                Section("Model") {
                    ForEach(AGModelOption.allCases) { model in
                        Button {
                            selectedModel = model
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.displayName)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(model.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedModel == model {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Model & Effort")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
