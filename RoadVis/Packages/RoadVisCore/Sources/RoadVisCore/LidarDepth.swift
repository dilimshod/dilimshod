import Foundation

// LiDAR depth (iPhone Pro, ARKit `sceneDepth`) — the platform-independent part.
//
// Physics this code is designed around (also stated in the UI and the README):
// - The iPhone LiDAR is a dToF sensor that is reliable to about 5 m. Depth beyond `LidarDepthSampler.validRange`
//   is ignored; fusion hands over to the monocular camera estimate between 4.5 and 6 m (`LidarFusion`).
// - Windscreen glass and IR-reflective coatings weaken or block the returns. Depth is therefore never trusted
//   blindly: only pixels of medium / high ARKit confidence count, and a box needs enough of them
//   (`LidarDepthSampler.minValidPixels`, `minValidFraction`), otherwise the monocular estimate is used.
//
// No ARKit types here: the depth map is a row-major `[Float]` (metres) with `[UInt8]` confidence
// (ARConfidenceLevel raw values: 0 low, 1 medium, 2 high), plus a `DepthMapMapping` from the upright normalized
// image coordinates the detector boxes use to depth-map pixels.

/// Where a displayed distance comes from (UI badge: "LiDAR", blend, camera estimate "≈").
public enum DistanceSource: String, Codable, Hashable, Sendable, CaseIterable {
    /// Monocular estimate from the box size (≈).
    case camera
    /// Linear blend of LiDAR and camera (LiDAR distance between `LidarFusion.lidarOnlyMaxMeters` and `blendMaxMeters`).
    case blend
    /// LiDAR depth (precise, ≤ 4.5 m).
    case lidar

    /// True for `.lidar` and `.blend`.
    public var usesLidar: Bool { self != .camera }
}

// MARK: - Mapping

/// Affine map from upright normalized image coordinates (u, v: 0…1, top-left origin — the coordinates of the
/// detector boxes) to depth-map pixel coordinates (x, y: 0…width / 0…height, pixel centres at +0.5):
/// `x = a·u + b·v + tx`, `y = c·u + d·v + ty`.
///
/// The ARKit depth map covers the same field of view as `ARFrame.capturedImage` in the sensor (landscape-right)
/// orientation; the app rotates the captured image upright by a multiple of 90°, so the map is that rotation scaled
/// to the depth size (`rotation(clockwiseDegrees:depthWidth:depthHeight:)`). The sampler assumes the map keeps
/// rectangles axis-aligned (rotations by multiples of 90° and scaling do).
public struct DepthMapMapping: Hashable, Codable, Sendable {
    public var a: Double
    public var b: Double
    public var c: Double
    public var d: Double
    public var tx: Double
    public var ty: Double

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    /// Depth-map pixel coordinates of an upright normalized image point.
    public func depthPoint(u: Double, v: Double) -> (x: Double, y: Double) {
        (a * u + b * v + tx, c * u + d * v + ty)
    }

    /// 0, 90, 180 or 270 for any multiple of 90° (other values snap to the nearest multiple).
    public static func normalizedRotation(_ degrees: Int) -> Int {
        let snapped = Int((Double(degrees) / 90).rounded()) * 90
        return ((snapped % 360) + 360) % 360
    }

    /// Mapping for an upright image that is the sensor image rotated clockwise by `clockwiseDegrees`
    /// (portrait interface: 90; landscape-right: 0; landscape-left: 180; portrait upside down: 270).
    ///
    /// Sensor normalized point (sx, sy) of an upright point (u, v): 0° → (u, v); 90° → (v, 1 − u);
    /// 180° → (1 − u, 1 − v); 270° → (1 − v, u). Depth pixel = (sx · width, sy · height).
    public static func rotation(clockwiseDegrees: Int, depthWidth: Int, depthHeight: Int) -> DepthMapMapping {
        let w = Double(max(0, depthWidth)), h = Double(max(0, depthHeight))
        switch normalizedRotation(clockwiseDegrees) {
        case 90: return DepthMapMapping(a: 0, b: w, c: -h, d: 0, tx: 0, ty: h)
        case 180: return DepthMapMapping(a: -w, b: 0, c: 0, d: -h, tx: w, ty: h)
        case 270: return DepthMapMapping(a: 0, b: -w, c: h, d: 0, tx: w, ty: 0)
        default: return DepthMapMapping(a: w, b: 0, c: 0, d: h, tx: 0, ty: 0)
        }
    }

