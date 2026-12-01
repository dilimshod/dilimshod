import XCTest
@testable import RoadVisCore

/// LiDAR depth mode: sampler, fusion, scale calibrator, auto switch, heat map, lead / pedestrian integration.
final class LidarDepthTests: XCTestCase {
    static let w = 256
    static let h = 192

    /// Simple deterministic noise (LCG) so the tests do not depend on a random generator.
    struct Noise {
        var state: UInt32 = 12345
        mutating func next() -> Float {
            state = state &* 1_664_525 &+ 1_013_904_223
            return Float(state >> 8) / Float(1 << 24) - 0.5   // −0.5…0.5
        }
    }

    /// Background at `background` m (high confidence) with a rectangle (depth pixels) at `objectDepth` ± noise.
    func makeMaps(objectRect: (x0: Int, y0: Int, x1: Int, y1: Int), objectDepth: Float, noise: Float = 0.04,
                  background: Float = 12, holeEvery: Int = 0) -> (depth: [Float], confidence: [UInt8]) {
        var depth = [Float](repeating: background, count: Self.w * Self.h)
        var confidence = [UInt8](repeating: 2, count: Self.w * Self.h)
        var rng = Noise()
        var n = 0
        for y in objectRect.y0..<objectRect.y1 {
            for x in objectRect.x0..<objectRect.x1 {
                let i = y * Self.w + x
                depth[i] = objectDepth + rng.next() * 2 * noise
                n += 1
                if holeEvery > 0, n % holeEvery == 0 {
                    confidence[i] = 0          // low-confidence hole (window reflection)
                    depth[i] = 0.5             // garbage value that must be ignored
                }
            }
        }
        return (depth, confidence)
    }

    // MARK: Mapping

    func testRotationMappingCorners() {
        let m0 = DepthMapMapping.rotation(clockwiseDegrees: 0, depthWidth: 256, depthHeight: 192)
        XCTAssertEqual(m0.depthPoint(u: 1, v: 1).x, 256)
        XCTAssertEqual(m0.depthPoint(u: 1, v: 1).y, 192)
        // Portrait (90° CW): upright top-left = sensor bottom-left (x 0, y 192); upright top-right = sensor top-left.
        let m90 = DepthMapMapping.rotation(clockwiseDegrees: 90, depthWidth: 256, depthHeight: 192)
        XCTAssertEqual(m90.depthPoint(u: 0, v: 0).x, 0)
        XCTAssertEqual(m90.depthPoint(u: 0, v: 0).y, 192)
        XCTAssertEqual(m90.depthPoint(u: 1, v: 0).x, 0)
        XCTAssertEqual(m90.depthPoint(u: 1, v: 0).y, 0)
        XCTAssertEqual(m90.depthPoint(u: 0, v: 1).x, 256)
        let m180 = DepthMapMapping.rotation(clockwiseDegrees: 180, depthWidth: 256, depthHeight: 192)
        XCTAssertEqual(m180.depthPoint(u: 0, v: 0).x, 256)
        XCTAssertEqual(m180.depthPoint(u: 0, v: 0).y, 192)
        let m270 = DepthMapMapping.rotation(clockwiseDegrees: -90, depthWidth: 256, depthHeight: 192)
        XCTAssertEqual(m270.depthPoint(u: 0, v: 0).x, 256)
        XCTAssertEqual(m270.depthPoint(u: 0, v: 0).y, 0)
        XCTAssertEqual(DepthMapMapping.normalizedRotation(450), 90)
        XCTAssertEqual(DepthMapMapping.uprightSize(sensorWidth: 1920, sensorHeight: 1440, clockwiseDegrees: 90).width, 1440)
        XCTAssertEqual(DepthMapMapping.uprightSize(sensorWidth: 1920, sensorHeight: 1440, clockwiseDegrees: 180).width, 1920)
    }

    // MARK: Sampler

