import XCTest
import CoreMedia
import CoreVideo
@testable import APart

final class AV1SoftwareDecoderTests: XCTestCase {
    private let points = [(10, 10), (320, 180), (100, 600), (200, 300), (359, 639)]
    private let expectedY: [[UInt8]] = [
        [24, 204, 109, 155, 229],
        [32, 164, 116, 115, 189],
        [39, 171, 76, 122, 197],
    ]
    private let expectedUV: [[(UInt8, UInt8)]] = [
        [(125, 135), (57, 141), (190, 173), (108, 174), (130, 117)],
        [(121, 152), (79, 48), (185, 191), (129, 81), (152, 23)],
        [(117, 169), (75, 67), (208, 96), (125, 98), (148, 40)],
    ]

    private func loadUnits() throws -> [Data] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "av1_sample", withExtension: "bin"))
        let all = try Data(contentsOf: url)
        var units: [Data] = []
        var p = all.startIndex
        while p + 4 <= all.endIndex {
            let len = all[p..<p + 4].reduce(0) { $0 << 8 | Int($1) }
            p += 4
            units.append(all.subdata(in: p..<p + len))
            p += len
        }
        return units
    }

    func testDecodesRealStreamPixelExact() throws {
        let units = try loadUnits()
        XCTAssertEqual(units.count, 3)
        let decoder = try XCTUnwrap(AV1SoftwareDecoder())

        for (i, unit) in units.enumerated() {
            let sample = try XCTUnwrap(decoder.decode(unit), "кадр \(i) не декодировался (ошибка \(decoder.lastError))")
            XCTAssertTrue(CMSampleBufferIsValid(sample))
            let pb = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
            XCTAssertEqual(CVPixelBufferGetWidth(pb), 640)
            XCTAssertEqual(CVPixelBufferGetHeight(pb), 360)
            XCTAssertEqual(CVPixelBufferGetPixelFormatType(pb), kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)

            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            let y = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
            let uv = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.assumingMemoryBound(to: UInt8.self)
            let ys = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
            let uvs = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
            for (k, (r, c)) in points.enumerated() {
                XCTAssertEqual(y[r * ys + c], expectedY[i][k], "Y кадр \(i) точка \(r),\(c)")
                XCTAssertEqual(uv[(r / 2) * uvs + (c / 2) * 2], expectedUV[i][k].0, "U кадр \(i) точка \(r),\(c)")
                XCTAssertEqual(uv[(r / 2) * uvs + (c / 2) * 2 + 1], expectedUV[i][k].1, "V кадр \(i) точка \(r),\(c)")
            }
            let fd = try XCTUnwrap(CMSampleBufferGetFormatDescription(sample))
            XCTAssertEqual(CMFormatDescriptionGetMediaType(fd), kCMMediaType_Video)
        }
    }

    func testStartWithoutKeyframeRecovers() throws {
        let units = try loadUnits()
        let decoder = try XCTUnwrap(AV1SoftwareDecoder())
        XCTAssertNil(decoder.decode(units[2]))
        XCTAssertNotNil(decoder.decode(units[0]))
        XCTAssertNotNil(decoder.decode(units[1]))
    }

    func testSoftwarePathOnlyWithoutHardware() {
        XCTAssertEqual(VideoCodec.av1.softwareOnly, !VideoCodec.av1.hardwareDecode)
        XCTAssertFalse(VideoCodec.h264.softwareOnly)
        XCTAssertFalse(VideoCodec.hevc.softwareOnly)
        XCTAssertTrue(VideoCodec.deviceSupported.contains(.av1))
        XCTAssertTrue(VideoCodec.deviceSupported.contains(.h264))
    }
}
