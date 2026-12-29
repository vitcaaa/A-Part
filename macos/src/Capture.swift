import AppKit
import ImageIO
import ScreenCaptureKit

struct Display: Equatable {
    var id: CGDirectDisplayID
    var bounds: CGRect
    var width: Int, height: Int
    var primary: Bool
    var name: String

    static func all() -> [Display] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32), n: UInt32 = 0
        guard CGGetActiveDisplayList(32, &ids, &n) == .success else { return [] }
        return ids.prefix(Int(n)).map { id in
            let b = CGDisplayBounds(id)
            var scale = 1.0
            if let m = CGDisplayCopyDisplayMode(id), m.width > 0 { scale = Double(m.pixelWidth) / Double(m.width) }
            return Display(id: id, bounds: b, width: Int((b.width * scale).rounded()), height: Int((b.height * scale).rounded()),
                           primary: CGDisplayIsMain(id) != 0, name: "Display \(id)")
        }.sorted { a, b in
            if a.primary != b.primary { return a.primary }
            return (a.bounds.minX, a.bounds.minY) < (b.bounds.minX, b.bounds.minY)
        }
    }
}

struct NoPermissionError: Error {}

final class ScreenCapturer: NSObject, SCStreamOutput, SCStreamDelegate {
    private(set) var display: Display?
    private(set) var width = 0, height = 0
    let broken = Atomic(false)

    private var bgra = false
    private var stream: SCStream?
    private var streamDisplay: SCDisplay?
    private var startedAt = 0.0
    private var legacy = false
    private static var legacyOnly = false
    private let queue = DispatchQueue(label: "apart.capture", qos: .userInteractive)

    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var fresh = false

    func configure(_ d: Display, maxWidth: Int, fps: Int, bgra: Bool) throws {
        stop()
        display = d
        self.bgra = bgra
        var w = d.width, h = d.height
        if maxWidth > 0 && w > maxWidth {
            h = Int((Double(h) * Double(maxWidth) / Double(w)).rounded())
            w = maxWidth
        }
        width = max(2, w & ~1)
        height = max(2, h & ~1)
        legacy = ScreenCapturer.legacyOnly
        guard !legacy else { return }
        do { try startStream(d, fps: fps) } catch {
            stopStream()
            if !CGPreflightScreenCaptureAccess() { throw NoPermissionError() }
            log("ScreenCaptureKit is not available: \(error.localizedDescription)")
            legacy = true
        }
    }

    private func shareableContent() throws -> SCShareableContent {
        let done = DispatchSemaphore(value: 0)
        var result: Result<SCShareableContent, Error> = .failure(TextError("timeout"))
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { content, error in
            if let c = content { result = .success(c) } else { result = .failure(error ?? TextError("no content")) }
            done.signal()
        }
        guard done.wait(timeout: .now() + 8) == .success else { throw TextError("timeout") }
        return try result.get()
    }

    private func filter(_ content: SCShareableContent, _ d: SCDisplay) -> SCContentFilter {
        let ids = Set(ScreenLock.shared.windowIDs.value)
        return SCContentFilter(display: d, excludingWindows: content.windows.filter { ids.contains($0.windowID) })
    }