    func testCarRearAt2mWithNoiseAndHoles() {
        // Car rear occupying depth pixels x 100…160, y 60…140 (landscape mapping = identity scale).
        let maps = makeMaps(objectRect: (100, 60, 160, 140), objectDepth: 2.0, noise: 0.05, holeEvery: 4)
        let mapping = DepthMapMapping.rotation(clockwiseDegrees: 0, depthWidth: Self.w, depthHeight: Self.h)
        let box = BBox(x: 100.0 / 256, y: 60.0 / 192, width: 60.0 / 256, height: 80.0 / 192)
        let result = LidarDepthSampler.distance(box: box, depth: maps.depth, confidence: maps.confidence,
                                                width: Self.w, height: Self.h, mapping: mapping)
        let lidar = try? XCTUnwrap(result)
        XCTAssertNotNil(lidar)
        // 25th percentile of 2 ± 0.05 → slightly below 2; the 0.5 m garbage in the holes is ignored.
        XCTAssertEqual(lidar?.meters ?? 0, 1.975, accuracy: 0.03)
        XCTAssertEqual(lidar?.validFraction ?? 0, 0.75, accuracy: 0.03)
        XCTAssertLessThan(lidar?.spread ?? 1, 0.06)
    }

    func testMostlyInvalidRegionReturnsNil() {
        // Windscreen blocks the returns: 90 % low confidence.
        let maps = makeMaps(objectRect: (100, 60, 160, 140), objectDepth: 2.0, holeEvery: 1)
        var confidence = maps.confidence
        // Re-enable every 12th pixel → ≈ 8 % valid (< 15 %).
        for i in stride(from: 0, to: confidence.count, by: 12) { confidence[i] = 2 }
        let mapping = DepthMapMapping.rotation(clockwiseDegrees: 0, depthWidth: Self.w, depthHeight: Self.h)
        let box = BBox(x: 100.0 / 256, y: 60.0 / 192, width: 60.0 / 256, height: 80.0 / 192)
        var depth = maps.depth
        for i in depth.indices where confidence[i] == 2 && depth[i] < 1 { depth[i] = 2 }
        XCTAssertNil(LidarDepthSampler.distance(box: box, depth: depth, confidence: confidence,
                                                width: Self.w, height: Self.h, mapping: mapping))
    }

    func testTooFewPixelsAndOutOfRangeDepthReturnNil() {
        let mapping = DepthMapMapping.rotation(clockwiseDegrees: 0, depthWidth: Self.w, depthHeight: Self.h)
        // A far car: region of only ≈ 2×2 depth pixels.
        let small = makeMaps(objectRect: (120, 90, 126, 96), objectDepth: 3)
        let tiny = BBox(x: 120.0 / 256, y: 90.0 / 192, width: 4.0 / 256, height: 4.0 / 192)
        XCTAssertNil(LidarDepthSampler.distance(box: tiny, depth: small.depth, confidence: small.confidence,
                                                width: Self.w, height: Self.h, mapping: mapping))
        // Object at 9 m: beyond the reliable range → no valid pixels.
        let far = makeMaps(objectRect: (100, 60, 160, 140), objectDepth: 9)
        let box = BBox(x: 100.0 / 256, y: 60.0 / 192, width: 60.0 / 256, height: 80.0 / 192)
        XCTAssertNil(LidarDepthSampler.distance(box: box, depth: far.depth, confidence: far.confidence,
                                                width: Self.w, height: Self.h, mapping: mapping))
        // Mismatched array sizes.
        XCTAssertNil(LidarDepthSampler.distance(box: box, depth: [1, 2], confidence: [2, 2], width: Self.w,
                                                height: Self.h, mapping: mapping))
    }

