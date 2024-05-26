import CoreGraphics
import Foundation

struct SpectrumRaster: Sendable {
    let decoded: LabSpectrum
    let format: SpectrumFormat
    let axis: SpectrumAxis
    let composite: CGImage?
    let values: Data
    let rgba: Data

    var width: Int { decoded.width }
    var height: Int { decoded.height }
    var count: Int { axis.count }

    init(decoded: LabSpectrum) throws {
        let width = decoded.width, height = decoded.height, channels = decoded.channels
        let raw = decoded.samples, color = decoded.composite
        guard (1...2048).contains(width), (1...2048).contains(height), (2...4096).contains(channels),
              let format = SpectrumFormat(rawValue: decoded.sampleFormat),
              decoded.bits == format.bytes * 8, raw.count == width * height * channels * format.bytes
        else { throw RenderError.decode }
        self.decoded = decoded
        self.format = format
        axis = SpectrumAxis(count: channels, start: decoded.startNM, end: decoded.endNM)
        values = raw
        rgba = color
        composite = color.isEmpty ? nil : try CGImage.displayRGBA8(color, width: width, height: height,
                                                                  profile: decoded.profile)
    }

    var compositeTitle: String {
        decoded.illuminant.isEmpty ? "ICC composite" : "\(decoded.illuminant) composite"
    }

    var reduced: Bool { width != decoded.sourceWidth || height != decoded.sourceHeight }

    func trace(at pixel: Int) -> [Double] {
        guard (0..<(width * height)).contains(pixel) else { return [] }
        let offset = pixel * count
        return values.withUnsafeBytes { bytes in
            (0..<count).map { format.read(bytes, at: (offset + $0) * format.bytes) }
        }
    }

    func rgb(at pixel: Int) -> String {
        guard !rgba.isEmpty, (0..<(width * height)).contains(pixel) else { return "" }
        let offset = pixel * 4
        return "RGB8  \(rgba[offset])  \(rgba[offset + 1])  \(rgba[offset + 2])"
    }

    // Contrast stretching is a display aid. It never changes the probe, plot or Studio input.
    func gray(index: Int, stretch: Bool) throws -> Data {
        guard (0..<count).contains(index) else { throw RenderError.image }
        let pixels = width * height
        let size = format.bytes, stride = size * count
        var result = Data(repeating: 255, count: pixels * 4)
        try values.withUnsafeBytes { src in
            func value(_ pixel: Int) -> Double {
                format.read(src, at: pixel * stride + index * size)
            }
            var low = 0.0, high = format.divisor
            if stretch {
                var minimum = value(0), maximum = minimum
                for pixel in 1..<pixels {
                    let raw = value(pixel)
                    minimum = min(minimum, raw)
                    maximum = max(maximum, raw)
                }
                if maximum > minimum { low = minimum; high = maximum }
            }
            try Task.checkCancellation()
            let range = high - low
            result.withUnsafeMutableBytes { dst in
                let bytes = dst.bindMemory(to: UInt8.self)
                for pixel in 0..<pixels {
                    let fraction = (value(pixel) - low) / range
                    let code = UInt8((min(1, max(0, Float(fraction))) * 255).rounded())
                    bytes[pixel * 4] = code
                    bytes[pixel * 4 + 1] = code
                    bytes[pixel * 4 + 2] = code
                }
            }
        }
        return result
    }
}

extension Renderer {
    func bandImage(_ raster: SpectrumRaster, index: Int, stretch: Bool = false) throws -> CGImage {
        try Task.checkCancellation()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw RenderError.image }
        let data = try raster.gray(index: index, stretch: stretch)
        return try CGImage.rgba8(data, width: raster.width, height: raster.height, in: space)
    }
}