    /// Size of the upright image for a sensor-oriented image of the given size (sides swap for 90° / 270°).
    public static func uprightSize(sensorWidth: Int, sensorHeight: Int, clockwiseDegrees: Int) -> (width: Int, height: Int) {
        let rotation = normalizedRotation(clockwiseDegrees)
        return rotation == 90 || rotation == 270 ? (sensorHeight, sensorWidth) : (sensorWidth, sensorHeight)
    }
}

// MARK: - Sampler

/// LiDAR distance to one detected object.
public struct LidarDistance: Hashable, Sendable {
    /// 25th percentile of the valid depths in the sampled region (the nearest surface of the object), metres.
    public var meters: Double
    /// Valid pixels ÷ pixels of the sampled region (0…1).
    public var validFraction: Double
    /// Interquartile range (75th − 25th percentile) of the valid depths, metres (small = a flat rear / torso).
    public var spread: Double
    /// Number of valid pixels.
    public var validCount: Int

    public init(meters: Double, validFraction: Double, spread: Double, validCount: Int) {
        self.meters = meters
        self.validFraction = validFraction
        self.spread = spread
        self.validCount = validCount
    }
}

/// Part of a detection box that is sampled for depth (fractions of the box width / height).
public enum LidarSampleRegion: Hashable, Sendable {
    /// Car / truck / bus / motorcycle rear: middle 50 % of the width, 25–75 % of the height (skips the road under
    /// the car, the sky / background around the roof and the neighbouring lanes at the sides).
    case vehicleRear
    /// Person: the torso (30–70 % of the width, 20–55 % of the height) — not the head, legs or the gap between them.
    case torso

    public var xRange: ClosedRange<Double> {
        switch self {
        case .vehicleRear: return 0.25...0.75
        case .torso: return 0.3...0.7
        }
    }

    public var yRange: ClosedRange<Double> {
        switch self {
        case .vehicleRear: return 0.25...0.75
        case .torso: return 0.2...0.55
        }
    }

    /// Region for an object class; nil for classes whose distance is not shown (lights, signs, other).
    public static func forKind(_ kind: VehicleKind) -> LidarSampleRegion? {
        switch kind {
        case .person: return .torso
        case .car, .truck, .bus, .motorcycle, .bicycle: return .vehicleRear
        case .trafficLight, .stopSign, .other: return nil
        }
    }
}

/// Robust LiDAR distance of a detection box from the depth + confidence maps.
public enum LidarDepthSampler {
    /// ARKit confidence `.medium` (raw 1) or `.high` (raw 2) is required.
    public static let minConfidence: UInt8 = 1
    /// Depths outside this range are ignored, metres (the sensor is reliable only to ≈ 5 m).
    public static let validRange: ClosedRange<Float> = 0.2...6
    /// Fewer valid pixels than this → nil (fall back to the camera estimate).
    public static let minValidPixels = 12
    /// A smaller valid share of the region than this → nil (windscreen reflections, IR-blocking coating, sky).
    public static let minValidFraction = 0.15
    /// Percentile reported as the distance (nearest surface of the object, not the background through a window).
    public static let percentile = 0.25

