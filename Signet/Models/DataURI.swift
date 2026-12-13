import Foundation

/// An inline image carried in a `data:` URI (RFC 2397), as fully on-chain NFTs give their
/// artwork: `data:image/svg+xml;base64,…`, or the SVG itself, percent-encoded or as is
/// (`data:image/svg+xml;utf8,<svg …>`). Nothing is fetched: the bytes are in the metadata.
///
/// Only image types are accepted, and at most `maxBytes` once decoded (the same cap as a
/// downloaded artwork), so a token's metadata cannot hand the decoder anything else.
struct DataURI: Equatable, Sendable {
    let mimeType: String
    let data: Data

    static let maxBytes = ImageLoader.maxBytes

    /// What a tile can show. SVG is drawn by NSImage, the rest by ImageIO.
    static let imageTypes: Set<String> = [
        "image/svg+xml", "image/png", "image/jpeg", "image/jpg", "image/gif",
        "image/webp", "image/avif", "image/bmp", "image/tiff", "image/heic",
    ]

    /// The image in `text`, or `nil` when it is not a well-formed `data:` URI of an image type
    /// within the size limit.
    static func parse(_ text: String, maxBytes: Int = maxBytes) -> DataURI? {
        let utf8 = text.utf8
        // Percent-encoding at most triples the bytes; anything longer cannot fit.
        guard utf8.count <= maxBytes * 3 + 1024 else { return nil }
        var trimmed = Substring(text)
        while let first = trimmed.first, first.isWhitespace { trimmed.removeFirst() }
        while let last = trimmed.last, last.isWhitespace { trimmed.removeLast() }
        guard trimmed.prefix(5).lowercased() == "data:", let comma = trimmed.firstIndex(of: ",") else { return nil }
        let header = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)..<comma]
        let payload = trimmed[trimmed.index(after: comma)...]

        let params = header.split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let mime = params.first, imageTypes.contains(mime) else { return nil }
        let isBase64 = params.dropFirst().contains("base64")

        let data: Data?
        if isBase64 {
            // Whitespace is ignored; a percent-encoded `=` or `+` is undone; padding is optional.
            var base64 = String(payload.filter { !$0.isWhitespace })
            if base64.contains("%") { base64 = base64.removingPercentEncoding ?? base64 }
            base64 = base64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            let remainder = base64.count % 4
            if remainder == 1 { return nil }
            if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
            data = Data(base64Encoded: base64)
        } else {
            let text = String(payload)
            data = Data((text.removingPercentEncoding ?? text).utf8)
        }
        guard let data, !data.isEmpty, data.count <= maxBytes else { return nil }
        return DataURI(mimeType: mime == "image/jpg" ? "image/jpeg" : mime, data: data)
    }

    /// The image in a `data:` URL, as `url` made it.
    init?(url: URL) {
        guard Self.isDataURL(url), let parsed = Self.parse(url.absoluteString) else { return nil }
        self = parsed
    }

    private init(mimeType: String, data: Data) {
        self.mimeType = mimeType
        self.data = data
    }

    /// The same image in one canonical form, `data:<type>;base64,<bytes>`, which `URL` always
    /// accepts (a raw SVG has spaces and angle brackets that it may not).
    var url: URL? {
        URL(string: "data:\(mimeType);base64,\(data.base64EncodedString())")
    }

    /// `uri` as a canonical `data:` URL, or `nil` when it is not an inline image.
    static func imageURL(for uri: String) -> URL? {
        parse(uri)?.url
    }

    static func isDataURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "data"
    }
}
