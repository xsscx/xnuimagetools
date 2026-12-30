import Photos
import PhotosUI
import SwiftUI

@main
struct ColorLabApp: App {
    var body: some Scene {
        WindowGroup { LabView() }
    }
}

struct Measurements: Decodable {
    struct Row: Decodable {
        let name, status, detail, checksum: String
        let pixels: Int
        let medianMpxPerSec, minMpxPerSec, maxMpxPerSec: Double
    }
    let rows: [Row]
    let libraryVersion, appleNeon, metalDevice, status: String
    let repeats: Int
    let simulator: Bool
}

@MainActor @Observable
final class Lab {
    let renderer = Renderer()
    private let documents = URL.documentsDirectory
    private var documentInput = false
    var files = Inputs()
    private var renderTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    var adjustments = Adjustments() { didSet { schedule() } }
    var mode = PreviewMode.split {
        didSet {
            if mode != oldValue && !overview { schedule(immediate: true) }
        }
    }
    var overview = false {
        didSet {
            if overview != oldValue && mode != .split { schedule(immediate: true) }
        }
    }
    private var exportMode: PreviewMode { overview ? .split : mode }
    var panel: LabPanel { exportMode.exportPanel }
    var preview: Preview?
    var rendering = false
    var loading = false
    var renderError: String?
    var results: Measurements?
    var measuring = false
    var benchmarkError: String?
    var repeats = 3
    var hasPhoto: Bool { files.photo != nil }
    var canShare: Bool { preview?.panel == panel && !rendering && !loading && renderError == nil }
    var savingPhoto = false
    struct PhotoNotice: Identifiable {
        let id = UUID()
        let title, message: String
        var showSettings = false
    }
    var photoNotice: PhotoNotice?
    var savedPhoto: String?

    func saveToPhotos() {
        guard canShare, !savingPhoto, let preview else { return }
        // Snapshot the verified export before the permission prompt. A new
        // render can replace the file while Photos is awaiting permission.
        let data = preview.imageData
        let format = preview.controls.format
        let title = preview.panel.title
        let filename = preview.panel.filename(format)
        let size = "\(preview.edited.width) x \(preview.edited.height)"
        savedPhoto = nil
        savingPhoto = true
        Task {
            defer { savingPhoto = false }
            let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard access == .authorized || access == .limited else {
                photoNotice = PhotoNotice(title: "Photos access required",
                    message: "Allow Color Lab to add photos in Settings, "
                        + "or use Share to save the selected image to Files.",
                    showSettings: access == .denied)
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = filename
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: options)
                }
                savedPhoto = "\(title) \(format.label) at \(size) pixels."
            } catch {
                let hint = format == .tiff
                    ? "Use Share to save this TIFF to Files, or choose PNG for Photos."
                    : "Use Share to save the selected image to Files."
                photoNotice = PhotoNotice(title: "Could not save \(format.label)",
                                          message: "\(error.localizedDescription)\n\(hint)")
            }
        }
    }

    // Keep private photos in temporary storage. The deterministic chart and
    // benchmark reports are also available for device QA via devicectl.
    private var folder: URL {
        let store = hasPhoto && !documentInput ? URL.temporaryDirectory : documents
        return store.appending(path: "Preview", directoryHint: .isDirectory)
    }
    var imageURL: URL { folder.appending(path: panel.filename(adjustments.format)) }
    var linkURL: URL { folder.appending(path: "Adjustments.icc") }
    var reportURL: URL { folder.appending(path: "ColorLab.json") }
    var benchmarkURL: URL { documents.appending(path: "Benchmark.json") }

    func select(_ item: PhotosPickerItem? = nil, urls: [URL] = [], reset: Bool = false,
                fromDocuments: Bool = false, spectrum: SpectrumHandoff? = nil) {
        loadTask?.cancel()
        renderTask?.cancel()
        rendering = false
        loading = true
        renderError = nil
        preview = nil
        loadTask = Task {
            await load(item, urls: urls, reset: reset, fromDocuments: fromDocuments, spectrum: spectrum)
        }
    }

    private func setPhoto(_ data: Data?, restoreSettings: Bool = false) {
        files.photo = data
        guard !restoreSettings else { return }
        adjustments.band = nil
        adjustments.direct = data?.isTIFF == true
        if data?.isTIFF == true, adjustments.tiffDepth == nil {
            adjustments.tiffDepth = .uint16
        }
    }

    private func load(_ item: PhotosPickerItem?, urls: [URL], reset: Bool,
                      fromDocuments: Bool, spectrum: SpectrumHandoff?) async {
        do {
            try Task.checkCancellation()
            try await renderer.clear(folder)
            try Task.checkCancellation()
            if let item {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw RenderError.decode
                }
                try Task.checkCancellation()
                documentInput = false
                setPhoto(data)
            } else if let spectrum {
                let data = try await Task.detached(priority: .userInitiated) { try spectrum.source.read() }.value
                try Task.checkCancellation()
                files = Inputs()
                applyImports([.photo(data), .settings(spectrum.settings, .source)],
                             fromDocuments: spectrum.source.isBundled)
            } else if !urls.isEmpty {
                let imports = try await Task.detached(priority: .userInitiated) {
                    try urls.map(ImportedFile.read)
                }.value
                try Task.checkCancellation()
                applyImports(imports, fromDocuments: fromDocuments)
            } else {
                setPhoto(nil)
                if reset {
                    files = Inputs()
                    adjustments = Adjustments()
                }
            }
            loading = false
            schedule(immediate: true)
        } catch {
            guard !Task.isCancelled else { return }
            loading = false
            renderError = error.localizedDescription
        }
    }

    private func applyImports(_ imports: [ImportedFile], fromDocuments: Bool) {
        let restored = imports.contains {
            if case .settings = $0 { return true }
            return false
        }
        for file in imports {
            switch file {
            case .photo(let image):
                documentInput = fromDocuments
                setPhoto(image, restoreSettings: restored)
            case .cube(let cube):
                files.cube = cube
                files.link = nil
                if !restored { mode = .edited }
            case .profile(let profile):
                if profile.isLink {
                    files.link = profile
                    files.cube = nil
                    if !restored { mode = .edited }
                } else {
                    files.proof = profile
                    adjustments.direct = false
                    adjustments.profile = .custom
                }
            case .settings(let settings, let restoredMode):
                adjustments = settings
                overview = false
                mode = restoredMode
            }
        }
    }

    func start() {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--open") {
            let names = args.dropFirst(index + 1).prefix { !$0.hasPrefix("--") }
            let inputs = documents.appending(path: "Inputs")
            let urls = names.map { inputs.appending(path: ($0 as NSString).lastPathComponent) }
            select(urls: urls, fromDocuments: true)
        } else {
            schedule(immediate: true)
        }
    }

    func schedule(immediate: Bool = false) {
        guard !loading else { return }
        renderTask?.cancel()
        rendering = true
        renderError = nil
        renderTask = Task {
            do {
                if !immediate { try await Task.sleep(for: .milliseconds(150)) }
                try await renderer.clear(folder)
                try Task.checkCancellation()
                let result = try await renderer.render(files: files, controls: adjustments,
                                                       mode: exportMode, previous: preview)
                try Task.checkCancellation()
                try await renderer.save(result, image: imageURL, link: linkURL, report: reportURL)
                try Task.checkCancellation()
                preview = result
            } catch {
                guard !Task.isCancelled else { return }
                preview = nil
                renderError = error.localizedDescription
            }
            rendering = false
        }
    }

    func run() {
        guard !measuring else { return }
        results = nil
        benchmarkError = nil
        measuring = true
        Task {
            defer { measuring = false }
            do {
                results = try await renderer.benchmark(repeats: repeats, saveTo: benchmarkURL)
            } catch {
                benchmarkError = error.localizedDescription
            }
        }
    }
}

