import CoreGraphics
import Foundation

/// Servers find where the credits begin and then take them to the end of the file: a scene after them goes along with them, and
/// was skipped with them, or cut off by the next episode. The little pictures along the timeline show it: credits are mostly black,
/// a scene seldom is.
enum SceneSpotter {
    /// How much of a picture is (nearly) black. Only its middle: the bars of a wide film are black in every picture.
    static func darkness(_ image: CGImage) -> Double {
        let width = 64, height = 36
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        let middle = pixels[(height / 5 * width)..<(height * 4 / 5 * width)]
        return Double(middle.filter { $0 < 32 }.count) / Double(max(middle.count, 1))
    }

    /// A scene within the last credits, after at least ten seconds of them: where it begins, and where it ends if more credits follow it.
    static func scene(in credits: Marker, previews: Previews, duration: Double) -> ClosedRange<Double>? {
        // Plex makes one every two to ten seconds.
        guard let step = previews.spacing, step > 0, step <= 10, credits.end > credits.start + 20 else { return nil }
        let end = min(credits.end, duration)
        let times = Array(stride(from: (credits.start / step).rounded(.up) * step, to: end - step / 2, by: step))
        let dark = times.map { time in previews.image(at: time).map(darkness) }
        guard dark.count >= 4, dark.allSatisfy({ $0 != nil }) else { return nil }
        let values = dark.map { $0! }
        let isCredits = values.map { $0 >= 0.72 }, isScene = values.map { $0 <= 0.45 }
        let least = max(2, Int((8 / step).rounded(.up))), creditsFirst = max(2, Int((10 / step).rounded(.up)))
        var i = 0, creditsSeen = 0
        while i < values.count {
            if isCredits[i] { creditsSeen += 1; i += 1; continue }
            guard isScene[i], creditsSeen >= creditsFirst else { i += 1; continue }
            // As long as it lasts: one unsure picture in it (a dark shot) doesn't end it.
            var j = i, last = i
            while j < values.count, isScene[j] || (!isCredits[j] && j + 1 < values.count && isScene[j + 1]) { if isScene[j] { last = j }; j += 1 }
            guard last - i + 1 >= least else { i = j; continue }
            // Somewhere between the last picture of credits and this one: rather a little early than its beginning lost.
            let begins = max(credits.start, times[i] - step * 0.7)
            // Credits again after it, for a good while: a scene in the middle of them. Otherwise it goes on to the end (a sign at the very end aside).
            let after = values[(last + 1)...].filter { $0 >= 0.72 }.count
            if after >= creditsFirst, times[last] + step < end - 10 { return begins...(times[last] + step / 2) }
            return begins...duration
        }
        return nil
    }
}
