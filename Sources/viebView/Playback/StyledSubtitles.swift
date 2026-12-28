import CoreText
import CoreVideo
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Subtitles that bring a look of their own (ASS, as fan-made and anime releases have them): fonts, colours, outlines, places on the
/// picture, signs drawn over signs, lines that move or fade. Drawn here with Core Text.
///
/// Not done: colours and sizes that change while a line shows (`\t`), karaoke filling up word by word (`\k`: the words show at once),
/// tilting into the depth (`\frx`, `\fry`) and cutting along a drawn shape (`\clip` with a drawing).
final class StyledScript: @unchecked Sendable {
    struct Colour: Equatable {
        var r = 1.0, g = 1.0, b = 1.0, a = 1.0
        func times(_ x: Double) -> Colour { var c = self; c.a *= x; return c }
        var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    }
    struct Look: Equatable {
        var font = "Arial", size = 18.0, bold = false, italic = false, underline = false, struck = false
        var fill = Colour(), line = Colour(r: 0, g: 0, b: 0), back = Colour(r: 0, g: 0, b: 0)
        var border = 2.0, shadowX = 2.0, shadowY = 2.0, blur = 0.0
        var scaleX = 1.0, scaleY = 1.0, spacing = 0.0, shear = 0.0
        /// A box behind the line instead of an outline.
        var box = false
    }
    struct Style {
        var look = Look()
        var align = 2, left = 10.0, right = 10.0, vertical = 10.0, angle = 0.0
    }

    /// What the script's own numbers are measured in.
    private(set) var width = 384.0, height = 288.0
    private(set) var styles: [String: Style] = [:]
    private(set) var wrap = 0
    /// Outlines are measured in the script's points; otherwise in the film's.
    private(set) var scalesBorders = true
    let videoHeight: Double
    let fonts: StyledFonts
    /// Made from plain subtitles by a program: there's no look in it that anybody chose.
    let isPlain: Bool

    init?(header: String, videoHeight: Int, fonts: StyledFonts) {
        guard header.contains("Style") else { return nil }
        self.videoHeight = Double(videoHeight)
        self.fonts = fonts
        var section = "", columns: [String] = [], x: Double?, y: Double?
        for raw in header.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { section = line.lowercased(); continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased(), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if section.contains("script info") {
                switch key {
                case "playresx": x = Double(value).flatMap { $0 > 0 ? $0 : nil }
                case "playresy": y = Double(value).flatMap { $0 > 0 ? $0 : nil }
                case "wrapstyle": wrap = Int(value) ?? 0
                case "scaledborderandshadow": scalesBorders = value.lowercased() == "yes" || value == "1"
                default: break
                }
            } else if section.contains("styles") {
                if key == "format" { columns = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }
                else if key == "style" {
                    let old = section.contains("v4 styles")
                    let parts = value.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                    var named: [String: String] = [:]
                    for (name, part) in zip(columns, parts) { named[name] = part }
                    styles[Self.name(named["name"] ?? "Default")] = Self.style(named, old: old)
                }
            }
        }
        switch (x, y) {
        case (let x?, let y?): width = x; height = y
        case (let x?, nil): width = x; height = x == 1280 ? 1024 : x * 3 / 4
        case (nil, let y?): height = y; width = y == 1024 ? 1280 : y * 4 / 3
        default: break
        }
        isPlain = styles.count < 2 && width == 384 && height == 288 && styles.values.allSatisfy { ["arial", "default", ""].contains($0.look.font.lowercased()) }
    }

    private static func name(_ s: String) -> String { (s.hasPrefix("*") ? String(s.dropFirst()) : s).lowercased() }

