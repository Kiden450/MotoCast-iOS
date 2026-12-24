import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo

/// Codificador H.264 por hardware mediante VideoToolbox.
/// Emite unidades de acceso Annex-B (`00 00 00 01`) con SPS/PPS antepuestos en cada IDR,
/// compatible directamente con el decodificador embebido EasyConn/CarbitLink de la moto.
public final class HardwareH264Encoder {
    public var onEncodedFrame: ((Data, Bool) -> Void)?
    public var onInvalidated: ((OSStatus) -> Void)?

    private var session: VTCompressionSession?
    private let lock = NSLock()
    private var currentWidth: Int = 0
    private var currentHeight: Int = 0
    private var currentFPS: Int = 0
    private var currentBitrate: Int = 0
    private var currentUseBaseline: Bool = false
    private var forceNextIDR = true
    private var spsData: Data?
    private var ppsData: Data?
    private var frameCounter: Int64 = 0
    private var lastEncodeDurationMs: Double = 0
    private var totalEncodedBytes: Int64 = 0
    private var totalEncodedFrames: Int64 = 0
    private var encodeStartTimes: [CFTimeInterval] = []

    private static let annexBStartCode = Data([0x00, 0x00, 0x00, 0x01])

    public init() {}

    deinit {
        invalidate()
    }

    public var isConfigured: Bool {
        lock.lock()
        defer { lock.unlock() }
        return session != nil
    }

