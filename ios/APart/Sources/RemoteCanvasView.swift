import UIKit
import SwiftUI
import AVFoundation

final class RemoteCanvasView: UIView, UIGestureRecognizerDelegate {
    weak var session: RemoteSession?
    var mode: MouseMode = .trackpad
    var speed: CGFloat = 1

    let keyInput = KeyInputView()

    private let imageLayer = CALayer()
    private let videoLayer = AVSampleBufferDisplayLayer()
    private var lastVideoType: FourCharCode = 0
    var onNeedKeyframe: (@MainActor () -> Void)?
    private let cursorLayer = CALayer()
    private var frameSize: CGSize = .zero

    private var zoom: CGFloat = 1
    private var origin: CGPoint = .zero
    private var lastBounds: CGSize = .zero

    private var cursor = CGPoint(x: 200, y: 200)
    private var cursorShape: UInt8 = 0
    private var cursorVisible = true
    private var lastLocalMove = Date.distantPast

    private var scrollAccum = CGPoint.zero
    private var pinchStartZoom: CGFloat = 1
    private var pinchAnchor = CGPoint.zero
    private var zooming = false
    private var dragLast = CGPoint.zero

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .linear
        imageLayer.minificationFilter = .trilinear
        imageLayer.backgroundColor = UIColor(white: 0.06, alpha: 1).cgColor
        layer.addSublayer(imageLayer)
        videoLayer.videoGravity = .resize
        videoLayer.isHidden = true
        layer.addSublayer(videoLayer)
        cursorLayer.zPosition = 10
        layer.addSublayer(cursorLayer)
        updateCursorImage()

