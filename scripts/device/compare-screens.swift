// Compares the screenshots of a device check run with a baseline and with text rules, on the
// development Mac. Built by the caller:
//   swiftc -O -target arm64-apple-macos26 compare-screens.swift -o compare-screens
//   codesign -s - -f compare-screens
//
// Usage:
//   compare-screens --run DIR --baseline DIR --expectations FILE [--report FILE] [--accept]
//   compare-screens --self-test
//
// Per `*.png` in the run directory (`*-diff.png` is ignored), keyed by the file stem:
//   - text: Vision reads the image; every `mustContain` string has to be there and no
//     `mustNotContain` string may be (case-insensitive, whitespace and quotes normalized).
//   - pixels: a pixel counts as changed when an RGB channel differs from the baseline by more
//     than `channelTolerance`, outside the masks. A ratio above `maxChangedRatio` fails.
//     `<stem>-diff.png` is written into the run directory when a baseline exists.
// Output: one line `PASS|FAIL|NEW|MISSING  <stem>  <reason>` per checkpoint on stdout, an
// optional Markdown table in --report, and the summary on stderr.
// Exit: 0 no FAIL, 1 at least one FAIL (a required checkpoint without a PNG is MISSING and
// counts as FAIL), 2 usage or input error.
//
// Trust boundary: the run directory, baseline and expectations come from a device or lab
// session, so none of them is trusted. Every file is opened without following a link and read
// to a byte limit; an image is checked for its type and size from its header before it is
// decoded; the expectations file is strictly typed and range-checked. Anything out of bounds
// fails the checkpoint (or the run, for the expectations file), never passes it. The tool never
// prints recognized text: a screenshot can show host names or personal data, so a result line
// carries only the rule strings of the expectations file.

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

// MARK: - Limits

enum Limits {
    static let expectationsBytes = 1 << 20
    static let imageFileBytes = 64 << 20
    static let maxDimension = 8192
    static let maxDecodedBytes = 64 << 20
    static let maxCheckpoints = 1024
    static let maxImages = 512
    static let maxRuleStrings = 64
    static let maxRuleStringLength = 256
    static let maxMasks = 32
    static let maxStemLength = 128
}

struct ToolError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) {
        self.description = description
    }
}

// MARK: - Expectations