    /// LiDAR distance of `box` (upright normalized image coordinates), or nil when the depth is not trustworthy.
    /// `depth` and `confidence` are row-major `width × height` maps; `mapping` converts image to depth pixels.
    public static func distance(box: BBox, depth: [Float], confidence: [UInt8], width: Int, height: Int,
                                mapping: DepthMapMapping, region: LidarSampleRegion = .vehicleRear) -> LidarDistance? {
        guard width > 0, height > 0, depth.count >= width * height, confidence.count >= width * height,
              box.width > 0, box.height > 0 else { return nil }
        let u0 = min(1, max(0, box.x + box.width * region.xRange.lowerBound))
        let u1 = min(1, max(0, box.x + box.width * region.xRange.upperBound))
        let v0 = min(1, max(0, box.y + box.height * region.yRange.lowerBound))
        let v1 = min(1, max(0, box.y + box.height * region.yRange.upperBound))
        guard u1 > u0, v1 > v0 else { return nil }
        let corners = [mapping.depthPoint(u: u0, v: v0), mapping.depthPoint(u: u1, v: v0),
                       mapping.depthPoint(u: u0, v: v1), mapping.depthPoint(u: u1, v: v1)]
        let minX = corners.map(\.x).min() ?? 0, maxX = corners.map(\.x).max() ?? 0
        let minY = corners.map(\.y).min() ?? 0, maxY = corners.map(\.y).max() ?? 0
        // Pixels whose centre (i + 0.5) lies inside the mapped region.
        let xStart = max(0, Int((minX - 0.5).rounded(.up)))
        let xEnd = min(width - 1, Int((maxX - 0.5).rounded(.down)))
        let yStart = max(0, Int((minY - 0.5).rounded(.up)))
        let yEnd = min(height - 1, Int((maxY - 0.5).rounded(.down)))
        guard xEnd >= xStart, yEnd >= yStart else { return nil }
        let total = (xEnd - xStart + 1) * (yEnd - yStart + 1)
        guard total >= minValidPixels else { return nil }

        var valid: [Float] = []
        valid.reserveCapacity(total)
        depth.withUnsafeBufferPointer { depthPointer in
            confidence.withUnsafeBufferPointer { confidencePointer in
                for y in yStart...yEnd {
                    let row = y * width
                    for x in xStart...xEnd {
                        let index = row + x
                        guard confidencePointer[index] >= minConfidence else { continue }
                        let value = depthPointer[index]
                        if value.isFinite, validRange.contains(value) { valid.append(value) }
                    }
                }
            }
        }
        let fraction = Double(valid.count) / Double(total)
        guard valid.count >= minValidPixels, fraction >= minValidFraction else { return nil }
        valid.sort()
        let p25 = Double(valid[percentileIndex(percentile, count: valid.count)])
        let p75 = Double(valid[percentileIndex(0.75, count: valid.count)])
        return LidarDistance(meters: p25, validFraction: fraction, spread: max(0, p75 - p25), validCount: valid.count)
    }

    /// Index of the `p` percentile in a sorted array of `count` values (nearest rank on 0…count−1).
    static func percentileIndex(_ p: Double, count: Int) -> Int {
        guard count > 1 else { return 0 }
        return min(count - 1, max(0, Int((Double(count - 1) * p).rounded())))
    }
}

// MARK: - Fusion

/// A distance with the source it came from.
public struct FusedDistance: Hashable, Sendable {
    public var meters: Double
    public var source: DistanceSource

    public init(meters: Double, source: DistanceSource) {
        self.meters = meters
        self.source = source
    }
}

/// Combines the monocular camera distance and the LiDAR distance of each track: LiDAR alone up to 4.5 m, a linear
/// blend from 4.5 to 6 m (camera weight 0 → 1), the camera beyond; then a median over the last 5 frames per track.
///
/// The median runs within one kind of measurement: a frame without LiDAR in the middle of LiDAR frames repeats the
/// last output (up to `maxLidarDropoutFrames`, so a single unreadable depth frame does not show the camera value),
/// and a real change between camera-only and LiDAR-involved values restarts the window (so 5 m from the camera does
/// not linger for frames after LiDAR measured 1.8 m). Not thread-safe (one instance per processing queue).
public final class LidarFusion {
    /// LiDAR distance up to which LiDAR alone is used, metres.
    public static let lidarOnlyMaxMeters = 4.5
    /// LiDAR distance from which the camera alone is used, metres.
    public static let blendMaxMeters = 6.0
    /// Median window, frames.
    public static let windowSize = 5
    /// Tracks without an update for this long are forgotten, seconds.
    public static let forgetSeconds: TimeInterval = 1.5

    /// Frames without LiDAR bridged with the last LiDAR-based output before the camera value takes over.
    public static let maxLidarDropoutFrames = 3

    private var windows: [Int: [Double]] = [:]
    private var lastOutput: [Int: FusedDistance] = [:]
    private var lastSeen: [Int: TimeInterval] = [:]
    private var dropouts: [Int: Int] = [:]

    public init() {}

    public func reset() {
        windows.removeAll()
        lastOutput.removeAll()
        lastSeen.removeAll()
        dropouts.removeAll()
    }

