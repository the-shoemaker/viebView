// Renders posters, backdrops, episode stills and faces for the mock server.
// swift make-art.swift manifest.json outdir
import AppKit
import CoreGraphics
import Foundation

struct Entry: Decodable { let file: String; let kind: String; let title: String; let subtitle: String?; let seed: Int }

let args = CommandLine.arguments
let entries = try! JSONDecoder().decode([Entry].self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
let out = URL(fileURLWithPath: args[2])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

struct Rand { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double((s >> 33) % 100000) / 100000 } }

func color(_ h: Double, _ s: Double, _ b: Double, _ a: Double = 1) -> CGColor { NSColor(hue: h - floor(h), saturation: s, brightness: b, alpha: a).cgColor }

func render(_ e: Entry) {
    let size: CGSize = switch e.kind { case "poster": CGSize(width: 600, height: 900); case "person": CGSize(width: 400, height: 400); case "still": CGSize(width: 960, height: 540); default: CGSize(width: 1920, height: 1080) }
    let w = Int(size.width), h = Int(size.height)
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    var r = Rand(s: UInt64(e.seed) &* 2654435761 &+ 7)
    let hue = r.next(), hue2 = hue + 0.08 + r.next() * 0.25, dark = e.kind == "poster" ? 0.16 + r.next() * 0.2 : 0.22 + r.next() * 0.25
    // Sky.
    let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [color(hue, 0.55, dark + 0.45), color(hue2, 0.7, dark)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width * 0.3, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    if e.kind == "person" {
        // A face, roughly.
        ctx.setFillColor(color(hue + 0.05, 0.25, 0.85))
        ctx.fillEllipse(in: CGRect(x: size.width * 0.32, y: size.height * 0.42, width: size.width * 0.36, height: size.height * 0.4))
        ctx.fillEllipse(in: CGRect(x: size.width * 0.12, y: -size.height * 0.25, width: size.width * 0.76, height: size.height * 0.6))
    } else {
        // A sun or moon.
        let sun = CGPoint(x: size.width * (0.2 + r.next() * 0.6), y: size.height * (0.55 + r.next() * 0.3))
        let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [color(hue2 + 0.5, 0.35, 1, 0.95), color(hue2 + 0.5, 0.5, 1, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: sun, startRadius: 0, endCenter: sun, endRadius: size.width * 0.35, options: [])
        ctx.setFillColor(color(hue2 + 0.5, 0.25, 1, 0.9))
        let sr = size.width * 0.06
        ctx.fillEllipse(in: CGRect(x: sun.x - sr, y: sun.y - sr, width: sr * 2, height: sr * 2))
        // Hills, nearer ones darker.
        for layer in 0..<4 {
            let base = size.height * (0.42 - Double(layer) * 0.1), amp = size.height * (0.05 + r.next() * 0.08)
            ctx.setFillColor(color(hue + Double(layer) * 0.03, 0.6, max(0.05, dark - Double(layer) * 0.05 + 0.1)))
            ctx.move(to: CGPoint(x: 0, y: 0))
            var x = 0.0
            let f1 = 1 + r.next() * 3, f2 = 3 + r.next() * 5, ph = r.next() * 6
            while x <= size.width { ctx.addLine(to: CGPoint(x: x, y: base + amp * sin(x / size.width * .pi * f1 + ph) + amp * 0.4 * sin(x / size.width * .pi * f2))); x += 8 }
            ctx.addLine(to: CGPoint(x: size.width, y: 0)); ctx.closePath(); ctx.fillPath()
        }
        // A figure or a building for stills.
        if e.kind == "still" || e.kind == "backdrop" {
            ctx.setFillColor(color(0, 0, 0.05, 0.85))
            let bx = size.width * (0.55 + r.next() * 0.3), bw = size.width * 0.05
            ctx.fill(CGRect(x: bx, y: size.height * 0.1, width: bw, height: size.height * (0.25 + r.next() * 0.25)))
            ctx.fill(CGRect(x: bx + bw * 1.3, y: size.height * 0.1, width: bw * 0.7, height: size.height * (0.15 + r.next() * 0.2)))
        }
    }
    // Vignette.
    let vignette = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.45)] as CFArray, locations: [0.55, 1])!
    ctx.drawRadialGradient(vignette, startCenter: CGPoint(x: size.width / 2, y: size.height / 2), startRadius: 0, endCenter: CGPoint(x: size.width / 2, y: size.height / 2), endRadius: max(size.width, size.height) * 0.75, options: [.drawsAfterEndLocation])
    if e.kind == "poster" {
        let shade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(gray: 0, alpha: 0.75), CGColor(gray: 0, alpha: 0)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(shade, start: .zero, end: CGPoint(x: 0, y: size.height * 0.45), options: [])
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let font = NSFont.systemFont(ofSize: e.title.count > 16 ? 58 : 72, weight: .heavy)
        let title = NSAttributedString(string: e.title.uppercased(), attributes: [.font: font, .foregroundColor: NSColor.white, .paragraphStyle: para, .kern: 2])
        title.draw(with: CGRect(x: 40, y: 90, width: size.width - 80, height: 260), options: [.usesLineFragmentOrigin])
        if let sub = e.subtitle {
            NSAttributedString(string: sub.uppercased(), attributes: [.font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.75), .paragraphStyle: para, .kern: 4])
                .draw(with: CGRect(x: 40, y: 40, width: size.width - 80, height: 40), options: [.usesLineFragmentOrigin])
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    if e.kind == "person" {
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let initials = e.title.split(separator: " ").compactMap(\.first).prefix(2).map(String.init).joined()
        NSAttributedString(string: initials, attributes: [.font: NSFont.systemFont(ofSize: 64, weight: .bold), .foregroundColor: NSColor.white.withAlphaComponent(0.35), .paragraphStyle: para])
            .draw(with: CGRect(x: 0, y: 30, width: size.width, height: 90), options: [.usesLineFragmentOrigin])
        NSGraphicsContext.restoreGraphicsState()
    }
    let image = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: image)
    let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])!
    try! data.write(to: out.appendingPathComponent(e.file))
}

DispatchQueue.concurrentPerform(iterations: entries.count) { render(entries[$0]) }
print("rendered \(entries.count)")
