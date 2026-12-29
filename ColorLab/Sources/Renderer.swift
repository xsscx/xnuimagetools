import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

enum PreviewMode: String, CaseIterable, Codable {
    case split = "Compare", source = "Source", managed = "ICC", edited = "Edit", delta = "Delta"

    var exportPanel: LabPanel {
        switch self {
        case .source: .source
        case .managed: .managed
        case .edited, .split: .edited
        case .delta: .delta
        }
    }
}

extension LabPanel {
    var title: String {
        switch self {
        case .source: "Source"
        case .managed: "ICC"
        case .delta: "Delta 12x"
        default: "Edited"
        }
    }

    func filename(_ format: ExportFormat) -> String {
        let suffix = self == .edited ? "" : "-" + title.replacingOccurrences(of: " ", with: "-")
        return "ColorLab" + suffix + "." + format.rawValue
    }
}

struct Adjustments: Codable, Equatable {
    var edge = 960
    var grid = 17
    var tetrahedral = true
    var intent = Intent.relative
    var profile = ProfileChoice.matrix
    var assign = false
    var profileTetrahedral = false
    var format = ExportFormat.png
    // Omitted by older render reports.
    var direct: Bool?
    var band: Int?
    var tiffDepth: TIFFDepth?
    var exposure = 0.0
    var contrast = 1.0
    var saturation = 1.0
    var warmth = 0.0

    func settings(cube: Cube?, panel: LabPanel) -> LabSettings {
        var settings = LabSettings()
        settings.grid = Int32(grid)
        settings.tetrahedral = tetrahedral
        settings.profileTetrahedral = profileTetrahedral
        settings.assign = assign
        settings.direct = direct == true
        settings.highPrecision = format == .tiff && (tiffDepth ?? .uint8) != .uint8
        settings.exportPanel = panel
        settings.intent = Int32(intent.rawValue)
        settings.exposure = Float(exposure)
        settings.contrast = Float(contrast)
        settings.saturation = Float(saturation)
        settings.warmth = Float(warmth)
        if let cube {
            settings.cubeGrid = Int32(cube.grid)
            settings.cubeMin = (cube.minimum[0], cube.minimum[1], cube.minimum[2])
            settings.cubeMax = (cube.maximum[0], cube.maximum[1], cube.maximum[2])
        }
        return settings
    }
}

enum RenderError: String, LocalizedError {
    case decode = "Could not read this photo. Choose another image or use the sample."
    case image = "Could not create an sRGB preview."
    var errorDescription: String? { rawValue }
}

struct TIFFInfo {
    let channels, bits, displayedBand: Int
    let sampleFormat, details: String
    let minimum, maximum: Float
}

struct Preview {
    let panel: LabPanel
    let source, managed, edited, difference: CGImage
    let mean: Double
    let peak: Int
    let proofMean: Double
    let proofPeak: Int
    let imageData, report, adjustmentLink: Data
    let tiff: TIFFInfo?
    let controls: Adjustments
    let managedRGBA: Data
    let transformSummary: String
    let comparison: String?
}