struct Mask: Decodable, Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    
    private enum CodingKeys: String, CodingKey { case x, y, w, h }
    
    init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
    
    init(from decoder: Decoder) throws {
        try requireKnownKeys(decoder, ["x", "y", "w", "h"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        w = try c.decode(Double.self, forKey: .w)
        h = try c.decode(Double.self, forKey: .h)
    }
}

struct Defaults: Decodable {
    var channelTolerance: Int
    var maxChangedRatio: Double
    var masks: [Mask]
    
    private enum CodingKeys: String, CodingKey { case channelTolerance, maxChangedRatio, masks }
    
    init(from decoder: Decoder) throws {
        try requireKnownKeys(decoder, ["channelTolerance", "maxChangedRatio", "masks"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        channelTolerance = try c.decode(Int.self, forKey: .channelTolerance)
        maxChangedRatio = try c.decode(Double.self, forKey: .maxChangedRatio)
        masks = try c.decodeIfPresent([Mask].self, forKey: .masks) ?? []
    }
}

struct Rule: Decodable {
    var mustContain: [String]
    var mustNotContain: [String]
    var masks: [Mask]
    var maxChangedRatio: Double?
    var channelTolerance: Int?
    var pixelDiff: Bool?
    var required: Bool?
    
    private enum CodingKeys: String, CodingKey {
        case mustContain, mustNotContain, masks, maxChangedRatio, channelTolerance, pixelDiff, required
    }
    
    init(from decoder: Decoder) throws {
        try requireKnownKeys(
            decoder,
            ["mustContain", "mustNotContain", "masks", "maxChangedRatio", "channelTolerance", "pixelDiff", "required"]
        )
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mustContain = try c.decodeIfPresent([String].self, forKey: .mustContain) ?? []
        mustNotContain = try c.decodeIfPresent([String].self, forKey: .mustNotContain) ?? []
        masks = try c.decodeIfPresent([Mask].self, forKey: .masks) ?? []
        maxChangedRatio = try c.decodeIfPresent(Double.self, forKey: .maxChangedRatio)
        channelTolerance = try c.decodeIfPresent(Int.self, forKey: .channelTolerance)
        pixelDiff = try c.decodeIfPresent(Bool.self, forKey: .pixelDiff)
        required = try c.decodeIfPresent(Bool.self, forKey: .required)
    }
}

struct Expectations: Decodable {
    var version: Int
    var defaults: Defaults
    var checkpoints: [String: Rule]
    
    private enum CodingKeys: String, CodingKey { case version, defaults, checkpoints }
    
    init(from decoder: Decoder) throws {
        try requireKnownKeys(decoder, ["version", "defaults", "checkpoints"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        defaults = try c.decode(Defaults.self, forKey: .defaults)
        checkpoints = try c.decodeIfPresent([String: Rule].self, forKey: .checkpoints) ?? [:]
    }
}

private struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? {
        nil
    }
    
    init?(stringValue: String) {
        self.stringValue = stringValue
    }
    
    init?(intValue: Int) {
        nil
    }
}

/// Typed decoding alone ignores unknown keys. A misspelled rule key would then switch a check
/// off without a sign, so an unknown key is an error.
private func requireKnownKeys(_ decoder: Decoder, _ allowed: Set<String>) throws {
    let container = try decoder.container(keyedBy: AnyKey.self)
    let unknown = container.allKeys.map(\.stringValue).filter { !allowed.contains($0) }.sorted()
    guard unknown.isEmpty else {
        throw DecodingError.dataCorrupted(.init(
            codingPath: decoder.codingPath,
            debugDescription: "unknown key \(unknown.joined(separator: ", "))"
        ))
    }
}

func isValidStem(_ stem: String) -> Bool {
    guard !stem.isEmpty, stem.utf8.count <= Limits.maxStemLength else { return false }
    for (index, byte) in stem.utf8.enumerated() {
        let alphanumeric = (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
        if alphanumeric {
            continue
        }
        if index > 0, byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-") {
            continue
        }
        return false
    }
    return true
}

func loadExpectations(path: String) throws -> Expectations {
    try decodeExpectations(readBounded(path: path, limit: Limits.expectationsBytes))
}

func decodeExpectations(_ json: String) throws -> Expectations {
    try decodeExpectations(Data(json.utf8))
}

func decodeExpectations(_ data: Data) throws -> Expectations {
    let expectations: Expectations
    do {
        expectations = try JSONDecoder().decode(Expectations.self, from: data)
    } catch {
        throw ToolError("expectations file is not valid: \(describe(error))")
    }
    try validate(expectations)
    return expectations
}

private func describe(_ error: Error) -> String {
    guard let decoding = error as? DecodingError else { return "malformed JSON" }
    switch decoding {
    case .dataCorrupted(let context): return context.debugDescription
    case .keyNotFound(let key, _): return "missing key \(key.stringValue)"
    case .typeMismatch(_, let context), .valueNotFound(_, let context):
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        return "wrong type at \(path)"
    @unknown default: return "malformed JSON"
    }
}

private func validate(_ expectations: Expectations) throws {
    guard expectations.version == 1 else { throw ToolError("expectations version \(expectations.version) is not supported") }
    guard expectations.checkpoints.count <= Limits.maxCheckpoints else { throw ToolError("too many checkpoints") }
    try validateTolerance(expectations.defaults.channelTolerance, "defaults")
    try validateRatio(expectations.defaults.maxChangedRatio, "defaults")
    try validateMasks(expectations.defaults.masks, "defaults")
    for (key, rule) in expectations.checkpoints {
        guard key == "*" || isValidStem(key.hasSuffix("*") ? String(key.dropLast()) : key) else { throw ToolError("checkpoint name is not valid") }
        if let tolerance = rule.channelTolerance {
            try validateTolerance(tolerance, key)
        }
        if let ratio = rule.maxChangedRatio {
            try validateRatio(ratio, key)
        }
        try validateMasks(rule.masks, key)
        try validateStrings(rule.mustContain, key)
        try validateStrings(rule.mustNotContain, key)
    }
}

private func validateTolerance(_ value: Int, _ scope: String) throws {
    guard (0...255).contains(value) else { throw ToolError("\(scope): channelTolerance is outside 0...255") }
}

private func validateRatio(_ value: Double, _ scope: String) throws {
    guard value.isFinite, (0.0...1.0).contains(value) else { throw ToolError("\(scope): maxChangedRatio is outside 0...1") }
}

private func validateMasks(_ masks: [Mask], _ scope: String) throws {
    guard masks.count <= Limits.maxMasks else { throw ToolError("\(scope): too many masks") }
    for mask in masks {
        let values = [mask.x, mask.y, mask.w, mask.h]
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }), mask.w > 0, mask.h > 0,
              mask.x + mask.w <= 1.000001, mask.y + mask.h <= 1.000001
        else { throw ToolError("\(scope): a mask is outside the image") }
    }
}

private func validateStrings(_ strings: [String], _ scope: String) throws {
    guard strings.count <= Limits.maxRuleStrings else { throw ToolError("\(scope): too many rule strings") }
    for string in strings {
        guard !string.isEmpty, string.utf8.count <= Limits.maxRuleStringLength,
              !string.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
        else { throw ToolError("\(scope): a rule string is empty, too long or has a control character") }
    }
}

struct EffectiveRule {
    var mustContain: [String] = []
    var mustNotContain: [String] = []
    var masks: [Mask]
    var tolerance: Int
    var maxChangedRatio: Double
    var pixelDiff = true
    var required = false
    
    var hasTextChecks: Bool {
        !mustContain.isEmpty || !mustNotContain.isEmpty
    }
}

extension Expectations {
    /// The exact stem, else the longest prefix rule (`vm-*`), else the `*` entry, else the
    /// defaults. Default masks always apply.
    func rule(for stem: String) -> EffectiveRule {
        var effective = EffectiveRule(
            masks: defaults.masks,
            tolerance: defaults.channelTolerance,
            maxChangedRatio: defaults.maxChangedRatio
        )
        let prefixRule = checkpoints
            .filter { $0.key != "*" && $0.key.hasSuffix("*") && stem.hasPrefix($0.key.dropLast()) }
            .max { $0.key.count < $1.key.count }?.value
        guard let rule = checkpoints[stem] ?? prefixRule ?? checkpoints["*"] else { return effective }
        effective.mustContain = rule.mustContain
        effective.mustNotContain = rule.mustNotContain
        effective.masks += rule.masks
        effective.tolerance = rule.channelTolerance ?? effective.tolerance
        effective.maxChangedRatio = rule.maxChangedRatio ?? effective.maxChangedRatio
        effective.pixelDiff = rule.pixelDiff ?? true
        effective.required = rule.required ?? false
        return effective
    }
}

// MARK: - Files

func readBounded(path: String, limit: Int) throws -> Data {
    let name = (path as NSString).lastPathComponent
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { throw ToolError("cannot open \(name)") }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
        throw ToolError("\(name) is not a regular file")
    }
    guard info.st_size >= 0, info.st_size <= limit else { throw ToolError("\(name) is larger than \(limit) bytes") }
    var data = Data()
    data.reserveCapacity(Int(info.st_size))
    var buffer = [UInt8](repeating: 0, count: 1 << 16)
    while true {
        let count = read(descriptor, &buffer, buffer.count)
        if count < 0 {
            if errno == EINTR {
                continue
            }
            throw ToolError("cannot read \(name)")
        }
        if count == 0 {
            break
        }
        data.append(buffer, count: count)
        guard data.count <= limit else { throw ToolError("\(name) is larger than \(limit) bytes") }
    }
    return data
}

/// Writes to a new private file and renames it over the target, so a link planted at the
/// target is replaced and never followed.
func writeAtomically(_ data: Data, to path: String) throws {
    let directory = (path as NSString).deletingLastPathComponent
    let temporary = (directory.isEmpty ? "." : directory) + "/.\(UUID().uuidString).tmp"
    let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw ToolError("cannot write \((path as NSString).lastPathComponent)") }
    var finished = false
    defer {
        if !finished {
            unlink(temporary)
        }
    }
    var offset = 0
    var failed = false
    data.withUnsafeBytes { bytes in
        while offset < bytes.count {
            let written = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
            if written < 0 {
                if errno == EINTR {
                    continue
                }
                failed = true
                return
            }
            offset += written
        }
    }
    let closed = close(descriptor) == 0
    guard !failed, closed, rename(temporary, path) == 0 else {
        throw ToolError("cannot write \((path as NSString).lastPathComponent)")
    }
    finished = true
}

