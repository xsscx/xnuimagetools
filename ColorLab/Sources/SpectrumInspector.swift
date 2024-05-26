import SwiftUI

struct SpectrumInspector: View {
    @Binding var selection: SpectrumSelection
    let renderer: Renderer
    let raster: SpectrumRaster
    let source: SpectrumSource
    @State private var band: (key: BandKey, image: CGImage)?
    @State private var errorText: String?
    @State private var fineTune = false
    @Environment(\.dynamicTypeSize) private var type

    private struct BandKey: Equatable {
        let index: Int
        let stretch: Bool
    }

    private var width: Int { raster.width }
    private var height: Int { raster.height }
    private var channel: Binding<Int> {
        Binding(get: { min(raster.count - 1, max(0, selection.index)) }, set: { value in
            if selection.source == source { selection.index = min(raster.count - 1, max(0, value)) }
        })
    }

    var body: some View {
        if selection.source == source, (0..<width).contains(selection.column), (0..<height).contains(selection.row) {
            let pixel = selection.row * width + selection.column
            let trace = raster.trace(at: pixel)
            let key = BandKey(index: channel.wrappedValue, stretch: selection.stretch)
            let raw = trace[key.index]
            VStack(spacing: 12) {
                if !source.isBundled { metadata }
                pictures(rgb: raster.rgb(at: pixel), raw: raw, key: key)
                controls(index: key.index)
                Divider()
                readout(raw: raw)
                if fineTune {
                    let prefix = raster.reduced ? "Preview " : ""
                    Stepper("\(prefix)Column \(selection.column)", value: $selection.column, in: 0...(width - 1))
                    Stepper("\(prefix)Row \(selection.row)", value: $selection.row, in: 0...(height - 1))
                }
                SpectrumPlot(axis: raster.axis, format: raster.format, values: trace, index: channel)
                Text("Tap an image to inspect a pixel. Drag across the graph to select a channel.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .panel()
            .task(id: key) {
                errorText = nil
                do {
                    let image = try await renderer.bandImage(raster, index: key.index, stretch: key.stretch)
                    try Task.checkCancellation()
                    band = (key, image)
                } catch {
                    if !Task.isCancelled { errorText = error.localizedDescription }
                }
            }
        }
    }

    private var metadata: some View {
        let info = raster.decoded
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(info.sourceWidth) x \(info.sourceHeight)  /  \(raster.count) channels  /  \(info.sampleFormat)")
                .font(.subheadline.bold())
            if raster.reduced {
                Text("Sampled preview \(width) x \(height). Pixel coordinates refer to the original.")
            }
            if raster.composite == nil {
                Text("Raw channels only. No matching spectral conversion.")
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pictures(rgb: String, raw: Double, key: BandKey) -> some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 12))
        return VStack(spacing: 8) {
            layout {
                if let composite = raster.composite {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(raster.compositeTitle).font(.subheadline.bold())
                        picture(composite, name: "composite")
                        Text(rgb).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(raster.axis.label(key.index)).font(.subheadline.bold()).foregroundStyle(.tint)
                    picture(band?.key == key ? band?.image : nil, name: "band")
                    Text(raster.format.rawValue + " " + raster.format.code(raw))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary).accessibilityIdentifier("Spectrum value")
                }
            }
            if !source.isBundled {
                Toggle("Stretch channel preview", isOn: $selection.stretch)
                    .font(.subheadline)
                if selection.stretch {
                    Text("Only the gray preview uses the channel's minimum and maximum. Export keeps the source scale.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func picture(_ image: CGImage?, name: String) -> some View {
        Color.clear.aspectRatio(CGFloat(width) / CGFloat(height), contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.none)
                } else if let errorText {
                    Text(errorText).font(.footnote)
                } else {
                    ProgressView()
                }
            }
            .overlay {
                GeometryReader { proxy in
                    let size = proxy.size
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { point in
                            guard selection.source == source, size.width > 0, size.height > 0 else { return }
                            selection.column = min(width - 1, max(0, Int(point.x / size.width * CGFloat(width))))
                            selection.row = min(height - 1, max(0, Int(point.y / size.height * CGFloat(height))))
                        }
                    Circle().stroke(.white, lineWidth: 2)
                        .background(Circle().stroke(.black, lineWidth: 4))
                        .frame(width: 14, height: 14)
                        .position(x: (CGFloat(selection.column) + 0.5) * size.width / CGFloat(width),
                                  y: (CGFloat(selection.row) + 0.5) * size.height / CGFloat(height))
                        .allowsHitTesting(false)
                }
            }
            .clipped()
            .frame(maxHeight: 460)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name == "band" ? "Selected channel" : raster.compositeTitle)
            .accessibilityIdentifier("Spectrum " + name)
            .accessibilityValue("Column \(selection.column), row \(selection.row)")
            .accessibilityHint("Adjust to move the selected pixel horizontally")
            .accessibilityAdjustableAction { direction in
                guard selection.source == source else { return }
                let delta = direction == .increment ? 1 : -1
                selection.column = max(0, min(width - 1, selection.column + delta))
            }
    }

    private func controls(index: Int) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text("Channel \(index + 1) of \(raster.count)").font(.headline.monospacedDigit())
                    .accessibilityIdentifier("Spectrum channel")
                Spacer()
                Stepper("Choose channel", value: channel, in: 0...(raster.count - 1))
                    .labelsHidden().accessibilityIdentifier("Spectrum stepper")
            }
            Slider(value: Binding(get: { Double(channel.wrappedValue) },
                                  set: { channel.wrappedValue = Int($0.rounded()) }),
                   in: 0...Double(raster.count - 1), step: 1)
                .accessibilityLabel("Spectral channel")
                .accessibilityValue(raster.axis.label(index))
        }
    }

    private func readout(raw: Double) -> some View {
        let normalized = raw / raster.format.divisor
        let column = raster.decoded.sourceColumn(selection.column)
        let row = raster.decoded.sourceRow(selection.row)
        return HStack {
            Text("Pixel (" + String(column) + ", " + String(row) + ")")
                .accessibilityIdentifier("Spectrum pixel")
            Button {
                fineTune.toggle()
            } label: {
                Image(systemName: fineTune ? "chevron.up.circle.fill" : "scope")
                    .font(.title3)
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(fineTune ? "Hide pixel controls" : "Fine-tune pixel")
            Spacer()
            if raster.format.divisor != 1 {
                Text("Normalized \(normalized, format: .number.precision(.fractionLength(6)))")
                    .multilineTextAlignment(.trailing)
            }
        }
        .font(.subheadline.monospacedDigit().weight(.semibold))
    }
}
