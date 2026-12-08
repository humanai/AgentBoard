import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Run the compiled generator with assets/AgentBoard.icns as its output path.
// The drawing uses a 1024-point canvas and scales directly to each raster size.
@main
struct RenderAppIcon {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            throw IconError.usage
        }
        activeConcept = ProcessInfo.processInfo.environment["AGENTBOARD_ICON_CONCEPT"] ?? "signal"
        // ICNS tags distinguish 1x and 2x representations with the same pixel size.
        let retinaAndLargeSizes = [
            ("ic11", 32), ("ic12", 64), ("ic07", 128),
            ("ic13", 256), ("ic08", 256), ("ic14", 512), ("ic09", 512), ("ic10", 1024)
        ]
        var images = Data()
        // Use the RGB and alpha-mask pairs accepted by IconServices for small 1x sizes.
        for (rgbType, maskType, pixels) in [("is32", "s8mk", 16), ("il32", "l8mk", 32)] {
            let canvas = try render(pixels: pixels)
            let (rgb, mask) = try smallIconData(canvas, pixels: pixels)
            images.append(icnsChunk(rgbType, containing: rgb))
            images.append(icnsChunk(maskType, containing: mask))
        }
        var encodedSizes: [Int: Data] = [:]
        for (type, pixels) in retinaAndLargeSizes {
            let image = try encodedSizes[pixels] ?? pngData(render(pixels: pixels))
            encodedSizes[pixels] = image
            images.append(icnsChunk(type, containing: image))
        }
        let destination = URL(fileURLWithPath: CommandLine.arguments[1])
        try icnsChunk("icns", containing: images).write(to: destination, options: .atomic)
    }

    private static var activeConcept = "signal"

    private static func icnsChunk(_ type: String, containing data: Data) -> Data {
        var bytes = Data(type.utf8)
        let length = UInt32(data.count + 8).bigEndian
        withUnsafeBytes(of: length) { bytes.append(contentsOf: $0) }
        bytes.append(data)
        return bytes
    }

    private static func render(pixels: Int) throws -> CGContext {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: colorSpace,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                        | CGBitmapInfo.byteOrder32Big.rawValue) else {
            throw IconError.renderFailed
        }
        let scale = CGFloat(pixels) / 1024
        canvas.scaleBy(x: scale, y: scale)

        switch activeConcept {
        case "signal":
            drawSignalConcept(canvas)
        case "layers":
            drawLayersConcept(canvas)
        default:
            throw IconError.usage
        }
        return canvas
    }

    private static func drawSignalConcept(_ canvas: CGContext) {
        drawTile(canvas, tint: 0xF0F5FC)
        let panel = CGRect(x: 202, y: 230, width: 620, height: 564)
        roundedFill(canvas, panel, radius: 116, tint: 0xFFFFFF)
        strokeRoundedRect(canvas, panel, radius: 116, tint: 0xD9E4F5, width: 14)
        drawStatusRows(canvas, origin: CGPoint(x: 300, y: 374), rowWidth: 424, rowHeight: 86, spacing: 46)
    }

    private static func drawLayersConcept(_ canvas: CGContext) {
        drawTile(canvas, tint: 0xF3F6FC)
        roundedFill(canvas, CGRect(x: 310, y: 302, width: 490, height: 414), radius: 102, tint: 0xD7E3F7)
        roundedFill(canvas, CGRect(x: 242, y: 352, width: 536, height: 448), radius: 108, tint: 0xE8EEF9)
        let front = CGRect(x: 190, y: 270, width: 574, height: 476)
        roundedFill(canvas, front, radius: 112, tint: 0xFFFFFF)
        strokeRoundedRect(canvas, front, radius: 112, tint: 0xD9E4F5, width: 14)
        drawStatusRows(canvas, origin: CGPoint(x: 274, y: 390), rowWidth: 414, rowHeight: 72, spacing: 38)
    }

    private static func drawTile(_ canvas: CGContext, tint: UInt32) {
        let tile = CGPath(roundedRect: CGRect(x: 74, y: 74, width: 876, height: 876),
                          cornerWidth: 198, cornerHeight: 198, transform: nil)
        canvas.saveGState()
        canvas.setShadow(offset: CGSize(width: 0, height: -15), blur: 34, color: color(0x627DA5, alpha: 0.18))
        canvas.addPath(tile)
        canvas.setFillColor(color(tint))
        canvas.fillPath()
        canvas.restoreGState()
    }

    private static func drawStatusRows(_ canvas: CGContext, origin: CGPoint, rowWidth: CGFloat,
                                       rowHeight: CGFloat, spacing: CGFloat) {
        let rowTints: [UInt32] = [0xEDF3FD, 0xF1F4FB, 0xF4F1FC]
        let dotTints: [UInt32] = [0x4C79E6, 0x7191D6, 0x7959D8]
        let barTints: [UInt32] = [0x567FE0, 0x8BA4D9, 0x9078D9]
        let barWidths: [CGFloat] = [206, 264, 178]

        for index in 0..<3 {
            let y = origin.y + CGFloat(2 - index) * (rowHeight + spacing)
            let row = CGRect(x: origin.x, y: y, width: rowWidth, height: rowHeight)
            roundedFill(canvas, row, radius: rowHeight / 2, tint: rowTints[index])

            let dotSize = rowHeight * 0.56
            let dotRect = CGRect(x: row.minX + rowHeight * 0.24, y: row.midY - dotSize / 2,
                                 width: dotSize, height: dotSize)
            canvas.setFillColor(color(dotTints[index]))
            canvas.fillEllipse(in: dotRect)

            let barHeight = rowHeight * 0.28
            let barRect = CGRect(x: row.minX + rowHeight * 1.22, y: row.midY - barHeight / 2,
                                 width: barWidths[index], height: barHeight)
            roundedFill(canvas, barRect, radius: barHeight / 2, tint: barTints[index])
        }
    }

    private static func strokeRoundedRect(_ canvas: CGContext, _ rect: CGRect, radius: CGFloat,
                                          tint: UInt32, width: CGFloat) {
        canvas.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        canvas.setStrokeColor(color(tint))
        canvas.setLineWidth(width)
        canvas.strokePath()
    }

    private static func smallIconData(_ canvas: CGContext, pixels: Int) throws -> (rgb: Data, mask: Data) {
        guard let buffer = canvas.data?.assumingMemoryBound(to: UInt8.self) else {
            throw IconError.renderFailed
        }
        var channels = Array(repeating: Data(), count: 3)
        var alphaMask = Data()
        for y in 0..<pixels {
            for x in 0..<pixels {
                let offset = y * canvas.bytesPerRow + x * 4
                let alpha = Int(buffer[offset + 3])
                alphaMask.append(UInt8(alpha))
                for channel in channels.indices {
                    let component = Int(buffer[offset + channel])
                    let straight = alpha == 0 ? 0 : min(255, (component * 255 + alpha / 2) / alpha)
                    channels[channel].append(UInt8(straight))
                }
            }
        }

        var rgb = Data()
        // ICNS planar RLE allows up to 128 literal bytes following a length byte.
        for channel in channels {
            for start in stride(from: 0, to: channel.count, by: 128) {
                let end = min(start + 128, channel.count)
                rgb.append(UInt8(end - start - 1))
                rgb.append(channel[start..<end])
            }
        }
        return (rgb, alphaMask)
    }

    private static func pngData(_ canvas: CGContext) throws -> Data {
        let png = NSMutableData()
        guard let image = canvas.makeImage(),
              let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
        else { throw IconError.renderFailed }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw IconError.renderFailed }
        return png as Data
    }

    private static func roundedFill(_ canvas: CGContext, _ rect: CGRect, radius: CGFloat, tint: UInt32) {
        canvas.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        canvas.setFillColor(color(tint))
        canvas.fillPath()
    }

    private static func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255,
                alpha: alpha)
    }

    private enum IconError: Error {
        case usage
        case renderFailed
    }
}
