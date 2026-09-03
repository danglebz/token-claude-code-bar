import AppKit

/// The Claude mark, kept as its original SVG path so it stays crisp at any
/// size instead of being baked into a bitmap.
enum ClaudeLogo {
    /// Anthropic's clay, the logo's own fill colour.
    static let clay = NSColor(srgbRed: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1)

    /// viewBox is 0 0 100 100.
    private static let pathData = """
    m19.6 66.5 19.7-11 .3-1-.3-.5h-1l-3.3-.2-11.2-.3L14 53l-9.5-.5-2.4-.5L0 49l.2-1.5 2-1.3 2.9.2 \
    6.3.5 9.5.6 6.9.4L38 49.1h1.6l.2-.7-.5-.4-.4-.4L29 41l-10.6-7-5.6-4.1-3-2-1.5-2-.6-4.2 2.7-3 \
    3.7.3.9.2 3.7 2.9 8 6.1L37 36l1.5 1.2.6-.4.1-.3-.7-1.1L33 25l-6-10.4-2.7-4.3-.7-2.6c-.3-1-.4-2-.4-3l3-4.2L28 0l4.2.6L33.8 \
    2l2.6 6 4.1 9.3L47 29.9l2 3.8 1 3.4.3 1h.7v-.5l.5-7.2 1-8.7 1-11.2.3-3.2 1.6-3.8 3-2L61 2.6l2 \
    2.9-.3 1.8-1.1 7.7L59 27.1l-1.5 8.2h.9l1-1.1 4.1-5.4 6.9-8.6 3-3.5L77 13l2.3-1.8h4.3l3.1 \
    4.7-1.4 4.9-4.4 5.6-3.7 4.7-5.3 7.1-3.2 5.7.3.4h.7l12-2.6 6.4-1.1 7.6-1.3 3.5 1.6.4 1.6-1.4 \
    3.4-8.2 2-9.6 2-14.3 3.3-.2.1.2.3 6.4.6 2.8.2h6.8l12.6 1 3.3 2 1.9 2.7-.3 2-5.1 2.6-6.8-1.6-16-3.8-5.4-1.3h-.8v.4l4.6 \
    4.5 8.3 7.5L89 80.1l.5 2.4-1.3 2-1.4-.2-9.2-7-3.6-3-8-6.8h-.5v.7l1.8 2.7 9.8 14.7.5 4.5-.7 \
    1.4-2.6 1-2.7-.6-5.8-8-6-9-4.7-8.2-.5.4-2.9 30.2-1.3 1.5-3 1.2-2.5-2-1.4-3 1.4-6.2 1.6-8 \
    1.3-6.4 1.2-7.9.7-2.6v-.2H49L43 72l-9 12.3-7.2 7.6-1.7.7-3-1.5.3-2.8L24 86l10-12.8 6-7.9 \
    4-4.6-.1-.5h-.3L17.2 77.4l-4.7.6-2-2 .2-3 1-1 8-5.5Z
    """

    private static let glyph = SVGPath.parse(pathData.replacingOccurrences(of: "\n", with: ""))

    /// Draws the mark centred in `rect`, scaled to fit and flipped out of SVG's
    /// y-down space into AppKit's y-up one.
    static func draw(in rect: CGRect, color: NSColor) {
        guard let copy = glyph.copy() as? NSBezierPath else { return }
        let scale = min(rect.width, rect.height) / 100

        var transform = AffineTransform.identity
        transform.translate(x: rect.midX - 50 * scale, y: rect.midY + 50 * scale)
        transform.scale(x: scale, y: -scale)
        copy.transform(using: transform)

        color.setFill()
        copy.fill()
    }
}

