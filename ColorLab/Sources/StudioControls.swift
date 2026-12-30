import SwiftUI

extension StudioView {
    func adjustmentFile(_ preview: Preview) -> StudioFile {
        StudioFile(data: preview.adjustmentLink, name: lab.linkURL.lastPathComponent, type: StudioFile.icc)
    }

    func shareICC(_ file: StudioFile, title: String) -> some View {
        ShareLink(item: file, preview: SharePreview(file.name)) {
            Label(title, systemImage: "cube")
        }
    }

    private enum Conversion: String, CaseIterable {
        case direct = "Direct", proof = "Proof", assign = "Assign"
    }

    var controls: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Adjustments").font(.headline)
                Spacer()
                Button("Reset") {
                    showEdits()
                    lab.adjustments.exposure = 0
                    lab.adjustments.contrast = 1
                    lab.adjustments.saturation = 1
                    lab.adjustments.warmth = 0
                }
                    .font(.subheadline.weight(.medium))
            }
            adjust("Exposure", "sun.max", $lab.adjustments.exposure, -2...2)
            adjust("Contrast", "circle.lefthalf.filled", $lab.adjustments.contrast, 0.5...1.5)
            adjust("Saturation", "drop", $lab.adjustments.saturation, 0...2)
            adjust("Warmth", "thermometer.medium", $lab.adjustments.warmth, -1...1)
            if let name = lab.files.cube?.name ?? lab.files.link?.name {
                HStack {
                    Label(name, systemImage: "cube").lineLimit(2).font(.caption)
                    Spacer()
                    Button("Remove") {
                        lab.files.cube = nil
                        lab.files.link = nil
                        lab.schedule()
                    }
                }
            }
            Divider()
            option("Grid points", values: [9, 17, 33, 65],
                   selection: changing($lab.adjustments.grid, showEdits))
            Picker("Interpolation", selection: changing($lab.adjustments.tetrahedral, showEdits)) {
                Text("Trilinear").tag(false)
                Text("Tetrahedral").tag(true)
            }.pickerStyle(.segmented)
        }
        .panel().disabled(lab.loading || lab.renderError != nil)
    }

    // Only a user action should switch panels. Restoring a report can set
    // the grid, intent and panel together, in any order.
    private func changing<T>(_ binding: Binding<T>, _ select: @escaping () -> Void) -> Binding<T> {
        Binding(get: { binding.wrappedValue }, set: {
            select()
            binding.wrappedValue = $0
        })
    }

    private func showEdits() {
        if !lab.overview && (lab.mode == .managed || lab.mode == .source) { lab.mode = .edited }
    }

    private func adjust(_ title: String, _ icon: String, _ value: Binding<Double>,
                        _ range: ClosedRange<Double>) -> some View {
        VStack(spacing: 3) {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Text(value.wrappedValue, format: .number.precision(.fractionLength(2)))
                    .monospacedDigit().foregroundStyle(.secondary)
            }.font(.subheadline)
            Slider(value: Binding(get: { value.wrappedValue }, set: {
                showEdits()
                let rounded = ($0 * 100).rounded() / 100
                if rounded != value.wrappedValue { value.wrappedValue = rounded }
            }), in: range) { Text(title) }
        }
    }

    private func option(_ name: String, values: [Int], selection: Binding<Int>) -> some View {
        HStack {
            Text(name).font(.subheadline)
            Picker(name, selection: selection) {
                ForEach(values, id: \.self) { Text(String($0)).tag($0) }
            }.pickerStyle(.segmented)
        }
    }

    private var profileName: String {
        lab.adjustments.profile == .custom ? lab.files.proof?.name ?? "Imported ICC"
                                           : lab.adjustments.profile.rawValue
    }

    private var profiles: [ProfileChoice] {
        ProfileChoice.allCases.filter { $0 != .custom || lab.files.proof != nil }
    }

    private var conversion: Binding<Conversion> {
        Binding(get: {
            lab.adjustments.direct == true ? .direct : lab.adjustments.assign ? .assign : .proof
        }, set: { newValue in
            showConversion()
            var next = lab.adjustments
            next.direct = newValue == .direct
            next.assign = newValue == .assign
            lab.adjustments = next
        })
    }

    var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("ICC profile").font(.headline)
                Spacer()
                Button("Import ICC", action: importICC)
            }
            Picker("Use profile", selection: conversion) {
                ForEach(Conversion.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if lab.adjustments.direct == true {
                Text("Direct keeps the decoded RGB values before edits. Select Proof or Assign to use another profile.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                profileControls
            }
        }
        .panel().disabled(lab.loading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var profileControls: some View {
        HStack {
            Menu {
                Picker("Profile", selection: changing($lab.adjustments.profile, showConversion)) {
                    ForEach(profiles, id: \.self) { choice in
                        Text(choice == .custom ? lab.files.proof?.name ?? "Custom" :
                                choice.rawValue).tag(choice)
                    }
                }
            } label: {
                Label(profileName, systemImage: "chevron.up.chevron.down").lineLimit(2)
            }
            Spacer()
            Button("Next") {
                showConversion()
                let index = profiles.firstIndex(of: lab.adjustments.profile) ?? 0
                lab.adjustments.profile = profiles[(index + 1) % profiles.count]
            }.buttonStyle(.bordered)
        }
        LabeledContent("Intent") {
            Picker("Rendering intent", selection: changing($lab.adjustments.intent, showConversion)) {
                ForEach(Intent.allCases, id: \.self) { Text($0.name).tag($0) }
            }.pickerStyle(.menu).labelsHidden()
        }.font(.subheadline)
        if let preview = lab.preview, !lab.rendering, lab.renderError == nil {
            if let comparison = preview.comparison {
                Label(comparison, systemImage: "arrow.left.arrow.right")
                    .font(.footnote.weight(.semibold))
                    .accessibilityAddTraits(.updatesFrequently)
            }
            Text(preview.transformSummary)
                .font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        Text(lab.adjustments.intent.hint)
            .font(.footnote).foregroundStyle(.secondary)
        Picker("ICC interpolation", selection: changing($lab.adjustments.profileTetrahedral, showConversion)) {
            Text("Linear").tag(false)
            Text("Tetrahedral").tag(true)
        }.pickerStyle(.segmented)
        Text(lab.adjustments.assign
             ? "Assign interprets working RGB as the selected profile. Tap Next to compare profiles."
             : "Proof applies the intent on the way to the selected profile. The return to sRGB uses Relative.")
            .font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    var saveToPhotos: some View {
        Button { lab.saveToPhotos() } label: {
            Label(lab.savingPhoto ? "Saving to Photos..." : "Save \(lab.panel.title) to Photos",
                  systemImage: "photo.badge.plus")
        }
        .disabled(!lab.canShare || lab.savingPhoto)
    }

    var exportOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export \(lab.panel.title)").font(.headline)
            if lab.overview || lab.mode == .split {
                Text("Compare and the grid save the edited image. Select one panel to save it instead.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if lab.mode == .delta {
                Text("Saves the displayed 12x RGB difference. Higher TIFF depths preserve the same 8-bit steps.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            option("Long edge", values: [480, 960, 1920], selection: $lab.adjustments.edge)
            Picker("Image format", selection: $lab.adjustments.format) {
                ForEach(ExportFormat.allCases, id: \.self) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented)
            if lab.adjustments.format == .tiff {
                Picker("TIFF precision", selection: Binding(
                    get: { lab.adjustments.tiffDepth ?? .uint8 },
                    set: { lab.adjustments.tiffDepth = $0 })) {
                    Text("8-bit").tag(TIFFDepth.uint8)
                    Text("16-bit").tag(TIFFDepth.uint16)
                    Text("Float32").tag(TIFFDepth.float32)
                }.pickerStyle(.segmented)
                if lab.panel != .delta {
                    Text("""
                         TIFF saves rendered RGB at the chosen size. Direct with neutral edits and no LUT \
                         preserves extended Float32 values. The screen preview is 8-bit.
                         """)
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("Exports the 8-bit preview over white. PNG is lossless. JPEG is lossy.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            saveToPhotos.buttonStyle(.borderedProminent)
            Text("The ICC DeviceLink saves only the adjustment sliders, excluding proof and imported LUTs.")
                .font(.footnote).foregroundStyle(.secondary)
            if let preview = lab.preview {
                shareICC(adjustmentFile(preview), title: "Save adjustments as ICC").disabled(!lab.canShare)
            }
        }.panel().disabled(lab.loading || lab.renderError != nil)
    }
}

struct PhotoReceipt: View {
    let details: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text("Saved to Photos").font(.headline)
                Text(details).font(.subheadline)
            }
            Spacer()
            Button("OK") { dismiss() }.buttonStyle(.bordered)
        }
        .padding().background(.regularMaterial)
        .onAppear { AccessibilityNotification.Announcement("Saved to Photos. " + details).post() }
    }
}
