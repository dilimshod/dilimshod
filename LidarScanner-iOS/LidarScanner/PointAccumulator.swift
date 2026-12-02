import ARKit
import SceneKit
import simd

struct ColoredPoint {
    var p: SIMD3<Float>
    var r: UInt8
    var g: UInt8
    var b: UInt8
}

struct RoadCell {
    var u: Int
    var v: Int
    var sum: Float
    var n: Int
    var mean: Float { sum / Float(n) }
}

struct RoadReport {
    var inliers: Int
    var total: Int
    var defectArea: Float      // м², ячейки 2×2 см со средним отклонением < −1 см
    var maxDepth: Float        // м, по средним значениям ячеек
    var cells: [RoadCell]
    static let cellSize: Float = 0.02

    var text: String {
        let s = String(format: "Плоскость: %d из %d точек в пределах ±1 см\nВпадины глубже 1 см: %.2f м²\nМакс. глубина (ячейка 2 см): %.1f см",
                       inliers, total, defectArea, maxDepth * 100)
        return s.replacingOccurrences(of: ".", with: ",")
    }
}

/// Накопление реальных точек из карты глубины LiDAR (ARFrame.sceneDepth).
/// Все методы вызываются из одной последовательной очереди ScanController.
final class PointAccumulator {
    private(set) var points: [ColoredPoint] = []
    private(set) var deviations: [Float] = []
    private var voxels = Set<Int64>()

    var voxelSize: Float = 0.01        // одна точка на 1 см³
    var maxPoints = 1_500_000
    var maxRange: Float = 5.0
    var minConfidence: UInt8 = 2       // ARConfidenceLevel.high

    var count: Int { points.count }

    func reset() {
        points.removeAll(keepingCapacity: true)
        voxels.removeAll(keepingCapacity: true)
        deviations = []
    }

