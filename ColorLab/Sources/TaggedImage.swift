import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum TaggedImage {
    enum Failure: String, LocalizedError {
        case encode = "Could not encode the selected image."
        case profile = "Could not verify the embedded RGB color profile."
        case invalid = "Could not read the exported image."
        case pixels = "The TIFF pixels differ from the selected image."
        var errorDescription: String? { rawValue }
    }

    static func validateProfile(_ profile: Data) throws {
        guard (132...32 * 1024 * 1024).contains(profile.count),
              profile.prefix(4).reduce(0, { ($0 << 8) | Int($1) }) == profile.count,
              profile.dropFirst(16).starts(with: "RGB ".utf8),
              profile.dropFirst(36).starts(with: "acsp".utf8),
              CGColorSpace(iccData: profile as CFData)?.model == .rgb else { throw Failure.profile }
    }

    // The caller supplies already converted RGB samples in an Apple sRGB carrier.
    // Keep ImageIO from performing another conversion before replacing APP2.
    private static func encodeJPEG(_ image: CGImage) throws -> Data {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let standard = space.copyICCData() as Data?,
              image.colorSpace?.copyICCData() as Data? == standard else { throw Failure.profile }
        let buffer = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.encode }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.98]
        CGImageDestinationAddImage(writer, image, options as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw Failure.encode }
        return buffer as Data
    }

    private static let identifier = Data("ICC_PROFILE\0".utf8)

    static func jpeg(_ image: CGImage, profile: Data) throws -> Data {
        try validateProfile(profile)
        guard let length = UInt16(exactly: profile.count + 16) else { throw Failure.profile }
        var data = try encodeJPEG(image)
        var packet = Data([0xFF, 0xE2, UInt8(length >> 8), UInt8(length & 255)])
        packet.append(identifier)
        packet.append(contentsOf: [1, 1]) // One complete profile in APP2.
        packet.append(profile)

        // ImageIO may omit sRGB or replace it with an equivalent profile.
        let header = try jpegHeader(data)
        for range in header.tags.reversed() { data.removeSubrange(range) }
        data.insert(contentsOf: packet, at: header.insertAt)
        let tags = try jpegHeader(data).tags
        guard tags.count == 1, data[tags[0]] == packet else { throw Failure.profile }
        return data
    }

    // Scan only the marker header of our ImageIO output. Keep JFIF and Exif first.
    private static func jpegHeader(_ data: Data) throws -> (insertAt: Int, tags: [Range<Int>]) {
        guard data.starts(with: [0xFF, 0xD8]), data.suffix(2) == Data([0xFF, 0xD9])
        else { throw Failure.invalid }
        var offset = 2, insertAt = 2
        var tags: [Range<Int>] = []
        while offset < data.count {
            guard data[offset] == 0xFF else { throw Failure.invalid }
            while offset < data.count && data[offset] == 0xFF { offset += 1 }
            guard offset <= data.count - 3 else { throw Failure.invalid }
            let start = offset - 1, marker = data[offset]
            offset += 1
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { continue }
            let length = Int(data[offset]) << 8 | Int(data[offset + 1])
            guard length >= 2, length <= data.count - offset else { throw Failure.invalid }
            if marker == 0xDA { return (insertAt, tags) }
            let end = offset + length
            if start == insertAt && (marker == 0xE0 || marker == 0xE1) { insertAt = end }
            if marker == 0xE2 && data[(offset + 2)..<end].starts(with: identifier) {
                tags.append(start..<end)
            }
            offset = end
        }
        throw Failure.invalid
    }
}
