import AppKit

let source = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
func chunk(_ type: String, _ data: Data) -> Data {
    var size = UInt32(data.count + 8).bigEndian
    return Data(type.utf8) + withUnsafeBytes(of: &size) { Data($0) } + data
}

// macOS decodes the small 1x entries as planar ARGB with run-length encoding.
// Literal runs suffice for these two sizes.
func smallIcon(_ png: Data, size: Int) -> Data {
    let image = NSBitmapImageRep(data: png)!.cgImage!
    precondition(image.width == size && image.height == size)
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                            bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
    defer { withExtendedLifetime(context) {} }
    var result = Data("ARGB".utf8)
    for channel in 0..<4 {
        for y in 0..<size {
            result.append(UInt8(size - 1))
            for x in 0..<size {
                result.append(pixels[(y * size + x) * 4 + channel])
            }
        }
    }
    return result
}

var icons = Data()
for (size, standard, retina) in [(16,"ic04","ic11"), (32,"ic05","ic12"), (128,"ic07","ic13"),
                                 (256,"ic08","ic14"), (512,"ic09","ic10")] {
    for (suffix, type) in [("", standard), ("@2x", retina)] {
        let file = source.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        let png = try Data(contentsOf: file)
        icons.append(chunk(type, size <= 32 && suffix.isEmpty ? smallIcon(png, size: size) : png))
    }
}
try chunk("icns", icons).write(to: output, options: .atomic)