// Limit peak memory and serialize native calls when a slider moves during a render.
actor Renderer {
    private struct Input {
        let width, height, edge: Int
        let rgba, profile: Data
        let photo, floatRGB: Data?
        let band: Int
        let tiff: TIFFInfo?
    }
    private var cache: Input?

    // The link contains only the creative CLUT. Use the exact native slider values,
    // independently of the input image, proof chain, imported links or export panel.
    private struct LinkKey: Equatable {
        let grid: Int32
        let tetrahedral: Bool
        let exposure, contrast, saturation, warmth: UInt32

        init(_ settings: LabSettings) {
            grid = settings.grid
            tetrahedral = settings.tetrahedral
            exposure = settings.exposure.bitPattern
            contrast = settings.contrast.bitPattern
            saturation = settings.saturation.bitPattern
            warmth = settings.warmth.bitPattern
        }
    }

    private struct VerifiedLink {
        let key: LinkKey
        let data: Data
        let digest: String
    }
    private var lastLink: VerifiedLink?

    private func nativeInput(_ photo: Data, edge: Int, band: Int, profile: Data) throws -> Input {
        let decoded = try LabTIFF.decode(photo, edge: edge, band: band, outputProfile: profile)
        let rgb = decoded.rgb
        let pixels = decoded.width * decoded.height
        guard pixels > 0, rgb.count == pixels * 3 * MemoryLayout<Float>.size else {
            throw RenderError.decode
        }
        var rgba = Data(repeating: 255, count: pixels * 4)
        var low = Float.infinity, high = -Float.infinity
        try rgba.withUnsafeMutableBytes { destination in
            try rgb.withUnsafeBytes { source in
                let display = destination.bindMemory(to: UInt8.self)
                let values = source.bindMemory(to: Float.self)
                for pixel in 0..<pixels {
                    for channel in 0..<3 {
                        let sample = values[pixel * 3 + channel]
                        guard sample.isFinite else { throw RenderError.decode }
                        low = min(low, sample)
                        high = max(high, sample)
                        display[pixel * 4 + channel] = UInt8((min(1, max(0, sample)) * 255).rounded())
                    }
                }
            }
        }
        let info = TIFFInfo(channels: decoded.channels, bits: decoded.bits,
                            displayedBand: decoded.displayedBand, sampleFormat: decoded.sampleFormat,
                            details: decoded.details, minimum: low, maximum: high)
        return Input(width: decoded.width, height: decoded.height, edge: edge,
                     rgba: rgba, profile: decoded.profile, photo: photo, floatRGB: rgb,
                     band: band, tiff: info)
    }

    private func input(photo: Data?, edge: Int, band: Int, space: CGColorSpace,
                       profile: Data) throws -> Input {
        if let cache, cache.edge == edge, cache.band == band, cache.photo == photo { return cache }
        cache = nil
        let image: CGImage
        if let photo {
            if photo.isTIFF && (band >= 0 || !LabTIFF.canDelegate(photo)) {
                let input = try nativeInput(photo, edge: edge, band: band, profile: profile)
                cache = input
                return input
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let source = CGImageSourceCreateWithData(photo as CFData, nil),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { throw RenderError.decode }
            image = thumb
        } else {
            image = try Chart.make(width: edge, height: edge * 2 / 3)
        }

        let width = image.width, height = image.height
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw RenderError.image }
        // Flatten transparency explicitly. All three color channels are now straight RGB.
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard let pixels = context.data else { throw RenderError.image }
        let input = Input(width: width, height: height, edge: edge,
                          rgba: Data(bytes: pixels, count: width * height * 4), profile: profile,
                          photo: photo, floatRGB: nil, band: band, tiff: nil)
        cache = input
        return input
    }

    // Only compare completed previews with the same input and ICC settings
    // except for intent. A cancelled render must never become the baseline.
    private func compare(_ previous: Preview?, controls: Adjustments, rgba: Data) -> String? {
        guard let previous, controls.direct != true, previous.controls.intent != controls.intent,
              previous.managedRGBA.count == rgba.count else { return nil }
        var check = previous.controls
        check.intent = controls.intent
        guard check == controls else { return nil }
        let label = previous.controls.intent.name
        if previous.managedRGBA == rgba { return "Same RGB8 pixels as \(label)." }
        var changed = 0, peak = 0
        rgba.withUnsafeBytes { current in
            previous.managedRGBA.withUnsafeBytes { prior in
                let new = current.bindMemory(to: UInt8.self)
                let old = prior.bindMemory(to: UInt8.self)
                for index in stride(from: 0, to: rgba.count, by: 4) {
                    var delta = 0
                    for channel in index..<(index + 3) {
                        delta = max(delta, abs(Int(new[channel]) - Int(old[channel])))
                    }
                    if delta > 0 { changed += 1 }
                    peak = max(peak, delta)
                }
            }
        }
        return "vs \(label) - \(changed.formatted()) \(changed == 1 ? "pixel" : "pixels") changed, max \(peak)/255."
    }

    func render(files: Inputs, controls: Adjustments, mode: PreviewMode, previous: Preview?) throws -> Preview {
        try Task.checkCancellation()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let apple = space.copyICCData() as Data? else { throw RenderError.image }
        let input = try input(photo: files.photo, edge: controls.edge, band: controls.band ?? -1,
                              space: space, profile: apple)
        try Task.checkCancellation()
        let direct = controls.direct == true
        let proof = direct ? nil : try controls.profile.resolve(files.proof)
        let settings = controls.settings(cube: files.cube, panel: mode.exportPanel)
        let key = LinkKey(settings)
        let cached = lastLink?.key == key ? lastLink : nil
        let output = try LabFrames.apply(rgba: input.rgba, floatRGB: input.floatRGB,
                                         profile: direct ? input.profile : apple, proof: proof?.data,
                                         link: files.link?.data, cube: files.cube?.table,
                                         cachedAdjustmentLink: cached?.data, settings: settings)
        try Task.checkCancellation()
        // On a miss the native writer reopens and verifies the new link before returning.
        let link = cached ?? VerifiedLink(key: key, data: output.adjustmentLink, digest: hash(output.adjustmentLink))
        let frame = Frame(files: files, controls: controls, mode: mode, input: input,
                          space: space, apple: apple, proof: proof, output: output, link: link)
        let comparison = compare(previous, controls: controls, rgba: output.managed)
        let preview = try frame.preview(comparison: comparison)
        try Task.checkCancellation()
        lastLink = link
        return preview
    }

    func benchmark(repeats: Int, saveTo url: URL) throws -> Measurements {
        try clear(url)
        let data = try LabBenchmark.run(repeats: repeats)
        let measurements = try JSONDecoder().decode(Measurements.self, from: data)
        try data.write(to: url, options: .atomic)
        return measurements
    }
}