    private static func style(_ v: [String: String], old: Bool) -> Style {
        func number(_ key: String, _ other: Double) -> Double { v[key].flatMap(Double.init) ?? other }
        func yes(_ key: String) -> Bool { number(key, 0) != 0 }
        var s = Style()
        s.look.font = v["fontname"].flatMap { $0.isEmpty ? nil : $0 } ?? "Arial"
        s.look.size = number("fontsize", 18)
        s.look.bold = yes("bold"); s.look.italic = yes("italic"); s.look.underline = yes("underline"); s.look.struck = yes("strikeout")
        s.look.fill = v["primarycolour"].map { colour($0) } ?? Colour()
        s.look.line = (v["outlinecolour"] ?? v["tertiarycolour"]).map { colour($0) } ?? Colour(r: 0, g: 0, b: 0)
        s.look.back = v["backcolour"].map { colour($0) } ?? Colour(r: 0, g: 0, b: 0)
        // The old kind has one colour for both.
        if old { s.look.line = s.look.back }
        s.look.scaleX = number("scalex", 100) / 100; s.look.scaleY = number("scaley", 100) / 100
        s.look.spacing = number("spacing", 0)
        s.look.border = number("outline", 2)
        s.look.shadowX = number("shadow", 2); s.look.shadowY = s.look.shadowX
        s.look.box = number("borderstyle", 1) == 3 || number("borderstyle", 1) == 4
        s.angle = number("angle", 0)
        s.left = number("marginl", 10); s.right = number("marginr", 10); s.vertical = number("marginv", 10)
        let align = Int(number("alignment", 2))
        s.align = old ? place(old: align) : (1...9).contains(align) ? align : 2
        return s
    }
    /// The old way to say where: 1 to 3 along the bottom, 5 to 7 the top, 9 to 11 the middle.
    private static func place(old n: Int) -> Int {
        let column = n & 3
        guard column > 0 else { return 2 }
        return column + (n & 4 != 0 ? 6 : n & 8 != 0 ? 3 : 0)
    }

    /// `&HAABBGGRR`, where 00 is solid.
    static func colour(_ text: some StringProtocol, keeping alpha: Double? = nil) -> Colour {
        let digits = text.trimmingCharacters(in: CharacterSet(charactersIn: "&Hh \t"))
        let n = (text.contains("H") || text.contains("h") || text.contains("&")) ? UInt32(digits.suffix(8), radix: 16) ?? 0 : UInt32(truncatingIfNeeded: Int(digits) ?? 0)
        return Colour(r: Double(n & 255) / 255, g: Double(n >> 8 & 255) / 255, b: Double(n >> 16 & 255) / 255, a: alpha ?? 1 - Double(n >> 24) / 255)
    }

    // MARK: One line

    /// `ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text`
    func line(_ event: String) -> StyledLine? {
        let fields = event.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        guard fields.count == 9, let order = Int(fields[0]) else { return nil }
        let style = styles[Self.name(String(fields[2]))] ?? styles["default"] ?? Style()
        let line = StyledLine(script: self, order: order, layer: Int(fields[1]) ?? 0, style: style)
        if let m = Double(fields[4]), m != 0 { line.left = m }
        if let m = Double(fields[5]), m != 0 { line.right = m }
        if let m = Double(fields[6]), m != 0 { line.vertical = m }
        line.wrap = wrap
        read(String(fields[8]), into: line, style: style)
        guard line.rows.contains(where: { !$0.isEmpty }) else { return nil }
        return line
    }

