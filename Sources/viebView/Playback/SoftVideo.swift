import CVideo
import CoreMedia
import CoreVideo
import Foundation

/// Decodes what the hardware doesn't: older formats, and television's interlaced pictures, which come out as whole ones
/// (one for each half, so movement stays as smooth as it was on air). Used from one thread at a time.
final class SoftVideo: NSObject, @unchecked Sendable {
    struct Frame { let buffer: CVPixelBuffer, pts: Double, duration: Double }

    private let handle: OpaquePointer
    private var pool: CVPixelBufferPool?
    private var poolShape: (Int, Int, OSType) = (0, 0, 0)
    private var tags: CFDictionary?
    private var tagsFor: [Int32] = []
    /// Which jump its last packet belonged to: after another one it starts afresh.
    var generation = -1

    /// How bright an HDR film was made to be, as the file says. The pictures themselves don't carry it.
    private let light: [CFString: Any]

    init?(_ demuxer: Demuxer, stream: Int, fields: Bool, format: VideoFormat? = nil) {
        guard let handle = gf_video_open(demuxer.pointer, Int32(stream), fields) else { return nil }
        self.handle = handle
        light = (format?.extensions ?? [:]).filter { $0.key == kCMFormatDescriptionExtension_MasteringDisplayColorVolume || $0.key == kCMFormatDescriptionExtension_ContentLightLevelInfo }
    }
    deinit { gf_video_close(handle) }

    static func can(_ codec: String) -> Bool { gf_video_can(codec) }

    func decode(_ sample: CMSampleBuffer) -> [Frame] {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return [] }
        var length = 0, bytes: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &bytes) == noErr, let bytes else { return [] }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds, dts = CMSampleBufferGetDecodeTimeStamp(sample), duration = CMSampleBufferGetDuration(sample).seconds
        return bytes.withMemoryRebound(to: UInt8.self, capacity: length) { raw in
            decode(raw, length, pts: pts, dts: dts.isValid ? dts.seconds : .nan, duration: duration.isFinite ? duration : 0)
        }
    }
    func decode(_ data: UnsafePointer<UInt8>, _ size: Int, pts: Double, dts: Double, duration: Double) -> [Frame] {
        var frames: [Frame] = []
        // Full: some pictures have to come out first.
        for _ in 0..<8 {
            let sent = gf_video_send(handle, data, Int32(size), pts, dts, duration)
            frames += receive()
            if sent != Int32(GF_AGAIN) { break }
        }
        return frames
    }
    /// What it still holds back.
    func drain() -> [Frame] { _ = gf_video_send(handle, nil, 0, .nan, .nan, 0); return receive() }
    func flush() { gf_video_flush(handle) }

    private func receive() -> [Frame] {
        var frames: [Frame] = [], picture = GFPicture()
        while gf_video_receive(handle, &picture) == Int32(GF_OK) {
            guard !picture.pts.isNaN, let buffer = buffer(for: picture) else { continue }
            frames.append(Frame(buffer: buffer, pts: picture.pts, duration: picture.duration))
        }
        return frames
    }

    private func buffer(for p: GFPicture) -> CVPixelBuffer? {
        guard p.bits >= 8, p.bits <= 16, p.width > 0, p.height > 0 else { return nil }
        let deep = p.bits > 8, full = p.fullRange != 0
        // How the colour is made smaller, as near to the film's as there is a kind for.
        let small: (x: Int32, y: Int32) = p.chromaX == 0 ? (0, 0) : p.chromaY == 0 ? (1, 0) : (1, 1)
        let kind: OSType = switch (small.x, small.y, deep) {
        case (0, _, false): full ? kCVPixelFormatType_444YpCbCr8BiPlanarFullRange : kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange
        case (1, 0, false): full ? kCVPixelFormatType_422YpCbCr8BiPlanarFullRange : kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange
        case (_, _, false): full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        case (0, _, true): full ? kCVPixelFormatType_444YpCbCr10BiPlanarFullRange : kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange
        case (1, 0, true): full ? kCVPixelFormatType_422YpCbCr10BiPlanarFullRange : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        default: full ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        let shape = (Int(p.width), Int(p.height), kind)
        if pool == nil || poolShape != shape {
            let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kind, kCVPixelBufferWidthKey: shape.0, kCVPixelBufferHeightKey: shape.1,
                                               kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true]
            var new: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &new)
            pool = new; poolShape = shape
        }
        var made: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        var p = p
        gf_video_copy(&p, luma.assumingMemoryBound(to: UInt8.self), Int32(CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)),
                      chroma.assumingMemoryBound(to: UInt8.self), Int32(CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)), small.x, small.y)
        let key = [p.primaries, p.transfer, p.matrix, p.width, p.height, Int32(p.sampleAspect * 1000)]
        if tags == nil || tagsFor != key {
            tags = Colours.tags(primaries: p.primaries, transfer: p.transfer, matrix: p.matrix, width: Int(p.width), height: Int(p.height), sampleAspect: p.sampleAspect).merging(light) { own, _ in own } as CFDictionary
            tagsFor = key
        }
        if let tags { CVBufferSetAttachments(buffer, tags, .shouldPropagate) }
        return buffer
    }
}