/// Just enough of the SVG path grammar for the shapes we ship: moves, lines,
/// horizontal and vertical lines, cubic and quadratic curves, and close — in
/// both absolute and relative forms, including implicit repeats.
enum SVGPath {
    static func parse(_ data: String) -> NSBezierPath {
        let path = NSBezierPath()
        var reader = Reader(data)
        var command: Character = "M"
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero

        while !reader.isAtEnd {
            if let next = reader.takeCommand() {
                command = next
            } else if !reader.nextIsNumber {
                break
            }

            let relative = command.isLowercase
            let before = reader.offset

            func absolute(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
            }

            switch Character(command.lowercased()) {
            case "m":
                guard let x = reader.number(), let y = reader.number() else { break }
                current = absolute(x, y)
                subpathStart = current
                path.move(to: current)
                // Extra coordinate pairs after a moveto are implicit linetos.
                command = relative ? "l" : "L"

            case "l":
                guard let x = reader.number(), let y = reader.number() else { break }
                current = absolute(x, y)
                path.line(to: current)

            case "h":
                guard let x = reader.number() else { break }
                current = CGPoint(x: relative ? current.x + x : x, y: current.y)
                path.line(to: current)

            case "v":
                guard let y = reader.number() else { break }
                current = CGPoint(x: current.x, y: relative ? current.y + y : y)
                path.line(to: current)

            case "c":
                guard let x1 = reader.number(), let y1 = reader.number(),
                      let x2 = reader.number(), let y2 = reader.number(),
                      let x = reader.number(), let y = reader.number() else { break }
                let control1 = absolute(x1, y1)
                let control2 = absolute(x2, y2)
                current = absolute(x, y)
                path.curve(to: current, controlPoint1: control1, controlPoint2: control2)

            case "q":
                guard let cx = reader.number(), let cy = reader.number(),
                      let x = reader.number(), let y = reader.number() else { break }
                // AppKit has no quadratic segment, so raise it to a cubic:
                // the equivalent controls sit two thirds of the way from each
                // endpoint towards the quadratic's single control point.
                let control = absolute(cx, cy)
                let start = current
                let end = absolute(x, y)
                let control1 = CGPoint(x: start.x + 2 / 3.0 * (control.x - start.x),
                                       y: start.y + 2 / 3.0 * (control.y - start.y))
                let control2 = CGPoint(x: end.x + 2 / 3.0 * (control.x - end.x),
                                       y: end.y + 2 / 3.0 * (control.y - end.y))
                current = end
                path.curve(to: current, controlPoint1: control1, controlPoint2: control2)

            case "z":
                path.close()
                current = subpathStart

            default:
                break
            }

            // A command that consumed nothing means malformed input; stop
            // rather than spin.
            if reader.offset == before && Character(command.lowercased()) != "z" { break }
        }

        path.windingRule = .nonZero
        return path
    }

    private struct Reader {
        private let characters: [Character]
        private(set) var offset = 0

        init(_ text: String) { characters = Array(text) }

        var isAtEnd: Bool {
            var probe = self
            probe.skipSeparators()
            return probe.offset >= characters.count
        }

        var nextIsNumber: Bool {
            var probe = self
            probe.skipSeparators()
            guard probe.offset < characters.count else { return false }
            let c = characters[probe.offset]
            return c.isNumber || c == "-" || c == "+" || c == "."
        }

        mutating func skipSeparators() {
            while offset < characters.count,
                  characters[offset] == " " || characters[offset] == ","
                    || characters[offset].isNewline || characters[offset] == "\t" {
                offset += 1
            }
        }

        mutating func takeCommand() -> Character? {
            skipSeparators()
            guard offset < characters.count, characters[offset].isLetter else { return nil }
            defer { offset += 1 }
            return characters[offset]
        }

        /// SVG packs numbers without separators — "19.7-11" is two values, and
        /// a second "." starts a new one — so scan rather than split.
        mutating func number() -> CGFloat? {
            skipSeparators()
            var text = ""
            if offset < characters.count, characters[offset] == "-" || characters[offset] == "+" {
                text.append(characters[offset])
                offset += 1
            }
            var sawDot = false
            while offset < characters.count {
                let c = characters[offset]
                if c.isNumber {
                    text.append(c)
                } else if c == "." && !sawDot {
                    sawDot = true
                    text.append(c)
                } else {
                    break
                }
                offset += 1
            }
            return Double(text).map { CGFloat($0) }
        }
    }
}