    private func read(_ text: String, into line: StyledLine, style: Style) {
        var look = style.look, drawing = 0, below = 0.0, alignIsSet = false
        var rest = Substring(text)
        func add(_ piece: Substring) {
            guard !piece.isEmpty else { return }
            if drawing > 0 {
                guard let path = Self.shape(piece, scale: pow(2, Double(drawing - 1))) else { return }
                line.rows[line.rows.count - 1].append(.init(look: look, text: "", shape: path, below: below))
                return
            }
            var words = "", i = piece.startIndex
            func flush() { if !words.isEmpty { line.rows[line.rows.count - 1].append(.init(look: look, text: words)); words = "" } }
            while i < piece.endIndex {
                if piece[i] == "\\", let next = piece.index(i, offsetBy: 1, limitedBy: piece.endIndex), next < piece.endIndex, "Nnh".contains(piece[next]) {
                    switch piece[next] {
                    case "N": flush(); line.rows.append([])
                    case "n": if line.wrap == 2 { flush(); line.rows.append([]) } else { words += " " }
                    default: words += "\u{00A0}"
                    }
                    i = piece.index(after: next)
                } else { words.append(piece[i].isNewline ? " " : piece[i]); i = piece.index(after: i) }
            }
            flush()
        }
        while !rest.isEmpty {
            guard let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") else { add(rest); break }
            add(rest[..<open])
            for tag in Self.tags(rest[rest.index(after: open)..<close]) {
                let (name, value) = tag
                let number = Double(value)
                func values() -> [Double] { value.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) ?? 0 } }
                switch name {
                case "b": look.bold = number.map { $0 == 1 || $0 >= 600 } ?? style.look.bold
                case "i": look.italic = number.map { $0 != 0 } ?? style.look.italic
                case "u": look.underline = number.map { $0 != 0 } ?? style.look.underline
                case "s": look.struck = number.map { $0 != 0 } ?? style.look.struck
                case "fn": look.font = value.isEmpty || value == "0" ? style.look.font : value; line.chooses = true
                case "fs":
                    // With a sign it's so many tenths larger or smaller.
                    if let number { look.size = value.hasPrefix("+") || value.hasPrefix("-") ? look.size * (1 + number / 10) : number > 0 ? number : style.look.size } else { look.size = style.look.size }
                    line.chooses = true
                case "fsc": look.scaleX = style.look.scaleX; look.scaleY = style.look.scaleY
                case "fscx": look.scaleX = number.map { max($0, 0) / 100 } ?? style.look.scaleX
                case "fscy": look.scaleY = number.map { max($0, 0) / 100 } ?? style.look.scaleY
                case "fsp": look.spacing = number ?? style.look.spacing
                case "fax": look.shear = number ?? 0
                case "frz", "fr": line.angle = number ?? style.angle; line.chooses = true
                case "c", "1c": look.fill = value.isEmpty ? style.look.fill : Self.colour(value, keeping: look.fill.a); line.chooses = true
                case "3c": look.line = value.isEmpty ? style.look.line : Self.colour(value, keeping: look.line.a); line.chooses = true
                case "4c": look.back = value.isEmpty ? style.look.back : Self.colour(value, keeping: look.back.a); line.chooses = true
                case "alpha", "1a", "3a", "4a":
                    let solid = 1 - Self.colour(value).r
                    if name == "alpha" || name == "1a" { look.fill.a = value.isEmpty ? style.look.fill.a : solid }
                    if name == "alpha" || name == "3a" { look.line.a = value.isEmpty ? style.look.line.a : solid }
                    if name == "alpha" || name == "4a" { look.back.a = value.isEmpty ? style.look.back.a : solid }
                case "bord", "xbord", "ybord": look.border = number.map { max($0, 0) } ?? style.look.border
                case "shad": look.shadowX = number ?? style.look.shadowX; look.shadowY = look.shadowX
                case "xshad": look.shadowX = number ?? style.look.shadowX
                case "yshad": look.shadowY = number ?? style.look.shadowY
                case "blur": look.blur = max(number ?? 0, 0)
                case "be": look.blur = max((number ?? 0) * 0.6, 0)
                case "an": if !alignIsSet, let n = number.map({ Int($0) }), (1...9).contains(n) { line.align = n; alignIsSet = true }
                case "a": if !alignIsSet, let n = number.map({ Int($0) }), n > 0 { line.align = Self.place(old: n); alignIsSet = true }
                case "pos": let v = values(); if v.count >= 2, line.place == nil { line.place = CGPoint(x: v[0], y: v[1]) }
                case "move":
                    let v = values()
                    if v.count >= 4, line.place == nil { line.place = CGPoint(x: v[0], y: v[1]); line.move = (CGPoint(x: v[2], y: v[3]), v.count >= 6 && v[5] > v[4] ? v[4] / 1000 : 0, v.count >= 6 && v[5] > v[4] ? v[5] / 1000 : nil) }
                case "org": let v = values(); if v.count >= 2, line.origin == nil { line.origin = CGPoint(x: v[0], y: v[1]) }
                case "fad": let v = values(); if v.count >= 2 { line.fade = .init(from: 0, middle: 1, to: 0, times: [0, v[0] / 1000, nil, v[1] / 1000]) }
                case "fade":
                    let v = values()
                    if v.count == 2 { line.fade = .init(from: 0, middle: 1, to: 0, times: [0, v[0] / 1000, nil, v[1] / 1000]) }
                    if v.count >= 7 { line.fade = .init(from: 1 - v[0] / 255, middle: 1 - v[1] / 255, to: 1 - v[2] / 255, times: v[3...6].map { $0 / 1000 }) }
                case "clip": let v = values(); if v.count == 4 { line.clip = CGRect(x: min(v[0], v[2]), y: min(v[1], v[3]), width: abs(v[2] - v[0]), height: abs(v[3] - v[1])) }
                case "q": if let number { line.wrap = Int(number) }
                case "p": drawing = Int(number ?? 0)
                case "pbo": below = number ?? 0
                case "r": look = value.isEmpty ? style.look : styles[Self.name(value)]?.look ?? style.look
                default: break
                }
            }
            rest = rest[rest.index(after: close)...]
        }
    }

    private static let names = ["alpha", "xbord", "ybord", "bord", "xshad", "yshad", "shad", "fscx", "fscy", "fsc", "fade", "fad", "blur", "clip", "iclip", "move", "pos", "org", "pbo",
                                "frx", "fry", "frz", "fax", "fay", "fsp", "fn", "fs", "fr", "fe", "an", "be", "1c", "2c", "3c", "4c", "1a", "2a", "3a", "4a", "kf", "ko", "kt", "k", "K",
                                "a", "b", "c", "i", "p", "q", "r", "s", "t", "u"]
    /// `\pos(10,20)\fs30\t(0,500,\fs40)`: names and values. What's inside a change over time isn't taken: the line stays as it starts.
    private static func tags(_ block: Substring) -> [(String, String)] {
        var found: [(String, String)] = [], i = block.startIndex
        while i < block.endIndex {
            guard block[i] == "\\" else { i = block.index(after: i); continue }
            i = block.index(after: i)
            while i < block.endIndex, block[i] == " " { i = block.index(after: i) }
            guard let name = names.first(where: { block[i...].hasPrefix($0) }) else { continue }
            i = block.index(i, offsetBy: name.count)
            var depth = 0, value = ""
            while i < block.endIndex {
                let c = block[i]
                if c == "\\", depth == 0 { break }
                if c == "(" { depth += 1; if depth == 1 { i = block.index(after: i); continue } }
                if c == ")" { depth -= 1; if depth <= 0 { i = block.index(after: i); break } }
                value.append(c)
                i = block.index(after: i)
            }
            found.append((name, value.trimmingCharacters(in: .whitespaces)))
        }
        return found
    }

    /// `m 0 0 l 100 0 100 50 b …`: a drawing.
    private static func shape(_ text: Substring, scale: Double) -> CGPath? {
        let path = CGMutablePath()
        var mode: Character = " ", numbers: [Double] = [], begun = false
        func use() {
            func point(_ i: Int) -> CGPoint { CGPoint(x: numbers[i] / scale, y: numbers[i + 1] / scale) }
            switch mode {
            case "m", "n": while numbers.count >= 2 { if begun, mode == "m" { path.closeSubpath() }; path.move(to: point(0)); begun = true; numbers.removeFirst(2) }
            case "l", "p": while numbers.count >= 2, begun { path.addLine(to: point(0)); numbers.removeFirst(2) }
            case "b", "s": while numbers.count >= 6, begun { path.addCurve(to: point(4), control1: point(0), control2: point(2)); numbers.removeFirst(6) }
            default: break
            }
            numbers = []
        }
        for word in text.split(whereSeparator: { $0 == " " || $0 == "\\" || $0.isNewline }) {
            if let n = Double(word) { numbers.append(n) } else if let c = word.first, c.isLetter { use(); mode = c; if let n = Double(word.dropFirst()) { numbers.append(n) } }
        }
        use()
        guard begun else { return nil }
        path.closeSubpath()
        return path
    }
}

