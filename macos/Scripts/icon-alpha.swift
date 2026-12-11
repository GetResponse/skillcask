// Gives the icon its transparent background back; bundle.sh compiles and runs it.
//
// Quick Look (`qlmanage -t`) renders icon.svg with WebKit, gradients and blurs included, but always
// onto an opaque white canvas, which would put the icon on a white plate. So bundle.sh renders the
// SVG twice, once as it is (on white) and once with a black rectangle behind it (on black), and this
// tool recovers alpha by difference matting: a pixel of colour C and alpha a shows as a*C + (1-a)*255
// on white and as a*C on black, so a = 1 - (white - black) / 255, and the black rendering is already
// the premultiplied colour. That is exact for every pixel, the anti-aliased edge included, and needs
// nothing beyond macOS and Xcode.
//
//   icon-alpha backdrop IN.svg OUT.svg          copy of IN.svg with a black rectangle behind everything
//   icon-alpha matte ON_WHITE.png ON_BLACK.png OUT.png
//   icon-alpha check PNG...                     fails unless every corner is transparent, the centre opaque
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("icon-alpha: \(message)\n".utf8))
    exit(1)
}

guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { fail("no sRGB colour space") }

struct Bitmap {
    let width: Int
    let height: Int
    /// RGBA, 8 bits per channel, premultiplied, sRGB, top row first.
    var data: [UInt8]

    func alpha(_ x: Int, _ y: Int) -> UInt8 { data[(y * width + x) * 4 + 3] }
}

func read(_ path: String) -> Bitmap {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { fail("cannot read \(path)") }
    var bitmap = Bitmap(
        width: image.width, height: image.height, data: [UInt8](repeating: 0, count: image.width * image.height * 4))
    let drawn = bitmap.data.withUnsafeMutableBytes { buffer -> Bool in
        guard
            let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
    }
    guard drawn else { fail("cannot decode \(path)") }
    return bitmap
}

func write(_ bitmap: Bitmap, to path: String) {
    guard let provider = CGDataProvider(data: Data(bitmap.data) as CFData),
        let image = CGImage(
            width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: bitmap.width * 4, space: srgb,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent),
        let destination = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fail("cannot write \(path)") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("cannot write \(path)") }
}

func backdrop(_ input: String, _ output: String) {
    guard let svg = try? String(contentsOfFile: input, encoding: .utf8) else { fail("cannot read \(input)") }
    guard let open = svg.range(of: "<svg"), let end = svg.range(of: ">", range: open.upperBound..<svg.endIndex)
    else { fail("no <svg> element in \(input)") }
    var black = svg
    black.insert(contentsOf: #"<rect width="100%" height="100%" fill="black"/>"#, at: end.upperBound)
    do { try black.write(toFile: output, atomically: true, encoding: .utf8) } catch { fail("cannot write \(output)") }
}

func matte(_ onWhite: String, _ onBlack: String, _ output: String) {
    let white = read(onWhite)
    let black = read(onBlack)
    guard white.width == black.width, white.height == black.height else { fail("the two renderings differ in size") }
    // The background must be what the method assumes, or the result is garbage.
    guard white.data[0..<4] == [255, 255, 255, 255], black.data[0..<4] == [0, 0, 0, 255] else {
        fail("expected an opaque white and an opaque black corner; has the renderer changed?")
    }
    var result = Bitmap(width: white.width, height: white.height, data: white.data)
    for pixel in stride(from: 0, to: white.data.count, by: 4) {
        let differences = (0..<3).map { Int(white.data[pixel + $0]) - Int(black.data[pixel + $0]) }
        // Pure compositing changes all three channels alike; anything else is not a matte.
        guard differences.allSatisfy({ abs($0 - differences[0]) <= 2 }) else {
            fail("the renderings differ by more than a background at byte \(pixel); has the renderer changed?")
        }
        let alpha = UInt8(clamping: 255 - (differences.reduce(0, +) + 1) / 3)
        for channel in 0..<3 { result.data[pixel + channel] = min(black.data[pixel + channel], alpha) }
        result.data[pixel + 3] = alpha
    }
    write(result, to: output)
}

func check(_ paths: [String]) {
    for path in paths {
        let bitmap = read(path)
        let (right, bottom) = (bitmap.width - 1, bitmap.height - 1)
        let corners = [
            bitmap.alpha(0, 0), bitmap.alpha(right, 0), bitmap.alpha(0, bottom), bitmap.alpha(right, bottom),
        ]
        guard corners.allSatisfy({ $0 == 0 }) else {
            fail("\(path): a corner is not transparent (alpha \(corners)); the icon would sit on a plate")
        }
        guard bitmap.alpha(bitmap.width / 2, bitmap.height / 2) == 255 else {
            fail("\(path): the centre is not opaque")
        }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "backdrop" where arguments.count == 3: backdrop(arguments[1], arguments[2])
case "matte" where arguments.count == 4: matte(arguments[1], arguments[2], arguments[3])
case "check" where arguments.count > 1: check(Array(arguments.dropFirst()))
default: fail("usage: icon-alpha backdrop IN.svg OUT.svg | matte ON_WHITE.png ON_BLACK.png OUT.png | check PNG...")
}