    public var averageFrameBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalEncodedFrames > 0 ? Int(totalEncodedBytes / totalEncodedFrames) : 0
    }

    public var recentEncodeMs: Double {
        lock.lock()
        defer { lock.unlock() }
        return lastEncodeDurationMs
    }

    public func configure(width: Int, height: Int, fps: Int, bitrateBps: Int, useBaselineProfile: Bool = false) -> Bool {
        let alignedW = max(64, width & ~0x0F)
        let alignedH = max(64, height & ~0x0F)
        let safeFPS = max(5, min(60, fps))
        let safeBitrate = max(600_000, min(10_000_000, bitrateBps))

        lock.lock()
        defer { lock.unlock() }

        if session != nil,
           alignedW == currentWidth,
           alignedH == currentHeight,
           safeFPS == currentFPS,
           safeBitrate == currentBitrate,
           useBaselineProfile == currentUseBaseline {
            return true
        }

        invalidateLocked()

        var newSession: VTCompressionSession?
        let refCon = Unmanaged.passUnretained(self).toOpaque()
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(alignedW),
            height: Int32(alignedH),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: alignedW,
                kCVPixelBufferHeightKey as String: alignedH
            ] as CFDictionary,
            compressedDataAllocator: nil,
            outputCallback: HardwareH264Encoder.compressionCallback,
            refcon: refCon,
            compressionSessionOut: &newSession
        )

        guard status == noErr, let created = newSession else {
            return false
        }

        // Perfil compatible con decodificadores TFT embebidos (sin B-frames, cero lookahead, GOP corto)
        let profileLevel = useBaselineProfile
            ? kVTProfileLevel_H264_Baseline_AutoLevel
            : kVTProfileLevel_H264_Main_AutoLevel
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ProfileLevel, value: profileLevel)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 5 as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 0.25 as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: safeFPS as CFNumber)
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_AverageBitRate, value: safeBitrate as CFNumber)

        // Margen amplio (2.5x) para que los keyframes IDR sean nítidos y sin macrobloques
        let bytesPerSec = max(250_000, (safeBitrate * 5) / 16)
        let dataRateLimits: [CFNumber] = [bytesPerSec as CFNumber, 1 as CFNumber]
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_DataRateLimits, value: dataRateLimits as CFArray)

        let prepareStatus = VTCompressionSessionPrepareToEncodeFrames(created)
        guard prepareStatus == noErr else {
            VTCompressionSessionInvalidate(created)
            return false
        }

        self.session = created
        self.currentWidth = alignedW
        self.currentHeight = alignedH
        self.currentFPS = safeFPS
        self.currentBitrate = safeBitrate
        self.currentUseBaseline = useBaselineProfile
        self.forceNextIDR = true
        self.spsData = nil
        self.ppsData = nil
        self.totalEncodedBytes = 0
        self.totalEncodedFrames = 0
        self.encodeStartTimes.removeAll()
        return true
    }

    public func requestKeyframe() {
        lock.lock()
        forceNextIDR = true
        lock.unlock()
    }

    @discardableResult
    public func encode(pixelBuffer: CVPixelBuffer, presentationTime: CMTime? = nil) -> OSStatus {
        lock.lock()
        guard let activeSession = session else {
            lock.unlock()
            return kVTInvalidSessionErr
        }
        let shouldForceIDR = forceNextIDR
        forceNextIDR = false
        let fps = max(1, currentFPS)
        let pts = presentationTime ?? CMTime(value: frameCounter, timescale: Int32(fps))
        frameCounter += 1
        encodeStartTimes.append(CFAbsoluteTimeGetCurrent())
        if encodeStartTimes.count > 16 {
            encodeStartTimes.removeFirst()
        }
        lock.unlock()

        var frameProps: [CFString: Any]?
        if shouldForceIDR {
            frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!]
        }

        let duration = CMTime(value: 1, timescale: Int32(fps))
        var infoFlags = VTEncodeInfoFlags()
        let status = VTCompressionSessionEncodeFrame(
            activeSession,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: frameProps as CFDictionary?,
            sourceFrameRefcon: nil,
            infoFlagsOut: &infoFlags
        )

        if status == kVTInvalidSessionErr || status == kVTVideoEncoderMalfunctionErr || status == -12911 {
            invalidate()
            onInvalidated?(status)
        }
        return status
    }

    public func invalidate() {
        lock.lock()
        invalidateLocked()
        lock.unlock()
    }

    private func invalidateLocked() {
        if let active = session {
            VTCompressionSessionInvalidate(active)
            session = nil
        }
        spsData = nil
        ppsData = nil
        currentWidth = 0
        currentHeight = 0
    }

    private static let compressionCallback: VTCompressionOutputCallback = { outputCallbackRefCon, _, status, _, sampleBuffer in
        guard status == noErr, let refCon = outputCallbackRefCon, let sampleBuffer = sampleBuffer else {
            if let refCon = outputCallbackRefCon, status == kVTInvalidSessionErr || status == -12911 {
                let encoder = Unmanaged<HardwareH264Encoder>.fromOpaque(refCon).takeUnretainedValue()
                encoder.onInvalidated?(status)
            }
            return
        }

        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let encoder = Unmanaged<HardwareH264Encoder>.fromOpaque(refCon).takeUnretainedValue()
        encoder.handleSampleBuffer(sampleBuffer)
    }

    private func handleSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        var isKeyframe = false
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first {
            let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            isKeyframe = !notSync
        }

        if isKeyframe, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            extractSPSPPS(from: formatDesc)
        }

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        )
        guard status == kCMBlockBufferNoErr, let basePtr = dataPointer, totalLength > 4 else { return }

        var output = Data(capacity: totalLength + 128)

        if isKeyframe {
            lock.lock()
            let sps = spsData
            let pps = ppsData
            lock.unlock()
            if let sps = sps, let pps = pps {
                output.append(Self.annexBStartCode)
                output.append(sps)
                output.append(Self.annexBStartCode)
                output.append(pps)
            }
        }

        var offset = 0
        let rawBytes = UnsafeRawPointer(basePtr).assumingMemoryBound(to: UInt8.self)
        while offset + 4 <= totalLength {
            let naluLen =
                (Int(rawBytes[offset]) << 24) |
                (Int(rawBytes[offset + 1]) << 16) |
                (Int(rawBytes[offset + 2]) << 8) |
                Int(rawBytes[offset + 3])
            offset += 4
            guard naluLen > 0, offset + naluLen <= totalLength else { break }
            output.append(Self.annexBStartCode)
            output.append(rawBytes.advanced(by: offset), count: naluLen)
            offset += naluLen
        }

        if !output.isEmpty {
            lock.lock()
            totalEncodedBytes += Int64(output.count)
            totalEncodedFrames += 1
            if !encodeStartTimes.isEmpty {
                let started = encodeStartTimes.removeFirst()
                lastEncodeDurationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000.0
            }
            lock.unlock()
            onEncodedFrame?(output, isKeyframe)
        }
    }

    private func extractSPSPPS(from formatDesc: CMFormatDescription) {
        var spsPtr: UnsafePointer<UInt8>?
        var spsSize: Int = 0
        var spsCount: Int = 0
        var ppsPtr: UnsafePointer<UInt8>?
        var ppsSize: Int = 0
        var ppsCount: Int = 0

        let spsStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDesc,
            parameterSetIndex: 0,
            parameterSetPointerOut: &spsPtr,
            parameterSetSizeOut: &spsSize,
            parameterSetCountOut: &spsCount,
            nalUnitHeaderLengthOut: nil
        )
        let ppsStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDesc,
            parameterSetIndex: 1,
            parameterSetPointerOut: &ppsPtr,
            parameterSetSizeOut: &ppsSize,
            parameterSetCountOut: &ppsCount,
            nalUnitHeaderLengthOut: nil
        )

        guard spsStatus == noErr, ppsStatus == noErr,
              let sps = spsPtr, let pps = ppsPtr,
              spsSize > 0, ppsSize > 0 else {
            return
        }

        lock.lock()
        spsData = Data(bytes: sps, count: spsSize)
        ppsData = Data(bytes: pps, count: ppsSize)
        lock.unlock()
    }
}
