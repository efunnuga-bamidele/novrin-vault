import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Vision

/// Reads a file that the user gives. The file itself stays as it is.
public enum Intake {
    /// Slow: it may be on a server.
    public static func read(_ url: URL) throws -> Data {
        guard let d = try Disk.read(url, most: Limits.file) else { throw Trouble.unreadable("“\(url.lastPathComponent)” is not there.") }
        return d
    }
    public static func form(of d: Data) -> Paper.Form {
        if d.prefix(1024).range(of: Data("%PDF-".utf8)) != nil { return .pdf }
        if let s = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetType(s) != nil, CGImageSourceGetCount(s) > 0, CGImageSourceGetStatus(s) == .statusComplete { return .picture }
        return .other
    }
    /// A name for a file to be written, whatever the vault says.
    public static func safeName(_ s: String) -> String {
        let t = s.unicodeScalars.map { "/:\\".unicodeScalars.contains($0) || CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? "-" : String($0) }.joined().trimmingCharacters(in: .whitespaces)
        let u = t.hasPrefix(".") ? "-" + t.dropFirst() : t
        return u.isEmpty ? "File" : String(u.prefix(100))
    }
}

/// The pages of a PDF or picture, drawn from memory. Nothing in them can be clicked, and nothing is written.
public final class Pages: @unchecked Sendable {
    public enum Fault: Error { case hasPassword, unreadable, tooLarge }
    private let pdf: PDFDocument?, source: CGImageSource?
    private let turn = NSLock()
    public let count: Int

    /// Slow for large files.
    public init(_ d: Data, _ form: Paper.Form) throws {
        switch form {
        case .pdf:
            guard let p = PDFDocument(data: d) else { throw Fault.unreadable }
            guard !p.isLocked else { throw Fault.hasPassword }
            guard p.pageCount > 0 else { throw Fault.unreadable }
            (pdf, source, count) = (p, nil, p.pageCount)
        case .picture:
            guard let s = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(s) > 0 else { throw Fault.unreadable }
            (pdf, source) = (nil, s)
            // The other pictures of a GIF or a photo are not pages
            count = CGImageSourceGetType(s) as String? == "public.tiff" ? CGImageSourceGetCount(s) : 1
            guard let i = Self.pixels(s, 0), i.0 > 0, i.1 > 0 else { throw Fault.unreadable }
            guard i.0 <= Limits.pixels / i.1 else { throw Fault.tooLarge }
        case .other: throw Fault.unreadable
        }
    }
    private static func pixels(_ s: CGImageSource, _ n: Int) -> (Int, Int)? {
        guard let p = CGImageSourceCopyPropertiesAtIndex(s, n, nil) as? [CFString: Any], let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }
    /// Height of a page for a width of 1.
    public func shape(_ n: Int) -> Double {
        turn.withLock {
            var r = 1.4142
            if let p = pdf?.page(at: n) {
                let b = p.bounds(for: .cropBox).size
                if b.width > 0, b.height > 0 { r = p.rotation % 180 == 0 ? b.height / b.width : b.width / b.height }
            } else if let s = source, let (w, h) = Self.pixels(s, n), w > 0, h > 0 {
                let turned = ((CGImageSourceCopyPropertiesAtIndex(s, n, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? Int ?? 1) > 4
                r = turned ? Double(w) / Double(h) : Double(h) / Double(w)
            }
            return min(20, max(0.05, r))
        }
    }
    /// Slow. Nil when the page cannot be drawn.
    public func image(_ n: Int, width: Int) -> CGImage? {
        let shape = shape(n), k = min(1, 5000 / (Double(width) * max(1, shape)))
        let w = max(1, Int(Double(width) * k)), h = max(1, Int(Double(width) * k * shape))
        return turn.withLock {
            autoreleasepool {
                if let page = pdf?.page(at: n) {
                    // Open comment windows would lie over the text
                    for a in page.annotations where a.type == "Popup" { page.removeAnnotation(a) }
                    guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
                    c.setFillColor(CGColor(gray: 1, alpha: 1))
                    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
                    let b = page.bounds(for: .cropBox).size, across = page.rotation % 180 == 0 ? b.width : b.height
                    guard across > 0 else { return nil }
                    c.scaleBy(x: Double(w) / across, y: Double(w) / across)
                    page.draw(with: .cropBox, to: c)
                    return c.makeImage()
                }
                guard let s = source, let (a, b) = Self.pixels(s, n), a > 0, b > 0, a <= Limits.pixels / b else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(s, n, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: max(w, h)] as CFDictionary)
            }
        }
    }
    /// The text for the search; from pictures of text it is read by this Mac itself. Slow, and it stops when `stop` says so.
    public func words(stop: () -> Bool = { false }) -> String {
        var out = "", read = 0
        for n in 0..<count where !stop() && out.count < Limits.words {
            autoreleasepool {
                let own = turn.withLock { pdf?.page(at: n)?.string ?? "" }
                if own.contains(where: \.isLetter) || own.contains(where: \.isNumber) { out += own + "\n"; return }
                guard read < Limits.readPages, let i = image(n, width: 2000) else { return }
                read += 1
                let q = VNRecognizeTextRequest()
                q.recognitionLevel = .accurate
                q.usesLanguageCorrection = false
                q.automaticallyDetectsLanguage = true
                guard (try? VNImageRequestHandler(cgImage: i).perform([q])) != nil else { return }
                for l in q.results ?? [] { if let t = l.topCandidates(1).first { out += t.string + "\n" } }
            }
        }
        return String(out.prefix(Limits.words))
    }
}
