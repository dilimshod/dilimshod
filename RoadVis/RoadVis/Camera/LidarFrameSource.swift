import ARKit
import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import UIKit
import simd

/// Depth of one ARKit frame, copied out of the `ARDepthData` buffers (so the `ARFrame` is released at once).
/// `depth` is row-major metres, `confidence` the ARConfidenceLevel raw values (0 low, 1 medium, 2 high), both
/// `width × height` (typically 256 × 192, sensor orientation). `mapping` converts the upright normalized image
/// coordinates of the detector boxes into depth pixels.
struct LidarDepthFrame: Sendable {
    let depth: [Float]
    let confidence: [UInt8]
    let width: Int
    let height: Int
    let mapping: DepthMapMapping
    /// Clockwise rotation from the sensor orientation to the upright image (portrait: 90).
    let rotationDegrees: Int
}

/// One converted ARKit frame: upright BGRA picture (same format as `CameraService` frames) plus its depth.
struct LidarFrame: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer
    /// `ARFrame.timestamp` (system uptime clock), seconds.
    let timestamp: TimeInterval
    let depth: LidarDepthFrame?
    /// Horizontal field of view of the long image side from the camera intrinsics, degrees.
    let horizontalFieldOfView: Double?
}

/// Frame source for the LiDAR depth mode: an `ARSession` (world tracking + `.sceneDepth`) that delivers upright
/// BGRA frames with the LiDAR depth and confidence maps to the recognition worker.
///
/// - Only on devices with LiDAR (`isSupported`); the app hides the feature elsewhere.
/// - ARKit owns the camera exclusively: `CameraService` must be stopped before `start()` (the pipeline waits until
///   it no longer runs) and started again only after `stop()` (`isHoldingCamera` covers the hand-over time).
/// - `ARFrame.capturedImage` is YUV 420f in the sensor (landscape-right) orientation, typically 1920 × 1440 (4:3).
///   It is rotated upright for the current interface orientation and converted to BGRA with Core Image into buffers
///   from a reusable `CVPixelBufferPool`, on the private delegate queue, at most `maxFramesPerSecond` and only when
///   the worker would accept the frame (`frameGate`) — the other frames are returned to ARKit immediately (holding
///   `ARFrame`s stalls the session).
/// - A 30 fps video format is chosen when available (less heat than 60 fps). No AVFoundation video stabilization
///   exists in this mode.
///
/// Threading: `start()` / `stop()` / `setInterfaceOrientation(_:)` are called on the main thread; frames, state and
/// errors are delivered on the private `lidar.frames` queue. Shared state is lock-protected.
final class LidarFrameSource: NSObject, @unchecked Sendable {
    /// True on iPhone / iPad models with a LiDAR scanner (ARKit scene depth).
    static var isSupported: Bool {
        ARWorldTrackingConfiguration.isSupported && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    }

    /// Upper bound of converted frames per second (the worker processes ≤ 15 fps).
    static let maxFramesPerSecond: Double = 15
    /// After `stop()` the camera is treated as busy for this long (ARKit releases it asynchronously).
    static let releaseGraceSeconds: TimeInterval = 0.6

    /// The session (also shown by `LidarPreviewView`).
    let session = ARSession()

    private let delegateQueue = DispatchQueue(label: "lidar.frames", qos: .userInitiated)
    private let ciContext = CIContext(options: [CIContextOption.cacheIntermediates: false])
    private let colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    // MARK: Delegate-queue state
    private var pool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0
    private var lastConvertedTimestamp: TimeInterval = -.infinity

    // MARK: Lock-protected state
    private let lock = NSLock()
    private var storedFrameHandler: ((LidarFrame) -> Void)?
    private var storedFrameGate: (() -> Bool)?
    private var storedStateHandler: (@Sendable (_ isRunning: Bool, _ isInterrupted: Bool) -> Void)?
    private var storedErrorHandler: (@Sendable (String) -> Void)?
    private var storedRotation = 90
    private var storedIsRunning = false
    private var storedIsInterrupted = false
    private var storedStoppedAt: TimeInterval = -.infinity
    private var storedFieldOfView: Double = CameraService.fallbackFieldOfView

    override init() {
        super.init()
        session.delegate = self
        session.delegateQueue = delegateQueue
    }

    // MARK: - Public state

    /// Called on the `lidar.frames` queue with every converted frame.
    var frameHandler: ((LidarFrame) -> Void)? {
        get { withLock { storedFrameHandler } }
        set { withLock { storedFrameHandler = newValue } }
    }

    /// Asked (on the `lidar.frames` queue) before a frame is converted; false skips it (worker busy / inactive).
    var frameGate: (() -> Bool)? {
        get { withLock { storedFrameGate } }
        set { withLock { storedFrameGate = newValue } }
    }

    /// Running / interrupted changes (any queue).
    var stateHandler: (@Sendable (_ isRunning: Bool, _ isInterrupted: Bool) -> Void)? {
        get { withLock { storedStateHandler } }
        set { withLock { storedStateHandler = newValue } }
    }

