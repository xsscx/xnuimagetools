import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// Share a snapshot without asking the system to look up a file provider for a local URL.
struct StudioFile: Transferable {
    static let icc = UTType(filenameExtension: "icc") ?? .data
    let data: Data
    let name: String
    let type: UTType

    // The system sheet omits Copy for in-memory profiles and reports.
    @MainActor func copy() {
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerDataRepresentation(for: type, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        UIPasteboard.general.itemProviders = [provider]
    }

    private static func representation(_ type: UTType) -> some TransferRepresentation<StudioFile> {
        DataRepresentation(exportedContentType: type) { (file: Self) in file.data }
            .exportingCondition { $0.type == type }
            .suggestedFileName { $0.name }
    }

    static var transferRepresentation: some TransferRepresentation {
        representation(.png)
        representation(.jpeg)
        representation(.tiff)
        representation(icc)
        representation(.json)
    }
}

struct StudioView: View {
    @Bindable var lab: Lab
    private var mode: PreviewMode {
        get { lab.mode }
        nonmutating set { lab.mode = newValue }
    }
    @State private var importing = false
    @State private var fileTypes = ImportedFile.types
    @State private var importError: String?
    private var overview: Bool {
        get { lab.overview }
        nonmutating set { lab.overview = newValue }
    }
    @State private var profileFirst = false
    @State private var split = 0.5
    @State private var selection: PhotosPickerItem?
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let wide = size.width >= 780 && !type.isAccessibilitySize
            if wide {
                ScrollView {
                    HStack(alignment: .top, spacing: 20) {
                        VStack(spacing: 14) {
                            viewer(height: min(size.height * 0.64, 580))
                            sourceOptions
                            details
                        }
                        VStack(spacing: 14) {
                            controls
                            exportOptions
                        }
                        .frame(width: min(360, size.width * 0.39))
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 30)
                    .frame(maxWidth: 1340)
                    .frame(maxWidth: .infinity)
                }
            } else {
                let pinned = size.height >= 620 && !type.isAccessibilitySize && lab.renderError == nil
                VStack(spacing: 12) {
                    if pinned { viewer(height: size.height * 0.36) }
                    ScrollView {
                        VStack(spacing: 14) {
                            if !pinned { viewer(height: 360) }
                            sourceOptions
                            if profileFirst { details }
                            controls
                            if !profileFirst { details }
                            exportOptions
                        }
                        .padding(.bottom, 30)
                    }
                    .id(profileFirst)
                }
                .padding(.horizontal, 16)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: fileTypes) { result in
            switch result {
            case .success(let url):
                let ext = url.pathExtension.lowercased()
                mode = ["icc", "icm"].contains(ext) ? .managed : .split
                profileFirst = mode == .managed
                overview = false
                lab.select(urls: [url])
            case .failure(let error): importError = error.localizedDescription
            }
        }
        .alert("Could not open file", isPresented: Binding(get: { importError != nil },
                                                         set: { if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: { Text(importError ?? "") }
        .onChange(of: lab.mode) { _, newMode in
            if newMode == .managed { profileFirst = true }
        }
    }

    @ViewBuilder private var sourceOptions: some View {
        if let info = lab.preview?.tiff {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("TIFF", systemImage: "square.3.layers.3d").font(.headline)
                    Spacer()
                    Text("\(info.channels) channels / \(info.sampleFormat)").font(.subheadline)
                }
                Text(info.details).font(.footnote)
                if info.channels > 1 {
                    let selected = lab.adjustments.band ?? -1
                    Toggle("Inspect one channel", isOn: Binding(get: { selected >= 0 }, set: {
                        showBand($0 ? 0 : nil)
                    })).font(.subheadline)
                    if selected >= 0 {
                        Stepper("Channel \(selected + 1) of \(info.channels)", value: Binding(
                            get: { selected }, set: { showBand($0) }), in: 0...(info.channels - 1))
                            .monospacedDigit()
                        Slider(value: Binding(get: { Double(selected) }, set: { showBand(Int($0)) }),
                               in: 0...Double(info.channels - 1), step: 1) { Text("TIFF channel") }
                    }
                }
                Text("""
                     RGB range \(info.minimum, specifier: "%.5g") to \(info.maximum, specifier: "%.5g"). \
                     Preview clips to 0...1.
                     """)
                    .font(.caption).foregroundStyle(.secondary)
            }
            .panel()
            .disabled(lab.loading)
        }
    }

