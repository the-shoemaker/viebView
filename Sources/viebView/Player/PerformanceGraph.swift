import SwiftUI

/// How playing went at one moment, taken twice a second.
struct PlaybackSample: Equatable {
    var at: Date
    /// kbit/s, nil while nothing's being measured.
    var kbps: Double?
    /// What the film needs right now, kbit/s.
    var needs: Double
    /// Seconds in hand.
    var ahead: Double
    /// Pictures that came too late since the sample before.
    var late: Int
    var waiting: Bool

    static let span: TimeInterval = 90
}

/// The last minute and a half in three lines under each other, on one time axis: the connection against what the film needs,
/// what's in hand, and pictures that came too late. Point at it for the values at that moment.
struct PerformanceGraph: View {
    let samples: [PlaybackSample]
    /// From this device: no connection to draw.
    var isLocal = false
    @State private var pointer: CGFloat?
    @State private var width: CGFloat = 1

    private static let trouble = Color(red: 1, green: 0.62, blue: 0.25)
    static var labels: CGFloat { Platform.isPhone ? 64 : 82 }
    /// The phone has little height between the buttons and the bar: lower lines, without the words below them.
    private static var small: Bool { Platform.isPhone }

    var body: some View {
        let now = samples.last?.at ?? Date()
        let picked = pointer.flatMap { x in nearest(to: x, now: now) }
        let shown = picked ?? samples.last
        VStack(alignment: .leading, spacing: Self.small ? 5 : 9) {
            if !isLocal {
            line(L("Speed"), value: shown.map { $0.kbps.map { Rung.rate(Int($0)) } ?? L("idle") } ?? "·", note: shown.map { L("needs \(Rung.rate(Int($0.needs)))") }, height: Self.small ? 14 : 30, now: now, picked: picked) { size, context in
                let top = max((samples.compactMap(\.kbps).max() ?? 0), samples.map(\.needs).max() ?? 0, 1) * 1.1
                // Under this line, it isn't enough by itself.
                if let needs = samples.last?.needs, needs > 0 {
                    let y = size.height * (1 - needs / top)
                    context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(.white.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                area(samples.map { ($0.at, $0.kbps.map { $0 / top }) }, in: size, now: now, context)
            }
            line(L("In hand"), value: shown.map { String(format: "%.0f s", $0.ahead) } ?? "·", note: shown?.waiting == true ? L("waiting") : nil, height: Self.small ? 14 : 30, now: now, picked: picked) { size, context in
                let top = max(samples.map(\.ahead).max() ?? 0, 10) * 1.1
                // Where it stood still, behind the line.
                for sample in samples where sample.waiting {
                    let x = place(sample.at, now, size.width)
                    context.fill(Path(CGRect(x: x - 1.5, y: 0, width: 3, height: size.height)), with: .color(Self.trouble.opacity(0.45)))
                }
                area(samples.map { ($0.at, $0.ahead / top) }, in: size, now: now, context)
            }
            }
            line(L("Dropped"), value: picked.map { "\($0.late)" } ?? "\(samples.reduce(0) { $0 + $1.late })", note: L("frames"), height: Self.small ? 10 : 16, now: now, picked: picked) { size, context in
                let top = Double(max(samples.map(\.late).max() ?? 0, 4))
                for sample in samples where sample.late > 0 {
                    let x = place(sample.at, now, size.width), h = max(3, size.height * Double(sample.late) / top)
                    context.fill(Path(roundedRect: CGRect(x: x - 1.5, y: size.height - h, width: 3, height: h), cornerRadius: 1.5), with: .color(Self.trouble))
                }
            }
            if !Self.small { HStack {
                Text("\(picked.map { Int(now.timeIntervalSince($0.at).rounded()) } ?? 90) s ago")
                Spacer()
                Text("now")
            }
            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45)).padding(.leading, Self.labels + 10).padding(.trailing, 102) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Performance over the last 90 seconds")
        .accessibilityValue(samples.last.map { L("Connection \($0.kbps.map { Rung.rate(Int($0)) } ?? L("idle")), \(Int($0.ahead)) seconds in hand, \(samples.reduce(0) { $0 + $1.late }) dropped frames") } ?? "")
    }

    private func place(_ at: Date, _ now: Date, _ width: CGFloat) -> CGFloat { width * (1 - now.timeIntervalSince(at) / PlaybackSample.span) }

    private func nearest(to x: CGFloat, now: Date) -> PlaybackSample? {
        let at = now.addingTimeInterval(-PlaybackSample.span * (1 - x / width))
        return samples.min { abs($0.at.timeIntervalSince(at)) < abs($1.at.timeIntervalSince(at)) }
    }

    /// A line with a light fill under it. Without a value there's a gap.
    private func area(_ points: [(Date, Double?)], in size: CGSize, now: Date, _ context: GraphicsContext) {
        var runs: [[CGPoint]] = [[]]
        for (at, share) in points {
            guard let share else { if !(runs.last?.isEmpty ?? true) { runs.append([]) }; continue }
            runs[runs.count - 1].append(CGPoint(x: place(at, now, size.width), y: size.height * (1 - min(max(share, 0), 1))))
        }
        for run in runs where run.count > 1 {
            var line = Path(); line.addLines(run)
            var fill = line
            fill.addLine(to: CGPoint(x: run[run.count - 1].x, y: size.height)); fill.addLine(to: CGPoint(x: run[0].x, y: size.height)); fill.closeSubpath()
            context.fill(fill, with: .linearGradient(Gradient(colors: [.white.opacity(0.28), .white.opacity(0.04)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(.white.opacity(0.95)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }

    private func line(_ title: String, value: String, note: String?, height: CGFloat, now: Date, picked: PlaybackSample?, draw: @escaping (CGSize, GraphicsContext) -> Void) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(title).foregroundStyle(.white.opacity(0.55)).frame(width: Self.labels, alignment: .trailing)
            Canvas { context, size in
                context.clip(to: Path(CGRect(origin: .zero, size: size)))
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: size.height - 0.5)); $0.addLine(to: CGPoint(x: size.width, y: size.height - 0.5)) }, with: .color(.white.opacity(0.18)), lineWidth: 1)
                draw(size, context)
                if let picked {
                    let x = place(picked.at, now, size.width)
                    context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(.white.opacity(0.7)), lineWidth: 1)
                }
            }
            .frame(height: height)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
            .contentShape(Rectangle().inset(by: -5))
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): pointer = min(max(p.x, 0), width)
                case .ended: pointer = nil
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                if let note, !Self.small { Text(note).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)) }
            }
            .lineLimit(1).monospacedDigit()
            .frame(width: Self.small ? 60 : 92, alignment: .leading)
        }
    }
}
