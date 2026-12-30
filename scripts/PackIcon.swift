// Run from the repository root after editing the three flat fills in icon.svg.
// swift scripts/PackIcon.swift icon.svg AppIcon.icns
import AppKit
import zlib

let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let svg = try String(contentsOf: input, encoding: .utf8)
let fills = svg.matches(of: #/fill="#([0-9A-Fa-f]{6})"/#).map { match -> [Int] in
    let rgb = Int(match.1, radix: 16)!
    return [rgb >> 16, (rgb >> 8) & 255, rgb & 255]
}
precondition(fills.count == 3, "Expected background, lower feather and upper feather fills")
let size = 128
let image = NSImage(contentsOf: input)!
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
image.draw(in: CGRect(x: 0, y: 0, width: size, height: size))
NSGraphicsContext.current = nil

// The only blends are the transparent outside edge and each feather against the tile.
let steps = 9
let tile = fills[0]
let alpha = (0..<steps).map { 255 * $0 / steps }
var palette = Array(repeating: tile, count: steps + 1)
for color in fills.dropFirst().reversed() {
    for step in 1...steps {
        palette.append(zip(tile, color).map { ($0 * (steps - step) + $1 * step) / steps })
    }
}
let premultiplied = palette.enumerated().map { index, rgb in
    let a = index < alpha.count ? alpha[index] : 255
    return rgb.map { $0 * a / 255 } + [a]
}
var rows = [UInt8]()
withExtendedLifetime(context) {
    let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<size {
        rows.append(0) // PNG filter: None
        for x in 0..<size {
            let p = pixels.advanced(by: (y * size + x) * 4)
            var best = Int.max
            var index = 0
            for (i, color) in premultiplied.enumerated() {
                var distance = 0
                for c in 0..<4 {
                    let delta = color[c] - Int(p[c])
                    distance += delta * delta * (c == 3 ? 2 : 1)
                }
                if distance < best { best = distance; index = i }
                if best == 0 { break }
            }
            rows.append(UInt8(index))
        }
    }
}

func be32(_ value: Int) -> [UInt8] { withUnsafeBytes(of: UInt32(value).bigEndian, Array.init) }
func pngChunk(_ name: String, _ bytes: [UInt8]) -> [UInt8] {
    let body = Array(name.utf8) + bytes
    return be32(bytes.count) + body + be32(Int(crc32(0, body, UInt32(body.count))))
}

var length = compressBound(UInt(rows.count))
var compressed = [UInt8](repeating: 0, count: Int(length))
let result = compress2(&compressed, &length, rows, UInt(rows.count), Z_BEST_COMPRESSION)
precondition(result == Z_OK)
var png: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
png += pngChunk("IHDR", be32(size) + be32(size) + [8, 3, 0, 0, 0])
png += pngChunk("PLTE", palette.flatMap { $0.map { UInt8($0) } })
png += pngChunk("tRNS", alpha.map { UInt8($0) })
png += pngChunk("IDAT", Array(compressed.prefix(Int(length))))
png += pngChunk("IEND", [])
var icon = Array("icns".utf8) + be32(png.count + 16)
icon += Array("ic07".utf8) + be32(png.count + 8) + png
precondition(icon.count <= 1024, "Icon exceeds 1 KiB. Reduce steps or simplify the SVG.")
try Data(icon).write(to: output, options: .atomic)
print("Packed \(icon.count) bytes")
