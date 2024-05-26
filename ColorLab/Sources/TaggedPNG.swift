import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum TaggedPNG {
    private enum Failure: String, LocalizedError {
        case encode = "Could not encode the selected image as PNG."
        case invalid = "The exported PNG failed its integrity check."
        case profile = "Could not embed and verify the sRGB color profile."
        var errorDescription: String? { rawValue }
    }

    private static let signature = Data([137, 80, 78, 71, 13, 10, 26, 10])
    private static let colorChunks: Set<String> = ["iCCP", "sRGB", "gAMA", "cHRM", "cICP", "mDCV", "cLLI"]
    private static let header = Data("sRGB\0\0".utf8) // Profile name, terminator, compression method.

    static func encode(_ image: CGImage, profile: Data) throws -> Data {
        guard profile.count >= 132, read32(profile) == profile.count,
              profile.dropFirst(36).starts(with: "acsp".utf8),
              CGColorSpace(iccData: profile as CFData)?.model == .rgb else { throw Failure.profile }
        let buffer = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(
            buffer, UTType.png.identifier as CFString, 1, nil
        ) else { throw Failure.encode }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw Failure.encode }

        // ImageIO can encode Apple sRGB as a rendering intent instead of an ICC payload.
        // Keep its compressed pixels intact and place one iCCP immediately after IHDR.
        var png = signature
        for chunk in try chunks(buffer as Data) where !colorChunks.contains(chunk.type) {
            png.append(chunk.bytes)
            if chunk.type == "IHDR" { png.append(try profileChunk(profile)) }
        }
        let tags = try chunks(png).filter { colorChunks.contains($0.type) }
        guard tags.count == 1, tags[0].type == "iCCP" else { throw Failure.profile }
        let payload = tags[0].bytes.dropFirst(8).dropLast(4)
        guard payload.starts(with: header) else { throw Failure.profile }
        let compressed = payload.dropFirst(header.count)
        var restored = [UInt8](repeating: 0, count: profile.count)
        var size = uLong(restored.count)
        let status = compressed.withUnsafeBytes { bytes in
            uncompress(&restored, &size, bytes.bindMemory(to: UInt8.self).baseAddress, uLong(bytes.count))
        }
        guard status == Z_OK, size == profile.count, profile.elementsEqual(restored) else {
            throw Failure.profile
        }
        return png
    }

    private static func profileChunk(_ profile: Data) throws -> Data {
        var size = compressBound(uLong(profile.count))
        var compressed = [UInt8](repeating: 0, count: Int(size))
        let status = profile.withUnsafeBytes { bytes in
            compress2(&compressed, &size, bytes.bindMemory(to: UInt8.self).baseAddress,
                      uLong(bytes.count), Z_DEFAULT_COMPRESSION)
        }
        guard status == Z_OK, size <= uLong(Int32.max) - uLong(header.count) else { throw Failure.profile }
        var body = Data("iCCP".utf8)
        body.append(header)
        body.append(contentsOf: compressed.prefix(Int(size)))
        var length = UInt32(body.count - 4).bigEndian
        var crc = checksum(body).bigEndian
        var chunk = Data(bytes: &length, count: 4)
        chunk.append(body)
        chunk.append(Data(bytes: &crc, count: 4))
        return chunk
    }

    private static func read32(_ bytes: Data) -> UInt32 {
        bytes.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func checksum(_ bytes: Data) -> UInt32 {
        bytes.withUnsafeBytes {
            UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count)))
        }
    }

    private static func chunks(_ png: Data) throws -> [(type: String, bytes: Data)] {
        guard png.starts(with: signature) else { throw Failure.invalid }
        var result: [(type: String, bytes: Data)] = []
        var remaining = png.dropFirst(signature.count)
        while remaining.count >= 12 {
            let length = Int(read32(remaining))
            guard length <= Int32.max, length <= remaining.count - 12 else { throw Failure.invalid }
            let chunk = remaining.prefix(length + 12)
            let body = chunk.dropFirst(4).dropLast(4)
            guard checksum(body) == read32(chunk.suffix(4)) else { throw Failure.invalid }
            guard let type = String(bytes: body.prefix(4), encoding: .ascii) else { throw Failure.invalid }
            result.append((type, chunk))
            remaining = remaining.dropFirst(chunk.count)
            if type == "IEND" { break }
        }
        guard remaining.isEmpty, result.first?.type == "IHDR", result.last?.type == "IEND",
              result.contains(where: { $0.type == "IDAT" }) else { throw Failure.invalid }
        return result
    }
}
