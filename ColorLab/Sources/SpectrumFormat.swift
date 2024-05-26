import Foundation

enum SpectrumFormat: String, Sendable {
    case uint8 = "UInt8", uint16 = "UInt16", uint32 = "UInt32"
    case int8 = "Int8", int16 = "Int16", int32 = "Int32"
    case float16 = "Float16", float32 = "Float32", float64 = "Float64"

    var bytes: Int {
        switch self {
        case .uint8, .int8: 1
        case .uint16, .int16, .float16: 2
        case .uint32, .int32, .float32: 4
        case .float64: 8
        }
    }

    // Match Studio's integer scaling. Floating-point samples are already in working units.
    var divisor: Double {
        switch self {
        case .uint8: Double(UInt8.max)
        case .uint16: Double(UInt16.max)
        case .uint32: Double(UInt32.max)
        case .int8: Double(Int8.max)
        case .int16: Double(Int16.max)
        case .int32: Double(Int32.max)
        default: 1
        }
    }

    func read(_ data: UnsafeRawBufferPointer, at offset: Int) -> Double {
        switch self {
        case .uint8: Double(data[offset])
        case .uint16: Double(data.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
        case .uint32: Double(data.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        case .int8: Double(data.loadUnaligned(fromByteOffset: offset, as: Int8.self))
        case .int16: Double(data.loadUnaligned(fromByteOffset: offset, as: Int16.self))
        case .int32: Double(data.loadUnaligned(fromByteOffset: offset, as: Int32.self))
        case .float16: Double(data.loadUnaligned(fromByteOffset: offset, as: Float16.self))
        case .float32: Double(data.loadUnaligned(fromByteOffset: offset, as: Float.self))
        case .float64: data.loadUnaligned(fromByteOffset: offset, as: Double.self)
        }
    }

    func code(_ raw: Double) -> String {
        switch self {
        case .float16: String(Float16(raw))
        case .float32: String(Float(raw))
        case .float64: String(raw)
        default: String(Int64(raw))
        }
    }
}

struct SpectrumAxis: Sendable {
    let count: Int
    let start, end: Double

    var hasWavelengths: Bool {
        start > 0 && end > start && start.isFinite && end.isFinite
    }

    func label(_ index: Int) -> String {
        guard hasWavelengths else { return "Ch \(index + 1)" }
        let wavelength = start + Double(index) * (end - start) / Double(count - 1)
        let value = wavelength.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
        return value + " nm"
    }

    var initialIndex: Int {
        guard hasWavelengths, (start...end).contains(580) else { return 0 }
        return Int(((580 - start) / (end - start) * Double(count - 1)).rounded())
    }
}