extension Renderer {
    private struct Frame {
        let files: Inputs
        let controls: Adjustments
        let mode: PreviewMode
        let input: Input
        let space: CGColorSpace
        let apple: Data
        let proof: RGBProfile?
        let output: LabFrames
        let link: VerifiedLink

        var panel: LabPanel { mode.exportPanel }
        var direct: Bool { controls.direct == true }
        var depth: TIFFDepth { controls.tiffDepth ?? .uint8 }

        func makeImage(_ data: Data, in colorSpace: CGColorSpace) throws -> CGImage {
            try CGImage.rgba8(data, width: input.width, height: input.height, in: colorSpace)
        }

        func selection() throws -> (pixels: Data, profile: Data) {
            let profile = direct ? input.profile : apple
            switch panel {
            case .source: return (input.rgba, input.profile)
            case .managed: return (output.managed, profile)
            case .edited: return (output.edited, profile)
            case .delta: return (output.difference, apple)
            default: throw RenderError.image
            }
        }

        func encode(_ pixels: Data, profile: Data) throws -> Data {
            switch controls.format {
            case .png:
                return try TaggedPNG.encode(makeImage(pixels, in: space), profile: profile)
            case .tiff:
                return try TaggedImage.tiff(size: (input.width, input.height), rgba: pixels,
                                            floatRGB: output.exportFloatRGB, depth: depth, profile: profile)
            case .jpg:
                return try TaggedImage.jpeg(makeImage(pixels, in: space), profile: profile)
            }
        }

