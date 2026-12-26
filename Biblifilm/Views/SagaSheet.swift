import SwiftUI

/// "Ranger dans une saga": pick a saga of the library, type a new one, or none.
struct SagaSheet: View {
    @ObservedObject var model: LibraryModel
    let item: MediaItem
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ranger dans une saga").font(.title3.bold())
            Text(item.displayTitle).foregroundStyle(.secondary)

            if !model.sagaNames.isEmpty {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.sagaNames, id: \.self) { saga in
                            Button { choose(saga) } label: {
                                HStack {
                                    Image(systemName: "rectangle.stack.fill").foregroundStyle(Theme.accent)
                                    Text(saga)
                                    Spacer()
                                }
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }

            HStack {
                TextField("Nouvelle saga…", text: $name).textFieldStyle(.roundedBorder).onSubmit { choose(name) }
                Button("Créer") { choose(name) }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("Une saga s'affiche dès qu'elle réunit deux films. Le choix est gardé, même après une nouvelle analyse.")
                .font(.caption).foregroundStyle(.secondary)

            HStack {
                Button("Aucune saga") { model.setSaga("", for: item); dismiss() }
                if SagaOverrides.hasOverride(item) {
                    Button("Choix automatique") { model.setSaga(nil, for: item); dismiss() }
                }
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 420)
    }

    private func choose(_ saga: String) {
        let trimmed = saga.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        model.setSaga(trimmed, for: item)
        dismiss()
    }
}
