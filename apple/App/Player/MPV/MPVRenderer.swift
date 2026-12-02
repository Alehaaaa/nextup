#if os(iOS)
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Libmpv
import NextupKit
import UIKit

/// Picture in Picture for mpv. On screen mpv draws with its own video output; while Picture in Picture
/// is up it switches to mpv's software output (`vo=libmpv`, the "sw" render API), which needs no GPU and
/// so keeps running in the background. Each frame lands in a pixel buffer shown on an
/// `AVSampleBufferDisplayLayer`, the layer the system's Picture in Picture window plays.
///
/// mpv writes the pixels in the buffer's own byte order (`bgr0` into 32BGRA), so no colour conversion
/// happens here.
final class MPVRenderer: @unchecked Sendable {
    let displayLayer = AVSampleBufferDisplayLayer()

    private let mpv: OpaquePointer
    private let queue = DispatchQueue(label: "app.nextup.mpv-pip", qos: .userInteractive)
    private let videoRenderer: AVSampleBufferVideoRenderer
    private let timebase: CMTimebase?
    private let pendingLock = NSLock()
    private var pending = false

    // Owned by `queue`.
    private var context: OpaquePointer?
    private var pool: CVPixelBufferPool?
    private var poolSize = (width: 0, height: 0)
    private var format: CMVideoFormatDescription?

    @MainActor
    init(mpv: OpaquePointer) {
        self.mpv = mpv
        var timebase: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase)
        self.timebase = timebase
        displayLayer.videoGravity = .resizeAspect
        if let timebase {
            CMTimebaseSetTime(timebase, time: .zero)
            CMTimebaseSetRate(timebase, rate: 0)
            displayLayer.controlTimebase = timebase
        }
        videoRenderer = displayLayer.sampleBufferRenderer
    }

    var isAttached: Bool { queue.sync { context != nil } }

    /// Creates the software render context; call before switching mpv to `vo=libmpv`.
    func attach() -> Bool {
        queue.sync {
            if context != nil { return true }
            var created: OpaquePointer?
            let result = "sw".withCString { api in
                var params = [
                    mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(mutating: api)),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                return mpv_render_context_create(&created, mpv, &params)
            }
            guard result >= 0, let created else {
                Log.error("mpv Picture in Picture context: \(String(cString: mpv_error_string(result)))", "mpv")
                return false
            }
            context = created
            mpv_render_context_set_update_callback(created, { raw in
                guard let raw else { return }
                Unmanaged<MPVRenderer>.fromOpaque(raw).takeUnretainedValue().frameReady()
            }, Unmanaged.passUnretained(self).toOpaque())
            return true
        }
    }

    /// Frees the software render context; call after switching mpv back to its screen output.
    func detach() {
        queue.sync {
            guard let context else { return }
            mpv_render_context_set_update_callback(context, nil, nil)
            mpv_render_context_free(context)
            self.context = nil
            pool = nil
            format = nil
        }
    }

    func destroy() {
        detach()
        videoRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    /// Keeps the layer's clock in step with mpv, so Picture in Picture shows the right time.
    func sync(position: Double, rate: Double) {
        guard let timebase else { return }
        if abs(CMTimebaseGetTime(timebase).seconds - position) > 0.5 {
            CMTimebaseSetTime(timebase, time: CMTime(seconds: position, preferredTimescale: 600))
        }
        if CMTimebaseGetRate(timebase) != rate { CMTimebaseSetRate(timebase, rate: rate) }
    }

    // MARK: Render queue

    /// From mpv's own thread: a new frame is due. Coalesces into one pass on the render queue.
    private func frameReady() {
        pendingLock.lock()
        let alreadyPending = pending
        pending = true
        pendingLock.unlock()
        guard !alreadyPending else { return }
        queue.async { [self] in
            pendingLock.lock()
            pending = false
            pendingLock.unlock()
            render()
        }
    }

    private func render() {
        guard let context else { return }
        let flags = mpv_render_context_update(context)
        guard flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0,
              let size = frameSize(), let buffer = pixelBuffer(size) else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            var dimensions: [Int32] = [Int32(size.width), Int32(size.height)]
            var stride = CVPixelBufferGetBytesPerRow(buffer)
            "bgr0".withCString { pixelFormat in
                dimensions.withUnsafeMutableBufferPointer { dimensionsPointer in
                    withUnsafeMutablePointer(to: &stride) { stridePointer in
                        var params = [
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: UnsafeMutableRawPointer(dimensionsPointer.baseAddress)),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(mutating: pixelFormat)),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: UnsafeMutableRawPointer(stridePointer)),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: base),
                            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                        ]
                        _ = mpv_render_context_render(context, &params)
                    }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        mpv_render_context_report_swap(context)
        show(buffer)
    }

    /// The video's display size, capped at 720p: the window is small.
    private func frameSize() -> (width: Int, height: Int)? {
        var width: Int64 = 0, height: Int64 = 0
        guard mpv_get_property(mpv, "dwidth", MPV_FORMAT_INT64, &width) >= 0,
              mpv_get_property(mpv, "dheight", MPV_FORMAT_INT64, &height) >= 0,
              width > 0, height > 0 else { return nil }
        let scale = min(1, 1280 / Double(max(width, height)))
        func even(_ value: Double) -> Int { max(2, Int(value / 2) * 2) }
        return (even(Double(width) * scale), even(Double(height) * scale))
    }

    private func pixelBuffer(_ size: (width: Int, height: Int)) -> CVPixelBuffer? {
        if pool == nil || poolSize != size {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: size.width,
                kCVPixelBufferHeightKey: size.height,
                kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &created)
            pool = created
            poolSize = size
            format = nil
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess else { return nil }
        return buffer
    }

    private func show(_ buffer: CVPixelBuffer) {
        if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: buffer) {
            var created: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &created)
            format = created
        }
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: timebase.map { CMTimebaseGetTime($0) } ?? .zero,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
                                                      sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample else { return }
        // mpv already paced the frame; show it now rather than at its timestamp.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if videoRenderer.status == .failed { videoRenderer.flush() }
        videoRenderer.enqueue(sample)
    }
}
#endif
