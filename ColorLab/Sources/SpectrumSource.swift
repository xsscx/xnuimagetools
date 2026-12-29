import CoreTransferable
import Foundation
import UniformTypeIdentifiers

enum SpectrumSample: String {
    case original = "81-band cows"
    case reconstructed = "36-band cows"
    case hybrid = "8-channel icon"
    case overprint = "6-channel overprint"
    case shirt = "5-channel shirt"

    var url: URL {
        let file = rawValue.replacingOccurrences(of: " ", with: "-")
        return Bundle.main.bundleURL.appending(path: "Samples/\(file).tif")
    }
}

// Hold one immutable snapshot. Switching tabs, sharing and opening in Studio
// never require another read from the file provider or a persistent bookmark.
struct SpectrumFile: Transferable, Hashable {
    private let id = UUID()
    let name: String
    let data: Data

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .tiff) { $0.data }
            .suggestedFileName { file in
                // Files appends .tiff if the suggested name ends in the alternate .tif suffix.
                let name = file.name as NSString
                guard name.pathExtension.lowercased() == "tif" else { return file.name }
                return name.deletingPathExtension + ".tiff"
            }
    }

    static func read(_ url: URL) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var failure: NSError?
        var loaded: Result<Data, Error>?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [], error: &failure) { local in
            loaded = Result {
                let limit = 128 * 1024 * 1024
                let info = try local.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard info.isRegularFile == true, let size = info.fileSize, size <= limit else {
                    throw ImportFailure.size
                }
                let handle = try FileHandle(forReadingFrom: local)
                defer { try? handle.close() }
                guard let data = try handle.read(upToCount: limit + 1), data.count == size,
                      data.isTIFF else { throw CocoaError(.fileReadCorruptFile) }
                return data
            }
        }
        if let failure { throw failure }
        guard let loaded else { throw CocoaError(.fileReadUnknown) }
        return try Self(name: url.lastPathComponent, data: loaded.get())
    }
}

enum SpectrumSource: Hashable, Sendable {
    case sample(SpectrumSample)
    case file(SpectrumFile)

    var title: String {
        switch self {
        case .sample(let sample): sample.rawValue
        case .file(let file): file.name
        }
    }

    var isBundled: Bool {
        if case .sample = self { return true }
        return false
    }

    func read() throws -> Data {
        switch self {
        case .sample(let sample): try Data(contentsOf: sample.url, options: .mappedIfSafe)
        case .file(let file): file.data
        }
    }
}

struct SpectrumSelection {
    var source = SpectrumSource.sample(.original)
    var index = 40
    var column = 350
    var row = 250
    var stretch = false
    private(set) var started = false

    init() {}

    init(source: SpectrumSource, raster: SpectrumRaster) {
        self.source = source
        started = true
        switch source {
        case .sample(.hybrid):
            column = 54
            row = 37
            index = 3
        case .sample:
            // The center of the two bundled cows is black at every wavelength.
            index = raster.axis.initialIndex
        case .file:
            column = raster.width / 2
            row = raster.height / 2
            index = raster.axis.initialIndex
        }
    }
}

struct SpectrumHandoff: Sendable {
    let source: SpectrumSource
    let band: Int?

    var settings: Adjustments {
        var controls = Adjustments()
        controls.direct = true
        controls.band = band
        controls.format = .tiff
        controls.tiffDepth = .float32
        return controls
    }
}

enum SpectrumRequest: Hashable {
    case resume
    case sample(SpectrumSample)
    case file(URL, UUID)

    static var initial: Self {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--spectrum-file"), index + 1 < args.count else { return .resume }
        let filename = (args[index + 1] as NSString).lastPathComponent
        let folder = URL.documentsDirectory.appending(path: "Inputs")
        return .file(folder.appending(path: filename), UUID())
    }
}

extension Renderer {
    func loadSpectrum(_ request: SpectrumRequest, current: SpectrumSource) throws -> (SpectrumSource, SpectrumRaster) {
        try Task.checkCancellation()
        let source: SpectrumSource
        switch request {
        case .resume: source = current
        case .sample(let sample): source = .sample(sample)
        case .file(let url, _): source = .file(try SpectrumFile.read(url))
        }
        try Task.checkCancellation()
        let raster = try SpectrumRaster(decoded: LabSpectrum.decode(source.read()))
        return (source, raster)
    }
}