    /// The session failed (localized message, any queue). The session is stopped.
    var errorHandler: (@Sendable (String) -> Void)? {
        get { withLock { storedErrorHandler } }
        set { withLock { storedErrorHandler = newValue } }
    }

    /// True between `start()` and `stop()` (or a failure).
    var isRunning: Bool { withLock { storedIsRunning } }

    var isInterrupted: Bool { withLock { storedIsInterrupted } }

    /// True while ARKit may still hold the camera (running, or stopped less than `releaseGraceSeconds` ago).
    var isHoldingCamera: Bool {
        withLock {
            storedIsRunning || ProcessInfo.processInfo.systemUptime - storedStoppedAt < Self.releaseGraceSeconds
        }
    }

    /// Horizontal field of view of the last frame (long image side), degrees.
    var horizontalFieldOfView: Double { withLock { storedFieldOfView } }

    /// Interface orientation the frames are rotated for (call on the main thread when it changes).
    func setInterfaceOrientation(_ orientation: UIInterfaceOrientation) {
        let degrees: Int
        switch orientation {
        case .landscapeRight: degrees = 0
        case .landscapeLeft: degrees = 180
        case .portraitUpsideDown: degrees = 270
        case .portrait, .unknown: degrees = 90
        @unknown default: degrees = 90
        }
        withLock { storedRotation = degrees }
    }

    // MARK: - Start / stop (main thread)

    /// Runs the session (world tracking + scene depth, 30 fps format when available).
    func start() {
        guard Self.isSupported else {
            errorHandler?(L("lidar.err.unsupported"))
            return
        }
        let configuration = ARWorldTrackingConfiguration()
        configuration.frameSemantics = [.sceneDepth]
        if let format = Self.preferredVideoFormat() {
            configuration.videoFormat = format
        }
        configuration.planeDetection = []
        configuration.environmentTexturing = .none
        configuration.isLightEstimationEnabled = false
        configuration.isAutoFocusEnabled = true
        withLock {
            storedIsRunning = true
            storedIsInterrupted = false
        }
        delegateQueue.async { [weak self] in self?.lastConvertedTimestamp = -.infinity }
        session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        notifyState()
    }

    /// Pauses the session (releases the camera). Harmless when not running.
    func stop() {
        let wasRunning: Bool = withLock {
            let running = storedIsRunning
            if running { storedStoppedAt = ProcessInfo.processInfo.systemUptime }
            storedIsRunning = false
            storedIsInterrupted = false
            return running
        }
        session.pause()
        if wasRunning { notifyState() }
    }

    /// 30 fps back wide-angle format, preferring 1920 × 1440 (never 4K); nil = ARKit's default.
    private static func preferredVideoFormat() -> ARConfiguration.VideoFormat? {
        let candidates = ARWorldTrackingConfiguration.supportedVideoFormats.filter { format in
            format.framesPerSecond == 30 && format.captureDevicePosition == .back
                && format.captureDeviceType == .builtInWideAngleCamera && format.imageResolution.width <= 1920
        }
        if let exact = candidates.first(where: { $0.imageResolution.width == 1920 && $0.imageResolution.height == 1440 }) {
            return exact
        }
        return candidates.max { a, b in
            a.imageResolution.width * a.imageResolution.height < b.imageResolution.width * b.imageResolution.height
        }
    }

    // MARK: - Conversion (delegate queue)

    private func handle(_ frame: ARFrame) {
        let (handler, gate, rotation) = withLock { (storedFrameHandler, storedFrameGate, storedRotation) }
        let timestamp: TimeInterval = frame.timestamp
        guard let handler,
              timestamp - lastConvertedTimestamp >= (1 / Self.maxFramesPerSecond) * 0.9,
              gate?() ?? true else { return }
        lastConvertedTimestamp = timestamp

        let fov = Self.horizontalFieldOfView(of: frame.camera)
        if let fov { withLock { storedFieldOfView = fov } }
        guard let upright = makeUprightBGRA(frame.capturedImage, rotation: rotation) else { return }
        let depthData: ARDepthData? = frame.sceneDepth
        let depth = depthData.flatMap { Self.copyDepth($0, rotation: rotation) }
        handler(LidarFrame(pixelBuffer: upright, timestamp: timestamp, depth: depth, horizontalFieldOfView: fov))
    }

