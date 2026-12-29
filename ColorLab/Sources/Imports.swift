import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ProfileChoice: String, CaseIterable, Codable {
    case matrix = "sRGB D65 matrix"
    case displayP3 = "Display P3"
    case adobe = "Adobe RGB (1998)"
    case srgb = "sRGB"
    case romm = "ProPhoto RGB (ROMM)"
    case cinema = "DCI-P3"
    case rec2020 = "Rec. 2020"
    case custom = "Imported ICC"

    func resolve(_ imported: RGBProfile?) throws -> RGBProfile? {
        let space: CFString
        switch self {
        case .matrix: return nil
        case .custom:
            guard let imported else { throw ImportFailure.profile }
            return imported
        case .displayP3: space = CGColorSpace.displayP3
        case .adobe: space = CGColorSpace.adobeRGB1998
        case .srgb: space = CGColorSpace.sRGB
        case .romm: space = CGColorSpace.rommrgb
        case .cinema: space = CGColorSpace.dcip3
        case .rec2020: space = CGColorSpace.itur_2020
        }
        guard let data = CGColorSpace(name: space)?.copyICCData() as Data? else {
            throw ImportFailure.profile
        }
        return try RGBProfile(data: data, name: rawValue)
    }
}

enum ExportFormat: String, Codable, CaseIterable {
    case png, tiff, jpg

    var label: String { self == .jpg ? "JPEG" : rawValue.uppercased() }

    var contentType: UTType {
        switch self {
        case .png: .png
        case .jpg: .jpeg
        case .tiff: .tiff
        }
    }
}

enum TIFFDepth: String, Codable, CaseIterable {
    case uint8, uint16, float32

    var bits: Int {
        switch self {
        case .uint8: 8
        case .uint16: 16
        case .float32: 32
        }
    }
}

extension Data {
    var isTIFF: Bool {
        starts(with: [0x49, 0x49, 42, 0]) || starts(with: [0x4d, 0x4d, 0, 42]) ||
        starts(with: [0x49, 0x49, 43, 0]) || starts(with: [0x4d, 0x4d, 0, 43])
    }
}

enum Intent: Int, Codable, CaseIterable {
    case perceptual, relative, saturation, absolute
    var name: String {
        switch self {
        case .perceptual: "Perceptual"
        case .relative: "Relative colorimetric"
        case .saturation: "Saturation"
        case .absolute: "Absolute colorimetric"
        }
    }

    var hint: String {
        switch self {
        case .perceptual: "Maps the overall appearance to the destination gamut."
        case .relative: "Maps source white to destination white. Out-of-gamut colors can clip."
        case .saturation: "Favors vivid colors. Profiles without a saturation table can reuse another transform."
        case .absolute: "Uses profile white points. Similar whites can look identical to Relative."
        }
    }
}

struct RGBProfile {
    let data: Data
    let name: String
    let version: String
    let isLink: Bool

    init(data: Data, name: String) throws {
        guard data.count >= 132, data.count <= 32 * 1024 * 1024,
              data.prefix(4).reduce(0, { $0 << 8 | Int($1) }) == data.count,
              data[36..<40].elementsEqual("acsp".utf8),
              data[16..<20].elementsEqual("RGB ".utf8) else { throw ImportFailure.profile }
        isLink = data[12..<16].elementsEqual("link".utf8)
        if isLink {
            guard data[20..<24].elementsEqual("RGB ".utf8) else { throw ImportFailure.profile }
        } else {
            guard let kind = String(bytes: data[12..<16], encoding: .ascii),
                  ["mntr", "prtr", "spac", "scnr"].contains(kind) else { throw ImportFailure.profile }
        }
        version = "v\(data[8]).\(data[9] >> 4)"
        self.data = data
        self.name = name
    }
}

enum ImportFailure: String, LocalizedError {
    case profile = "Choose a bidirectional RGB proof profile or an RGB to RGB DeviceLink."
    case size = "Choose a smaller file. The limit is 32 MiB for color files and 128 MiB for images."
    case format = "Open an image, ICC or ICM profile, 3D Cube, or Color Lab render report."
    case settings = "Choose a Color Lab render report with valid adjustment settings."
    var errorDescription: String? { rawValue }
}

enum ImportedFile {
    case photo(Data), profile(RGBProfile), cube(Cube), settings(Adjustments, PreviewMode)

    static let profileTypes = ["icc", "icm"].compactMap { UTType(filenameExtension: $0) }
    static let types: [UTType] = [.image, .json] + profileTypes + [UTType(filenameExtension: "cube")].compactMap { $0 }

    static func read(_ url: URL) throws -> ImportedFile {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        let limit = ["icc", "icm", "cube", "json"].contains(ext) ? 32 : 128
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let count = values.fileSize,
              count <= limit * 1024 * 1024 else { throw ImportFailure.size }
        let data = try Data(contentsOf: url)
        switch ext {
        case "icc", "icm":
            return .profile(try RGBProfile(data: data, name: url.lastPathComponent))
        case "cube":
            return .cube(try Cube(data: data, name: url.lastPathComponent))
        case "json":
            struct Report: Decodable {
                let settings: Adjustments
                let previewMode: PreviewMode?
            }
            let report = try? JSONDecoder().decode(Report.self, from: data)
            guard let settings = report?.settings,
                  [480, 960, 1920].contains(settings.edge), [9, 17, 33, 65].contains(settings.grid),
                  (-2...2).contains(settings.exposure), (0.5...1.5).contains(settings.contrast),
                  (0...2).contains(settings.saturation), (-1...1).contains(settings.warmth),
                  (-1...65534).contains(settings.band ?? -1)
            else { throw ImportFailure.settings }
            return .settings(settings, report?.previewMode ?? .split)
        default:
            guard data.isTIFF || CGImageSourceCreateWithData(data as CFData, nil) != nil else {
                throw ImportFailure.format
            }
            return .photo(data)
        }
    }
}

struct Inputs {
    var photo: Data?
    var proof: RGBProfile?
    var link: RGBProfile?
    var cube: Cube?

    var isSample: Bool { photo == nil && proof == nil && link == nil && cube == nil }
}