    private func showBand(_ band: Int?) {
        if !overview { mode = .source }
        lab.adjustments.band = band
    }

    func showConversion() {
        if !overview && mode == .source {
            mode = .managed
            profileFirst = true
        }
    }

    func importICC() {
        fileTypes = ImportedFile.profileTypes
        importing = true
    }
}

private extension StudioView {
    func viewer(height: CGFloat) -> some View {
        VStack(spacing: 12) {
            viewerHeader
            previewCanvas(height: height)
            if !overview {
                Picker("Preview", selection: Binding(get: { mode }, set: {
                    mode = $0
                    profileFirst = $0 == .managed
                })) {
                    ForEach(PreviewMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if let preview = lab.preview, lab.renderError == nil {
                previewMetrics(preview)
            }
        }
    }

    var viewerHeader: some View {
        HStack {
            PhotosPicker(selection: $selection, matching: .images) {
                Label("Photo", systemImage: "photo.on.rectangle")
            }
            .onChange(of: selection) { _, item in
                if let item {
                    lab.select(item)
                    selection = nil
                }
            }
            Button {
                fileTypes = ImportedFile.types
                importing = true
            } label: { Label("Files", systemImage: "folder") }
            if lab.hasPhoto && lab.renderError == nil {
                Button("Sample") { lab.select() }
            }
            Spacer()
            if lab.rendering || lab.loading {
                ProgressView().controlSize(.small)
            } else if let preview = lab.preview, !lab.hasPhoto {
                Text("\(preview.edited.width) x \(preview.edited.height)")
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            Button {
                overview.toggle()
            } label: {
                Label(overview ? "Single preview" : "All previews",
                      systemImage: overview ? "rectangle" : "square.grid.2x2")
                    .labelStyle(.iconOnly).frame(width: 36, height: 38)
            }
            .disabled(lab.preview == nil)
            Menu {
                saveToPhotos
                if let preview = lab.preview {
                    let image = StudioFile(data: preview.imageData, name: lab.imageURL.lastPathComponent,
                                           type: lab.adjustments.format.contentType)
                    ShareLink(item: image, preview: SharePreview(image.name)) {
                        Label(lab.panel.title + " " + lab.adjustments.format.label, systemImage: "photo")
                    }
                    let profile = adjustmentFile(preview)
                    shareICC(profile, title: "Adjustment ICC link")
                    let report = StudioFile(data: preview.report, name: lab.reportURL.lastPathComponent, type: .json)
                    ShareLink(item: report, preview: SharePreview(report.name)) {
                        Label("Render report", systemImage: "doc.text")
                    }
                    Divider()
                    Button("Copy adjustment ICC", systemImage: "doc.on.doc", action: profile.copy)
                    Button("Copy render report", systemImage: "doc.on.doc", action: report.copy)
                }
            } label: {
                Label("Share", systemImage: "square.and.arrow.up").labelStyle(.iconOnly)
                    .frame(width: 38, height: 38)
            }
            .disabled(!lab.canShare)
        }
        .font(.subheadline.weight(.semibold))
    }

    @ViewBuilder func previewCanvas(height: CGFloat) -> some View {
        if let error = lab.renderError {
            ContentUnavailableView {
                Label("Preview unavailable", systemImage: "photo.badge.exclamationmark")
            } description: { Text(error) } actions: {
                if lab.files.photo?.isTIFF == true && lab.adjustments.band != 0 {
                    Button("Try first channel") { showBand(0) }
                }
                Button("Reset to sample") { lab.select(reset: true) }
            }
        } else if let preview = lab.preview {
            let ratio = CGFloat(preview.edited.width) / CGFloat(preview.edited.height)
            Color.clear
                .aspectRatio(ratio, contentMode: .fit)
                .overlay {
                    if overview {
                        grid(preview)
                    } else if mode == .split {
                        comparison(preview)
                    } else {
                        singlePreview(preview)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                .frame(maxWidth: max(180, height) * ratio)
                .frame(maxWidth: .infinity)
        } else {
            RoundedRectangle(cornerRadius: 15).fill(.quaternary).aspectRatio(1.5, contentMode: .fit)
                .overlay { ProgressView("Preparing preview") }
        }
    }

    func singlePreview(_ preview: Preview) -> some View {
        let image = switch mode {
        case .source: preview.source
        case .managed: preview.managed
        case .edited, .split: preview.edited
        case .delta: preview.difference
        }
        return Image(decorative: image, scale: 1).resizable()
            .accessibilityLabel(mode.rawValue + " preview")
            .overlay(alignment: .topLeading) {
                Text(mode == .managed ? previewTitle(preview) : mode.rawValue)
                    .font(.caption.bold()).lineLimit(1)
                    .foregroundStyle(.white).padding(7)
                    .background(.black.opacity(0.65), in: Capsule()).padding(10)
            }
    }

    func previewMetrics(_ preview: Preview) -> some View {
        let proof = mode == .managed && !overview
        return Group {
            if lab.rendering {
                Text("Updating preview...").frame(maxWidth: .infinity, alignment: .leading)
            } else if mode == .source && !overview {
                Text("Source before proof and edits").frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack {
                    Text(proof ? "Source vs ICC" :
                         mode == .delta || overview ? "RGB difference 12x" : "Source vs edit")
                    Spacer()
                    let mean = proof ? preview.proofMean : preview.mean
                    let peak = proof ? preview.proofPeak : preview.peak
                    Text("Mean \(mean, specifier: "%.2f")   Max \(peak)")
                        .monospacedDigit()
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    func previewTitle(_ preview: Preview) -> String {
        let settings = preview.controls
        if settings.direct == true { return "Direct RGB" }
        let name = settings.profile == .custom ? lab.files.proof?.name ?? "Imported ICC"
                                               : settings.profile.rawValue
        return "\(settings.assign ? "Assign" : "Proof") / \(settings.intent.name) / \(name)"
    }

    func grid(_ preview: Preview) -> some View {
        func tile(_ image: CGImage, _ choice: PreviewMode) -> some View {
            Button {
                mode = choice
                profileFirst = choice == .managed
                overview = false
            } label: {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .overlay(alignment: .topLeading) {
                        Text(choice.rawValue).font(.caption2.bold()).foregroundStyle(.white)
                            .padding(5).background(.black.opacity(0.6), in: Capsule()).padding(6)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(choice.rawValue)
            .accessibilityHint("Opens this panel for viewing and export.")
        }
        return VStack(spacing: 2) {
            HStack(spacing: 2) {
                tile(preview.source, .source)
                tile(preview.managed, .managed)
            }
            HStack(spacing: 2) {
                tile(preview.edited, .edited)
                tile(preview.difference, .delta)
            }
        }
    }

    func comparison(_ preview: Preview) -> some View {
        GeometryReader { geo in
            let divider = geo.size.width * split
            ZStack(alignment: .leading) {
                Image(decorative: preview.edited, scale: 1).resizable()
                Image(decorative: preview.source, scale: 1).resizable()
                    .mask(alignment: .leading) { Rectangle().frame(width: divider) }
                Rectangle().fill(.white).frame(width: 2).offset(x: divider - 1)
                Image(systemName: "arrow.left.and.right")
                    .font(.caption.bold()).foregroundStyle(.black)
                    .frame(width: 32, height: 32).background(.white, in: Circle())
                    .shadow(radius: 3).offset(x: divider - 16)
                if geo.size.width > 175 {
                    HStack {
                        Text("Source")
                        Spacer()
                        Text("Edited")
                    }
                    .font(.caption.bold()).foregroundStyle(.white).shadow(radius: 3)
                    .padding(12).frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .horizontalSelection { position in
                split = max(0.05, min(0.95, position / max(1, geo.size.width)))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Source and edited comparison")
            .accessibilityValue("\(Int(split * 100)) percent source")
            .accessibilityAdjustableAction { direction in
                split = min(0.95, max(0.05, split + (direction == .increment ? 0.1 : -0.1)))
            }
        }
    }
}