    /// Rotates the YUV captured image upright and converts it to BGRA into a pooled buffer.
    private func makeUprightBGRA(_ captured: CVPixelBuffer, rotation: Int) -> CVPixelBuffer? {
        let size = DepthMapMapping.uprightSize(sensorWidth: CVPixelBufferGetWidth(captured),
                                               sensorHeight: CVPixelBufferGetHeight(captured),
                                               clockwiseDegrees: rotation)
        guard size.width > 0, size.height > 0, let pool = pixelBufferPool(width: size.width, height: size.height) else {
            return nil
        }
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &output) == kCVReturnSuccess,
              let buffer = output else { return nil }
        var image = CIImage(cvPixelBuffer: captured).oriented(Self.orientation(forRotation: rotation))
        let extent = image.extent
        if extent.origin.x != 0 || extent.origin.y != 0 {
            image = image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        }
        ciContext.render(image, to: buffer,
                         bounds: CGRect(x: 0, y: 0, width: CGFloat(size.width), height: CGFloat(size.height)),
                         colorSpace: colorSpace)
        return buffer
    }

    private func pixelBufferPool(width: Int, height: Int) -> CVPixelBufferPool? {
        if let pool, poolWidth == width, poolHeight == height { return pool }
        let bufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let poolAttributes: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: 3]
        var created: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttributes as CFDictionary,
                                             bufferAttributes as CFDictionary, &created)
        guard status == kCVReturnSuccess, let created else { return nil }
        pool = created
        poolWidth = width
        poolHeight = height
        return created
    }

    /// Core Image orientation that rotates the sensor image clockwise by `rotation` degrees.
    static func orientation(forRotation rotation: Int) -> CGImagePropertyOrientation {
        switch DepthMapMapping.normalizedRotation(rotation) {
        case 90: return .right
        case 180: return .down
        case 270: return .left
        default: return .up
        }
    }

    /// FOV of the long image side from the intrinsics: 2·atan(w / 2fx).
    static func horizontalFieldOfView(of camera: ARCamera) -> Double? {
        let fx = Double(camera.intrinsics.columns.0.x)
        let width = Double(max(camera.imageResolution.width, camera.imageResolution.height))
        guard fx > 1, width > 1 else { return nil }
        let degrees: Double = 2 * atan(width / (2 * fx)) * 180 / .pi
        return degrees.isFinite && degrees > 10 && degrees < 170 ? degrees : nil
    }

    /// Copies the Float32 depth map and the UInt8 confidence map (missing confidence → all "low" → not used).
    static func copyDepth(_ data: ARDepthData, rotation: Int) -> LidarDepthFrame? {
        let map: CVPixelBuffer = data.depthMap
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32 else { return nil }
        let width = CVPixelBufferGetWidth(map), height = CVPixelBufferGetHeight(map)
        guard width > 0, height > 0 else { return nil }
        var depth = [Float](repeating: 0, count: width * height)
        guard CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else { return nil }
        if let base = CVPixelBufferGetBaseAddress(map) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(map)
            depth.withUnsafeMutableBytes { destination in
                guard let target = destination.baseAddress else { return }
                for row in 0..<height {
                    memcpy(target.advanced(by: row * width * MemoryLayout<Float>.size),
                           base.advanced(by: row * bytesPerRow), width * MemoryLayout<Float>.size)
                }
            }
        }
        _ = CVPixelBufferUnlockBaseAddress(map, .readOnly)

        var confidence = [UInt8](repeating: 0, count: width * height)
        if let confidenceMap: CVPixelBuffer = data.confidenceMap,
           CVPixelBufferGetPixelFormatType(confidenceMap) == kCVPixelFormatType_OneComponent8,
           CVPixelBufferGetWidth(confidenceMap) == width, CVPixelBufferGetHeight(confidenceMap) == height,
           CVPixelBufferLockBaseAddress(confidenceMap, .readOnly) == kCVReturnSuccess {
            if let base = CVPixelBufferGetBaseAddress(confidenceMap) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(confidenceMap)
                confidence.withUnsafeMutableBytes { destination in
                    guard let target = destination.baseAddress else { return }
                    for row in 0..<height {
                        memcpy(target.advanced(by: row * width), base.advanced(by: row * bytesPerRow), width)
                    }
                }
            }
            _ = CVPixelBufferUnlockBaseAddress(confidenceMap, .readOnly)
        }
        let mapping = DepthMapMapping.rotation(clockwiseDegrees: rotation, depthWidth: width, depthHeight: height)
        return LidarDepthFrame(depth: depth, confidence: confidence, width: width, height: height, mapping: mapping,
                               rotationDegrees: DepthMapMapping.normalizedRotation(rotation))
    }

    // MARK: - Helpers

    private func notifyState() {
        let (handler, running, interrupted) = withLock { (storedStateHandler, storedIsRunning, storedIsInterrupted) }
        handler?(running, interrupted)
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

// MARK: - ARSessionDelegate (called on `delegateQueue`)

extension LidarFrameSource: ARSessionDelegate {
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        handle(frame)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        let message = error.localizedDescription
        let handler: (@Sendable (String) -> Void)? = withLock {
            if storedIsRunning { storedStoppedAt = ProcessInfo.processInfo.systemUptime }
            storedIsRunning = false
            storedIsInterrupted = false
            return storedErrorHandler
        }
        notifyState()
        handler?(message)
    }

    func sessionWasInterrupted(_ session: ARSession) {
        withLock { storedIsInterrupted = true }
        notifyState()
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        withLock { storedIsInterrupted = false }
        notifyState()
    }
}