    private func startStream(_ d: Display, fps: Int) throws {
        let generation = ScreenLock.shared.generation.value
        let content = try shareableContent()
        guard let sd = content.displays.first(where: { $0.displayID == d.id }) else { throw TextError("display \(d.id) was not found") }
        let c = SCStreamConfiguration()
        c.width = width
        c.height = height
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        c.pixelFormat = bgra ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.colorSpaceName = CGColorSpace.sRGB
        if !bgra { c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2 }
        c.showsCursor = false
        c.queueDepth = 6
        let s = SCStream(filter: filter(content, sd), configuration: c, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        s.startCapture { e in failure = e; done.signal() }
        guard done.wait(timeout: .now() + 8) == .success else { throw TextError("timeout") }
        if let f = failure { throw f }
        stream = s
        streamDisplay = sd
        startedAt = now()
        ScreenLock.shared.hiddenGeneration.value = generation
    }

    func refreshFilter() {
        let generation = ScreenLock.shared.generation.value
        guard generation != ScreenLock.shared.hiddenGeneration.value else { return }
        if let s = stream, let d = streamDisplay {
            guard let content = try? shareableContent() else { return }
            let done = DispatchSemaphore(value: 0)
            var failure: Error?
            s.updateContentFilter(filter(content, d)) { e in failure = e; done.signal() }
            _ = done.wait(timeout: .now() + 3)
            if let f = failure { log("capture filter: \(f.localizedDescription)"); return }
        }
        ScreenLock.shared.hiddenGeneration.value = generation
    }

    private func stopStream() {
        guard let s = stream else { return }
        stream = nil
        streamDisplay = nil
        let done = DispatchSemaphore(value: 0)
        s.stopCapture { _ in done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }

    func stop() {
        stopStream()
        broken.value = false
        lock.locked { latest = nil; fresh = false }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let image = CMSampleBufferGetImageBuffer(sampleBuffer),
              let info = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        lock.locked { latest = image; fresh = true }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("capture stopped: \(error.localizedDescription)")
        broken.value = true
    }

    func grab() -> (image: CVPixelBuffer, changed: Bool)? {
        if legacy { snapshot() }
        let r: (CVPixelBuffer, Bool)? = lock.locked {
            guard let l = latest else { return nil }
            defer { fresh = false }
            return (l, fresh)
        }
        if r == nil && !legacy && now() - startedAt > 4 {
            log("ScreenCaptureKit sends no frames, using snapshots")
            stopStream()
            ScreenCapturer.legacyOnly = true
            legacy = true
        }
        return r
    }

    private typealias CreateImage = @convention(c) (CGDirectDisplayID) -> Unmanaged<CGImage>?
    private static let createImage: CreateImage? = {
        guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGDisplayCreateImage") else { return nil }
        return unsafeBitCast(p, to: CreateImage.self)
    }()

    private func snapshot() {
        guard let d = display, let image = ScreenCapturer.createImage?(d.id)?.takeRetainedValue() else { return }
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess, let b = buffer else { return }
        CVPixelBufferLockBaseAddress(b, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(b), width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.interpolationQuality = .medium
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(b, [])
        let old = lock.locked { latest }
        if let o = old, same(o, b) { return }
        lock.locked { latest = b; fresh = true }
    }

    private func same(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Bool {
        withBits(a) { x, sx in
            withBits(b) { y, sy in (0..<height).allSatisfy { memcmp(x + $0 * sx, y + $0 * sy, width * 4) == 0 } }
        }
    }
}

func withBits<T>(_ b: CVPixelBuffer, _ body: (UnsafeMutablePointer<UInt8>, Int) -> T) -> T {
    CVPixelBufferLockBaseAddress(b, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    return body(CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRow(b))
}

final class JpegTiles {
    private var previous: CVPixelBuffer?

    func reset() { previous = nil }

    func message(_ image: CVPixelBuffer, id: UInt32, quality: Int) -> Data? {
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        var rects: [CGRect] = []
        if let p = previous, CVPixelBufferGetWidth(p) == w, CVPixelBufferGetHeight(p) == h { rects = changes(p, image, w, h) }
        else { rects = [CGRect(x: 0, y: 0, width: w, height: h)] }
        if rects.isEmpty { return nil }
        previous = image
        let parts: [(CGRect, Data)] = withBits(image) { bits, stride in
            rects.compactMap { r in
                let x = Int(r.minX), y = Int(r.minY), rw = Int(r.width), rh = Int(r.height)
                var tight = Data(capacity: rw * rh * 4)
                for row in y..<(y + rh) { tight.append(bits + row * stride + x * 4, count: rw * 4) }
                guard let provider = CGDataProvider(data: tight as CFData),
                      let cg = CGImage(width: rw, height: rh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rw * 4,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
                let out = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
                CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100] as CFDictionary)
                return CGImageDestinationFinalize(dest) ? (r, out as Data) : nil
            }
        }
        var m = Writer(Msg.frame, reserve: 1 << 16).u32(id).u16(w).u16(h).u16(parts.count)
        for (r, jpeg) in parts {
            m = m.u16(Int(r.minX)).u16(Int(r.minY)).u16(Int(r.width)).u16(Int(r.height)).u32(UInt32(jpeg.count)).raw(jpeg)
        }
        return m.data
    }

    private func changes(_ a: CVPixelBuffer, _ b: CVPixelBuffer, _ w: Int, _ h: Int) -> [CGRect] {
        let tile = 64
        var rects: [CGRect] = [], dirty = 0
        withBits(a) { pa, sa in
            withBits(b) { pb, sb in
                for y in stride(from: 0, to: h, by: tile) {
                    let y1 = min(y + tile, h)
                    var start = -1
                    for x in stride(from: 0, through: w + tile - 1, by: tile) {
                        var differs = false
                        if x < w {
                            let n = min(tile, w - x) * 4
                            differs = (y..<y1).contains { memcmp(pa + $0 * sa + x * 4, pb + $0 * sb + x * 4, n) != 0 }
                        }
                        if differs { dirty += 1; if start < 0 { start = x } }
                        else if start >= 0 {
                            rects.append(CGRect(x: start, y: y, width: min(x, w) - start, height: y1 - y))
                            start = -1
                        }
                    }
                }
            }
        }
        let total = ((w + tile - 1) / tile) * ((h + tile - 1) / tile)
        return dirty > total * 55 / 100 ? [CGRect(x: 0, y: 0, width: w, height: h)] : rects
    }
}

struct CursorState: Equatable {
    var x = -1, y = -1
    var shape: UInt8 = 255
    var visible = false
}

final class CursorShape {
    let value = Atomic<UInt8>(0)
    private var timer: Timer?
    private var known: [(size: NSSize, image: Data, shape: UInt8)] = []

    func start() {
        DispatchQueue.main.async {
            let list: [(NSCursor, UInt8)] = [
                (.arrow, 0), (.iBeam, 1), (.pointingHand, 2), (.crosshair, 4), (.resizeLeftRight, 5), (.resizeLeft, 5), (.resizeRight, 5),
                (.resizeUpDown, 6), (.resizeUp, 6), (.resizeDown, 6), (.openHand, 9), (.closedHand, 9), (.operationNotAllowed, 10),
            ]
            self.known = list.compactMap { c, s in c.image.tiffRepresentation.map { (c.image.size, $0, s) } }
            self.timer = commonTimer(0.12) { [weak self] in self?.poll() }
        }
    }

    func stop() { DispatchQueue.main.async { self.timer?.invalidate(); self.timer = nil } }

    private func poll() {
        guard let image = NSCursor.currentSystem?.image else { return }
        let same = known.filter { $0.size == image.size }
        guard !same.isEmpty, let data = image.tiffRepresentation else { value.value = 0; return }
        value.value = same.first { $0.image == data }?.shape ?? 0
    }

    func state(on d: Display, frameWidth w: Int, frameHeight h: Int) -> CursorState {
        let p = InputInjector.shared.position
        let x = Int((p.x - d.bounds.minX) * Double(w) / d.bounds.width), y = Int((p.y - d.bounds.minY) * Double(h) / d.bounds.height)
        return CursorState(x: min(max(x, 0), w - 1), y: min(max(y, 0), h - 1), shape: value.value, visible: d.bounds.contains(p))
    }
}
