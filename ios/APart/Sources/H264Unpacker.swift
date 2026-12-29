import Foundation
import CoreMedia
import VideoToolbox

enum VideoCodec: String, CaseIterable, Identifiable {
    case h264, hevc, av1
    var id: String { rawValue }

    var title: String {
        switch self {
        case .h264: "H.264"
        case .hevc: "H.265"
        case .av1: "AV1"
        }
    }

    var detail: String {
        switch self {
        case .h264: L(.codecH264Note)
        case .hevc: L(.codecHevcNote)
        case .av1: L(.codecAv1Note)
        }
    }

    var hardwareDecode: Bool {
        switch self {
        case .h264: true
        case .hevc: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        case .av1: VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        }
    }

    var softwareOnly: Bool { self == .av1 && !hardwareDecode }

    var supportedOnDevice: Bool { self == .hevc ? hardwareDecode : true }

    static var deviceSupported: [VideoCodec] { allCases.filter(\.supportedOnDevice) }

    init?(wire: UInt8) {
        switch wire {
        case 0: self = .h264
        case 1: self = .hevc
        case 2: self = .av1
        default: return nil
        }
    }
}

protocol VideoUnpacker: AnyObject {
    func sampleBuffer(from data: Data, width: Int, height: Int) -> CMSampleBuffer?
}

func makeVideoUnpacker(_ codec: VideoCodec) -> VideoUnpacker {
    switch codec {
    case .h264: H264Unpacker()
    case .hevc: HEVCUnpacker()
    case .av1: AV1Unpacker()
    }
}

private func makeSample(_ payload: Data, format: CMFormatDescription) -> CMSampleBuffer? {
    var block: CMBlockBuffer?
    let count = payload.count
    guard count > 0,
          CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: count,
                                             blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                             offsetToData: 0, dataLength: count, flags: 0,
                                             blockBufferOut: &block) == noErr, let block else { return nil }
    let copied = payload.withUnsafeBytes { raw -> OSStatus in
        CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: count)
    }
    guard copied == noErr else { return nil }

    var sample: CMSampleBuffer?
    var sizes = [count]
    guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                    sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                    sampleSizeEntryCount: 1, sampleSizeArray: &sizes,
                                    sampleBufferOut: &sample) == noErr, let sample else { return nil }

    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
       CFArrayGetCount(attachments) > 0 {
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(dict,
                             Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
    return sample
}

private func splitAnnexB(_ data: Data) -> [Data] {
    let b = [UInt8](data)
    var starts: [Int] = []
    var i = 0
    while i + 2 < b.count {
        if b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1 {
            starts.append(i + 3)
            i += 3
        } else {
            i += 1
        }
    }
    var out: [Data] = []
    for (k, s) in starts.enumerated() {
        var e = k + 1 < starts.count ? starts[k + 1] - 3 : b.count
        while e > s && b[e - 1] == 0 { e -= 1 }
        if e > s { out.append(Data(b[s..<e])) }
    }
    return out
}

private func appendLengthPrefixed(_ nal: Data, to payload: inout Data) {
    var len = UInt32(nal.count).bigEndian
    withUnsafeBytes(of: &len) { payload.append(contentsOf: $0) }
    payload.append(nal)
}

private func withParameterSets<R>(_ sets: [Data], _ body: ([UnsafePointer<UInt8>], [Int]) -> R) -> R {
    var copies = sets.map { [UInt8]($0) }
    var pointers: [UnsafePointer<UInt8>] = []
    func nest(_ i: Int) -> R {
        if i == copies.count { return body(pointers, copies.map(\.count)) }
        return copies[i].withUnsafeBufferPointer { buf in
            pointers.append(buf.baseAddress!)
            return nest(i + 1)
        }
    }
    defer { copies.removeAll() }
    return nest(0)
}

final class H264Unpacker: VideoUnpacker {
    private var sps: Data?, pps: Data?
    private var format: CMVideoFormatDescription?

    func sampleBuffer(from data: Data, width: Int, height: Int) -> CMSampleBuffer? {
        var payload = Data()
        var changed = false
        for nal in splitAnnexB(data) {
            guard let first = nal.first else { continue }
            switch first & 0x1F {
            case 7: if sps != nal { sps = nal; changed = true }
            case 8: if pps != nal { pps = nal; changed = true }
            case 9: continue
            default: appendLengthPrefixed(nal, to: &payload)
            }
        }
        if changed || format == nil, let sps, let pps {
            var fd: CMVideoFormatDescription?
            let st = withParameterSets([sps, pps]) { ptrs, sizes in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fd)
            }
            if st == noErr, let fd { format = fd }
        }
        guard let format else { return nil }
        return makeSample(payload, format: format)
    }
}