    func testPortraitMappingFindsTheSameObject() {
        // Object in sensor pixels x 100…160, y 60…140 → in the upright portrait image (90° CW):
        // u = 1 − sy, v = sx → u 1−140/192 … 1−60/192, v 100/256 … 160/256.
        let maps = makeMaps(objectRect: (100, 60, 160, 140), objectDepth: 3.2, noise: 0.02)
        let mapping = DepthMapMapping.rotation(clockwiseDegrees: 90, depthWidth: Self.w, depthHeight: Self.h)
        let box = BBox(x: 1 - 140.0 / 192, y: 100.0 / 256, width: 80.0 / 192, height: 60.0 / 256)
        let result = LidarDepthSampler.distance(box: box, depth: maps.depth, confidence: maps.confidence,
                                                width: Self.w, height: Self.h, mapping: mapping)
        XCTAssertEqual(result?.meters ?? 0, 3.2, accuracy: 0.03)
        XCTAssertEqual(result?.validFraction ?? 0, 1, accuracy: 0.001)
        // The same box with the landscape mapping looks at the wrong pixels (background 12 m → out of range → nil).
        let wrong = DepthMapMapping.rotation(clockwiseDegrees: 0, depthWidth: Self.w, depthHeight: Self.h)
        let miss = LidarDepthSampler.distance(box: BBox(x: 0.02, y: 0.02, width: 0.2, height: 0.2),
                                              depth: maps.depth, confidence: maps.confidence,
                                              width: Self.w, height: Self.h, mapping: wrong)
        XCTAssertNil(miss)
    }

    func testTorsoRegionIgnoresTheGapBetweenLegs() {
        // Person: torso at 2.5 m in the upper part of the box, background (12 m, out of range) elsewhere.
        var maps = makeMaps(objectRect: (118, 40, 138, 100), objectDepth: 2.5, noise: 0.02)
        // Legs region of the box stays background.
        for y in 100..<160 { for x in 118..<138 { maps.depth[y * Self.w + x] = 12 } }
        let mapping = DepthMapMapping.rotation(clockwiseDegrees: 0, depthWidth: Self.w, depthHeight: Self.h)
        let box = BBox(x: 118.0 / 256, y: 30.0 / 192, width: 20.0 / 256, height: 130.0 / 192)
        let torso = LidarDepthSampler.distance(box: box, depth: maps.depth, confidence: maps.confidence,
                                               width: Self.w, height: Self.h, mapping: mapping, region: .torso)
        XCTAssertEqual(torso?.meters ?? 0, 2.5, accuracy: 0.05)
        XCTAssertEqual(LidarSampleRegion.forKind(.person), .torso)
        XCTAssertEqual(LidarSampleRegion.forKind(.truck), .vehicleRear)
        XCTAssertNil(LidarSampleRegion.forKind(.trafficLight))
    }

    // MARK: Fusion

    func testFusionZones() {
        XCTAssertEqual(LidarFusion.combine(cameraMeters: 5, lidarMeters: 1.8), FusedDistance(meters: 1.8, source: .lidar))
        XCTAssertEqual(LidarFusion.combine(cameraMeters: 5, lidarMeters: 4.5)?.source, .lidar)
        let blend = LidarFusion.combine(cameraMeters: 6, lidarMeters: 5.25)
        XCTAssertEqual(blend?.source, .blend)
        XCTAssertEqual(blend?.meters ?? 0, 5.625, accuracy: 1e-9)       // halfway: 0.5 × 5.25 + 0.5 × 6
        XCTAssertEqual(LidarFusion.combine(cameraMeters: 9, lidarMeters: 6), FusedDistance(meters: 9, source: .camera))
        XCTAssertEqual(LidarFusion.combine(cameraMeters: 9, lidarMeters: nil), FusedDistance(meters: 9, source: .camera))
        XCTAssertEqual(LidarFusion.combine(cameraMeters: nil, lidarMeters: 2.2)?.source, .lidar)
        XCTAssertNil(LidarFusion.combine(cameraMeters: nil, lidarMeters: nil))
        XCTAssertNil(LidarFusion.combine(cameraMeters: .nan, lidarMeters: -1))
    }

    func testMedianFilterRejectsSingleOutliers() {
        let fusion = LidarFusion()
        var outputs: [Double] = []
        // LiDAR 1.8 m, one frame without LiDAR (camera 5 m), one bad LiDAR frame (0.4 m).
        let lidar: [Double?] = [1.8, 1.82, nil, 1.79, 0.4, 1.81]
        for (i, value) in lidar.enumerated() {
            let fused = fusion.fuse(trackID: 7, cameraMeters: 5, lidarMeters: value, timestamp: Double(i) / 15)
            outputs.append(fused?.meters ?? -1)
        }
        // From the third frame on the median never shows the outliers.
        for value in outputs.dropFirst(3) { XCTAssertEqual(value, 1.8, accuracy: 0.03) }
        XCTAssertEqual(fusion.last(trackID: 7)?.source, .lidar)
        // Separate tracks have separate windows; stale tracks are forgotten.
        XCTAssertEqual(fusion.fuse(trackID: 8, cameraMeters: 20, lidarMeters: nil, timestamp: 0.5)?.meters, 20)
        _ = fusion.fuse(trackID: 8, cameraMeters: 20, lidarMeters: nil, timestamp: 5)
        XCTAssertNil(fusion.last(trackID: 7))
        XCTAssertEqual(LidarFusion.median([3, 1, 2, 4]), 2.5)
    }

