import Foundation

struct Cube: Equatable {
    let name: String
    let grid: Int
    let minimum, maximum: [Float]
    let table: Data

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    init(data: Data, name: String) throws {
        var parser = Parser()
        try parser.read(data)
        self.name = name
        grid = parser.size
        minimum = parser.low
        maximum = parser.high
        table = parser.entries.withUnsafeBytes { Data($0) }
    }

    private struct Parser {
        var low: [Float] = [0, 0, 0]
        var high: [Float] = [1, 1, 1]
        var size = 0
        var entries: [Float] = []
        private var row = 0
        private var line = 0

        private func invalid(_ message: String) -> Failure {
            Failure(message: "Cube line \(line): \(message)")
        }

        mutating func read(_ data: Data) throws {
            guard let text = String(data: data, encoding: .utf8) else {
                throw Failure(message: "Choose a UTF-8 text .cube file.")
            }
            var remaining = text.dropFirst(text.first == "\u{feff}" ? 1 : 0)
            while !remaining.isEmpty {
                line += 1
                let end = remaining.firstIndex(where: \.isNewline) ?? remaining.endIndex
                let content = remaining[..<end].prefix { $0 != "#" }
                remaining = remaining[end...].dropFirst()
                let fields = content.split(maxSplits: 4, whereSeparator: \.isWhitespace)
                guard let key = fields.first else { continue }
                if key.first?.isLetter == true {
                    try readHeader(key, arguments: fields.dropFirst())
                } else {
                    try readRow(fields)
                }
            }
            guard size > 0 else { throw Failure(message: "The file needs a LUT_3D_SIZE header.") }
            guard row == entries.count / 3 else {
                throw Failure(message: "Expected \(entries.count / 3) RGB rows, found \(row).")
            }
            for channel in 0..<3 {
                let span = high[channel] - low[channel]
                guard span.isFinite, span > 0 else {
                    throw Failure(message: "Each input channel needs a finite, increasing range.")
                }
            }
        }

        private mutating func readHeader(_ key: Substring, arguments: ArraySlice<Substring>) throws {
            guard row == 0 else { throw invalid("Place all headers before the RGB values.") }
            switch key {
            case "TITLE":
                guard !arguments.isEmpty else { throw invalid("Provide a title or remove TITLE.") }
            case "LUT_3D_SIZE":
                guard size == 0, arguments.count == 1, let token = arguments.first,
                      let count = Int(token), (2...65).contains(count) else {
                    throw invalid("Specify LUT_3D_SIZE once, with an integer from 2 to 65.")
                }
                size = count
                entries = [Float](repeating: 0, count: size * size * size * 3)
            case "DOMAIN_MIN", "DOMAIN_MAX", "LUT_3D_INPUT_RANGE":
                try readBounds(key, arguments: arguments)
            case "LUT_1D_SIZE", "LUT_1D_INPUT_RANGE":
                throw invalid("Export a 3D RGB LUT without a 1D shaper.")
            case "LUT_IN_VIDEO_RANGE", "LUT_OUT_VIDEO_RANGE":
                throw invalid("Export a full-range LUT without video-range scaling.")
            default:
                throw invalid("Unsupported directive \(key.prefix(40)). Choose a 3D RGB LUT.")
            }
        }

        private mutating func readBounds(_ key: Substring, arguments: ArraySlice<Substring>) throws {
            var bounds = try arguments.map { token -> Float in
                guard let value = Float(token), value.isFinite else {
                    throw invalid("Use finite input bounds for \(key).")
                }
                return value
            }
            if key == "LUT_3D_INPUT_RANGE" {
                guard bounds.count == 2 else { throw invalid("Provide both input endpoints.") }
                low = Array(repeating: bounds[0], count: 3)
                high = Array(repeating: bounds[1], count: 3)
            } else {
                // iccFromCube repeats the last endpoint for omitted channels.
                guard (1...3).contains(bounds.count), let last = bounds.last else {
                    throw invalid("Supply one to three values for \(key).")
                }
                while bounds.count < 3 { bounds.append(last) }
                if key == "DOMAIN_MIN" { low = bounds } else { high = bounds }
            }
        }

        private mutating func readRow(_ fields: [Substring]) throws {
            guard size > 0 else { throw invalid("Declare LUT_3D_SIZE before the RGB values.") }
            guard row < entries.count / 3 else { throw invalid("Too many RGB rows for this grid.") }
            guard fields.count == 3 else { throw invalid("Provide exactly three values per RGB row.") }
            // Cube advances red first. CIccCLUT advances blue first, retaining RGB triplets.
            let red = row % size, green = row / size % size, blue = row / (size * size)
            let offset = 3 * ((red * size + green) * size + blue)
            for channel in 0..<3 {
                guard let value = Double(fields[channel]), (0...1).contains(value) else {
                    throw invalid("Use finite RGB output values from 0 to 1.")
                }
                entries[offset + channel] = Float(value)
            }
            row += 1
        }
    }
}
