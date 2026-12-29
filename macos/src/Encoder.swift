import CoreMedia
import Foundation
import VideoToolbox

final class VideoEncoder {
    static let codecs = ["h264", "hevc"]

    let codec: String, name: String
    var index: UInt8 { UInt8(VideoEncoder.codecs.firstIndex(of: codec)!) }
    private let session: VTCompressionSession

    static let available: [String] = codecs.filter { $0 == "h264" || (try? VideoEncoder($0, width: 1280, height: 720, fps: 30, kbps: 4000)) != nil }

    init(_ codec: String, width: Int, height: Int, fps: Int, kbps: Int) throws {
        let hevc = codec == "hevc"
        let spec: [CFString: Any] = hevc ? [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
                                         : [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true]
        var s: VTCompressionSession?
        let rc = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                            codecType: hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
                                            encoderSpecification: spec as CFDictionary, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard rc == noErr, let session = s else { throw TextError("VTCompressionSessionCreate \(rc)") }
        self.session = session
        self.codec = codec
        func set(_ key: CFString, _ value: Any) { VTSessionSetProperty(session, key: key, value: value as CFTypeRef) }
        set(kVTCompressionPropertyKey_RealTime, true)
        set(kVTCompressionPropertyKey_AllowFrameReordering, false)
        set(kVTCompressionPropertyKey_ProfileLevel, hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_AverageBitRate, kbps * 1000)
        set(kVTCompressionPropertyKey_DataRateLimits, [Double(kbps) * 1000 / 8 * 1.5, 1.0])
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 36000)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 3600)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        let ready = VTCompressionSessionPrepareToEncodeFrames(session)
        guard ready == noErr else { VTCompressionSessionInvalidate(session); throw TextError("VTCompressionSessionPrepareToEncodeFrames \(ready)") }
        var id: CFTypeRef?
        VTSessionCopyProperty(session, key: kVTCompressionPropertyKey_EncoderID, allocator: nil, valueOut: &id)
        name = (id as? String) ?? "VideoToolbox"
    }

    deinit { VTCompressionSessionInvalidate(session) }

    func encode(_ image: CVPixelBuffer, forceKey: Bool) -> [(data: Data, key: Bool)]? {
        let time = CMTime(value: Int64(now() * 90000), timescale: 90000)
        let options = forceKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let lock = NSLock()
        var samples: [CMSampleBuffer] = [], failed = false
        let rc = VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: time, duration: .invalid,
                                                 frameProperties: options, infoFlagsOut: nil) { status, _, sample in
            lock.locked { if status != noErr { failed = true } else if let s = sample { samples.append(s) } }
        }
        guard rc == noErr, VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) == noErr else { return nil }
        return lock.locked { failed ? nil : samples.compactMap(annexB) }
    }

    private func annexB(_ s: CMSampleBuffer) -> (data: Data, key: Bool)? {
        guard let block = CMSampleBufferGetDataBuffer(s), let format = CMSampleBufferGetFormatDescription(s) else { return nil }
        let attachment = (CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: false) as? [[CFString: Any]])?.first
        let key = !((attachment?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        let start: [UInt8] = [0, 0, 0, 1]
        let length = CMBlockBufferGetDataLength(block)
        var out = Data(capacity: length + 256)
        if key {
            var count = 1, i = 0
            while i < count {
                var p: UnsafePointer<UInt8>?, size = 0
                let rc = codec == "hevc"
                    ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &size,
                                                                         parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                    : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &size,
                                                                         parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                guard rc == noErr, let set = p else { return nil }
                out.append(contentsOf: start)
                out.append(set, count: size)
                i += 1
            }
        }
        var bytes = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes) == noErr else { return nil }
        var p = 0
        while p + 4 <= length {
            let n = Int(bytes[p]) << 24 | Int(bytes[p + 1]) << 16 | Int(bytes[p + 2]) << 8 | Int(bytes[p + 3])
            p += 4
            guard n > 0, p + n <= length else { return nil }
            out.append(contentsOf: start)
            out.append(contentsOf: bytes[p..<(p + n)])
            p += n
        }
        return out.isEmpty ? nil : (out, key)
    }
}
