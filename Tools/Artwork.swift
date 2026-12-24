// Run from the project root with xcrun --sdk macosx swift Tools/Artwork.swift.
// Build the distributable rasters from the full-resolution paintings in Artwork/.
import AppKit
import ImageIO

let files = FileManager.default
let source = URL(fileURLWithPath: "Artwork", isDirectory: true)
let resources = URL(fileURLWithPath: "Resources", isDirectory: true)
let iconset = files.temporaryDirectory.appendingPathComponent("VoyagerOne-\(UUID().uuidString).iconset")
try files.createDirectory(at: resources, withIntermediateDirectories: true)
try files.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? files.removeItem(at: iconset) }

func load(_ name: String) throws -> CGImage {
    let url = source.appendingPathComponent(name + ".png")
    guard let input = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(input, 0, nil) else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
    }
    return image
}

func save(_ image: CGImage, to url: URL, width: Int, height: Int, icon: Bool = false) throws {
    let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    var rect = CGRect(x: 0, y: 0, width: width, height: height)
    if icon {
        let scale = CGFloat(width) / 512
        c.scaleBy(x: scale, y: scale)
        rect = CGRect(x: 46, y: 46, width: 420, height: 420)
        let tile = CGPath(roundedRect: rect, cornerWidth: 94, cornerHeight: 94, transform: nil)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -7), blur: 12,
                    color: CGColor(gray: 0, alpha: 0.24))
        c.addPath(tile)
        c.fillPath()
        c.restoreGState()
        c.addPath(tile)
        c.clip()
    }
    c.draw(image, in: rect)
    let bitmap = NSBitmapImageRep(cgImage: c.makeImage()!)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try png.write(to: url, options: .atomic)
}

// Keep identical framing for the two exposures. The menu crops from the left only.
for name in ["Night", "Sunrise"] {
    let image = try load(name)
    precondition(image.width * 4 == image.height * 11, "Expected an 11:4 panorama")
    try save(image, to: resources.appendingPathComponent(name + ".png"), width: 1584, height: 576)
}

let icon = try load("Icon")
precondition(icon.width == icon.height, "Expected square artwork")
for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let name = "icon_\(size)x\(size)" + (scale == 1 ? "" : "@2x") + ".png"
        try save(icon, to: iconset.appendingPathComponent(name), width: size * scale,
                 height: size * scale, icon: true)
    }
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("VoyagerOne.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(1) }