/// nil when nothing exists at the path; an error when it exists and is not a regular file.
func regularFileExists(_ path: String) throws -> Bool {
    var info = stat()
    if lstat(path, &info) != 0 {
        if errno == ENOENT {
            return false
        }
        throw ToolError("cannot inspect \((path as NSString).lastPathComponent)")
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
        throw ToolError("\((path as NSString).lastPathComponent) is not a regular file")
    }
    return true
}

func isDirectory(_ path: String) -> Bool {
    var info = stat()
    return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
}

// MARK: - Images

struct Bitmap {
    let width: Int
    let height: Int
    /// RGBA, 8 bits per channel, row 0 at the top of the image.
    let pixels: [UInt8]
    let image: CGImage
}

func decodePNG(_ data: Data) throws -> Bitmap {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          (CGImageSourceGetType(source) as String?) == UTType.png.identifier,
          CGImageSourceGetCount(source) == 1,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { throw ToolError("not a single-frame PNG") }
    // The header is read before any pixel is decoded, so a decompression bomb is refused cheaply.
    guard width > 0, height > 0, width <= Limits.maxDimension, height <= Limits.maxDimension,
          width * height * 4 <= Limits.maxDecodedBytes
    else { throw ToolError("image is \(width)x\(height), over the size limit") }
    guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
          image.width == width, image.height == height
    else { throw ToolError("PNG cannot be decoded") }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw ToolError("no sRGB color space") }
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(
            data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return false }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { throw ToolError("PNG cannot be rendered") }
    return Bitmap(width: width, height: height, pixels: pixels, image: image)
}

func encodePNG(_ image: CGImage) throws -> Data {
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
        throw ToolError("cannot encode PNG")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw ToolError("cannot encode PNG") }
    return output as Data
}

/// `true` marks a masked pixel. Mask fractions run from the top left, like the pixel rows.
func maskGrid(_ masks: [Mask], width: Int, height: Int) -> [Bool] {
    var grid = [Bool](repeating: false, count: width * height)
    for mask in masks {
        let x0 = max(0, Int((mask.x * Double(width)).rounded(.down)))
        let y0 = max(0, Int((mask.y * Double(height)).rounded(.down)))
        let x1 = min(width, Int(((mask.x + mask.w) * Double(width)).rounded(.up)))
        let y1 = min(height, Int(((mask.y + mask.h) * Double(height)).rounded(.up)))
        guard x0 < x1, y0 < y1 else { continue }
        for row in y0..<y1 {
            for column in x0..<x1 {
                grid[row * width + column] = true
            }
        }
    }
    return grid
}

struct PixelDiff {
    var changed: Int
    var considered: Int
    var image: CGImage
    
    var ratio: Double {
        considered == 0 ? 0 : Double(changed) / Double(considered)
    }
}

func comparePixels(baseline: Bitmap, run: Bitmap, tolerance: Int, masks: [Mask]) throws -> PixelDiff {
    let grid = maskGrid(masks, width: run.width, height: run.height)
    var overlay = [UInt8](repeating: 255, count: run.pixels.count)
    var changed = 0
    var considered = 0
    let count = run.width * run.height
    baseline.pixels.withUnsafeBufferPointer { old in
        run.pixels.withUnsafeBufferPointer { new in
            for index in 0..<count {
                let offset = index * 4
                let luma = (299 * Int(new[offset]) + 587 * Int(new[offset + 1]) + 114 * Int(new[offset + 2])) / 1000
                let dimmed = UInt8(luma * 2 / 5)
                if grid[index] {
                    overlay[offset] = dimmed
                    overlay[offset + 1] = dimmed
                    overlay[offset + 2] = dimmed
                    continue
                }
                considered += 1
                let delta = max(
                    abs(Int(old[offset]) - Int(new[offset])),
                    abs(Int(old[offset + 1]) - Int(new[offset + 1])),
                    abs(Int(old[offset + 2]) - Int(new[offset + 2]))
                )
                if delta > tolerance {
                    changed += 1
                    overlay[offset] = 255
                    overlay[offset + 1] = 0
                    overlay[offset + 2] = 0
                } else {
                    overlay[offset] = dimmed
                    overlay[offset + 1] = dimmed
                    overlay[offset + 2] = dimmed
                }
            }
        }
    }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw ToolError("no sRGB color space") }
    let image: CGImage? = overlay.withUnsafeMutableBytes { buffer in
        CGContext(
            data: buffer.baseAddress, width: run.width, height: run.height, bitsPerComponent: 8,
            bytesPerRow: run.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )?.makeImage()
    }
    guard let image else { throw ToolError("cannot build the diff image") }
    return PixelDiff(changed: changed, considered: considered, image: image)
}