/// One line as the file wants it to look.
final class StyledLine: @unchecked Sendable {
    struct Piece { var look: StyledScript.Look; var text: String; var shape: CGPath? = nil; var below = 0.0 }
    /// How solid it is: from, middle and to, and when each change begins and ends. Without the last two, they're counted back from the end.
    struct Fade {
        var from: Double, middle: Double, to: Double, times: [Double?]
        func value(at t: Double, of length: Double) -> Double {
            let t1 = times[0] ?? 0, t2 = times[1] ?? 0
            let t3 = times[2] ?? max(length - (times[3] ?? 0), 0), t4 = times[2] == nil ? length : times[3] ?? length
            if t < t1 { return from }
            if t < t2 { return from + (middle - from) * (t - t1) / max(t2 - t1, 0.001) }
            if t < t3 { return middle }
            if t < t4 { return middle + (to - middle) * (t - t3) / max(t4 - t3, 0.001) }
            return to
        }
    }
    let script: StyledScript
    let order: Int, layer: Int
    var rows: [[Piece]] = [[]]
    var align: Int, left: Double, right: Double, vertical: Double, angle: Double, wrap = 0
    var place: CGPoint?, origin: CGPoint?, clip: CGRect?, fade: Fade?
    /// To where, and from when until when. Without an end, for as long as it shows.
    var move: (to: CGPoint, from: Double, until: Double?)?
    /// Something was chosen for this very line: a colour, a font, a place.
    var chooses = false

    init(script: StyledScript, order: Int, layer: Int, style: StyledScript.Style) {
        self.script = script; self.order = order; self.layer = layer
        align = style.align; left = style.left; right = style.right; vertical = style.vertical; angle = style.angle
    }