        keyInput.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        keyInput.alpha = 0.01
        addSubview(keyInput)
        setupGestures()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setVideo(_ sample: CMSampleBuffer, width: Int, height: Int) {
        applyFrameSize(CGSize(width: width, height: height))
        if videoLayer.isHidden {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer.isHidden = false
            imageLayer.isHidden = true
            CATransaction.commit()
        }
        let renderer = videoLayer.sampleBufferRenderer
        if let fd = CMSampleBufferGetFormatDescription(sample) {
            let type = CMFormatDescriptionGetMediaSubType(fd)
            if lastVideoType != 0 && type != lastVideoType { renderer.flush() }
            lastVideoType = type
        }
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            onNeedKeyframe?()
        }
        renderer.enqueue(sample)
    }

    func setFrame(_ img: CGImage) {
        applyFrameSize(CGSize(width: img.width, height: img.height))
        if imageLayer.isHidden {
            videoLayer.isHidden = true
            imageLayer.isHidden = false
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = img
        CATransaction.commit()
    }

    private func applyFrameSize(_ size: CGSize) {
        if size != frameSize {
            if frameSize.width > 0 {
                cursor.x *= size.width / frameSize.width
                cursor.y *= size.height / frameSize.height
            }
            frameSize = size
            zoom = 1
            relayout()
        }
    }

    func setRemoteCursor(x: Int, y: Int, shape: UInt8, visible: Bool) {
        if Date().timeIntervalSince(lastLocalMove) > 0.3 {
            cursor = CGPoint(x: x, y: y)
        }
        if shape != cursorShape { cursorShape = shape; updateCursorImage() }
        cursorVisible = visible
        updateLayers()
    }

    private var fitScale: CGFloat {
        guard frameSize.width > 0, frameSize.height > 0 else { return 1 }
        return min(bounds.width / frameSize.width, bounds.height / frameSize.height)
    }
    private var scale: CGFloat { fitScale * zoom }
    private var contentSize: CGSize { CGSize(width: frameSize.width * scale, height: frameSize.height * scale) }

    private func toFrame(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale)
    }

    private func toView(_ q: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + q.x * scale, y: origin.y + q.y * scale)
    }

    private func clampOrigin() {
        let c = contentSize
        if c.width <= bounds.width { origin.x = (bounds.width - c.width) / 2 }
        else { origin.x = min(0, max(bounds.width - c.width, origin.x)) }
        if c.height <= bounds.height { origin.y = (bounds.height - c.height) / 2 }
        else { origin.y = min(0, max(bounds.height - c.height, origin.y)) }
    }

    private func relayout() {
        clampOrigin()
        updateLayers()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBounds {
            let center = lastBounds == .zero ? nil : toFrame(CGPoint(x: lastBounds.width / 2, y: lastBounds.height / 2))
            lastBounds = bounds.size
            if let center {
                origin = CGPoint(x: bounds.width / 2 - center.x * scale, y: bounds.height / 2 - center.y * scale)
            }
            relayout()
        }
    }

    private func updateLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = CGRect(origin: origin, size: contentSize)
        videoLayer.frame = imageLayer.frame
        let size = min(34, 20 * max(1, sqrt(zoom)))
        cursorLayer.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        cursorLayer.position = toView(cursor)
        cursorLayer.isHidden = !cursorVisible || frameSize == .zero
        CATransaction.commit()
    }

    private func updateCursorImage() {
        let ibeam = cursorShape == 1
        cursorLayer.anchorPoint = ibeam ? CGPoint(x: 0.5, y: 0.5) : CGPoint(x: 0.08, y: 0.04)
        cursorLayer.contents = (ibeam ? Self.ibeamImage : Self.arrowImage).cgImage
        cursorLayer.contentsScale = 3
    }

    private static let arrowImage: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in
        let p = UIBezierPath()
        p.move(to: CGPoint(x: 3, y: 2))
        p.addLine(to: CGPoint(x: 3, y: 32))
        p.addLine(to: CGPoint(x: 10.5, y: 25))
        p.addLine(to: CGPoint(x: 15.5, y: 36.5))
        p.addLine(to: CGPoint(x: 20.5, y: 34.5))
        p.addLine(to: CGPoint(x: 15.5, y: 23))
        p.addLine(to: CGPoint(x: 25, y: 23))
        p.close()
        p.lineJoinStyle = .round
        UIColor.white.setFill(); p.fill()
        UIColor.black.setStroke(); p.lineWidth = 2; p.stroke()
    }

    private static let ibeamImage: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in
        let p = UIBezierPath()
        p.move(to: CGPoint(x: 13, y: 4)); p.addLine(to: CGPoint(x: 27, y: 4))
        p.move(to: CGPoint(x: 20, y: 4)); p.addLine(to: CGPoint(x: 20, y: 36))
        p.move(to: CGPoint(x: 13, y: 36)); p.addLine(to: CGPoint(x: 27, y: 36))
        p.lineCapStyle = .round
        UIColor.white.setStroke(); p.lineWidth = 5; p.stroke()
        UIColor.black.setStroke(); p.lineWidth = 2.2; p.stroke()
    }

    private func setupGestures() {
        let pan1 = UIPanGestureRecognizer(target: self, action: #selector(onPan1(_:)))
        pan1.minimumNumberOfTouches = 1; pan1.maximumNumberOfTouches = 1
        let pan2 = UIPanGestureRecognizer(target: self, action: #selector(onPan2(_:)))
        pan2.minimumNumberOfTouches = 2; pan2.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinch(_:)))
        let tap1 = UITapGestureRecognizer(target: self, action: #selector(onTap1(_:)))
        let tap2 = UITapGestureRecognizer(target: self, action: #selector(onTap2(_:)))
        tap2.numberOfTouchesRequired = 2
        let tap3 = UITapGestureRecognizer(target: self, action: #selector(onTap3(_:)))
        tap3.numberOfTouchesRequired = 3
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(onHold(_:)))
        hold.minimumPressDuration = 0.35

        pan1.require(toFail: hold)
        tap1.require(toFail: tap2)
        tap2.require(toFail: tap3)
        for g in [pan1, pan2, pinch, tap1, tap2, tap3, hold] as [UIGestureRecognizer] {
            g.delegate = self
            addGestureRecognizer(g)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer) ||
        (g is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
    }

    private func inFrame(_ q: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, q.x), max(0, frameSize.width - 1)), y: min(max(0, q.y), max(0, frameSize.height - 1)))
    }

    private func moveLocal(to q: CGPoint) {
        cursor = inFrame(q)
        lastLocalMove = Date()
        followCursor()
        updateLayers()
    }

    private func followCursor() {
        guard zoom > 1.01, mode == .trackpad else { return }
        let v = toView(cursor)
        let m: CGFloat = 70
        if v.x < m { origin.x += m - v.x } else if v.x > bounds.width - m { origin.x -= v.x - (bounds.width - m) }
        if v.y < m { origin.y += m - v.y } else if v.y > bounds.height - m { origin.y -= v.y - (bounds.height - m) }
        clampOrigin()
    }

    private func trackpadDelta(_ t: CGPoint, velocity v: CGPoint) -> CGPoint {
        guard bounds.width > 0, frameSize.width > 0 else { return .zero }
        let speedPt = hypot(v.x, v.y)
        let accel = 1 + min(speedPt / 1100, 1.8)
        let k = frameSize.width / bounds.width * 0.85 * speed * accel
        return CGPoint(x: t.x * k, y: t.y * k)
    }

    @objc private func onPan1(_ g: UIPanGestureRecognizer) {
        guard let s = session, frameSize != .zero else { return }
        switch mode {
        case .trackpad:
            guard g.state == .changed else { return }
            let d = trackpadDelta(g.translation(in: self), velocity: g.velocity(in: self))
            g.setTranslation(.zero, in: self)
            s.moveRelative(dx: d.x, dy: d.y)
            moveLocal(to: CGPoint(x: cursor.x + d.x, y: cursor.y + d.y))
        case .touch:
            let q = inFrame(toFrame(g.location(in: self)))
            switch g.state {
            case .began:
                let start = inFrame(toFrame(CGPoint(x: g.location(in: self).x - g.translation(in: self).x,
                                                    y: g.location(in: self).y - g.translation(in: self).y)))
                s.moveAbsolute(x: start.x, y: start.y)
                s.button(.left, down: true)
                moveLocal(to: start)
            case .changed:
                s.moveAbsolute(x: q.x, y: q.y)
                moveLocal(to: q)
            case .ended, .cancelled, .failed:
                s.moveAbsolute(x: q.x, y: q.y)
                s.button(.left, down: false)
            default: break
            }
        }
    }

    @objc private func onPan2(_ g: UIPanGestureRecognizer) {
        guard let s = session else { return }
        if g.state == .began { scrollAccum = .zero }
        guard g.state == .changed else { return }
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if zooming { return }
        scrollAccum.y += t.y * 3
        scrollAccum.x -= t.x * 3
        let dy = Int(scrollAccum.y), dx = Int(scrollAccum.x)
        if dy != 0 || dx != 0 {
            scrollAccum.y -= CGFloat(dy); scrollAccum.x -= CGFloat(dx)
            s.wheel(dy: dy, dx: dx)
        }
    }

    @objc private func onPinch(_ g: UIPinchGestureRecognizer) {
        let loc = g.location(in: self)
        switch g.state {
        case .began:
            pinchStartZoom = zoom
            pinchAnchor = toFrame(loc)
            zooming = false
        case .changed:
            if abs(g.scale - 1) > 0.07 { zooming = true }
            guard zooming else { return }
            zoom = min(8, max(1, pinchStartZoom * g.scale))
            origin = CGPoint(x: loc.x - pinchAnchor.x * scale, y: loc.y - pinchAnchor.y * scale)
            relayout()
        default:
            zooming = false
        }
    }

    @objc private func onTap1(_ g: UITapGestureRecognizer) {
        guard let s = session, frameSize != .zero else { return }
        if mode == .touch {
            let q = inFrame(toFrame(g.location(in: self)))
            s.moveAbsolute(x: q.x, y: q.y)
            moveLocal(to: q)
        }
        s.click(.left)
    }

    @objc private func onTap2(_ g: UITapGestureRecognizer) {
        guard let s = session, frameSize != .zero else { return }
        if mode == .touch {
            let q = inFrame(toFrame(g.location(in: self)))
            s.moveAbsolute(x: q.x, y: q.y)
            moveLocal(to: q)
        }
        s.click(.right)
    }

    @objc private func onTap3(_ g: UITapGestureRecognizer) {
        session?.click(.middle)
    }

    @objc private func onHold(_ g: UILongPressGestureRecognizer) {
        guard let s = session, frameSize != .zero else { return }
        let loc = g.location(in: self)
        switch mode {
        case .touch:
            if g.state == .began {
                let q = inFrame(toFrame(loc))
                s.moveAbsolute(x: q.x, y: q.y)
                moveLocal(to: q)
                s.click(.right)
                haptic.impactOccurred()
            }
        case .trackpad:
            switch g.state {
            case .began:
                dragLast = loc
                s.button(.left, down: true)
                haptic.impactOccurred()
            case .changed:
                let t = CGPoint(x: loc.x - dragLast.x, y: loc.y - dragLast.y)
                dragLast = loc
                let d = trackpadDelta(t, velocity: .zero)
                s.moveRelative(dx: d.x, dy: d.y)
                moveLocal(to: CGPoint(x: cursor.x + d.x, y: cursor.y + d.y))
            case .ended, .cancelled, .failed:
                s.button(.left, down: false)
            default: break
            }
        }
    }
}