final class HEVCUnpacker: VideoUnpacker {
    private var vps: Data?, sps: Data?, pps: Data?
    private var format: CMVideoFormatDescription?

    func sampleBuffer(from data: Data, width: Int, height: Int) -> CMSampleBuffer? {
        var payload = Data()
        var changed = false
        for nal in splitAnnexB(data) {
            guard let first = nal.first else { continue }
            switch (first >> 1) & 0x3F {
            case 32: if vps != nal { vps = nal; changed = true }
            case 33: if sps != nal { sps = nal; changed = true }
            case 34: if pps != nal { pps = nal; changed = true }
            case 35: continue
            default: appendLengthPrefixed(nal, to: &payload)
            }
        }
        if changed || format == nil, let vps, let sps, let pps {
            var fd: CMVideoFormatDescription?
            let st = withParameterSets([vps, sps, pps]) { ptrs, sizes in
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 3, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fd)
            }
            if st == noErr, let fd { format = fd }
        }
        guard let format else { return nil }
        return makeSample(payload, format: format)
    }
}

final class AV1Unpacker: VideoUnpacker {
    private var seqHeader: Data?
    private var format: CMVideoFormatDescription?
    private var size = (0, 0)

    func sampleBuffer(from data: Data, width: Int, height: Int) -> CMSampleBuffer? {
        let b = [UInt8](data)
        var payload = Data()
        var i = 0
        while i < b.count {
            let header = b[i]
            let type = (header >> 3) & 0x0F
            let hasExt = (header >> 2) & 1 == 1
            let hasSize = (header >> 1) & 1 == 1
            var p = i + 1 + (hasExt ? 1 : 0)
            var obuSize = 0
            if hasSize {
                var shift = 0
                while p < b.count {
                    let byte = Int(b[p]); p += 1
                    obuSize |= (byte & 0x7F) << shift
                    shift += 7
                    if byte & 0x80 == 0 || shift > 56 { break }
                }
            } else {
                obuSize = b.count - p
            }
            let end = min(b.count, p + obuSize)
            guard end >= p else { break }
            let obu = Data(b[i..<end])
            switch type {
            case 2:
                break
            case 1:
                if seqHeader != obu {
                    seqHeader = obu
                    format = nil
                }
                payload.append(obu)
            default:
                payload.append(obu)
            }
            i = end
        }
        if size != (width, height) { size = (width, height); format = nil }
        if format == nil, let seqHeader { format = Self.makeFormat(seqHeaderOBU: seqHeader, width: width, height: height) }
        guard let format else { return nil }
        return makeSample(payload, format: format)
    }

    private static func makeFormat(seqHeaderOBU: Data, width: Int, height: Int) -> CMVideoFormatDescription? {
        let cfg = AV1SequenceInfo(obu: [UInt8](seqHeaderOBU)) ?? AV1SequenceInfo.fallback
        let byte1: Int = (cfg.profile << 5) | cfg.level
        var byte2: Int = cfg.tier << 7
        byte2 |= cfg.highBitdepth << 6
        byte2 |= cfg.twelveBit << 5
        byte2 |= cfg.monochrome << 4
        byte2 |= cfg.subX << 3
        byte2 |= cfg.subY << 2
        byte2 |= cfg.chromaPos
        let header: [UInt8] = [0x81, UInt8(truncatingIfNeeded: byte1), UInt8(truncatingIfNeeded: byte2), 0x00]
        var av1C = Data(header)
        av1C.append(seqHeaderOBU)
        let atoms: [CFString: Any] = ["av1C" as CFString: av1C as CFData]
        let ext: [CFString: Any] = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: atoms as CFDictionary]
        var fd: CMVideoFormatDescription?
        let st = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_AV1,
                                                width: Int32(width), height: Int32(height),
                                                extensions: ext as CFDictionary, formatDescriptionOut: &fd)
        return st == noErr ? fd : nil
    }
}