// MARK: - Text

func normalizeText(_ text: String) -> String {
    var result = text.lowercased()
    for (from, to) in [("\u{2019}", "'"), ("\u{2018}", "'"), ("\u{201C}", "\""), ("\u{201D}", "\"")] {
        result = result.replacingOccurrences(of: from, with: to)
    }
    return result.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
}

func recognizedText(in image: CGImage) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    request.recognitionLanguages = ["en-US"]
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    return normalizeText(lines.joined(separator: " "))
}

// MARK: - Comparison

enum Status: String {
    case pass = "PASS"
    case fail = "FAIL"
    case new = "NEW"
    case missing = "MISSING"
}

struct CheckResult {
    let stem: String
    let status: Status
    let reason: String
}

func percent(_ ratio: Double) -> String {
    String(format: "%.2f%%", ratio * 100)
}

func evaluate(stem: String, runDirectory: String, baselineDirectory: String, rule: EffectiveRule) -> CheckResult {
    var problems: [String] = []
    var notes: [String] = []
    var isNew = false
    do {
        let run = try decodePNG(readBounded(path: runDirectory + "/" + stem + ".png", limit: Limits.imageFileBytes))
        if rule.hasTextChecks {
            let text = try recognizedText(in: run.image)
            for needle in rule.mustContain where !text.contains(normalizeText(needle)) {
                problems.append("missing \"\(needle)\"")
            }
            for needle in rule.mustNotContain where text.contains(normalizeText(needle)) {
                problems.append("forbidden \"\(needle)\" present")
            }
            if problems.isEmpty {
                notes.append("text ok")
            }
        }
        if rule.pixelDiff {
            let baselinePath = baselineDirectory + "/" + stem + ".png"
            if try regularFileExists(baselinePath) {
                let baseline = try decodePNG(readBounded(path: baselinePath, limit: Limits.imageFileBytes))
                if baseline.width != run.width || baseline.height != run.height {
                    problems.append("size changed \(baseline.width)x\(baseline.height) to \(run.width)x\(run.height)")
                } else {
                    let diff = try comparePixels(baseline: baseline, run: run, tolerance: rule.tolerance, masks: rule.masks)
                    try writeAtomically(encodePNG(diff.image), to: runDirectory + "/" + stem + "-diff.png")
                    if diff.considered == 0 {
                        problems.append("masks cover the whole image")
                    } else if diff.ratio > rule.maxChangedRatio {
                        problems.append("changed \(percent(diff.ratio)), limit \(percent(rule.maxChangedRatio))")
                    } else {
                        notes.append("changed \(percent(diff.ratio))")
                    }
                }
            } else {
                isNew = true
                notes.append("no baseline")
            }
        }
    } catch {
        problems.append("\(error)")
    }
    if !problems.isEmpty {
        return CheckResult(stem: stem, status: .fail, reason: problems.joined(separator: "; "))
    }
    return CheckResult(stem: stem, status: isNew ? .new : .pass, reason: notes.isEmpty ? "ok" : notes.joined(separator: ", "))
}

let ignoredStemPrefix = "zz-"

func listRunStems(_ runDirectory: String) throws -> (stems: [String], rejected: [String]) {
    let names = try FileManager.default.contentsOfDirectory(atPath: runDirectory).sorted()
    var stems: [String] = []
    var rejected: [String] = []
    for name in names where name.hasSuffix(".png") && !name.hasSuffix("-diff.png") && !name.hasPrefix(".") {
        let stem = String(name.dropLast(4))
        // `zz-` files (the final device screenshot) are evidence, not checkpoints.
        if stem.hasPrefix(ignoredStemPrefix) {
            continue
        }
        if isValidStem(stem), (try? regularFileExists(runDirectory + "/" + name)) == true {
            stems.append(stem)
        } else {
            rejected.append(sanitizedForDisplay(stem))
        }
    }
    guard stems.count + rejected.count <= Limits.maxImages else { throw ToolError("more than \(Limits.maxImages) screenshots") }
    return (stems, rejected)
}

func sanitizedForDisplay(_ text: String) -> String {
    let allowed = text.unicodeScalars.map { scalar -> Character in
        (scalar.value >= 0x20 && scalar.value < 0x7F && scalar != "|") ? Character(scalar) : "?"
    }
    return String(allowed.prefix(Limits.maxStemLength))
}

struct Comparison {
    var results: [CheckResult]
    var checkpointCount: Int
    var belowMinimum: Bool
    /// `--accept` was asked for and refused, so nothing was copied.
    var acceptRefused: Bool
    
    var failureCount: Int {
        results.filter { $0.status == .fail || $0.status == .missing }.count
    }
}