    func testSourceChangeRestartsTheWindow() {
        let fusion = LidarFusion()
        // Camera-only frames at 5 m, then LiDAR measures 1.8 m: the first LiDAR frame already shows 1.8 m.
        for i in 0..<5 { _ = fusion.fuse(trackID: 1, cameraMeters: 5, lidarMeters: nil, timestamp: Double(i) / 15) }
        let first = fusion.fuse(trackID: 1, cameraMeters: 5, lidarMeters: 1.8, timestamp: 0.4)
        XCTAssertEqual(first, FusedDistance(meters: 1.8, source: .lidar))
        // LiDAR lost for longer than the bridge: the camera value takes over again.
        var last: FusedDistance?
        for i in 0..<(LidarFusion.maxLidarDropoutFrames + 1) {
            last = fusion.fuse(trackID: 1, cameraMeters: 5, lidarMeters: nil, timestamp: 0.5 + Double(i) / 15)
            if i < LidarFusion.maxLidarDropoutFrames { XCTAssertEqual(last?.source, .lidar) }
        }
        XCTAssertEqual(last, FusedDistance(meters: 5, source: .camera))
    }

    // MARK: Calibrator

    func testCalibratorConvergesAfterMinimumSamples() {
        var calibrator = MonocularScaleCalibrator()
        // Monocular says 5 m when LiDAR says 3.5 m → ratio 0.7 (with noise and one outlier).
        for i in 0..<(MonocularScaleCalibrator.minSamples - 1) {
            let noise = Double(i % 5 - 2) * 0.02
            XCTAssertTrue(calibrator.add(kind: .car, lidarMeters: 3.5 + noise, monocularMeters: 5))
        }
        XCTAssertNil(calibrator.learnedScale(for: .car), "below the minimum sample count")
        XCTAssertNil(calibrator.scale(for: .car))
        XCTAssertFalse(calibrator.add(kind: .car, lidarMeters: 3.5, monocularMeters: 0.5), "ratio 7 is an outlier")
        XCTAssertFalse(calibrator.add(kind: .car, lidarMeters: 1.5, monocularMeters: 2), "LiDAR below 2 m is not used")
        XCTAssertFalse(calibrator.add(kind: .car, lidarMeters: 5.5, monocularMeters: 6), "LiDAR above 5 m is not used")
        calibrator.add(kind: .car, lidarMeters: 3.5, monocularMeters: 5)
        XCTAssertEqual(calibrator.sampleCount(for: .car), MonocularScaleCalibrator.minSamples)
        XCTAssertEqual(calibrator.learnedScale(for: .car) ?? 0, 0.7, accuracy: 0.01)
        XCTAssertEqual(calibrator.corrected(20, kind: .car), 14, accuracy: 0.2)
        XCTAssertEqual(calibrator.corrected(20, kind: .truck), 20, "other kinds are unaffected")
    }