private struct AV1SequenceInfo {
    var profile = 0, level = 8, tier = 0
    var highBitdepth = 0, twelveBit = 0, monochrome = 0, subX = 1, subY = 1, chromaPos = 0

    static let fallback = AV1SequenceInfo()

    private struct Bits {
        let b: [UInt8]
        var pos: Int
        var overflow = false
        mutating func f(_ n: Int) -> Int {
            var v = 0
            for _ in 0..<n {
                guard pos >> 3 < b.count else { overflow = true; return v }
                let bit = (Int(b[pos >> 3]) >> (7 - (pos & 7))) & 1
                v = v << 1 | bit
                pos += 1
            }
            return v
        }
        mutating func uvlc() -> Int {
            var lz = 0
            while f(1) == 0 && !overflow { lz += 1; if lz >= 32 { return 0 } }
            return lz == 0 ? 0 : f(lz) + (1 << lz) - 1
        }
    }

    init() {}

    init?(obu: [UInt8]) {
        guard let first = obu.first else { return nil }
        let hasExt = (first >> 2) & 1 == 1
        let hasSize = (first >> 1) & 1 == 1
        var p = 1 + (hasExt ? 1 : 0)
        if hasSize { while p < obu.count && obu[p] & 0x80 != 0 { p += 1 }; p += 1 }
        guard p < obu.count else { return nil }
        var r = Bits(b: obu, pos: p * 8)

        profile = r.f(3)
        _ = r.f(1)
        let reduced = r.f(1) == 1
        if reduced {
            level = r.f(5)
        } else {
            var decoderModelInfo = 0, bufferDelayLen = 0
            if r.f(1) == 1 {
                _ = r.f(32); _ = r.f(32)
                if r.f(1) == 1 { _ = r.uvlc() }
                decoderModelInfo = r.f(1)
                if decoderModelInfo == 1 {
                    bufferDelayLen = r.f(5) + 1
                    _ = r.f(32); _ = r.f(5); _ = r.f(5)
                }
            }
            let initialDisplayDelay = r.f(1)
            let ops = r.f(5) + 1
            for i in 0..<ops {
                _ = r.f(12)
                let lvl = r.f(5)
                var t = 0
                if lvl > 7 { t = r.f(1) }
                if decoderModelInfo == 1 && r.f(1) == 1 { _ = r.f(bufferDelayLen); _ = r.f(bufferDelayLen); _ = r.f(1) }
                if initialDisplayDelay == 1 && r.f(1) == 1 { _ = r.f(4) }
                if i == 0 { level = lvl; tier = t }
            }
        }
        let wBits = r.f(4) + 1, hBits = r.f(4) + 1
        _ = r.f(wBits); _ = r.f(hBits)
        if !reduced && r.f(1) == 1 { _ = r.f(4); _ = r.f(3) }
        _ = r.f(1); _ = r.f(1); _ = r.f(1)
        if !reduced {
            _ = r.f(1); _ = r.f(1); _ = r.f(1); _ = r.f(1)
            let orderHint = r.f(1)
            if orderHint == 1 { _ = r.f(1); _ = r.f(1) }
            var forceSCT = 2
            if r.f(1) == 0 { forceSCT = r.f(1) }
            if forceSCT > 0 && r.f(1) == 0 { _ = r.f(1) }
            if orderHint == 1 { _ = r.f(3) }
        }
        _ = r.f(1); _ = r.f(1); _ = r.f(1)

        highBitdepth = r.f(1)
        if profile == 2 && highBitdepth == 1 { twelveBit = r.f(1) }
        monochrome = profile == 1 ? 0 : r.f(1)
        var cp = 2, tc = 2, mc = 2
        if r.f(1) == 1 { cp = r.f(8); tc = r.f(8); mc = r.f(8) }
        if monochrome == 1 {
            subX = 1; subY = 1; chromaPos = 0
        } else if cp == 1 && tc == 13 && mc == 0 {
            subX = 0; subY = 0
        } else {
            _ = r.f(1)
            if profile == 0 { subX = 1; subY = 1 }
            else if profile == 1 { subX = 0; subY = 0 }
            else if highBitdepth == 1 && twelveBit == 1 {
                subX = r.f(1)
                subY = subX == 1 ? r.f(1) : 0
            } else { subX = 1; subY = 0 }
            if subX == 1 && subY == 1 { chromaPos = r.f(2) }
        }
        if r.overflow { return nil }
    }
}