/// A baseline is the reference every later run is judged by. `--accept` therefore copies nothing
/// from a run that has a failed or missing checkpoint, or too few checkpoints, unless `force`.
func compare(
    runDirectory: String, baselineDirectory: String, expectations: Expectations,
    accept: Bool, force: Bool = false, minCheckpoints: Int = 0
) throws -> Comparison {
    let listing = try listRunStems(runDirectory)
    var results = listing.rejected.map {
        CheckResult(stem: $0, status: .fail, reason: "not a regular PNG with a valid name")
    }
    for stem in listing.stems {
        results.append(evaluate(
            stem: stem, runDirectory: runDirectory, baselineDirectory: baselineDirectory,
            rule: expectations.rule(for: stem)
        ))
    }
    let present = Set(listing.stems)
    for key in expectations.checkpoints.keys.sorted() where !key.hasSuffix("*") && !present.contains(key) {
        if expectations.rule(for: key).required {
            results.append(CheckResult(stem: key, status: .missing, reason: "required screenshot is not in the run"))
        }
    }
    var comparison = Comparison(
        results: results.sorted { $0.stem < $1.stem },
        checkpointCount: listing.stems.count,
        belowMinimum: listing.stems.count < minCheckpoints,
        acceptRefused: false
    )
    if accept {
        if !force, comparison.failureCount > 0 || comparison.belowMinimum {
            comparison.acceptRefused = true
        } else {
            try acceptBaselines(stems: listing.stems, runDirectory: runDirectory, baselineDirectory: baselineDirectory)
        }
    }
    return comparison
}

