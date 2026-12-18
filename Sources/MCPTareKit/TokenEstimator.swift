import Foundation

/// Heuristic tokenizer. Claude's and GPT's tokenizers are not public; this stays within roughly +/-15% on
/// English prose and JSON, which is enough to rank items and forecast budgets.
public enum TokenEstimator {
    public enum Kind: Sendable, Hashable { case prose, code, json }

    public static func estimate(_ text: String, kind: Kind = .prose) -> Int {
        if text.isEmpty { return 0 }
        var asciiLetters = 0, digits = 0, symbols = 0, cjk = 0, other = 0, whitespace = 0, words = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // Skills, source and tool schemas are mostly ASCII. Classify that range directly rather than
            // asking Unicode's property tables for every character; keep the same scalar rules elsewhere.
            if v < 128 {
                if v == 0x20 || (0x09...0x0D).contains(v) {
                    whitespace += 1
                    if inWord { words += 1; inWord = false }
                } else if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                    asciiLetters += 1; inWord = true
                } else if (0x30...0x39).contains(v) {
                    digits += 1; inWord = true
                } else {
                    symbols += 1
                    if inWord { words += 1; inWord = false }
                }
            } else if scalar.properties.isWhitespace {
                whitespace += 1
                if inWord { words += 1; inWord = false }
            } else if (0x4E00...0x9FFF).contains(v) || (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjk += 1
                if inWord { words += 1; inWord = false }
            } else {
                other += 1; inWord = true
            }
        }
        if inWord { words += 1 }
        let latinChars = Double(asciiLetters + digits + other)
        let est: Double
        switch kind {
        case .prose:
            // ~1.3 tokens per word; long words split. Symbols mostly become their own tokens.
            est = max(Double(words) * 1.3, latinChars / 4.3) + Double(symbols) * 0.7
        case .code:
            est = latinChars / 3.6 + Double(symbols) * 0.85 + Double(whitespace) * 0.12
        case .json:
            est = latinChars / 3.4 + Double(symbols) * 0.8 + Double(whitespace) * 0.05
        }
        return Int((est + Double(cjk) * 1.1).rounded(.up))
    }

    public static func estimateJSON(_ object: Any) -> Int {
        guard JSONSerialization.isValidJSONObject(object),
              let d = try? JSONSerialization.data(withJSONObject: object, options: []) else { return 0 }
        return estimate(String(decoding: d, as: UTF8.self), kind: .json)
    }
}

// MARK: - Images

extension TokenEstimator {
    /// The side of one image patch, in pixels.
    public static let imagePatchSide = 28

    /// Median patch cost fallback when neither the sent bytes nor a recorded size is available.
    public static let imageTokensWhenUnknown = 1_763

    /// Input tokens for one image the model received at `width` x `height` pixels.
    public static func imageTokens(width: Int, height: Int) -> Int {
        guard width > 0, height > 0 else { return imageTokensWhenUnknown }
        let side = imagePatchSide
        let w = min(width, imageSideLimit), h = min(height, imageSideLimit)
        return ((w + side - 1) / side) * ((h + side - 1) / side)
    }

    /// Bounds arithmetic on sizes decoded from untrusted image headers or transcript metadata.
    public static let imageSideLimit = 65_535

    /// Pixel size read from the head of an image's own base64 payload.
    public static func imageDimensions<S: StringProtocol>(base64 encoded: S, maxBytes: Int = 32 << 10) -> (width: Int, height: Int)? {
        guard maxBytes > 0 else { return nil }
        let boundedMaxBytes = min(maxBytes, 16 << 20)
        let wanted = (boundedMaxBytes / 3) * 4
        guard wanted > 0 else { return nil }
        let head: String
        if encoded.utf8.count <= wanted {
            head = String(encoded)
        } else {
            var filtered = ""
            filtered.reserveCapacity(wanted)
            var collected = 0
            for scalar in encoded.unicodeScalars {
                let v = scalar.value
                let isBase64 = (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
                    || (0x30...0x39).contains(v) || v == 0x2B || v == 0x2F || v == 0x3D
                if isBase64 {
                    filtered.unicodeScalars.append(scalar)
                    collected += 1
                    if collected == wanted { break }
                }
            }
            let aligned = (collected / 4) * 4
            guard aligned > 0 else { return nil }
            head = aligned == collected ? filtered : String(decoding: filtered.utf8.prefix(aligned), as: UTF8.self)
        }
        guard let data = Data(base64Encoded: head, options: [.ignoreUnknownCharacters]) else { return nil }
        return imageDimensions(header: data)
    }

    /// Pixel size from an image header (PNG, JPEG, GIF, WebP); returns nil for unknown or degenerate headers.
    public static func imageDimensions(header: Data) -> (width: Int, height: Int)? {
        guard let size = parseImageHeader(header), size.width > 0, size.height > 0 else { return nil }
        return size
    }

    private static func parseImageHeader(_ header: Data) -> (width: Int, height: Int)? {
        let b = [UInt8](header)
        guard b.count >= 16 else { return nil }
        func be16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        func be32(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
        func le16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }

        if b.count >= 24, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47,
           b[12] == 0x49, b[13] == 0x48, b[14] == 0x44, b[15] == 0x52 {
            return (be32(16), be32(20))
        }
        if b[0] == 0x47, b[1] == 0x49, b[2] == 0x46 {
            return (le16(6), le16(8))
        }
        if b[0] == 0xFF, b[1] == 0xD8 {
            var i = 2
            while i + 1 < b.count {
                guard b[i] == 0xFF else { i += 1; continue }
                while i + 1 < b.count, b[i + 1] == 0xFF { i += 1 }
                guard i + 1 < b.count else { return nil }
                let marker = b[i + 1]
                if marker == 0x00 || marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) {
                    i += 2; continue
                }
                if marker == 0xD9 || marker == 0xDA { return nil }
                if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC {
                    guard i + 8 < b.count else { return nil }
                    return (be16(i + 7), be16(i + 5))
                }
                guard i + 3 < b.count else { return nil }
                let length = be16(i + 2)
                if length < 2 { return nil }
                i += 2 + length
            }
            return nil
        }
        if b.count >= 30, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
           b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 {
            switch (b[12], b[13], b[14], b[15]) {
            case (0x56, 0x50, 0x38, 0x58):
                return ((Int(b[24]) | Int(b[25]) << 8 | Int(b[26]) << 16) + 1, (Int(b[27]) | Int(b[28]) << 8 | Int(b[29]) << 16) + 1)
            case (0x56, 0x50, 0x38, 0x20):
                return b.count >= 30 ? (le16(26) & 0x3FFF, le16(28) & 0x3FFF) : nil
            case (0x56, 0x50, 0x38, 0x4C):
                let bits = Int(b[21]) | Int(b[22]) << 8 | Int(b[23]) << 16 | Int(b[24]) << 24
                return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1)
            default: return nil
            }
        }
        return nil
    }
}
