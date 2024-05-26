import CoreGraphics
import Foundation

extension CGImage {
    static func displayRGBA8(_ data: Data, width: Int, height: Int, profile: Data) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let apple = space.copyICCData() as Data? else { throw RenderError.image }
        let pixels = profile == apple ? data : try LabTIFF.displayRGBA(data, from: profile, to: apple)
        return try rgba8(pixels, width: width, height: height, in: space)
    }

    static func rgba8(_ data: Data, width: Int, height: Int, in space: CGColorSpace) throws -> CGImage {
        guard data.count == width * height * 4, let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                                  bitmapInfo: [.byteOrder32Big, CGBitmapInfo(
                                      rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)],
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .relativeColorimetric) else { throw RenderError.image }
        return image
    }
}
