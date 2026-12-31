import SwiftUI

/// "Ranger dans une saga": pick a saga of the library, type a new one, or none. For one film, or for a
/// whole saga ("Creed" put into "Rocky", or given another name).
struct SagaSheet: View {
    @ObservedObject var model: LibraryModel
    let editing: SagaEditing
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    private var isWholeSaga: Bool { editing.saga != nil }
    private var choices: [String] { model.sagaNames.filter { $0 != editing.saga } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isWholeSaga ? "Regrouper ou renommer la saga" : "Ranger dans une saga").font(.title3.bold())
            Text(editing.title).foregroundStyle(.secondary)

            if !choices.isEmpty {
                if isWholeSaga { Text("Mettre tous ses films dans :").font(.callout) }
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(choices, id: \.self) { saga in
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
                TextField(isWholeSaga ? "Nouveau nom…" : "Nouvelle saga…", text: $name).textFieldStyle(.roundedBorder).onSubmit { choose(name) }
                Button(isWholeSaga ? "Renommer" : "Créer") { choose(name) }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("Une saga s'affiche dès qu'elle réunit deux films. Le choix est gardé, même après une nouvelle analyse.")
                .font(.caption).foregroundStyle(.secondary)

            HStack {
                Button(isWholeSaga ? "Défaire la saga" : "Aucune saga") { model.setSaga("", for: editing.films); dismiss() }
                if editing.films.contains(where: SagaOverrides.hasOverride) {
                    Button("Choix automatique") { model.setSaga(nil, for: editing.films); dismiss() }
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
        if let old = editing.saga, !model.sagaNames.contains(trimmed) { SagaPosters.rename(old, to: trimmed) }
        model.setSaga(trimmed, for: editing.films)
        dismiss()
    }
}