    /// One frame's combination (no filtering). The LiDAR distance decides the zone; without LiDAR → camera; without a
    /// camera estimate → LiDAR (whatever the zone); neither → nil.
    public static func combine(cameraMeters: Double?, lidarMeters: Double?) -> FusedDistance? {
        let camera = cameraMeters.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let lidar = lidarMeters.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        guard let lidar else { return camera.map { FusedDistance(meters: $0, source: .camera) } }
        guard let camera else { return FusedDistance(meters: lidar, source: .lidar) }
        if lidar <= lidarOnlyMaxMeters { return FusedDistance(meters: lidar, source: .lidar) }
        if lidar >= blendMaxMeters { return FusedDistance(meters: camera, source: .camera) }
        let w = (lidar - lidarOnlyMaxMeters) / (blendMaxMeters - lidarOnlyMaxMeters)   // camera weight
        return FusedDistance(meters: (1 - w) * lidar + w * camera, source: .blend)
    }

    /// Combined and median-filtered distance of a track for this frame; the source is this frame's source.
    public func fuse(trackID: Int, cameraMeters: Double?, lidarMeters: Double?,
                     timestamp: TimeInterval) -> FusedDistance? {
        forgetStale(now: timestamp)
        guard let combined = Self.combine(cameraMeters: cameraMeters, lidarMeters: lidarMeters) else { return nil }
        var window = windows[trackID] ?? []
        if let previous = lastOutput[trackID], previous.source.usesLidar != combined.source.usesLidar {
            if previous.source.usesLidar, (dropouts[trackID] ?? 0) < Self.maxLidarDropoutFrames {
                // LiDAR missed this frame (reflection, box jitter): keep the LiDAR-based value for a moment.
                dropouts[trackID] = (dropouts[trackID] ?? 0) + 1
                lastSeen[trackID] = timestamp
                return previous
            }
            window.removeAll()
        }
        dropouts[trackID] = 0
        window.append(combined.meters)
        if window.count > Self.windowSize { window.removeFirst(window.count - Self.windowSize) }
        windows[trackID] = window
        lastSeen[trackID] = timestamp
        let output = FusedDistance(meters: Self.median(window), source: combined.source)
        lastOutput[trackID] = output
        return output
    }

    /// Last output of a track (for coasted tracks, which get no new measurement).
    public func last(trackID: Int) -> FusedDistance? {
        lastOutput[trackID]
    }

    /// Median (mean of the two middle values for an even count); 0 for an empty array.
    public static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    private func forgetStale(now: TimeInterval) {
        for (id, seen) in lastSeen where now - seen > Self.forgetSeconds || now < seen {
            lastSeen[id] = nil
            windows[id] = nil
            lastOutput[id] = nil
            dropouts[id] = nil
        }
    }
}

// MARK: - Monocular scale learning

/// Learns how far the monocular (box-size) distance is off for this phone mount and these vehicles: while LiDAR
/// measures a vehicle at 2–5 m, the ratio LiDAR ÷ monocular is collected per vehicle kind; the robust median of at
/// least `minSamples` ratios, clamped to `scaleRange`, corrects monocular distances beyond the LiDAR range (and in the
/// normal camera mode later, once the app has persisted it).
public struct MonocularScaleCalibrator: Hashable, Sendable {
    public static let minSamples = 15
    /// Ratios kept per kind (oldest dropped first).
    public static let maxSamples = 90
    public static let scaleRange: ClosedRange<Double> = 0.6...1.6
    /// LiDAR distances used for learning, metres (closer: boxes are often cut by the frame; farther: LiDAR fades).
    public static let lidarRange: ClosedRange<Double> = 2...5
    /// Single ratios outside this range are outliers (wrong box, reflection) and are not stored.
    public static let ratioSanityRange: ClosedRange<Double> = 0.3...3

    /// Collected ratios per kind.
    public private(set) var samples: [VehicleKind: [Double]] = [:]
    /// Scales learned in earlier sessions (used until this session has `minSamples` of its own).
    public var persisted: [VehicleKind: Double]

    public init(persisted: [VehicleKind: Double] = [:]) {
        self.persisted = persisted
    }

    /// Adds one simultaneous measurement; returns true when it was stored.
    @discardableResult
    public mutating func add(kind: VehicleKind, lidarMeters: Double, monocularMeters: Double) -> Bool {
        guard lidarMeters.isFinite, monocularMeters.isFinite, monocularMeters > 0.3,
              Self.lidarRange.contains(lidarMeters) else { return false }
        let ratio = lidarMeters / monocularMeters
        guard Self.ratioSanityRange.contains(ratio) else { return false }
        var list = samples[kind] ?? []
        list.append(ratio)
        if list.count > Self.maxSamples { list.removeFirst(list.count - Self.maxSamples) }
        samples[kind] = list
        return true
    }

