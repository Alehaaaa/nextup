#if os(iOS)
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Libmpv
import NextupKit
import OpenGLES
import UIKit

/// The OpenGL ES library, for mpv to look its functions up in.
private let openGLESLibrary = dlopen("/System/Library/Frameworks/OpenGLES.framework/OpenGLES", RTLD_LAZY)

/// Draws mpv's frames into pixel buffers and shows them on an `AVSampleBufferDisplayLayer`, the layer
/// Picture in Picture and the system video pipeline work with.
///
/// Two ways to draw, through mpv's render API:
/// - `gpu`: OpenGL ES into IOSurface-backed buffers, with VideoToolbox frames handed over without a copy.
///   Full quality, HDR tone-mapped. Used while the app is on screen.
/// - `cpu`: mpv's software renderer, with no GPU work at all, which iOS doesn't allow in the background.
///   Used while Picture in Picture is up, where the picture is small anyway.
///
/// All drawing happens on one serial queue; mpv's update callback only schedules it.
final class MPVRenderer: @unchecked Sendable {
    enum Mode: String { case gpu, cpu }

    let displayLayer = AVSampleBufferDisplayLayer()
    private(set) var isReady = false

    private let mpv: OpaquePointer
    private let queue = DispatchQueue(label: "app.nextup.mpv-render", qos: .userInteractive)
    private let videoRenderer: AVSampleBufferVideoRenderer
    private let timebase: CMTimebase?
    private let screenDimension: Int
    private let pendingLock = NSLock()
    private var pending = false

    // Owned by `queue`.
    private var context: OpaquePointer?
    private var mode: Mode = .gpu
    private var suspended = false
    private var gl: EAGLContext?
    private var textureCache: CVOpenGLESTextureCache?
    private var framebuffer: GLuint = 0
    private var pool: CVPixelBufferPool?
    private var poolSize = (width: 0, height: 0)
    private var format: CMVideoFormatDescription?