@MainActor
final class CanvasController: ObservableObject {
    weak var view: RemoteCanvasView?
    @Published var keyboardShown = false
    private var observers: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboardShown = true }
        })
        observers.append(nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboardShown = false }
        })
    }

    func toggleKeyboard() {
        guard let k = view?.keyInput else { return }
        if k.isFirstResponder { k.resignFirstResponder() } else { k.becomeFirstResponder() }
    }

    func hideKeyboard() { view?.keyInput.resignFirstResponder() }
}

struct RemoteCanvas: UIViewRepresentable {
    let session: RemoteSession
    let controller: CanvasController
    var mode: MouseMode
    var speed: Double

    func makeUIView(context: Context) -> RemoteCanvasView {
        let v = RemoteCanvasView()
        v.session = session
        session.canvas = v
        v.onNeedKeyframe = { [weak session] in session?.refresh() }
        controller.view = v
        v.keyInput.onText = { [weak session] t in session?.typeFromKeyboard(t) }
        v.keyInput.onBackspace = { [weak session] in session?.press(VK.back) }
        v.keyInput.onHardwareKey = { [weak session] vk, down in session?.key(vk, down: down) }
        return v
    }

    func updateUIView(_ v: RemoteCanvasView, context: Context) {
        v.mode = mode
        v.speed = CGFloat(speed)
    }
}
