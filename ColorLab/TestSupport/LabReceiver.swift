import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

// Use the system picker to put an isolated set of sample files in local storage.
private struct SampleExporter: UIViewControllerRepresentable {
    let folder: URL

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [folder], asCopy: true)
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

// Independent recipient for the two Copy actions.
@main
struct LabReceiver: App {
    @State private var message = "Preparing samples"
    @State private var folder: URL?
    @State private var exporting = false
    private let profile = UTType(filenameExtension: "icc") ?? .data

    var body: some Scene {
        WindowGroup {
            VStack {
                Text(message).accessibilityIdentifier("Result")
                #if targetEnvironment(simulator)
                if let folder {
                    Button("Export samples") { exporting = true }
                        .sheet(isPresented: $exporting) { SampleExporter(folder: folder) }
                }
                #endif
                PasteButton(supportedContentTypes: [profile, .json]) { items in
                    guard let item = items.first else { return }
                    let type = item.hasItemConformingToTypeIdentifier(profile.identifier) ? profile : .json
                    _ = item.loadDataRepresentation(for: type) { bytes, _ in
                        let result = Self.check(bytes, profile: type != .json)
                        DispatchQueue.main.async { message = result }
                    }
                }
                .accessibilityIdentifier("Paste")
            }
            .task {
                do {
                    if let name = ProcessInfo.processInfo.environment["LAB_SAMPLES"] {
                        folder = try await Task.detached { try Self.prepareSamples(name) }.value
                    }
                    message = "Ready"
                } catch {
                    message = error.localizedDescription
                }
            }
        }
    }

    nonisolated private static func prepareSamples(_ name: String) throws -> URL {
        let files = FileManager.default
        let samples = Bundle.main.bundleURL.appending(path: "Samples")
        #if targetEnvironment(simulator)
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString).appending(component: name)
        #else
        let directory = URL.documentsDirectory.appending(component: name)
        #endif
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        // Distinguish this run from older folders with identical sample names.
        try Data(name.utf8).write(to: directory.appending(path: name + ".txt"))
        for file in ["81-band-cows.tif", "8-channel-icon.tif", "5-channel-shirt.tif"] {
            try files.copyItem(at: samples.appending(path: file), to: directory.appending(path: file))
        }
        guard WriteTestTIFFs(samples.path, directory.path) else { throw CocoaError(.fileWriteUnknown) }
        return directory
    }

    // Verify the pasted profile against the checksum of that same render in the pasted report.
    nonisolated private static func check(_ bytes: Data?, profile: Bool) -> String {
        guard let bytes else { return "Missing data" }
        if profile {
            guard bytes.count >= 128, bytes[36..<40] == Data("acsp".utf8) else { return "Invalid profile" }
            return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        }
        let report = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        return report?["adjustmentLinkSHA256"] as? String ?? "Missing profile checksum"
    }
}