    /// Переводит пиксели карты глубины в мировые координаты ARKit (метры, Y вверх) и
    /// окрашивает их цветом камеры. step = 2 → каждый второй пиксель карты 256×192.
    @discardableResult
    func add(frame: ARFrame, step: Int = 2, useRGB: Bool = true) -> Int {
        guard points.count < maxPoints, let depthData = frame.sceneDepth else { return 0 }
        let depthMap = depthData.depthMap
        let img = frame.capturedImage
        guard CVPixelBufferGetPlaneCount(img) >= 2 else { return 0 }
        let conf = depthData.confidenceMap

        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        CVPixelBufferLockBaseAddress(img, .readOnly)
        if let conf { CVPixelBufferLockBaseAddress(conf, .readOnly) }
        defer {
            CVPixelBufferUnlockBaseAddress(depthMap, .readOnly)
            CVPixelBufferUnlockBaseAddress(img, .readOnly)
            if let conf { CVPixelBufferUnlockBaseAddress(conf, .readOnly) }
        }
        guard let dBase = CVPixelBufferGetBaseAddress(depthMap),
              let yBase = CVPixelBufferGetBaseAddressOfPlane(img, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(img, 1) else { return 0 }

        let w = CVPixelBufferGetWidth(depthMap), h = CVPixelBufferGetHeight(depthMap)
        let dRow = CVPixelBufferGetBytesPerRow(depthMap)
        let cfBase = conf.flatMap { CVPixelBufferGetBaseAddress($0) }
        let cfRow = conf.map { CVPixelBufferGetBytesPerRow($0) } ?? 0
        let iw = CVPixelBufferGetWidthOfPlane(img, 0), ih = CVPixelBufferGetHeightOfPlane(img, 0)
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(img, 0)
        let cRow = CVPixelBufferGetBytesPerRowOfPlane(img, 1)

        // Внутренние параметры даны для разрешения RGB-кадра — масштабируем к карте глубины.
        let K = frame.camera.intrinsics
        let res = frame.camera.imageResolution
        let sx = Float(w) / Float(res.width), sy = Float(h) / Float(res.height)
        let fx = K[0][0] * sx, fy = K[1][1] * sy, cx = K[2][0] * sx, cy = K[2][1] * sy
        let T = frame.camera.transform
        let mask: Int64 = 0x1FFFFF

        var added = 0
        for v in stride(from: 0, to: h, by: step) {
            let dLine = dBase.advanced(by: v * dRow).assumingMemoryBound(to: Float32.self)
            for u in stride(from: 0, to: w, by: step) {
                let d = dLine[u]
                guard d.isFinite, d > 0.15, d < maxRange else { continue }
                if let cfBase, cfBase.load(fromByteOffset: v * cfRow + u, as: UInt8.self) < minConfidence { continue }

                let x = (Float(u) - cx) * d / fx
                let y = (Float(v) - cy) * d / fy
                // Камера ARKit: X вправо, Y вверх, взгляд по −Z; у изображения Y направлен вниз.
                let wp4 = T * SIMD4<Float>(x, -y, -d, 1)
                let wp = SIMD3<Float>(wp4.x, wp4.y, wp4.z)

                let ix = Int64((wp.x / voxelSize).rounded(.down)) & mask
                let iy = Int64((wp.y / voxelSize).rounded(.down)) & mask
                let iz = Int64((wp.z / voxelSize).rounded(.down)) & mask
                guard voxels.insert(ix | (iy << 21) | (iz << 42)).inserted else { continue }

                if useRGB {
                    let iu = min(iw - 1, u * iw / w), iv = min(ih - 1, v * ih / h)
                    let Y = Float(yBase.load(fromByteOffset: iv * yRow + iu, as: UInt8.self))
                    let cOff = (iv / 2) * cRow + (iu / 2) * 2
                    let cb = Float(cBase.load(fromByteOffset: cOff, as: UInt8.self)) - 128
                    let cr = Float(cBase.load(fromByteOffset: cOff + 1, as: UInt8.self)) - 128
                    let r = Y + 1.402 * cr
                    let g = Y - 0.344136 * cb - 0.714136 * cr
                    let b = Y + 1.772 * cb
                    points.append(ColoredPoint(p: wp, r: clamp8(r), g: clamp8(g), b: clamp8(b)))
                } else {
                    // Камера скрыта: цвет только по данным LiDAR (расстояние при съёмке, turbo).
                    let c = DepthColorizer.lut[Int(max(0, min(1, 1 - d / maxRange)) * 255)]
                    points.append(ColoredPoint(p: wp, r: c.0, g: c.1, b: c.2))
                }
                added += 1
                if points.count >= maxPoints { return added }
            }
        }
        return added
    }

    // MARK: Отображение

    func geometry(useDeviation: Bool, maxDisplay: Int = 400_000) -> SCNGeometry? {
        let n = points.count
        guard n > 0 else { return nil }
        let stepI = max(1, n / maxDisplay)
        let dev = useDeviation && deviations.count == n
        var verts = [Float](), cols = [Float]()
        verts.reserveCapacity(n / stepI * 3 + 3)
        cols.reserveCapacity(n / stepI * 3 + 3)
        var i = 0
        while i < n {
            let pt = points[i]
            verts.append(pt.p.x); verts.append(pt.p.y); verts.append(pt.p.z)
            let c = dev ? devColor(deviations[i]) : SIMD3<Float>(Float(pt.r) / 255, Float(pt.g) / 255, Float(pt.b) / 255)
            cols.append(c.x); cols.append(c.y); cols.append(c.z)
            i += stepI
        }
        let m = verts.count / 3
        let vData = verts.withUnsafeBufferPointer { Data(buffer: $0) }
        let cData = cols.withUnsafeBufferPointer { Data(buffer: $0) }
        let vs = SCNGeometrySource(data: vData, semantic: .vertex, vectorCount: m, usesFloatComponents: true,
                                   componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let cs = SCNGeometrySource(data: cData, semantic: .color, vectorCount: m, usesFloatComponents: true,
                                   componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let el = SCNGeometryElement(indices: Array(0..<UInt32(m)), primitiveType: .point)
        el.pointSize = 4
        el.minimumPointScreenSpaceRadius = 1.5
        el.maximumPointScreenSpaceRadius = 6
        let g = SCNGeometry(sources: [vs, cs], elements: [el])
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = UIColor.white
        g.materials = [mat]
        return g
    }

    private func devColor(_ d: Float) -> SIMD3<Float> {
        if d > 0.005 { return SIMD3(0.25, 0.55, 1.0) }       // выше плоскости
        if d > -0.005 { return SIMD3(0.55, 0.57, 0.6) }      // в пределах ±5 мм
        let t = min(1, -d / 0.06)                             // 0…6 см вниз: жёлтый → красный
        return SIMD3(1.0, 0.85 - 0.75 * t, 0.2 + 0.1 * t)
    }

    // MARK: Экспорт

    /// Бинарный PLY: x y z (метры, мировая система ARKit, Y вверх), RGB, при анализе — deviation (м).
    func writePLY(to url: URL) throws {
        let n = points.count
        let dev = deviations.count == n
        var header = "ply\nformat binary_little_endian 1.0\ncomment iPhone LiDAR (ARKit sceneDepth), metres, Y up\n"
        header += "element vertex \(n)\nproperty float x\nproperty float y\nproperty float z\n"
        header += "property uchar red\nproperty uchar green\nproperty uchar blue\n"
        if dev { header += "property float deviation\n" }
        header += "end_header\n"
        var data = Data(header.utf8)
        data.reserveCapacity(data.count + n * (dev ? 19 : 15))
        func put(_ f: Float) { withUnsafeBytes(of: f.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
        for i in 0..<n {
            let p = points[i]
            put(p.p.x); put(p.p.y); put(p.p.z)
            data.append(p.r); data.append(p.g); data.append(p.b)
            if dev { put(deviations[i]) }
        }
        try data.write(to: url)
    }

    // MARK: Анализ покрытия

    /// RANSAC-плоскость (порог 1 см) + уточнение МНК, затем отклонение каждой точки
    /// и сетка 2×2 см в плоскости. Значения — оценка, их нужно сверять с рейкой / щупом.
    func analyzeRoad() -> RoadReport? {
        let n = points.count
        guard n > 500 else { return nil }
        let sample = (0..<min(n, 40_000)).map { _ in points[Int.random(in: 0..<n)].p }

        var bestN = SIMD3<Float>(0, 1, 0), bestD: Float = 0, bestCount = 0
        for _ in 0..<300 {
            let a = sample.randomElement()!, b = sample.randomElement()!, c = sample.randomElement()!
            var nrm = simd_cross(b - a, c - a)
            let len = simd_length(nrm)
            if len < 1e-6 { continue }
            nrm /= len
            if abs(nrm.y) < 0.7 { continue }          // покрытие примерно горизонтально (Y ARKit — по гравитации)
            let d = -simd_dot(nrm, a)
            var cnt = 0
            for p in sample where abs(simd_dot(nrm, p) + d) < 0.01 { cnt += 1 }
            if cnt > bestCount { bestCount = cnt; bestN = nrm; bestD = d }
        }
        guard bestCount > 50 else { return nil }

        // МНК y = a·x + b·z + c по инлаерам, в центрированных координатах.
        let inl = sample.filter { abs(simd_dot(bestN, $0) + bestD) < 0.01 }
        var mean = SIMD3<Double>(0, 0, 0)
        for p in inl { mean += SIMD3<Double>(Double(p.x), Double(p.y), Double(p.z)) }
        mean /= Double(inl.count)
        var sxx = 0.0, sxz = 0.0, szz = 0.0, sx = 0.0, sz = 0.0, sxy = 0.0, szy = 0.0, sy = 0.0
        for p in inl {
            let x = Double(p.x) - mean.x, y = Double(p.y) - mean.y, z = Double(p.z) - mean.z
            sxx += x * x; sxz += x * z; szz += z * z; sx += x; sz += z; sxy += x * y; szy += z * y; sy += y
        }
        let A = simd_double3x3(rows: [SIMD3(sxx, sxz, sx), SIMD3(sxz, szz, sz), SIMD3(sx, sz, Double(inl.count))])
        var nrm = bestN, d = bestD
        if abs(simd_determinant(A)) > 1e-12 {
            let sol = simd_inverse(A) * SIMD3<Double>(sxy, szy, sy)
            let (a, b, c) = (sol.x, sol.y, sol.z)
            let nn = SIMD3<Double>(-a, 1, -b)
            let L = simd_length(nn)
            nrm = SIMD3<Float>(nn / L)
            d = Float((a * mean.x + b * mean.z - mean.y - c) / L)
        } else if nrm.y < 0 {
            nrm = -nrm; d = -d
        }

        deviations = points.map { simd_dot(nrm, $0.p) + d }

        let e1 = simd_normalize(simd_cross(nrm, SIMD3<Float>(0, 0, 1)))
        let e2 = simd_cross(nrm, e1)
        let cs = RoadReport.cellSize
        var grid: [Int64: RoadCell] = [:]
        var inliers = 0
        for i in 0..<n {
            let dv = deviations[i]
            if abs(dv) < 0.01 { inliers += 1 }
            guard abs(dv) < 0.15 else { continue }        // дальше 15 см от плоскости — не покрытие
            let p = points[i].p
            let u = Int((simd_dot(p, e1) / cs).rounded(.down)), v = Int((simd_dot(p, e2) / cs).rounded(.down))
            let key = (Int64(u) & 0xFFFFFFFF) | (Int64(v) << 32)
            if grid[key] == nil { grid[key] = RoadCell(u: u, v: v, sum: 0, n: 0) }
            grid[key]!.sum += dv
            grid[key]!.n += 1
        }
        let cells = grid.values.filter { $0.n >= 3 }
        let defects = cells.filter { $0.mean < -0.01 }
        let maxDepth = max(0, -(cells.map { $0.mean }.min() ?? 0))
        return RoadReport(inliers: inliers, total: n, defectArea: Float(defects.count) * cs * cs,
                          maxDepth: maxDepth, cells: cells.sorted { ($0.v, $0.u) < ($1.v, $1.u) })
    }
}

@inline(__always) func clamp8(_ v: Float) -> UInt8 { UInt8(max(0, min(255, v))) }