    var isDrawing: Bool { rows.contains { $0.contains { $0.shape != nil } } }
    /// Nothing the app's own look would lose.
    var isPlain: Bool { script.isPlain && !chooses && place == nil && !isDrawing }
    /// Has to be drawn again and again while it shows.
    var lives: Bool { move != nil || fade != nil }

    func opacity(at t: Double, of length: Double) -> Double { min(max(fade?.value(at: t, of: length) ?? 1, 0), 1) }
    /// How far it has moved, in the script's points.
    func moved(at t: Double, of length: Double) -> CGPoint {
        guard let move, let place else { return .zero }
        let end = move.until ?? length
        let x = min(max((t - move.from) / max(end - move.from, 0.001), 0), 1)
        return CGPoint(x: (move.to.x - place.x) * x, y: (move.to.y - place.y) * x)
    }

    // MARK: Drawing

    struct Picture {
        let image: CGImage
        /// Where on the video, in its pixels, before it's moved.
        let frame: CGRect
        /// How high the lines themselves are, without outline: what others keep clear of.
        let block: CGRect
    }
    private let lock = NSLock()
    private var made: (key: String, picture: Picture?)?

    /// `size`: of the video, in pixels. `larger`: how much larger you like subtitles; only for what isn't fixed to a place.
    func picture(_ size: CGSize, larger: Double) -> Picture? {
        let larger = place == nil ? larger : 1
        let key = "\(Int(size.width))x\(Int(size.height))x\(larger)"
        return lock.withLock {
            if let made, made.key == key { return made.picture }
            let new = draw(size, larger)
            made = (key, new)
            return new
        }
    }
    /// Not needed for now.
    func forget() { lock.withLock { made = nil } }

    /// A bit of a row, ready to be drawn: where it lies along the row, and how it looks.
    private struct Part { var path: CGPath; var look: StyledScript.Look; var width: Double }