// Serialize file changes with rendering, off the UI thread. The report marks a complete preview.
extension Renderer {
    func clear(_ url: URL) throws {
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func save(_ preview: Preview, image: URL, link: URL, report: URL) throws {
        try Task.checkCancellation()
        let folder = report.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try preview.imageData.write(to: image, options: .atomic)
            try Task.checkCancellation()
            try preview.adjustmentLink.write(to: link, options: .atomic)
            try Task.checkCancellation()
            try preview.report.write(to: report, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}

private enum Workspace {
    case studio, spectrum, benchmark

    static var initial: Self {
        if CommandLine.arguments.contains("--benchmark") { return .benchmark }
        return CommandLine.arguments.contains { ["--spectrum", "--spectrum-file"].contains($0) } ? .spectrum : .studio
    }
}

struct LabView: View {
    @State private var lab = Lab()
    @State private var workspace = Workspace.initial
    @State private var selection = SpectrumSelection()
    @State private var appearance: ColorScheme?
    @State private var launched = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Workspace", selection: $workspace) {
                    Text("Studio").tag(Workspace.studio)
                    Text("Spectrum").tag(Workspace.spectrum)
                    Text("Benchmark").tag(Workspace.benchmark)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 520)
                .padding(.horizontal).padding(.bottom, 10)

                switch workspace {
                case .studio: StudioView(lab: lab)
                case .spectrum: SpectrumView(selection: $selection, renderer: lab.renderer, open: openSample)
                case .benchmark: BenchmarkView(lab: lab)
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        Image(systemName: "circle.hexagongrid.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.indigo, .pink, .orange)
                        Text("XNU Color Lab").font(.headline)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Appearance", selection: $appearance) {
                            Text("System").tag(nil as ColorScheme?)
                            Text("Light").tag(ColorScheme.light as ColorScheme?)
                            Text("Dark").tag(ColorScheme.dark as ColorScheme?)
                        }
                        Link("iccDEV", destination:
                            URL(string: "https://github.com/InternationalColorConsortium/iccDEV")!)
                        Link("XNU Image Tools", destination: URL(string: "https://github.com/xsscx/xnuimagetools")!)
                    } label: {
                        Label("Appearance and project links", systemImage: "ellipsis")
                    }
                }
            }
        }
        .preferredColorScheme(appearance)
        // Keep the receipt visible across dismissal of the system permission prompt.
        .safeAreaInset(edge: .bottom) {
            if let details = lab.savedPhoto {
                PhotoReceipt(details: details) { lab.savedPhoto = nil }
            }
        }
        .alert(item: $lab.photoNotice) { notice in
            if notice.showSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                return Alert(title: Text(notice.title), message: Text(notice.message),
                             primaryButton: .default(Text("Open Settings")) { UIApplication.shared.open(url) },
                             secondaryButton: .cancel())
            }
            return Alert(title: Text(notice.title), message: Text(notice.message),
                         dismissButton: .default(Text("OK")))
        }
        .onAppear {
            if !launched {
                launched = true
                lab.start()
                if workspace == .benchmark { lab.run() }
            }
        }
    }

    private func openSample(_ source: SpectrumSource, band: Int?) {
        lab.select(spectrum: SpectrumHandoff(source: source, band: band))
        workspace = .studio
    }
}

extension View {
    // Keep vertical movement available to the surrounding ScrollView.
    func horizontalSelection(_ select: @escaping (CGFloat) -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture { point in select(point.x) }
            .simultaneousGesture(DragGesture().onChanged { drag in
                guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                select(drag.location.x)
            })
    }

    func panel() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