    /// Number of ratios collected for `kind` in this session.
    public func sampleCount(for kind: VehicleKind) -> Int {
        samples[kind]?.count ?? 0
    }

    /// Scale learned in this session (median of ≥ `minSamples` ratios, clamped), nil before that.
    public func learnedScale(for kind: VehicleKind) -> Double? {
        guard let list = samples[kind], list.count >= Self.minSamples else { return nil }
        return Self.clamp(LidarFusion.median(list))
    }

    /// Scale to apply: this session's learned one, else the persisted one (clamped), else nil (= 1).
    public func scale(for kind: VehicleKind) -> Double? {
        if let learned = learnedScale(for: kind) { return learned }
        guard let stored = persisted[kind], stored.isFinite, stored > 0 else { return nil }
        return Self.clamp(stored)
    }

    /// Every kind with a scale (learned or persisted).
    public var scales: [VehicleKind: Double] {
        var result: [VehicleKind: Double] = [:]
        for kind in Set(samples.keys).union(persisted.keys) {
            if let value = scale(for: kind) { result[kind] = value }
        }
        return result
    }

    /// Monocular distance corrected with the scale of `kind` (unchanged without one).
    public func corrected(_ monocularMeters: Double, kind: VehicleKind) -> Double {
        monocularMeters * (scale(for: kind) ?? 1)
    }

    /// Forgets the session's ratios and the persisted scales.
    public mutating func reset() {
        samples.removeAll()
        persisted.removeAll()
    }

    static func clamp(_ value: Double) -> Double {
        min(scaleRange.upperBound, max(scaleRange.lowerBound, value))
    }

    /// Scales keyed by `VehicleKind.rawValue` (for UserDefaults).
    public static func encode(_ scales: [VehicleKind: Double]) -> [String: Double] {
        var result: [String: Double] = [:]
        for (kind, value) in scales { result[kind.rawValue] = value }
        return result
    }

    /// Inverse of `encode` (unknown keys and non-finite values are dropped).
    public static func decode(_ stored: [String: Double]) -> [VehicleKind: Double] {
        var result: [VehicleKind: Double] = [:]
        for (key, value) in stored {
            if let kind = VehicleKind(rawValue: key), value.isFinite, value > 0 { result[kind] = value }
        }
        return result
    }
}

// MARK: - Mode switching

/// LiDAR depth mode setting.
public enum LidarMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// Normal camera only (default).
    case off
    /// ARKit + LiDAR at low own speed (traffic, stops, parking), normal camera when faster.
    case auto
    /// ARKit + LiDAR always.
    case on
}

/// Decides when the "auto" mode uses ARKit: at ≤ 25 km/h (after 2 s there), back to the normal camera only after
/// 5 s above 30 km/h (hysteresis: no flicker in stop-and-go traffic). An unknown speed keeps the current choice.
/// The first evaluation in auto mode decides at once (≤ 25 km/h or unknown → LiDAR).
public struct LidarAutoSwitch: Hashable, Sendable {
    public static let enterMaxKmh: Double = 25
    public static let exitMinKmh: Double = 30
    public static let enterHoldSeconds: TimeInterval = 2
    public static let exitHoldSeconds: TimeInterval = 5

    public private(set) var usesLidar: Bool
    private var initialized = false
    private var aboveSince: TimeInterval?
    private var belowSince: TimeInterval?

    public init(usesLidar: Bool = false) {
        self.usesLidar = usesLidar
    }

    public mutating func reset() {
        initialized = false
        aboveSince = nil
        belowSince = nil
    }

    /// Updates and returns whether ARKit / LiDAR should be used now.
    @discardableResult
    public mutating func update(mode: LidarMode, speedKmh: Double?, now: TimeInterval) -> Bool {
        switch mode {
        case .off:
            reset()
            usesLidar = false
            return false
        case .on:
            reset()
            usesLidar = true
            return true
        case .auto:
            break
        }
        let speed: Double? = speedKmh.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        if !initialized {
            initialized = true
            usesLidar = speed.map { $0 <= Self.enterMaxKmh } ?? true
            return usesLidar
        }
        guard let speed else {
            aboveSince = nil
            belowSince = nil
            return usesLidar
        }
        if usesLidar {
            belowSince = nil
            if speed > Self.exitMinKmh {
                let since = aboveSince ?? now
                aboveSince = since
                if now - since >= Self.exitHoldSeconds {
                    usesLidar = false
                    aboveSince = nil
                }
            } else {
                aboveSince = nil
            }
        } else {
            aboveSince = nil
            if speed <= Self.enterMaxKmh {
                let since = belowSince ?? now
                belowSince = since
                if now - since >= Self.enterHoldSeconds {
                    usesLidar = true
                    belowSince = nil
                }
            } else {
                belowSince = nil
            }
        }
        return usesLidar
    }
}