    private func draw(_ size: CGSize, _ larger: Double) -> Picture? {
        let sx = size.width / script.width, sy = size.height / script.height
        guard sx > 0, sy > 0, size.width < 16000 else { return nil }
        let scale = sy * larger
        let bordScale = (script.scalesBorders || script.videoHeight <= 0 ? sy : size.height / script.videoHeight) * larger

        // The rows, laid out from left to right with their base at zero.
        struct Row { var parts: [(x: Double, part: Part)] = []; var width = 0.0, up = 0.0, down = 0.0 }
        var laid: [Row] = []
        let room = max(size.width - (left + right) * sx, 40)
        for pieces in rows {
            if pieces.isEmpty {
                // An empty one is half as high.
                let look = rows.first { !$0.isEmpty }?.first?.look ?? .init()
                laid.append(Row(up: look.size * scale * 0.4, down: look.size * scale * 0.1))
                continue
            }
            if pieces.contains(where: { $0.shape != nil }) {
                var row = Row()
                for piece in pieces {
                    if let shape = piece.shape {
                        // Drawings lie on the row like letters, their top at its top.
                        let box = shape.boundingBoxOfPath
                        let wide = box.maxX * piece.look.scaleX * scale, high = box.maxY * piece.look.scaleY * scale
                        var t = CGAffineTransform(a: piece.look.scaleX * scale, b: 0, c: 0, d: piece.look.scaleY * scale, tx: 0, ty: -high + piece.below * scale)
                        if let path = shape.copy(using: &t) { row.parts.append((row.width, Part(path: path, look: piece.look, width: wide))) }
                        row.width += wide; row.up = max(row.up, high)
                    } else {
                        for each in lines([piece], .infinity, scale) { row.parts += each.parts.map { (row.width + $0.x, $0.part) }; row.width += each.width; row.up = max(row.up, each.up); row.down = max(row.down, each.down) }
                    }
                }
                laid.append(row)
                continue
            }
            for each in lines(pieces, wrap == 2 ? .infinity : room, scale) { laid.append(Row(parts: each.parts, width: each.width, up: each.up, down: each.down)) }
        }
        let wide = laid.map(\.width).max() ?? 0, high = laid.reduce(0) { $0 + $1.up + $1.down }
        guard wide > 0, high > 0 else { return nil }

        // Where the whole of it goes.
        let column = (align - 1) % 3, level = (align - 1) / 3
        let anchor: CGPoint
        if let place { anchor = CGPoint(x: place.x * sx, y: place.y * sy) } else {
            anchor = CGPoint(x: column == 0 ? left * sx : column == 1 ? (left * sx + size.width - right * sx) / 2 : size.width - right * sx,
                             y: level == 0 ? size.height - vertical * sy : level == 1 ? size.height / 2 : vertical * sy)
        }
        let block = CGRect(x: anchor.x - wide * Double(column) / 2, y: level == 0 ? anchor.y - high : level == 1 ? anchor.y - high / 2 : anchor.y, width: wide, height: high)

        // Turned about its place, or about another point it names.
        var turn = CGAffineTransform.identity
        if angle != 0 {
            let about = origin.map { CGPoint(x: $0.x * sx, y: $0.y * sy) } ?? anchor
            turn = CGAffineTransform(translationX: about.x, y: about.y).rotated(by: -angle * .pi / 180).translatedBy(x: -about.x, y: -about.y)
        }
        // The boxes of all rows are one, or they'd be darker where they meet.
        var parts: [Part] = [], boxes: [(CGPath, StyledScript.Look)] = [], bounds = CGRect.null, y = block.minY
        for row in laid {
            let x = block.minX + (wide - row.width) * Double(column) / 2
            if let look = row.parts.first?.part.look, look.box {
                let edge = look.border * bordScale
                var t = turn
                if let path = CGPath(rect: CGRect(x: x, y: y, width: row.width, height: row.up + row.down).insetBy(dx: -edge, dy: -edge), transform: nil).copy(using: &t) {
                    if let last = boxes.last, last.1 == look { boxes[boxes.count - 1].0 = last.0.union(path) } else { boxes.append((path, look)) }
                    bounds = bounds.union(path.boundingBoxOfPath)
                }
            }
            for (at, part) in row.parts {
                var t = CGAffineTransform(translationX: x + at, y: y + row.up).concatenating(turn)
                guard let path = part.path.copy(using: &t), !path.isEmpty else { continue }
                parts.append(Part(path: path, look: part.look, width: part.width))
                let extra = part.look.border * bordScale + part.look.blur * scale * 3 + max(abs(part.look.shadowX), abs(part.look.shadowY)) * bordScale + 2
                bounds = bounds.union(path.boundingBoxOfPath.insetBy(dx: -extra, dy: -extra))
            }
            y += row.up + row.down
        }
        for (_, look) in boxes { let s = max(abs(look.shadowX), abs(look.shadowY)) * bordScale + 1; bounds = bounds.insetBy(dx: -s, dy: -s) }
        guard !bounds.isNull else { return nil }
        var seen = CGRect(origin: .zero, size: size)
        if let clip { seen = CGRect(x: clip.minX * sx, y: clip.minY * sy, width: clip.width * sx, height: clip.height * sy) }
        // One that moves comes in from outside.
        let frame = (move == nil || clip != nil ? bounds.intersection(seen) : bounds).integral
        guard !frame.isNull, frame.width >= 1, frame.height >= 1, frame.width * frame.height < 40_000_000,
              let context = CGContext(data: nil, width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // From the top down, as the script counts.
        context.translateBy(x: -frame.minX, y: frame.height + frame.minY)
        context.scaleBy(x: 1, y: -1)
        context.setLineJoin(.round); context.setLineCap(.round)

        // Shadows below everything, then the outlines, then the letters: a neighbour's outline never lies over a letter.
        func away(_ look: StyledScript.Look) -> CGSize { CGSize(width: look.shadowX * bordScale, height: look.shadowY * bordScale) }
        func paint(_ path: CGPath, _ colour: StyledScript.Colour, stroke: Double, blur: Double, shift: CGSize = .zero, without hole: Bool = false) {
            guard colour.a > 0.004 else { return }
            context.saveGState()
            defer { context.restoreGState() }
            if blur > 0.3 {
                // Its shadow alone, thrown from beside the picture, is the shape softened.
                let far = frame.width + bounds.width + 200
                context.setShadow(offset: CGSize(width: far, height: 0), blur: blur * 2, color: colour.cg)
                context.translateBy(x: -far, y: 0)
                context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)); context.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            } else { context.setFillColor(colour.cg); context.setStrokeColor(colour.cg) }
            context.translateBy(x: shift.width, y: shift.height)
            // Fill and edge as one: half see-through, they'd show twice where they lie over each other.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            if blur <= 0.3 { context.setAlpha(1) }
            context.addPath(path)
            if stroke > 0 { context.setLineWidth(stroke * 2); context.drawPath(using: .fillStroke) } else { context.fillPath() }
            if hole { context.setBlendMode(.clear); context.setFillColor(CGColor(gray: 0, alpha: 1)); context.addPath(path); context.fillPath() }
            context.endTransparencyLayer()
        }
        for (path, look) in boxes {
            if look.shadowX != 0 || look.shadowY != 0 { paint(path, look.back, stroke: 0, blur: 0, shift: away(look)) }
            paint(path, look.line, stroke: 0, blur: look.blur * scale)
        }
        for part in parts where !part.look.box && (part.look.shadowX != 0 || part.look.shadowY != 0) {
            paint(part.path, part.look.back, stroke: part.look.border * bordScale, blur: part.look.blur * scale * 0.85, shift: away(part.look))
        }
        for part in parts where !part.look.box && part.look.border > 0 {
            paint(part.path, part.look.line, stroke: part.look.border * bordScale, blur: part.look.blur * scale * 0.85, without: part.look.fill.a < 0.98)
        }
        for part in parts { paint(part.path, part.look.fill, stroke: 0, blur: part.look.border > 0 && !part.look.box ? 0 : part.look.blur * scale * 0.85) }
        return context.makeImage().map { Picture(image: $0, frame: frame, block: block) }
    }

    /// Text broken into rows that fit. The usual way (`\q0`) makes them about as long as each other.
    private func lines(_ pieces: [Piece], _ room: Double, _ scale: Double) -> [(parts: [(x: Double, part: Part)], width: Double, up: Double, down: Double)] {
        let whole = NSMutableAttributedString()
        var looks: [(range: NSRange, look: StyledScript.Look, face: StyledFonts.Face)] = []
        for piece in pieces {
            let face = script.fonts.face(piece.look, points: piece.look.size * scale)
            let part = NSAttributedString(string: piece.text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): face.font, NSAttributedString.Key(kCTKernAttributeName as String): piece.look.spacing * scale / max(piece.look.scaleX, 0.01),
                                                                            NSAttributedString.Key("viebView.piece"): looks.count])
            looks.append((NSRange(location: whole.length, length: part.length), piece.look, face))
            whole.append(part)
        }
        guard whole.length > 0 else { return [] }
        let setter = CTTypesetterCreateWithAttributedString(whole), stretch = max(looks.map(\.look.scaleX).max() ?? 1, 0.01)
        func broken(_ width: Double) -> [CFRange] {
            guard width.isFinite else { return [CFRange(location: 0, length: whole.length)] }
            var all: [CFRange] = [], at = 0
            while at < whole.length, all.count < 60 { let n = max(CTTypesetterSuggestLineBreak(setter, at, width / stretch), 1); all.append(CFRange(location: at, length: n)); at += n }
            return all
        }
        var ranges = broken(room)
        if ranges.count > 1, wrap == 0 || wrap == 3 {
            var low = room / Double(ranges.count) * 0.7, high = room
            for _ in 0..<9 { let middle = (low + high) / 2; if broken(middle).count > ranges.count { low = middle } else { high = middle } }
            ranges = broken(high)
        }
        return ranges.map { range in
            // Spaces at the ends don't count: they'd push it off the middle.
            var from = range.location, to = range.location + range.length
            let text = whole.string as NSString
            func isSpace(_ i: Int) -> Bool { [32, 9].contains(text.character(at: i)) }
            if ranges.count > 1 || align % 3 == 2 { while to > from, isSpace(to - 1) { to -= 1 }; while from < to, isSpace(from) { from += 1 } }
            let line = CTTypesetterCreateLine(setter, CFRange(location: from, length: to - from))
            var parts: [(Double, Part)] = [], x = 0.0, up = 0.0, down = 0.0
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let i = attributes["viebView.piece"] as? Int else { continue }
                let (_, look, face) = looks[i]
                // Letters the font doesn't have come from another.
                let font = attributes[kCTFontAttributeName as String] as! CTFont, n = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: n), places = [CGPoint](repeating: .zero, count: n)
                CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &places)
                let width = CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil), start = places.map(\.x).min() ?? 0
                let path = CGMutablePath(), lean = (face.leans ? 0.21 : 0) + look.shear
                for (glyph, place) in zip(glyphs, places) {
                    guard let shape = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
                    let t = CGAffineTransform(a: look.scaleX, b: 0, c: lean * look.scaleX, d: -look.scaleY, tx: (place.x - start) * look.scaleX, ty: -place.y * look.scaleY)
                    path.addPath(shape, transform: t)
                }
                let size = look.size * scale * look.scaleY
                if look.underline { path.addRect(CGRect(x: 0, y: size * 0.08, width: width * look.scaleX, height: max(size * 0.045, 1))) }
                if look.struck { path.addRect(CGRect(x: 0, y: -size * 0.24, width: width * look.scaleX, height: max(size * 0.045, 1))) }
                // Made bold here, where the font has no bold.
                let solid: CGPath = face.thickens ? path.union(path.copy(strokingWithWidth: size * 0.035, lineCap: .round, lineJoin: .round, miterLimit: 1)) : path
                parts.append((x, Part(path: solid, look: look, width: width * look.scaleX)))
                x += width * look.scaleX
                up = max(up, face.up * look.scaleY); down = max(down, face.down * look.scaleY)
            }
            return (parts, x, up, down)
        }
    }
}

