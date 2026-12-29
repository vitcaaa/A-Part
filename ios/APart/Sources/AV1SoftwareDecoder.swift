import Foundation
import CoreMedia
import CoreVideo

final class AV1SoftwareDecoder {
    private var ctx: OpaquePointer?
    private var pool: CVPixelBufferPool?
    private var poolSize = (0, 0)
    private var frameIndex: Int64 = 0

    private(set) var lastError: Int32 = 0

    init?() {
        var s = Dav1dSettings()
        dav1d_default_settings(&s)
        s.n_threads = Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 1)))
        s.max_frame_delay = 1
        guard dav1d_open(&ctx, &s) == 0, ctx != nil else { return nil }
    }

    deinit {
        if ctx != nil { dav1d_close(&ctx) }
    }

    func decode(_ data: Data) -> CMSampleBuffer? {
        guard let ctx, !data.isEmpty else { return nil }
        var input = Dav1dData()
        guard let dst = dav1d_data_create(&input, data.count) else { return nil }
        data.copyBytes(to: dst, count: data.count)
        defer { dav1d_data_unref(&input) }

        var output: CMSampleBuffer?
        let again = -Int32(EAGAIN)
        var attempts = 0
        repeat {
            let res = dav1d_send_data(ctx, &input)
            if res < 0 && res != again { lastError = res; return output }
            while let s = takePicture() { output = s }
            attempts += 1
        } while input.sz > 0 && attempts < 32
        return output
    }

    private func takePicture() -> CMSampleBuffer? {
        guard let ctx else { return nil }
        var pic = Dav1dPicture()
        let res = dav1d_get_picture(ctx, &pic)
        guard res == 0 else {
            if res != -Int32(EAGAIN) { lastError = res }
            return nil
        }
        defer { dav1d_picture_unref(&pic) }
        lastError = 0
        guard let pb = makePixelBuffer(pic) else { return nil }
        return makeSample(pb)
    }

    private func makePixelBuffer(_ pic: Dav1dPicture) -> CVPixelBuffer? {
        let w = Int(pic.p.w), h = Int(pic.p.h)
        guard pic.p.bpc == 8, pic.p.layout == DAV1D_PIXEL_LAYOUT_I420, w > 0, h > 0,
              let ySrc = pic.data.0, let uSrc = pic.data.1, let vSrc = pic.data.2 else { return nil }

        if pool == nil || poolSize != (w, h) {
            let attrs: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey: w,
                kCVPixelBufferHeightKey: h,
                kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]() as CFDictionary,
            ]
            pool = nil
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
            poolSize = (w, h)
        }
        guard let pool else { return nil }
        var pbOut: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pbOut) == kCVReturnSuccess,
              let pb = pbOut else { return nil }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let yDst = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
              let uvDst = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return nil }
        let yDstStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let uvDstStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let ySrcStride = pic.stride.0, cSrcStride = pic.stride.1

        for row in 0..<h {
            memcpy(yDst + row * yDstStride, ySrc + row * ySrcStride, w)
        }
        let cw = (w + 1) / 2, ch = (h + 1) / 2
        let u = uSrc.assumingMemoryBound(to: UInt8.self)
        let v = vSrc.assumingMemoryBound(to: UInt8.self)
        let uv = uvDst.assumingMemoryBound(to: UInt8.self)
        for row in 0..<ch {
            let us = u + row * cSrcStride
            let vs = v + row * cSrcStride
            let d = uv + row * uvDstStride
            for x in 0..<cw {
                d[2 * x] = us[x]
                d[2 * x + 1] = vs[x]
            }
        }
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        return pb
    }

    private func makeSample(_ pb: CVPixelBuffer) -> CMSampleBuffer? {
        var fd: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb,
                                                           formatDescriptionOut: &fd) == noErr, let fd else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: CMTime(value: frameIndex, timescale: 30),
                                        decodeTimeStamp: .invalid)
        frameIndex += 1
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb,
                                                       formatDescription: fd, sampleTiming: &timing,
                                                       sampleBufferOut: &sb) == noErr, let sb else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }
}
