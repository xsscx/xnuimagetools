import SwiftUI

struct SpectrumPlot: View {
    let axis: SpectrumAxis
    let format: SpectrumFormat
    let values: [Double]
    @Binding var index: Int

    private var last: Int { values.count - 1 }
    private var stroke: LinearGradient {
        let colors: [Color] = !axis.hasWavelengths ? [.indigo, .teal] :
            [.purple, .blue, .teal, .green, .orange, .red, .pink]
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
    }

    private var spokenValue: String {
        let raw = format.code(values[index])
        let limit = format.divisor == 1 ? "" : " of \(Int64(format.divisor))"
        return axis.label(index) + ", " + raw + limit
    }

    private func tick(_ value: Double) -> String {
        if value == 0 || value == 0.5 || value == 1 { return String(value) }
        return String(format: "%.3g", value)
    }

    var body: some View {
        let low = min(0, values.min() ?? 0)
        let high = max(format.divisor, values.max() ?? 0)
        HStack(alignment: .top, spacing: 8) {
            VStack {
                Text(tick(high / format.divisor))
                Spacer()
                Text(tick((high + low) / (2 * format.divisor)))
                Spacer()
                Text(tick(low / format.divisor))
            }
            .frame(height: 122)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 6) {
                GeometryReader { proxy in
                    graph(size: proxy.size, low: low, high: high)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                            let fraction = event.location.x / max(proxy.size.width, 1)
                            index = Int((min(1, max(0, fraction)) * CGFloat(last)).rounded())
                        })
                }
                .frame(height: 122)
                HStack(spacing: 0) {
                    Text(axis.label(0))
                    Spacer()
                    Text(axis.label(last))
                }
                .foregroundStyle(.secondary)
            }
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("Spectrum plot")
        .accessibilityLabel(axis.hasWavelengths ? "Spectrum" : "Stored channel values")
        .accessibilityValue(spokenValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: index = min(last, index + 1)
            case .decrement: index = max(0, index - 1)
            @unknown default: break
            }
        }
    }

    private func graph(size: CGSize, low: Double, high: Double) -> some View {
        let width = size.width, base = size.height - 8
        let zero = base + CGFloat(low / (high - low)) * (base - 8)
        let points = values.enumerated().map { channel, value in
            CGPoint(x: CGFloat(channel) * width / CGFloat(last),
                    y: base - CGFloat((value - low) / (high - low)) * (base - 8))
        }
        let marker = points[index]
        return ZStack {
            Path { grid in
                for row in 0...4 {
                    let height = 8 + (base - 8) * CGFloat(row) / 4
                    grid.move(to: CGPoint(x: 0, y: height))
                    grid.addLine(to: CGPoint(x: width, y: height))
                }
            }
            .stroke(.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            if !axis.hasWavelengths && values.count <= 32 {
                Path { bars in
                    for point in points {
                        bars.move(to: CGPoint(x: point.x, y: zero))
                        bars.addLine(to: point)
                    }
                }
                .stroke(stroke, style: StrokeStyle(lineWidth: min(9, width * 0.7 / CGFloat(last)), lineCap: .round))
            } else {
                Path { area in
                    area.move(to: CGPoint(x: 0, y: zero))
                    area.addLines(points)
                    area.addLine(to: CGPoint(x: width, y: zero))
                    area.closeSubpath()
                }
                .fill(stroke.opacity(0.13))
                Path { $0.addLines(points) }
                    .stroke(stroke, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
            }
            Rectangle().fill(.primary.opacity(0.5)).frame(width: 1)
                .position(x: marker.x, y: size.height / 2)
            Circle().fill(.primary).frame(width: 10, height: 10)
                .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2))
                .position(marker)
        }
    }
}
