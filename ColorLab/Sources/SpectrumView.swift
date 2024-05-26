import SwiftUI
import UniformTypeIdentifiers

// A disappearing inspector can still receive SwiftUI updates. Its bindings
// must always refer to the coordinates of its own raster.
@Observable private final class SpectrumDocument {
    let raster: SpectrumRaster
    var selection: SpectrumSelection

    init(_ raster: SpectrumRaster, selection: SpectrumSelection) {
        self.raster = raster
        self.selection = selection
    }
}

struct SpectrumView: View {
    @Binding var selection: SpectrumSelection
    let renderer: Renderer
    let open: (SpectrumSource, Int?) -> Void
    @State private var request: SpectrumRequest?
    @State private var picking = false
    @State private var document: SpectrumDocument?
    @State private var loading = false
    @State private var failure: String?
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if loading { ProgressView("Reading TIFF...").frame(maxWidth: .infinity) }
                if let document {
                    @Bindable var current = document
                    SpectrumInspector(selection: $current.selection, renderer: renderer,
                                      raster: current.raster, source: current.selection.source)
                        .id(ObjectIdentifier(current))
                    studioActions(current)
                    notes(current.raster)
                } else if !loading {
                    ContentUnavailableView("Choose a TIFF", systemImage: "square.3.layers.3d",
                                           description: Text("Open Files or choose a sample above."))
                }
            }
            .disabled(loading)
            .frame(maxWidth: 1040)
            .padding(.horizontal, 16).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .task(id: request) { await read() }
        .onDisappear {
            if let document { selection = document.selection }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.tiff]) { result in
            switch result {
            case .success(let url): request = .file(url, UUID())
            case .failure(let error): failure = error.localizedDescription
            }
        }
        .alert("Could not open TIFF", isPresented: Binding(get: { failure != nil },
                                                           set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func read() async {
        let action = request ?? (selection.started ? .resume : .initial)
        loading = true
        do {
            let (source, image) = try await renderer.loadSpectrum(action, current: selection.source)
            try Task.checkCancellation()
            let next = action == .resume && selection.started ? selection :
                SpectrumSelection(source: source, raster: image)
            document = SpectrumDocument(image, selection: next)
            selection = next
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
        }
        loading = false
    }

    private var header: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return layout {
            menu.frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button { picking = true } label: { Label("Files", systemImage: "folder") }
                    .accessibilityLabel("Open TIFF from Files")
                if document != nil {
                    Group {
                        switch selection.source {
                        case .sample(let sample):
                            ShareLink(item: sample.url)
                        case .file(let file):
                            ShareLink(item: file, preview: SharePreview(file.name))
                        }
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Share original TIFF")
                }
            }
            .fixedSize()
            .buttonStyle(.bordered)
            .font(.subheadline.bold())
        }
    }

    private var menu: some View {
        Menu {
            Section("Spectrum") {
                ForEach([SpectrumSample.original, .reconstructed, .hybrid], id: \.self) { sample in
                    Button {
                        request = .sample(sample)
                    } label: {
                        if selection.source == .sample(sample) {
                            Label(sample.rawValue, systemImage: "checkmark")
                        } else {
                            Text(sample.rawValue)
                        }
                    }
                }
            }
            Section("Ink channels in Studio") {
                Button(SpectrumSample.overprint.rawValue) { open(.sample(.overprint), 5) }
                Button(SpectrumSample.shirt.rawValue) { open(.sample(.shirt), 4) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(selection.source.title).font(.title3.bold()).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down").font(.footnote.bold())
            }
        }
        .accessibilityLabel("Choose sample")
        .accessibilityValue(selection.source.title)
    }

    private func studioActions(_ current: SpectrumDocument) -> some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 12))
        let hasColor = current.raster.composite != nil
        return VStack(alignment: .leading, spacing: 8) {
            layout {
                Button { open(current.selection.source, current.selection.index) } label: {
                    Text("Open in Studio").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityHint("Open the selected channel in Studio")
                if hasColor {
                    Button { open(current.selection.source, nil) } label: {
                        Text("Open composite").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .font(.subheadline.weight(.semibold))
            .controlSize(.large)
            Text(hasColor ? "Open the selected channel or composite as a Float32 TIFF. This resets Studio edits."
                 : "Open the selected channel as a Float32 TIFF. This resets Studio edits.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func notes(_ raster: SpectrumRaster) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch selection.source {
            case .file:
                Text(raster.decoded.details)
                if !raster.axis.hasWavelengths {
                    Text("The plot shows stored channels. No wavelength is assumed.")
                }
                Text("The first TIFF image is shown. Sharing the original keeps every channel.")
                    .foregroundStyle(.secondary)
            case .sample(let sample):
                switch sample {
                case .original:
                    Text("Reflectance from 380 to 780 nm in 5 nm steps. Channels 77 to 81 are identical in this image.")
                case .reconstructed:
                    Text("Reconstructed from eight hybrid channels. The 10 nm samples can differ from the original.")
                default:
                    Text("Eight encoded values reconstruct 36 bands. Each bar is a stored channel.")
                }
                Text("MetaCow artwork by Munsell Color Science Laboratory, RIT.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
    }
}