/// What a film's numbers for its colours mean. Where it doesn't say (most older files don't), as every other player takes it:
/// high definition is Rec. 709, anything smaller the television standard of its size. Left open, small films came out with
/// high definition's colours: reds a little orange, greens a little off.
enum Colours {
    static func tags(primaries: Int32, transfer: Int32, matrix: Int32, width: Int, height: Int, sampleAspect: Double) -> [CFString: Any] {
        var ext: [CFString: Any] = [:]
        let isSmall = width < 1280 && height <= 576, isPAL = height == 576 || height == 288
        ext[kCMFormatDescriptionExtension_ColorPrimaries] = switch primaries {
        case 1: kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        case 4, 6, 7: kCMFormatDescriptionColorPrimaries_SMPTE_C
        case 5: kCMFormatDescriptionColorPrimaries_EBU_3213
        case 9: kCMFormatDescriptionColorPrimaries_ITU_R_2020
        case 11: kCMFormatDescriptionColorPrimaries_DCI_P3
        case 12: kCMFormatDescriptionColorPrimaries_P3_D65
        default: matrix == 9 || matrix == 10 ? kCMFormatDescriptionColorPrimaries_ITU_R_2020 : !isSmall ? kCMFormatDescriptionColorPrimaries_ITU_R_709_2 : isPAL ? kCMFormatDescriptionColorPrimaries_EBU_3213 : kCMFormatDescriptionColorPrimaries_SMPTE_C
        }
        switch transfer {
        case 16: ext[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
        case 18: ext[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
        case 7: ext[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_SMPTE_240M_1995
        case 8: ext[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_Linear
        case 13: ext[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_sRGB
        case 17: ext[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_SMPTE_ST_428_1
        default: ext[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_ITU_R_709_2
        }
        switch matrix {
        case 1: ext[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        case 4, 5, 6: ext[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4
        case 7: ext[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_SMPTE_240M_1995
        case 9, 10: ext[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
        // Said to be red, green and blue, or something the system has no name for: left alone.
        case 0, 8, 11...: break
        default: ext[kCMFormatDescriptionExtension_YCbCrMatrix] = primaries == 9 ? kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 : isSmall ? kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4 : kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        }
        if sampleAspect > 0, abs(sampleAspect - 1) > 0.002 {
            let r = fraction(sampleAspect)
            ext[kCMFormatDescriptionExtension_PixelAspectRatio] = [kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: r.0, kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: r.1]
        }
        return ext
    }

    static func fraction(_ x: Double) -> (Int, Int) {
        for d in 1...1000 { let n = (x * Double(d)).rounded(); if abs(n / Double(d) - x) < 0.00005 { return (Int(n), d) } }
        return (Int((x * 1000).rounded()), 1000)
    }
}
