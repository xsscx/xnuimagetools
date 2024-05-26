import CoreGraphics
import Foundation

enum Chart {
    private struct Curve {
        let control: CGPoint
        let end: CGPoint

        init(_ controlX: CGFloat, _ controlY: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
            control = CGPoint(x: controlX, y: controlY)
            end = CGPoint(x: endX, y: endY)
        }
    }

    static func make(width: Int, height: Int) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw CocoaError(.coderInvalidValue) }
        canvas.translateBy(x: 0, y: CGFloat(height))
        canvas.scaleBy(x: CGFloat(width) / 900, y: -CGFloat(height) / 600)

        func rgb(_ hex: Int) -> CGColor {
            let channels = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
            return CGColor(colorSpace: space, components: channels + [1])!
        }
        func wash(_ colors: [Int], from start: CGFloat, to end: CGFloat) {
            let paint = CGGradient(colorsSpace: space, colors: colors.map(rgb) as CFArray, locations: nil)!
            canvas.drawLinearGradient(paint, start: CGPoint(x: 0, y: start), end: CGPoint(x: 0, y: end),
                                      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        func hills(_ color: Int, _ left: CGFloat, _ curves: [Curve]) {
            canvas.move(to: CGPoint(x: 0, y: left))
            for curve in curves {
                canvas.addQuadCurve(to: curve.end, control: curve.control)
            }
            canvas.addLine(to: CGPoint(x: 900, y: 528))
            canvas.addLine(to: CGPoint(x: 0, y: 528))
            canvas.setFillColor(rgb(color))
            canvas.fillPath()
        }

        wash([0x252873, 0x7642BC, 0xEF5989, 0xFF9368, 0xFFE09F], from: 0, to: 327)
        canvas.setFillColor(rgb(0xFFF1A0))
        canvas.fillEllipse(in: CGRect(x: 526, y: 73, width: 204, height: 204))
        hills(0xBA4E85, 260, [.init(110, 92, 275, 205), .init(410, 286, 522, 239),
                              .init(614, 199, 702, 238), .init(780, 274, 900, 149)])
        hills(0x6943A1, 232, [.init(83, 110, 197, 195), .init(409, 342, 620, 276),
                              .init(723, 242, 778, 195), .init(828, 153, 900, 182)])
        hills(0x293B87, 189, [.init(95, 188, 210, 250), .init(375, 332, 607, 311), .init(768, 301, 900, 209)])

        canvas.saveGState()
        canvas.clip(to: CGRect(x: 0, y: 318, width: 900, height: 210))
        wash([0xFFC284, 0xEF7191, 0x534FAF, 0x173465], from: 318, to: 528)
        canvas.setFillColor(rgb(0xFFE18D))
        for (index, span) in [165, 119, 141, 90, 110, 75, 38].enumerated() {
            canvas.fill(CGRect(x: 628 - span / 2 + (index.isMultiple(of: 2) ? 5 : -7),
                               y: 320 + index * 10, width: span, height: 5))
        }
        canvas.restoreGState()
        hills(0x00B1AD, 230, [.init(92, 205, 282, 327), .init(522, 476, 731, 341), .init(796, 300, 900, 294)])
        hills(0x00778C, 332, [.init(149, 252, 331, 375), .init(505, 491, 708, 390), .init(822, 337, 900, 355)])
        hills(0x14395D, 322, [.init(167, 389, 337, 436), .init(527, 490, 716, 433), .init(810, 406, 900, 361)])
        hills(0x0B1B42, 440, [.init(142, 381, 392, 466), .init(656, 553, 900, 421)])

        drawPatches(in: canvas, rgb: rgb)
        guard let image = canvas.makeImage() else { throw CocoaError(.coderInvalidValue) }
        return image
    }

    private static func drawPatches(in canvas: CGContext, rgb: (Int) -> CGColor) {
        // Integral edges keep adjacent reference patches free of blending.
        let patches = [0xFF0000, 0xFF8000, 0xFFFF00, 0x80FF00, 0x00FF00, 0x00FF80,
                       0x00FFFF, 0x0080FF, 0x0000FF, 0x8000FF, 0xFF00FF, 0xFF0080,
                       0x000000, 0x333333, 0x666666, 0x999999, 0xCCCCCC, 0xFFFFFF]
        canvas.setShouldAntialias(false)
        for (index, color) in patches.enumerated() {
            canvas.setFillColor(rgb(color))
            canvas.fill(CGRect(x: index * 50, y: 528, width: 50, height: 72))
        }
    }
}
