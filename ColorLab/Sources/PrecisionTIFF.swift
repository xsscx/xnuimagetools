import Foundation

private extension TIFFDepth {
    var sampleFormat: Int { self == .float32 ? 3 : 1 }
}

extension TaggedImage {
    private static let fieldCount = 15

    // ImageIO can substitute the profile or quantize floating point samples.
    // Write one uncompressed, interleaved RGB strip in classic little-endian TIFF.
    static func tiff(size: (width: Int, height: Int), rgba: Data, floatRGB: Data?,
                     depth: TIFFDepth, profile: Data) throws -> Data {
        try validateProfile(profile)
        let (width, height) = size
        guard (1...2048).contains(width), (1...2048).contains(height),
              rgba.count == width * height * 4 else { throw Failure.pixels }
        let samples = try pack(rgba, floatRGB: floatRGB, depth: depth)
        let data = try encodeTIFF(size: size, samples: samples, depth: depth, profile: profile)
        try verifyTIFF(data, size: size, samples: samples, depth: depth, profile: profile)
        return data
    }

    private static func encodeTIFF(size: (width: Int, height: Int), samples: Data,
                                   depth: TIFFDepth, profile: Data) throws -> Data {
        let (width, height) = size
        let bits = 8 + 2 + fieldCount * 12 + 4
        let formats = bits + 6
        let resolution = formats + 6
        let icc = resolution + 8
        let strip = (icc + profile.count + 3) & ~3
        var data = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0])
        data.reserveCapacity(strip + samples.count)
        func short(_ value: Int) {
            var encoded = UInt16(value).littleEndian
            withUnsafeBytes(of: &encoded) { data.append(contentsOf: $0) }
        }
        func long(_ value: Int) {
            var encoded = UInt32(value).littleEndian
            withUnsafeBytes(of: &encoded) { data.append(contentsOf: $0) }
        }
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: Int) {
            short(tag)
            short(type)
            long(count)
            long(value)
        }
        short(fieldCount)
        entry(256, 4, 1, width)
        entry(257, 4, 1, height)
        entry(258, 3, 3, bits)
        entry(259, 3, 1, 1)
        entry(262, 3, 1, 2)
        entry(273, 4, 1, strip)
        entry(277, 3, 1, 3)
        entry(278, 4, 1, height)
        entry(279, 4, 1, samples.count)
        entry(282, 5, 1, resolution)
        entry(283, 5, 1, resolution)
        entry(284, 3, 1, 1)
        entry(296, 3, 1, 2)
        entry(339, 3, 3, formats)
        entry(34675, 7, profile.count, icc)
        long(0)
        for _ in 0..<3 { short(depth.bits) }
        for _ in 0..<3 { short(depth.sampleFormat) }
        long(72)
        long(1)
        guard data.count == icc else { throw Failure.encode }
        data.append(profile)
        data.count = strip
        data.append(samples)
        return data
    }

    // Use the actual IFD offsets to compare raw samples. An 8-bit preview can hide lost precision.
    private static func verifyTIFF(_ data: Data, size: (width: Int, height: Int), samples: Data,
                                   depth: TIFFDepth, profile: Data) throws {
        let (width, height) = size
        func field(_ offset: Int, _ size: Int) throws -> Int {
            guard offset <= data.count - size else { throw Failure.invalid }
            return data[offset..<(offset + size)].reversed().reduce(0) { ($0 << 8) | Int($1) }
        }
        let directory = try field(4, 4)
        guard try field(directory, 2) == fieldCount else { throw Failure.invalid }
        var tags: [Int: Int] = [:]
        for index in 0..<fieldCount {
            let offset = directory + 2 + 12 * index
            let tag = try field(offset, 2)
            let type = try field(offset + 2, 2)
            let count = try field(offset + 4, 4)
            let value = try field(offset + 8, 4)
            guard tags[tag] == nil else { throw Failure.invalid }
            tags[tag] = value
            if tag == 34675 {
                guard type == 7, count == profile.count, value <= data.count - count,
                      data[value..<(value + count)] == profile else { throw Failure.profile }
            }
            if tag == 258 || tag == 339 {
                guard type == 3, count == 3 else { throw Failure.invalid }
                for channel in 0..<3 {
                    guard try field(value + channel * 2, 2) == (tag == 258 ? depth.bits : depth.sampleFormat)
                    else { throw Failure.invalid }
                }
            }
        }
        guard tags[34675] != nil, tags[258] != nil, tags[339] != nil, tags[256] == width,
              tags[257] == height, tags[277] == 3, tags[279] == width * height * 3 * depth.bits / 8,
              let start = tags[273], start == data.count - samples.count,
              data[start...] == samples else { throw Failure.pixels }
    }

    private static func pack(_ rgba: Data, floatRGB: Data?, depth: TIFFDepth) throws -> Data {
        let count = rgba.count / 4 * 3
        if depth == .uint8 {
            var samples = Data(count: count)
            try samples.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                try rgba.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                    for index in 0..<(count / 3) {
                        guard input[4 * index + 3] == 255 else { throw Failure.pixels }
                        for channel in 0..<3 { out[3 * index + channel] = input[4 * index + channel] }
                    }
                }
            }
            return samples
        }
        guard let floatRGB, floatRGB.count == count * MemoryLayout<Float>.size else {
            throw Failure.pixels
        }
        return try floatRGB.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            let floats = input.bindMemory(to: Float.self)
            guard floats.allSatisfy(\.isFinite) else { throw Failure.pixels }
            // Native arm64 Float32 is little endian. Preserve extended-range values exactly.
            if depth == .float32 { return floatRGB }
            var samples = Data(count: count * 2)
            samples.withUnsafeMutableBytes { buffer in
                let out = buffer.bindMemory(to: UInt16.self)
                for index in floats.indices {
                    let value = min(max(floats[index], 0), 1)
                    out[index] = UInt16(Float(0.5).addingProduct(value, 65535)).littleEndian
                }
            }
            return samples
        }
    }
}
