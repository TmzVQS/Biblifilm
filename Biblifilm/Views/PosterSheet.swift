import SwiftUI
import UniformTypeIdentifiers

/// "Changer l'image": the posters of the saga's films, TMDB's other images of it, or a file.
struct PosterSheet: View {
    @ObservedObject var model: LibraryModel
    let group: SeasonGroup
    @State private var images: [String] = []
    @State private var isLoading = true
    @State private var picking = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Changer l'image").font(.title3.bold())
            Text(group.seriesTitle).foregroundStyle(.secondary)

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12)], spacing: 12) {
                    ForEach(images, id: \.self) { url in
                        Button { choose(url) } label: {
                            ArtworkView(urlString: url, seed: group.seriesTitle)
                                .overlay {
                                    if url == group.posterURL {
                                        RoundedRectangle(cornerRadius: Theme.posterRadius, style: .continuous)
                                            .strokeBorder(Theme.accent, lineWidth: 3)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                if isLoading { ProgressView().controlSize(.small).padding() }
            }

            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }

            HStack {
                Button("Choisir un fichier…") { picking = true }
                if group.chosenPoster != nil {
                    Button("Image automatique") { choose(nil) }
                }
                Spacer()
                Button("Annuler") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        #if os(macOS)
        .frame(width: 560, height: 520)
        #endif
        .task {
            images = group.knownPosters
            let more = await model.sagaPosters(for: group)
            images += more.filter { !images.contains($0) }
            isLoading = false
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { result in
            guard case .success(let file) = result else { return }
            if let url = SagaPosters.importImage(file) { choose(url) } else {
                problem = "Cette image n'a pas pu être lue."
            }
        }
    }

    private func choose(_ url: String?) {
        model.setPoster(url, for: group)
        dismiss()
    }
}