    /// Call on the main thread, after `mpv_initialize`.
    @MainActor
    init(mpv: OpaquePointer) {
        self.mpv = mpv
        let bounds = UIScreen.main.nativeBounds
        screenDimension = Int(max(bounds.width, bounds.height))
        var timebase: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase)
        self.timebase = timebase
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
        if let timebase {
            CMTimebaseSetTime(timebase, time: .zero)
            CMTimebaseSetRate(timebase, rate: 0)
            displayLayer.controlTimebase = timebase
        }
        videoRenderer = displayLayer.sampleBufferRenderer
        isReady = queue.sync { createContext(.gpu) || createContext(.cpu) }
    }

    // MARK: Called from the main thread

    /// Keeps the layer's clock in step with mpv, so Picture in Picture shows the right time.
    func sync(position: Double, rate: Double) {
        guard let timebase else { return }
        if abs(CMTimebaseGetTime(timebase).seconds - position) > 0.5 {
            CMTimebaseSetTime(timebase, time: CMTime(seconds: position, preferredTimescale: 600))
        }
        if CMTimebaseGetRate(timebase) != rate { CMTimebaseSetRate(timebase, rate: rate) }
    }

    /// Switches between GPU and CPU drawing. Waits until the switch is done, so no GPU work is left
    /// running when the app goes to the background.
    func setMode(_ newMode: Mode) {
        queue.sync {
            guard newMode != mode, context != nil else { return }
            let video = string("vid")
            let previous = mode
            freeContext()
            mpv_set_property_string(mpv, "hwdec", newMode == .gpu ? "videotoolbox" : "videotoolbox-copy")
            if !createContext(newMode) { _ = createContext(previous) }
            // The video output went away with the old context; select the track again to bring it back.
            if let video, video != "no" {
                mpv_set_property_string(mpv, "vid", "no")
                mpv_set_property_string(mpv, "vid", video)
            }
            Log.info("mpv draws on the \(mode.rawValue)", "mpv")
        }
    }

    /// Stops drawing (in the background without Picture in Picture), finishing any GPU work first.
    func suspend(_ value: Bool) {
        queue.sync {
            suspended = value
            if value, mode == .gpu, let gl, EAGLContext.setCurrent(gl) { glFinish() }
        }
    }

    func destroy() {
        queue.sync {
            freeContext()
            pool = nil
            textureCache = nil
            gl = nil
        }
        videoRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    // MARK: Render queue

    private func createContext(_ mode: Mode) -> Bool {
        var created: OpaquePointer?
        let result: Int32
        switch mode {
        case .gpu:
            if gl == nil { gl = EAGLContext(api: .openGLES3) ?? EAGLContext(api: .openGLES2) }
            guard let gl, EAGLContext.setCurrent(gl) else { return false }
            if textureCache == nil { CVOpenGLESTextureCacheCreate(kCFAllocatorDefault, nil, gl, nil, &textureCache) }
            if framebuffer == 0 { glGenFramebuffers(1, &framebuffer) }
            var initParams = mpv_opengl_init_params(get_proc_address: { _, name in
                guard let name else { return nil }
                return dlsym(openGLESLibrary, name)
            }, get_proc_address_ctx: nil)
            result = "opengl".withCString { api in
                withUnsafeMutablePointer(to: &initParams) { initPointer in
                    var params = [
                        mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(mutating: api)),
                        mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: UnsafeMutableRawPointer(initPointer)),
                        mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                    ]
                    return mpv_render_context_create(&created, mpv, &params)
                }
            }
        case .cpu:
            result = "sw".withCString { api in
                var params = [
                    mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(mutating: api)),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                return mpv_render_context_create(&created, mpv, &params)
            }
        }
        guard result >= 0, let created else {
            Log.error("mpv \(mode.rawValue) render context: \(String(cString: mpv_error_string(result)))", "mpv")
            return false
        }
        context = created
        self.mode = mode
        mpv_render_context_set_update_callback(created, { raw in
            guard let raw else { return }
            Unmanaged<MPVRenderer>.fromOpaque(raw).takeUnretainedValue().frameReady()
        }, Unmanaged.passUnretained(self).toOpaque())
        return true
    }

    private func freeContext() {
        guard let context else { return }
        mpv_render_context_set_update_callback(context, nil, nil)
        if mode == .gpu, let gl { EAGLContext.setCurrent(gl) }
        mpv_render_context_free(context)
        self.context = nil
    }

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
        guard flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0, !suspended,
              let size = frameSize(), let buffer = pixelBuffer(size) else { return }
        let drawn = mode == .gpu ? drawGPU(context, into: buffer, size) : drawCPU(context, into: buffer, size)
        mpv_render_context_report_swap(context)
        if drawn { show(buffer) }
    }

    /// The video's display size, scaled down to the screen (or to 720p in Picture in Picture).
    private func frameSize() -> (width: Int, height: Int)? {
        var width: Int64 = 0, height: Int64 = 0
        guard mpv_get_property(mpv, "dwidth", MPV_FORMAT_INT64, &width) >= 0,
              mpv_get_property(mpv, "dheight", MPV_FORMAT_INT64, &height) >= 0,
              width > 0, height > 0 else { return nil }
        let limit = Double(mode == .cpu ? 1280 : max(1280, screenDimension))
        let scale = min(1, limit / Double(max(width, height)))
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
                kCVPixelBufferOpenGLESCompatibilityKey: true,
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &created)
            pool = created
            poolSize = size
            format = nil
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        // mpv writes sRGB; tagging the frames as video (BT.709) made the system lift the shadows.
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        return buffer
    }

    private func drawGPU(_ context: OpaquePointer, into buffer: CVPixelBuffer, _ size: (width: Int, height: Int)) -> Bool {
        guard let gl, EAGLContext.setCurrent(gl), let textureCache else { return false }
        var texture: CVOpenGLESTexture?
        let status = CVOpenGLESTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, buffer, nil, GLenum(GL_TEXTURE_2D), GL_RGBA,
            GLsizei(size.width), GLsizei(size.height), GLenum(0x80E1 /* GL_BGRA */), GLenum(GL_UNSIGNED_BYTE), 0, &texture)
        guard status == kCVReturnSuccess, let texture else { return false }
        let target = CVOpenGLESTextureGetTarget(texture)
        let name = CVOpenGLESTextureGetName(texture)
        glBindTexture(target, name)
        glTexParameteri(target, GLenum(GL_TEXTURE_MIN_FILTER), GL_LINEAR)
        glTexParameteri(target, GLenum(GL_TEXTURE_MAG_FILTER), GL_LINEAR)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), target, name, 0)
        var fbo = mpv_opengl_fbo(fbo: Int32(framebuffer), w: Int32(size.width), h: Int32(size.height), internal_format: 0)
        // mpv already draws into textures top row first, which is how pixel buffers are read;
        // flipping (meant for the on-screen framebuffer) turned the picture upside down.
        var flip: Int32 = 0
        withUnsafeMutablePointer(to: &fbo) { fboPointer in
            withUnsafeMutablePointer(to: &flip) { flipPointer in
                var params = [
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: UnsafeMutableRawPointer(fboPointer)),
                    mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: UnsafeMutableRawPointer(flipPointer)),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                _ = mpv_render_context_render(context, &params)
            }
        }
        glFinish()
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), 0)
        glBindTexture(target, 0)
        CVOpenGLESTextureCacheFlush(textureCache, 0)
        return true
    }

    private func drawCPU(_ context: OpaquePointer, into buffer: CVPixelBuffer, _ size: (width: Int, height: Int)) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        var dimensions: [Int32] = [Int32(size.width), Int32(size.height)]
        var stride = CVPixelBufferGetBytesPerRow(buffer)
        "bgr0".withCString { format in
            dimensions.withUnsafeMutableBufferPointer { dimensionsPointer in
                withUnsafeMutablePointer(to: &stride) { stridePointer in
                    var params = [
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: UnsafeMutableRawPointer(dimensionsPointer.baseAddress)),
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(mutating: format)),
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: UnsafeMutableRawPointer(stridePointer)),
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: base),
                        mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                    ]
                    _ = mpv_render_context_render(context, &params)
                }
            }
        }
        return true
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

    private func string(_ name: String) -> String? {
        guard let raw = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(raw) }
        return String(cString: raw)
    }
}
#endif
