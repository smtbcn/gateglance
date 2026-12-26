// Bir SVG'yi verilen piksel boyutunda PNG'ye çizer. Kullanım: render <girdi.svg> <çıktı.png> <piksel>
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 4, let pixels = Int(arguments[3]), pixels > 0,
      let image = NSImage(contentsOfFile: arguments[1]),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
          data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
else {
    FileHandle.standardError.write(Data("Kullanım: render <girdi.svg> <çıktı.png> <piksel>\n".utf8))
    exit(1)
}
context.interpolationQuality = .high
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
guard let result = context.makeImage(),
      let data = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
else { exit(1) }
do { try data.write(to: URL(fileURLWithPath: arguments[2])) } catch { exit(1) }