        func preview(comparison: String?) throws -> Preview {
            let (pixels, profile) = try selection()
            let imageData = try encode(pixels, profile: profile)
            let data = try report(pixels: pixels, exportProfile: profile, imageData: imageData)
            // Keep the original codes and profile in exports. Only the screen
            // needs the relative conversion from the spectral working space.
            let source = try CGImage.displayRGBA8(input.rgba, width: input.width, height: input.height,
                                                  profile: input.profile)
            func display(_ rgba: Data) throws -> CGImage {
                if !direct || input.profile == apple { return try makeImage(rgba, in: space) }
                if rgba == input.rgba { return source }
                return try CGImage.displayRGBA8(rgba, width: input.width, height: input.height,
                                                profile: input.profile)
            }
            return try Preview(panel: panel, source: source,
                               managed: display(output.managed), edited: display(output.edited),
                               difference: makeImage(output.difference, in: space), mean: output.meanDelta,
                               peak: Int(output.peakDelta), proofMean: output.proofMean,
                               proofPeak: Int(output.proofPeak), imageData: imageData, report: data,
                               adjustmentLink: link.data, tiff: input.tiff, controls: controls,
                               managedRGBA: output.managed, transformSummary: output.transformSummary,
                               comparison: comparison)
        }

        func report(pixels: Data, exportProfile: Data, imageData: Data) throws -> Data {
            let proofName = proof?.name ?? "sRGB_D65_MAT.icc"
            let path = direct ? "Direct RGB" : controls.assign ?
                "Assigned RGB to Apple sRGB" : "Proof to Apple sRGB (relative)"
            let profiles = direct ? [] : controls.assign ? [proofName] : ["sRGB_v4_ICC_preference.icc", proofName]
            var report: [String: Any] = [
                "file": panel.filename(controls.format), "width": input.width, "height": input.height,
                "previewMode": mode.rawValue, "exportPanel": panel.title, "exportRGBASHA256": hash(pixels),
                "input": files.photo == nil ? "Sunset chart" : "Image", "alpha": "Flattened on white",
                "libraryVersion": output.libraryVersion, "backend": "iccDEV CPU",
                "profiles": profiles, "transform": output.transformSummary,
                "cmmInterpolation": direct ? "none" : controls.profileTetrahedral ? "tetrahedral" : "linear",
                "intent": direct ? "None" : controls.intent.name, "displayConversion": path,
                "outputBitsPerSample": controls.format == .tiff ? depth.bits : 8,
                "outputSampleType": controls.format == .tiff && depth == .float32 ? "float" : "unsigned",
                "managedRGBASHA256": hash(output.managed), "workingICCSHA256": hash(input.profile),
                "proofMeanDelta": output.proofMean, "proofMaxDelta": output.proofPeak,
                "settings": try JSONSerialization.jsonObject(with: JSONEncoder().encode(controls)),
                "difference": "absolute source vs edited RGB8, displayed at 12x",
                "meanChannelDelta": output.meanDelta, "maxChannelDelta": output.peakDelta,
                "sourceRGBASHA256": hash(input.rgba), "editedRGBASHA256": hash(output.edited),
                "adjustmentLinkSHA256": link.digest,
                "iccSHA256": hash(exportProfile), "fileSHA256": hash(imageData)
            ]
            if let info = input.tiff {
                report["tiff"] = ["channels": info.channels, "bits": info.bits, "type": info.sampleFormat,
                                  "bandIndex": info.displayedBand, "conversion": info.details,
                                  "minimumRGB": info.minimum, "maximumRGB": info.maximum] as [String: Any]
            }
            if let floats = output.exportFloatRGB {
                let digest = hash(floats)
                report["exportFloat32RGBSHA256"] = digest
                if panel == .edited { report["editedFloat32RGBSHA256"] = digest }
            }
            if let proof { report["proofSHA256"] = hash(proof.data) }
            if let link = files.link { report["deviceLinkSHA256"] = hash(link.data) }
            if let cube = files.cube {
                report["cube"] = ["name": cube.name, "grid": cube.grid,
                                  "minimum": cube.minimum, "maximum": cube.maximum,
                                  "floatTableSHA256": hash(cube.table)] as [String: Any]
            }
            return try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        }
    }
}

private func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