    func testCalibratorClampsAndPersists() {
        var calibrator = MonocularScaleCalibrator(persisted: [.bus: 2.5, .truck: 1.1])
        XCTAssertEqual(calibrator.scale(for: .bus), 1.6, "persisted values are clamped too")
        XCTAssertEqual(calibrator.scale(for: .truck), 1.1)
        // Ratio 0.45 (monocular far too long) → clamped to 0.6.
        for _ in 0..<20 { calibrator.add(kind: .car, lidarMeters: 2.25, monocularMeters: 5) }
        XCTAssertEqual(calibrator.scale(for: .car), 0.6)
        // This session's samples win over the persisted value.
        for _ in 0..<20 { calibrator.add(kind: .truck, lidarMeters: 4.4, monocularMeters: 4) }
        XCTAssertEqual(calibrator.scale(for: .truck) ?? 0, 1.1, accuracy: 1e-9)
        let encoded = MonocularScaleCalibrator.encode(calibrator.scales)
        XCTAssertEqual(encoded["car"], 0.6)
        let decoded = MonocularScaleCalibrator.decode(encoded.merging(["nonsense": 1, "person": .nan]) { a, _ in a })
        XCTAssertEqual(decoded[.car], 0.6)
        XCTAssertNil(decoded[.person])
        XCTAssertEqual(decoded.count, encoded.count)
        calibrator.reset()
        XCTAssertTrue(calibrator.scales.isEmpty)
    }

    // MARK: Auto switch

    func testAutoSwitchHysteresis() {
        var s = LidarAutoSwitch()
        XCTAssertFalse(s.update(mode: .off, speedKmh: 0, now: 0))
        XCTAssertTrue(s.update(mode: .on, speedKmh: 90, now: 0))
        s = LidarAutoSwitch()
        XCTAssertTrue(s.update(mode: .auto, speedKmh: 10, now: 0), "first auto decision is immediate")
        // 40 km/h for less than 5 s: stays on LiDAR; a dip below 30 restarts the timer.
        XCTAssertTrue(s.update(mode: .auto, speedKmh: 40, now: 1))
        XCTAssertTrue(s.update(mode: .auto, speedKmh: 40, now: 5.5))
        XCTAssertTrue(s.update(mode: .auto, speedKmh: 28, now: 5.8))
        XCTAssertTrue(s.update(mode: .auto, speedKmh: 40, now: 6))
        XCTAssertTrue(s.update(mode: .auto, speedKmh: 40, now: 10.9))
        XCTAssertFalse(s.update(mode: .auto, speedKmh: 40, now: 11.0), "5 s above 30 km/h → normal camera")
        // 27 km/h is between the thresholds: no change.
        XCTAssertFalse(s.update(mode: .auto, speedKmh: 27, now: 12))
        XCTAssertFalse(s.update(mode: .auto, speedKmh: 20, now: 13))
        XCTAssertFalse(s.update(mode: .auto, speedKmh: nil, now: 14), "unknown speed keeps the choice")
        XCTAssertFalse(s.update(mode: .auto, speedKmh: 20, now: 15))
        XCTAssertTrue(s.update(mode: .auto, speedKmh: 20, now: 17), "2 s at ≤ 25 km/h → LiDAR")
        var fast = LidarAutoSwitch()
        XCTAssertFalse(fast.update(mode: .auto, speedKmh: 60, now: 0))
    }

    // MARK: Heat map

    func testHeatmapColoursAndTransparency() {
        let near = LidarHeatmap.color(depthMeters: 0.5)
        XCTAssertGreaterThan(near.r, 200)
        XCTAssertLessThan(near.b, 50)
        let mid = LidarHeatmap.color(depthMeters: 3)
        XCTAssertGreaterThan(mid.g, 200)
        let far = LidarHeatmap.color(depthMeters: 7)
        XCTAssertGreaterThan(far.b, 200)
        XCTAssertLessThan(far.r, 100)
        var confidence = [UInt8](repeating: 2, count: 4)
        confidence[1] = 0
        let rgba = LidarHeatmap.render(depth: [1, 1, 3, 20], confidence: confidence, width: 2, height: 2,
                                       mapping: .rotation(clockwiseDegrees: 0, depthWidth: 2, depthHeight: 2),
                                       outputWidth: 2, outputHeight: 2, alpha: 200)
        XCTAssertEqual(rgba.count, 16)
        XCTAssertEqual(rgba[3], 200)          // valid
        XCTAssertEqual(rgba[7], 0)            // low confidence → transparent
        XCTAssertEqual(rgba[11], 200)         // 3 m valid
        XCTAssertEqual(rgba[15], 0)           // 20 m out of range → transparent
        XCTAssertLessThanOrEqual(rgba[0], 200, "premultiplied")
    }

