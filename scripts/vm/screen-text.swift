// Reads the text in a screenshot of the VM window, so vm-operator.sh can find what to click
// (ADR 0039 D7). Runs on the development Mac.
//
// Usage: screen-text lines PNG       one line per text: LEFT TOP WIDTH HEIGHT TEXT, tab separated
//        screen-text blue PNG X Y    exit 0 when the control at X Y is drawn in the accent blue
//                                    of a switch or checkbox that is on, else 1
// Coordinates are fractions of the image with four decimals, from the top left corner, so they do
// not depend on the display scale.
// Exit: 0 done; 1 not blue; 2 bad arguments or an unreadable image.
//
// Trust boundary: the picture shows whatever the VM displays, so its text is untrusted. Control
// characters become spaces, and the number and length of the texts are bounded; the caller only
// compares them with fixed strings.
//
// Build: swiftc -O -target arm64-apple-macos26 scripts/vm/screen-text.swift -o <out>

import CoreGraphics
import Foundation
import ImageIO
import Vision

let maximumPixels = 40_000_000
let maximumLines = 500
let maximumLength = 200

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("screen-text: \(message)\n".utf8))
    exit(2)
}

func loadImage(_ path: String) -> CGImage {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0, width <= maximumPixels / height,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { fail("unreadable image") }
    return image
}

func printLines(of image: CGImage) {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    // Correction would turn a product name into a dictionary word.
    request.usesLanguageCorrection = false
    request.recognitionLanguages = ["en-US"]
    do {
        try VNImageRequestHandler(cgImage: image).perform([request])
    } catch {
        fail("text recognition failed: \(error.localizedDescription)")
    }
    for observation in (request.results ?? []).prefix(maximumLines) {
        guard let candidate = observation.topCandidates(1).first else { continue }
        let text = candidate.string.unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
            .joined()
        let box = observation.boundingBox
        let numbers = [box.minX, 1 - box.maxY, box.width, box.height]
            .map { String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), $0) }
        print((numbers + [String(text.prefix(maximumLength))]).joined(separator: "\t"))
    }
}

/// Counts accent-blue pixels in a small square: a switch or checkbox that is on fills much of it,
/// and one that is off has none.
func isBlue(_ image: CGImage, x: Double, y: Double) -> Bool {
    let side = max(8, image.width / 100)
    let area = CGRect(
        x: Int(x * Double(image.width)) - side / 2,
        y: Int(y * Double(image.height)) - side / 2,
        width: side,
        height: side
    )
    guard let crop = image.cropping(to: area),
          let context = CGContext(
              data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
              bytesPerRow: crop.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
          )
    else { return false }
    context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
    guard let data = context.data else { return false }
    let bytes = data.bindMemory(to: UInt8.self, capacity: crop.width * crop.height * 4)
    var blue = 0
    for pixel in 0..<crop.width * crop.height {
        let red = Int(bytes[pixel * 4]), green = Int(bytes[pixel * 4 + 1]), value = Int(bytes[pixel * 4 + 2])
        if value > 150, value - red > 90, value - green > 40 {
            blue += 1
        }
    }
    return blue * 10 >= crop.width * crop.height
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch (arguments.first, arguments.count) {
case ("lines", 2):
    printLines(of: loadImage(arguments[1]))
case ("blue", 4):
    guard let x = Double(arguments[2]), let y = Double(arguments[3]), (0...1).contains(x), (0...1).contains(y) else {
        fail("X and Y are fractions from 0 to 1")
    }
    exit(isBlue(loadImage(arguments[1]), x: x, y: y) ? 0 : 1)
default:
    fail("usage: screen-text lines PNG | blue PNG X Y")
}