// MARK: - Heat map

/// Colour map of the "scan view": near = red / orange, 2–4 m = yellow / green, far = blue; low-confidence and
/// invalid pixels transparent.
public enum LidarHeatmap {
    /// Colour stops (metres, r, g, b).
    static let stops: [(d: Float, r: Float, g: Float, b: Float)] = [
        (0.3, 255, 30, 30), (1.2, 255, 120, 0), (2.0, 255, 220, 0), (3.0, 150, 230, 40),
        (4.0, 30, 210, 120), (5.0, 0, 170, 255), (6.0, 50, 70, 255),
    ]

    /// RGB of a depth (clamped to the first / last stop).
    public static func color(depthMeters: Float) -> (r: UInt8, g: UInt8, b: UInt8) {
        guard let first = stops.first, let last = stops.last else { return (0, 0, 0) }
        if !(depthMeters > first.d) { return (UInt8(first.r), UInt8(first.g), UInt8(first.b)) }
        if depthMeters >= last.d { return (UInt8(last.r), UInt8(last.g), UInt8(last.b)) }
        for index in 1..<stops.count where depthMeters <= stops[index].d {
            let lo = stops[index - 1], hi = stops[index]
            let t = (depthMeters - lo.d) / max(0.001, hi.d - lo.d)
            func mix(_ a: Float, _ b: Float) -> UInt8 { UInt8(max(0, min(255, (a + (b - a) * t).rounded()))) }
            return (mix(lo.r, hi.r), mix(lo.g, hi.g), mix(lo.b, hi.b))
        }
        return (UInt8(last.r), UInt8(last.g), UInt8(last.b))
    }

    /// Renders the depth map as premultiplied RGBA (row-major, `outputWidth × outputHeight × 4` bytes) in UPRIGHT
    /// image orientation, using the same mapping as the sampler (so it lines up with the boxes). Pixels with
    /// confidence below medium or depth outside 0.2…8 m are transparent; `alpha` is the opacity of the rest.
    public static func render(depth: [Float], confidence: [UInt8], width: Int, height: Int, mapping: DepthMapMapping,
                              outputWidth: Int, outputHeight: Int, alpha: UInt8 = 150) -> [UInt8] {
        guard outputWidth > 0, outputHeight > 0 else { return [] }
        var pixels = [UInt8](repeating: 0, count: outputWidth * outputHeight * 4)
        guard width > 0, height > 0, depth.count >= width * height, confidence.count >= width * height else {
            return pixels
        }
        let a = Float(alpha) / 255
        pixels.withUnsafeMutableBufferPointer { out in
            depth.withUnsafeBufferPointer { depthPointer in
                confidence.withUnsafeBufferPointer { confidencePointer in
                    for j in 0..<outputHeight {
                        let v = (Double(j) + 0.5) / Double(outputHeight)
                        for i in 0..<outputWidth {
                            let u = (Double(i) + 0.5) / Double(outputWidth)
                            let p = mapping.depthPoint(u: u, v: v)
                            let x = min(width - 1, max(0, Int(p.x))), y = min(height - 1, max(0, Int(p.y)))
                            let index = y * width + x
                            guard confidencePointer[index] >= LidarDepthSampler.minConfidence else { continue }
                            let value = depthPointer[index]
                            guard value.isFinite, value >= 0.2, value <= 8 else { continue }
                            let rgb = color(depthMeters: value)
                            let o = (j * outputWidth + i) * 4
                            out[o] = UInt8((Float(rgb.r) * a).rounded())
                            out[o + 1] = UInt8((Float(rgb.g) * a).rounded())
                            out[o + 2] = UInt8((Float(rgb.b) * a).rounded())
                            out[o + 3] = alpha
                        }
                    }
                }
            }
        }
        return pixels
    }
}