    // MARK: Lead vehicle / pedestrian integration

    private func car(id: Int = 1, box: BBox, missed: Int = 0) -> TrackedObject {
        TrackedObject(id: id, kind: .car, label: "car", box: box, confidence: 0.8, hits: 10, missed: missed,
                      firstSeen: 0, lastSeen: 1, isConfirmed: true)
    }

    func testLeadUsesLidarAndKeepsCameraToBumperSemantics() {
        let tracker = LeadVehicleTracker()
        tracker.cameraToBumperMeters = 2.2
        let geometry = CameraGeometry(horizontalFOVDegrees: 65, imageWidth: 1440, imageHeight: 1920)
        let box = BBox(x: 0.3, y: 0.55, width: 0.4, height: 0.2)
        // Normal camera mode: monocular only.
        let camera = tracker.update(tracks: [car(box: box)], geometry: geometry, timestamp: 0)
        XCTAssertEqual(camera?.distanceSource, .camera)
        let monocular = camera?.cameraDistanceMeters ?? 0
        XCTAssertGreaterThan(monocular, 3)
        // LiDAR mode: the depth (3.8 m) replaces the estimate at once (big jump → smoothing restarts).
        tracker.lidarActive = true
        tracker.lidarDistances = [1: 3.8]
        let lidar = tracker.update(tracks: [car(box: box)], geometry: geometry, timestamp: 0.07)
        XCTAssertEqual(lidar?.distanceSource, .lidar)
        XCTAssertEqual(lidar?.cameraDistanceMeters ?? 0, 3.8, accuracy: 0.01)
        XCTAssertEqual(lidar?.distanceMeters ?? 0, 1.6, accuracy: 0.01, "gap = camera distance − hood")
        XCTAssertEqual(lidar?.method, "LiDAR")
        // A coasted frame repeats the LiDAR value and source.
        let coasted = tracker.update(tracks: [car(box: box, missed: 1)], geometry: geometry, timestamp: 0.13)
        XCTAssertEqual(coasted?.distanceSource, .lidar)
        XCTAssertEqual(coasted?.cameraDistanceMeters ?? 0, 3.8, accuracy: 0.01)
    }

    func testLeadAppliesMonocularScaleOutsideLidar() {
        let geometry = CameraGeometry(horizontalFOVDegrees: 65, imageWidth: 1080, imageHeight: 1920)
        let box = BBox(x: 0.4, y: 0.5, width: 0.2, height: 0.08)
        let plain = LeadVehicleTracker()
        let scaled = LeadVehicleTracker()
        scaled.monocularScale = [.car: 0.8]
        let a = plain.update(tracks: [car(box: box)], geometry: geometry, timestamp: 0)?.cameraDistanceMeters ?? 0
        let b = scaled.update(tracks: [car(box: box)], geometry: geometry, timestamp: 0)?.cameraDistanceMeters ?? 0
        XCTAssertEqual(b, a * 0.8, accuracy: 1e-6)
    }

    func testPedestrianUsesFusedLidarDistance() {
        let detector = PedestrianHazardDetector()
        detector.minConfidence = 0.3
        let geometry = CameraGeometry(horizontalFOVDegrees: 65, imageWidth: 1440, imageHeight: 1920)
        var person = TrackedObject(id: 3, kind: .person, label: "person",
                                   box: BBox(x: 0.46, y: 0.3, width: 0.08, height: 0.5), confidence: 0.9, hits: 10,
                                   firstSeen: 0, lastSeen: 1, isConfirmed: true)
        person.distanceMeters = 1.4
        person.distanceSource = .lidar
        var result = PersonSceneResult()
        for i in 0..<8 {
            result = detector.evaluate(tracks: [person], ownSpeedKmh: 10, geometry: geometry, timestamp: Double(i) / 15)
        }
        let hazard = result.hazards.first { $0.trackID == 3 }
        XCTAssertEqual(hazard?.distanceSource, .lidar)
        XCTAssertEqual(hazard?.distanceMeters ?? 0, 1.4, accuracy: 1e-9)
        XCTAssertEqual(hazard?.level, .danger)
    }
}
