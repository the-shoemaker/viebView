// swift design/html2png.swift <page.html> <out.png> <width> <height>: draws a page at 2x, without a browser window.
import AppKit
import WebKit
let a = CommandLine.arguments, size = NSRect(x: 0, y: 0, width: Double(a[3])!, height: Double(a[4])!)
let page = URL(fileURLWithPath: a[1]), out = URL(fileURLWithPath: a[2])
final class Done: NSObject, WKNavigationDelegate {
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let how = WKSnapshotConfiguration(); how.rect = size; how.snapshotWidth = NSNumber(value: size.width * 2 / (NSScreen.main?.backingScaleFactor ?? 2))
            w.takeSnapshot(with: how) { image, error in
                guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { print(error as Any); exit(1) }
                try! rep.representation(using: .png, properties: [:])!.write(to: out); print(rep.pixelsWide, rep.pixelsHigh); exit(0)
            }
        }
    }
}
let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
let done = Done(), view = WKWebView(frame: size); view.navigationDelegate = done
let window = NSWindow(contentRect: size, styleMask: .borderless, backing: .buffered, defer: false); window.contentView = view
view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent().deletingLastPathComponent())
app.run()