func acceptBaselines(stems: [String], runDirectory: String, baselineDirectory: String) throws {
    if !isDirectory(baselineDirectory) {
        try FileManager.default.createDirectory(
            atPath: baselineDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
    }
    for stem in stems {
        let data = try readBounded(path: runDirectory + "/" + stem + ".png", limit: Limits.imageFileBytes)
        try writeAtomically(data, to: baselineDirectory + "/" + stem + ".png")
    }
}

func renderLines(_ results: [CheckResult]) -> String {
    results.map { "\($0.status.rawValue)  \($0.stem)  \($0.reason)" }.joined(separator: "\n")
}

func renderReport(_ results: [CheckResult]) -> String {
    var lines = ["| Checkpoint | Status | Reason |", "| --- | --- | --- |"]
    for result in results {
        let reason = sanitizedForDisplay(result.reason).replacingOccurrences(of: "|", with: "/")
        lines.append("| \(result.stem) | \(result.status.rawValue) | \(reason) |")
    }
    return lines.joined(separator: "\n") + "\n"
}

// MARK: - Command line

struct Options {
    var run: String?
    var baseline: String?
    var expectations: String?
    var report: String?
    var accept = false
    var force = false
    var minCheckpoints: Int?
    var selfTest = false
}

func parseArguments(_ arguments: [String]) throws -> Options {
    var options = Options()
    var index = 0
    func value(for flag: String) throws -> String {
        index += 1
        guard index < arguments.count else { throw ToolError("\(flag) needs a value") }
        return arguments[index]
    }
    func once(_ slot: inout String?, _ flag: String) throws {
        guard slot == nil else { throw ToolError("\(flag) is given twice") }
        slot = try value(for: flag)
    }
    while index < arguments.count {
        switch arguments[index] {
        case "--run": try once(&options.run, "--run")
        case "--baseline": try once(&options.baseline, "--baseline")
        case "--expectations": try once(&options.expectations, "--expectations")
        case "--report": try once(&options.report, "--report")
        case "--accept": options.accept = true
        case "--force": options.force = true
        case "--min-checkpoints":
            var text: String?
            try once(&text, "--min-checkpoints")
            guard options.minCheckpoints == nil, let number = text.flatMap({ Int($0) }), (0...Limits.maxImages).contains(number) else {
                throw ToolError("--min-checkpoints needs a number from 0 to \(Limits.maxImages)")
            }
            options.minCheckpoints = number
        case "--self-test": options.selfTest = true
        default: throw ToolError("unknown argument \(sanitizedForDisplay(arguments[index]))")
        }
        index += 1
    }
    if options.selfTest {
        guard options.run == nil, options.baseline == nil, options.expectations == nil, options.report == nil, !options.accept,
              !options.force, options.minCheckpoints == nil
        else {
            throw ToolError("--self-test takes no other option")
        }
    } else {
        guard options.run != nil, options.baseline != nil, options.expectations != nil else {
            throw ToolError("--run, --baseline and --expectations are required")
        }
        guard options.accept || !options.force else { throw ToolError("--force needs --accept") }
    }
    return options
}

let usage = """
usage: compare-screens --run DIR --baseline DIR --expectations FILE [--report FILE]
                       [--min-checkpoints N] [--accept [--force]]
       compare-screens --self-test
  --min-checkpoints N  exit 1 when the run has fewer than N checkpoint PNGs (default 0)
  --accept             copy the run PNGs into the baseline; refused (exit 1, nothing copied)
                       when a checkpoint is FAIL or MISSING or --min-checkpoints is not met
  --force              with --accept, copy anyway
  PNGs named zz-*.png (the final device screenshot) and *-diff.png are not checkpoints.
  Rule keys: an exact stem, a prefix ending in * (vm-*), or * alone; the most specific wins.
"""

func printError(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

func runTool(_ arguments: [String]) -> Int32 {
    let options: Options
    do {
        options = try parseArguments(arguments)
    } catch {
        printError("compare-screens: \(error)\n\(usage)")
        return 2
    }
    if options.selfTest {
        return SelfTest.run()
    }
    guard let run = options.run, let baseline = options.baseline, let expectationsPath = options.expectations else { return 2 }
    do {
        guard isDirectory(run) else { throw ToolError("--run is not a directory") }
        if access(baseline, F_OK) == 0, !isDirectory(baseline) {
            throw ToolError("--baseline is not a directory")
        }
        let expectations = try loadExpectations(path: expectationsPath)
        let comparison = try compare(
            runDirectory: run, baselineDirectory: baseline, expectations: expectations,
            accept: options.accept, force: options.force, minCheckpoints: options.minCheckpoints ?? 0
        )
        let results = comparison.results
        if !results.isEmpty {
            print(renderLines(results))
        }
        if let report = options.report {
            try writeAtomically(Data(renderReport(results).utf8), to: report)
        }
        let failures = comparison.failureCount
        let news = results.filter { $0.status == .new }.count
        printError("compare-screens: \(results.count) checkpoints, \(failures) failed, \(news) new")
        if comparison.belowMinimum {
            printError("compare-screens: \(comparison.checkpointCount) checkpoints, fewer than the required \(options.minCheckpoints ?? 0)")
        }
        if comparison.acceptRefused {
            printError("compare-screens: --accept refused, nothing was copied (use --force to override)")
        }
        return failures == 0 && !comparison.belowMinimum ? 0 : 1
    } catch {
        printError("compare-screens: \(error)")
        return 2
    }
}

// MARK: - Self-test

enum SelfTest {
    private static let width = 400
    private static let height = 800
    
    static func run() -> Int32 {
        let base = NSTemporaryDirectory() + (NSTemporaryDirectory().hasSuffix("/") ? "" : "/")
        var path = Array((base + "compare-screens-selftest.XXXXXX").utf8CString)
        guard mkdtemp(&path) != nil else {
            printError("self-test: cannot create a temporary directory")
            return 2
        }
        let root = String(cString: path)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let tally = Tally()
        do {
            try runCases(root: root, tally: tally)
        } catch {
            tally.check("self-test ran without an error", false, "\(error)")
        }
        print(tally.failures == 0 ? "self-test passed" : "self-test failed: \(tally.failures)")
        return tally.failures == 0 ? 0 : 1
    }
    
    private final class Tally {
        private(set) var failures = 0
        
        func check(_ name: String, _ condition: Bool, _ detail: String = "") {
            print("\(condition ? "PASS" : "FAIL")  selftest  \(name)\(detail.isEmpty || condition ? "" : " (\(detail))")")
            if !condition {
                failures += 1
            }
        }
    }
    
    private static func runCases(root: String, tally: Tally) throws {
        func check(_ name: String, _ condition: Bool, _ detail: String = "") {
            tally.check(name, condition, detail)
        }
        let run = root + "/run"
        let baseline = root + "/baseline"
        try FileManager.default.createDirectory(atPath: run, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: baseline, withIntermediateDirectories: true)
        
        let plain = try makePNG { _ in }
        let topBlock = try makePNG { context in
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            // 20% of the area, the top 10% to 30% of the image (CoreGraphics counts from the bottom).
            context.fill(CGRect(x: 0, y: Double(height) * 0.7, width: Double(width), height: Double(height) * 0.2))
        }
        let bottomBlock = try makePNG { context in
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: Double(width), height: Double(height) * 0.1))
        }
        let slightlyOff = try makePNG { context in
            context.setFillColor(CGColor(red: 1 - 10.0 / 255, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        let farOff = try makePNG { context in
            context.setFillColor(CGColor(red: 1 - 40.0 / 255, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        let shorter = try makePNG(width: width, height: height - 100) { _ in }
        let wide = try makePNG(width: Limits.maxDimension + 1, height: 2) { _ in }
        let text = try makePNG(width: 900, height: 240) { context in
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 72, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "WardAxis Blocked", attributes: attributes))
            context.textPosition = CGPoint(x: 40, y: 80)
            CTLineDraw(line, context)
        }
        
        func put(_ data: Data, _ name: String, in directory: String) throws {
            try data.write(to: URL(fileURLWithPath: directory + "/" + name + ".png"))
        }
        try put(plain, "t-identical", in: run)
        try put(plain, "t-identical", in: baseline)
        try put(topBlock, "t-changed", in: run)
        try put(plain, "t-changed", in: baseline)
        try put(topBlock, "t-masked", in: run)
        try put(plain, "t-masked", in: baseline)
        try put(topBlock, "t-wrongmask", in: run)
        try put(plain, "t-wrongmask", in: baseline)
        try put(topBlock, "t-new", in: run)
        try put(slightlyOff, "t-tolerance", in: run)
        try put(plain, "t-tolerance", in: baseline)
        try put(farOff, "t-beyondtol", in: run)
        try put(plain, "t-beyondtol", in: baseline)
        try put(shorter, "t-size", in: run)
        try put(plain, "t-size", in: baseline)
        try put(wide, "t-huge", in: run)
        try put(text, "t-text", in: run)
        try put(text, "t-text-missing", in: run)
        try put(text, "t-text-forbidden", in: run)
        try put(plain, "t-defaultmask", in: run)
        try put(bottomBlock, "t-defaultmask", in: baseline)
        try Data("not a png".utf8).write(to: URL(fileURLWithPath: run + "/t-garbage.png"))
        try Data().write(to: URL(fileURLWithPath: run + "/t-ignored-diff.png"))
        try put(topBlock, "zz-final", in: run)
        for stem in ["pre-a", "pre-exact", "pre-sub-b", "other-z"] {
            try put(topBlock, stem, in: run)
            try put(plain, stem, in: baseline)
        }
        
        let expectationsJSON = """
        {"version":1,
         "defaults":{"channelTolerance":24,"maxChangedRatio":0.02,"masks":[{"x":0.0,"y":0.9,"w":1.0,"h":0.1}]},
         "checkpoints":{
           "t-masked":{"masks":[{"x":0.0,"y":0.05,"w":1.0,"h":0.3}]},
           "t-wrongmask":{"masks":[{"x":0.0,"y":0.7,"w":1.0,"h":0.2}]},
           "t-text":{"mustContain":["wardaxis blocked"],"mustNotContain":["Server Not Found"],"pixelDiff":false},
           "t-text-missing":{"mustContain":["no such phrase"],"pixelDiff":false},
           "t-text-forbidden":{"mustNotContain":["blocked"],"pixelDiff":false},
           "t-absent":{"required":true},
           "t-optional-absent":{},
           "pre-*":{"maxChangedRatio":0.5},
           "pre-sub-*":{"maxChangedRatio":0.1},
           "pre-exact":{"maxChangedRatio":0.1},
           "never-*":{"required":true}
         }}
        """
        try Data(expectationsJSON.utf8).write(to: URL(fileURLWithPath: root + "/expectations.json"))
        let expectations = try loadExpectations(path: root + "/expectations.json")
        let results = try compare(runDirectory: run, baselineDirectory: baseline, expectations: expectations, accept: false).results
        func result(_ stem: String) -> CheckResult? {
            results.first { $0.stem == stem }
        }
        func expect(_ stem: String, _ status: Status, contains fragment: String = "") {
            let found = result(stem)
            let matches = found?.status == status && (fragment.isEmpty || (found?.reason.contains(fragment) ?? false))
            check("\(stem) is \(status.rawValue)", matches, found.map { "\($0.status.rawValue): \($0.reason)" } ?? "no result")
        }
        expect("t-identical", .pass)
        expect("t-changed", .fail, contains: "changed")
        check("t-changed wrote its diff image", FileManager.default.fileExists(atPath: run + "/t-changed-diff.png"))
        expect("t-masked", .pass)
        expect("t-wrongmask", .fail)
        expect("t-new", .new)
        expect("t-tolerance", .pass)
        expect("t-beyondtol", .fail)
        expect("t-size", .fail, contains: "size changed")
        expect("t-huge", .fail, contains: "size limit")
        expect("t-garbage", .fail)
        expect("t-text", .pass, contains: "text ok")
        expect("t-text-missing", .fail, contains: "no such phrase")
        expect("t-text-forbidden", .fail, contains: "blocked")
        expect("t-defaultmask", .pass)
        expect("t-absent", .missing)
        expect("pre-a", .pass)
        expect("pre-sub-b", .fail, contains: "limit 10.00%")
        expect("pre-exact", .fail, contains: "limit 10.00%")
        expect("other-z", .fail, contains: "limit 2.00%")
        check("a prefix rule is never MISSING", result("never-*") == nil)
        check("a zz- file is not a checkpoint", result("zz-final") == nil)
        let ordering = try decodeExpectations(
            #"{"version":1,"defaults":{"channelTolerance":1,"maxChangedRatio":0.1},"checkpoints":{"*":{"maxChangedRatio":0.2},"a-*":{"maxChangedRatio":0.3},"a-b-*":{"maxChangedRatio":0.4},"a-b-c":{"maxChangedRatio":0.5}}}"#
        )
        check(
            "rules resolve exact, longest prefix, *, defaults",
            ordering.rule(for: "a-b-c").maxChangedRatio == 0.5 && ordering.rule(for: "a-b-d").maxChangedRatio == 0.4
                && ordering.rule(for: "a-x").maxChangedRatio == 0.3 && ordering.rule(for: "z").maxChangedRatio == 0.2
        )
        let noStar = try decodeExpectations(#"{"version":1,"defaults":{"channelTolerance":1,"maxChangedRatio":0.1},"checkpoints":{"a-*":{}}}"#)
        check("defaults apply when no rule matches", noStar.rule(for: "z").maxChangedRatio == 0.1)
        check("an optional absent checkpoint is not reported", result("t-optional-absent") == nil)
        check("a diff file is not a checkpoint", result("t-ignored") == nil && result("t-ignored-diff") == nil)
        check("no result prints recognized text", !renderLines(results).lowercased().contains("wardaxis blocked"))
        
        let fresh = root + "/fresh-baseline"
        let refused = try compare(runDirectory: run, baselineDirectory: fresh, expectations: expectations, accept: true)
        check(
            "--accept is refused while a checkpoint fails, and copies nothing",
            refused.acceptRefused && !FileManager.default.fileExists(atPath: fresh)
        )
        let forced = try compare(runDirectory: run, baselineDirectory: fresh, expectations: expectations, accept: true, force: true)
        let accepted = ((try? FileManager.default.contentsOfDirectory(atPath: fresh)) ?? []).sorted()
        check("--accept --force copies the PNGs, no diff and no zz- file", !forced.acceptRefused && accepted.contains("t-changed.png")
            && !accepted.contains { $0.hasSuffix("-diff.png") || $0.hasPrefix("zz-") }, accepted.joined(separator: ","))
        check("--accept compares first", forced.results.first { $0.stem == "t-changed" }?.status == .new)
        let rerun = try compare(runDirectory: run, baselineDirectory: fresh, expectations: expectations, accept: false).results
        check("a run passes against the baseline it accepted", rerun.first { $0.stem == "t-changed" }?.status == .pass)
        
        let clean = root + "/clean-run"
        let cleanBaseline = root + "/clean-baseline"
        let permissive = try decodeExpectations(#"{"version":1,"defaults":{"channelTolerance":24,"maxChangedRatio":0.02}}"#)
        try FileManager.default.createDirectory(atPath: clean, withIntermediateDirectories: true)
        try put(plain, "c-one", in: clean)
        try put(plain, "zz-final", in: clean)
        let missingRequired = try decodeExpectations(#"{"version":1,"defaults":{"channelTolerance":24,"maxChangedRatio":0.02},"checkpoints":{"c-gone":{"required":true}}}"#)
        let refusedMissing = try compare(runDirectory: clean, baselineDirectory: cleanBaseline, expectations: missingRequired, accept: true)
        check("--accept is refused while a required checkpoint is MISSING", refusedMissing.acceptRefused && !FileManager.default.fileExists(atPath: cleanBaseline))
        let tooFew = try compare(runDirectory: clean, baselineDirectory: cleanBaseline, expectations: permissive, accept: true, minCheckpoints: 2)
        check("fewer checkpoints than --min-checkpoints is flagged and refuses --accept", tooFew.belowMinimum && tooFew.acceptRefused
            && tooFew.checkpointCount == 1 && !FileManager.default.fileExists(atPath: cleanBaseline))
        let enough = try compare(runDirectory: clean, baselineDirectory: cleanBaseline, expectations: permissive, accept: true, minCheckpoints: 1)
        check("a clean run is accepted without --force", !enough.belowMinimum && !enough.acceptRefused
            && FileManager.default.fileExists(atPath: cleanBaseline + "/c-one.png")
            && !FileManager.default.fileExists(atPath: cleanBaseline + "/zz-final.png"))
        let empty = root + "/empty-run"
        try FileManager.default.createDirectory(atPath: empty, withIntermediateDirectories: true)
        let emptyRun = try compare(runDirectory: empty, baselineDirectory: cleanBaseline, expectations: permissive, accept: false, minCheckpoints: 1)
        check("an empty run does not satisfy --min-checkpoints 1", emptyRun.belowMinimum && emptyRun.failureCount == 0)
        let emptyDefault = try compare(runDirectory: empty, baselineDirectory: cleanBaseline, expectations: permissive, accept: false)
        check("an empty run passes without --min-checkpoints", !emptyDefault.belowMinimum)
        check("--force needs --accept and --min-checkpoints needs a number", (try? parseArguments(["--run", "a", "--baseline", "b", "--expectations", "c", "--force"])) == nil
            && (try? parseArguments(["--run", "a", "--baseline", "b", "--expectations", "c", "--min-checkpoints", "-1"])) == nil
            && (try? parseArguments(["--run", "a", "--baseline", "b", "--expectations", "c", "--min-checkpoints", "3"]))?.minCheckpoints == 3)
        
        let report = renderReport(results)
        check("the report is a Markdown table", report.hasPrefix("| Checkpoint | Status | Reason |") && report.contains("| t-new | NEW |"))
        
        let oversize = root + "/oversize.json"
        try Data(repeating: 0x20, count: Limits.expectationsBytes + 1).write(to: URL(fileURLWithPath: oversize))
        func rejects(_ json: String, _ name: String) {
            let path = root + "/\(name).json"
            try? Data(json.utf8).write(to: URL(fileURLWithPath: path))
            check("expectations with \(name) are rejected", (try? loadExpectations(path: path)) == nil)
        }
        check("an oversize expectations file is rejected", (try? loadExpectations(path: oversize)) == nil)
        rejects(#"{"version":1,"defaults":{"channelTolerance":24,"maxChangedRatio":0.02},"checkpoints":{"a":{"mustContian":["x"]}}}"#, "an unknown key")
        rejects(#"{"version":2,"defaults":{"channelTolerance":24,"maxChangedRatio":0.02}}"#, "a wrong version")
        rejects(#"{"version":1,"defaults":{"channelTolerance":300,"maxChangedRatio":0.02}}"#, "a tolerance over 255")
        rejects(#"{"version":1,"defaults":{"channelTolerance":24,"maxChangedRatio":2}}"#, "a ratio over 1")
        rejects(#"{"version":1,"defaults":{"channelTolerance":24,"maxChangedRatio":0.02,"masks":[{"x":0.5,"y":0,"w":0.8,"h":1}]}}"#, "a mask outside the image")
        rejects(#"{"version":1,"defaults":{"channelTolerance":24,"maxChangedRatio":0.02},"checkpoints":{"../x":{}}}"#, "a path in a name")
        rejects(#"{"version":1,"defaults":{"channelTolerance":24,"maxChangedRatio":0.02},"checkpoints":{"a*b":{}}}"#, "a star inside a name")
        rejects(#"{"version":1,"defaults":{"channelTolerance":24,"maxChangedRatio":0.02},"checkpoints":{"a**":{}}}"#, "two trailing stars")
        
        let link = root + "/link.png"
        symlink(run + "/t-identical.png", link)
        check("a link is not read", (try? readBounded(path: link, limit: Limits.imageFileBytes)) == nil)
    }
    
    private static func makePNG(width: Int = SelfTest.width, height: Int = SelfTest.height, draw: (CGContext) -> Void) throws -> Data {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { throw ToolError("self-test: no drawing context") }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        guard let image = context.makeImage() else { throw ToolError("self-test: no image") }
        return try encodePNG(image)
    }
}

exit(runTool(Array(CommandLine.arguments.dropFirst())))