/// The fonts a film brings along for its subtitles, and the device's own.
final class StyledFonts: @unchecked Sendable {
    struct Face { let font: CTFont; let up: Double, down: Double; let thickens: Bool, leans: Bool }
    private struct Known { let names: Set<String>; let descriptor: CTFontDescriptor; let isBold: Bool, isItalic: Bool }
    private var known: [Known] = []
    private let lock = NSLock()
    private var faces: [String: Face] = [:]

    init(_ files: [Data] = []) {
        for data in files {
            for descriptor in CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor] ?? [] {
                let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil), traits = CTFontGetSymbolicTraits(font)
                let names = [CTFontCopyFamilyName(font) as String, CTFontCopyFullName(font) as String, CTFontCopyPostScriptName(font) as String]
                    + [kCTFontFamilyNameKey, kCTFontFullNameKey].compactMap { CTFontCopyName(font, $0) as String? }
                known.append(Known(names: Set(names.map { $0.lowercased() }), descriptor: descriptor, isBold: traits.contains(.traitBold), isItalic: traits.contains(.traitItalic)))
            }
        }
    }

    func face(_ look: StyledScript.Look, points: Double) -> Face {
        var name = look.font.hasPrefix("@") ? String(look.font.dropFirst()) : look.font
        name = name.trimmingCharacters(in: .whitespaces)
        let key = "\(name)|\(look.bold)|\(look.italic)|\(points)"
        return lock.withLock {
            if let face = faces[key] { return face }
            let face = make(name, look, points)
            if faces.count > 400 { faces = [:] }
            faces[key] = face
            return face
        }
    }

    private func make(_ name: String, _ look: StyledScript.Look, _ points: Double) -> Face {
        let low = name.lowercased()
        var plain: CTFont?
        if let best = known.filter({ $0.names.contains(low) }).max(by: { a, b in score(a, look) < score(b, look) }) { plain = CTFontCreateWithFontDescriptor(best.descriptor, 100, nil) }
        if plain == nil {
            let own = CTFontCreateWithName(name as CFString, 100, nil)
            // Asked for one that isn't there, the system hands out another.
            if [CTFontCopyFamilyName(own) as String, CTFontCopyFullName(own) as String, CTFontCopyPostScriptName(own) as String].contains(where: { $0.lowercased() == low }) { plain = own }
        }
        var font = plain ?? CTFontCreateWithName("Helvetica Neue" as CFString, 100, nil)
        var wanted: CTFontSymbolicTraits = []
        if look.bold { wanted.insert(.traitBold) }
        if look.italic { wanted.insert(.traitItalic) }
        let has = CTFontGetSymbolicTraits(font)
        if !wanted.isSubset(of: has), let better = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, wanted, [.traitBold, .traitItalic]) { font = better }
        let got = CTFontGetSymbolicTraits(font)
        // The size of a script's text is the height of the font's whole line, as Windows measures it, not of its letters.
        var up = CTFontGetAscent(font) / 100, down = CTFontGetDescent(font) / 100
        if let table = CTFontCopyTable(font, CTFontTableTag(kCTFontTableOS2), []) as Data?, table.count >= 78 {
            func number(_ i: Int) -> Double { Double(UInt16(table[table.startIndex + i]) << 8 | UInt16(table[table.startIndex + i + 1])) }
            let em = Double(CTFontGetUnitsPerEm(font)), a = number(74), d = number(76)
            if em > 0, a + d > 0 { up = a / em; down = d / em }
        }
        let real = points / max(up + down, 0.1)
        return Face(font: CTFontCreateCopyWithAttributes(font, real, nil, nil), up: up * real, down: down * real, thickens: look.bold && !got.contains(.traitBold), leans: look.italic && !got.contains(.traitItalic))
    }
    private func score(_ k: Known, _ look: StyledScript.Look) -> Int { (k.isBold == look.bold ? 2 : 0) + (k.isItalic == look.italic ? 1 : 0) }
}
