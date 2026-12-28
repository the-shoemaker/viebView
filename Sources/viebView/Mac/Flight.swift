import AppKit
import SwiftUI

/// Between the big player and the small one in the corner there's only one picture, and it goes from one place to the other:
/// the big player shrinks into the small one's frame, or grows out of it. The small one shows only once it has landed.
@MainActor @Observable final class Flight {
    static let shared = Flight()
    enum Phase { case none, up, down, landed }
    private(set) var phase = Phase.none
    static let duration = 0.42
    /// Where the small one really is, as long as it's there (in the window, from the top).
    @ObservationIgnored var mini = CGRect.zero
    @ObservationIgnored private var token = 0

    /// The big player stays until the small one has taken over.
    var holdsBig: Bool { phase == .down || phase == .landed }
    var hidesMini: Bool { phase == .up || phase == .down }

    /// Called as it changes, before anything is drawn.
    func changed(toMini: Bool) {
        let player = PlayerModel.shared
        token += 1
        // While the next episode is announced, the picture is small already, with all sorts around it: that fades instead.
        guard player.isOpen, !player.isStarting, !player.upNextShown, player.item != nil, !PictureInPicture.shared.isActive, !Platform.reduceMotion,
              let window = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) && $0.frame.width >= 800 }) else { phase = .none; return }
        let token = token
        if toMini {
            let content = window.contentLayoutRect, height = window.contentView?.bounds.height ?? content.maxY
            mini = MiniPlayer.frame(in: content.size, corner: UserDefaults.standard.object(forKey: "miniCorner") as? Int ?? 3).offsetBy(dx: content.minX, dy: height - content.maxY)
            NotchStrip.shared.hide()
        }
        phase = toMini ? .down : .up
        Task {
            try? await Task.sleep(for: .seconds(Self.duration + 0.02))
            guard token == self.token else { return }
            guard toMini else { self.phase = .none; return }
            self.phase = .landed
            // The small one fades in over the same picture: only its edge and its shadow are seen to come.
            try? await Task.sleep(for: .seconds(0.18))
            guard token == self.token else { return }
            var still = Transaction(); still.disablesAnimations = true
            withTransaction(still) { self.phase = .none }
        }
    }
}

/// Opening and closing the player fades; between big and small nothing does.
struct PlayerFade: ViewModifier {
    let shown: Double
    static let transition = AnyTransition.modifier(active: PlayerFade(shown: 0), identity: PlayerFade(shown: 1))
    func body(content: Content) -> some View { content.opacity(Flight.shared.phase == .none ? shown : 1) }
}

/// Moves a layer with all that's in it between its own place and a small frame, cut out to that frame on the way.
@MainActor final class FlightLayer {
    private let mask = CALayer()
    init() { mask.backgroundColor = .black; mask.cornerCurve = .continuous }

    /// `frame` and `picture`: where the small one is and the picture in it; `big`: where the picture is in the layer.
    func fly(_ layer: CALayer, controls: CALayer?, up: Bool, frame: CGRect, picture: CGRect, big: CGRect) {
        guard big.width > 0, picture.width > 0 else { return }
        let bounds = layer.bounds, scale = picture.width / big.width
        let middle = CGPoint(x: layer.anchorPoint.x * bounds.width, y: layer.anchorPoint.y * bounds.height)
        let small = CATransform3DScale(CATransform3DMakeTranslation(picture.midX - scale * big.midX + scale * middle.x - middle.x, picture.midY - scale * big.midY + scale * middle.y - middle.y, 0), scale, scale, 1)
        // The mask is scaled along with everything else: the small frame as it lies before that.
        let cut = CGRect(x: big.midX + (frame.minX - picture.midX) / scale, y: big.midY + (frame.minY - picture.midY) / scale, width: frame.width / scale, height: frame.height / scale)
        let flying = layer.mask === mask
        // Turned round halfway: on from where it is.
        let nowTransform = flying ? layer.presentation()?.sublayerTransform : nil, nowMask = flying ? mask.presentation() : nil
        let full = (rect: bounds, radius: CGFloat(0), transform: CATransform3DIdentity), tiny = (rect: cut, radius: 14 / scale, transform: small)
        let from = up ? tiny : full, to = up ? full : tiny
        CATransaction.begin(); CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak layer] in
            MainActor.assumeIsolated {
                guard up, let self, let layer, layer.mask === self.mask, self.mask.animation(forKey: "flight") == nil else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true); layer.mask = nil; CATransaction.commit()
            }
        }
        mask.bounds = CGRect(origin: .zero, size: to.rect.size)
        mask.position = CGPoint(x: to.rect.midX, y: to.rect.midY)
        mask.cornerRadius = to.radius
        layer.mask = mask
        layer.sublayerTransform = to.transform
        func move(_ key: String, _ from: Any, _ to: Any) -> CABasicAnimation { let a = CABasicAnimation(keyPath: key); a.fromValue = from; a.toValue = to; return a }
        let timing = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.12, 1)
        let group = CAAnimationGroup()
        group.animations = [move("bounds", nowMask?.bounds ?? CGRect(origin: .zero, size: from.rect.size), mask.bounds),
                            move("position", nowMask?.position ?? CGPoint(x: from.rect.midX, y: from.rect.midY), mask.position),
                            move("cornerRadius", nowMask?.cornerRadius ?? from.radius, to.radius)]
        group.duration = Flight.duration; group.timingFunction = timing
        mask.add(group, forKey: "flight")
        let whole = move("sublayerTransform", NSValue(caTransform3D: nowTransform ?? from.transform), NSValue(caTransform3D: to.transform))
        whole.duration = Flight.duration; whole.timingFunction = timing
        layer.add(whole, forKey: "flight")
        if let controls {
            // Not shrunk along with it to be read by nobody: gone first, or there last.
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = up ? [0, 0, 1] : [controls.presentation()?.opacity ?? 1, 0, 0]
            fade.keyTimes = up ? [0, 0.5, 1] : [0, 0.28, 1]
            fade.duration = Flight.duration + (up ? 0 : 0.4)
            if !up { fade.keyTimes = [0, 0.14, 1] }
            controls.add(fade, forKey: "flight")
        }
        CATransaction.commit()
    }
}
