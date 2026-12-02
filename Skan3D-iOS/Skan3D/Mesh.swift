import ARKit
import SceneKit
import simd

/// Кадр-эталон для окраски сетки: уменьшенный RGB, карта глубины LiDAR и поза камеры.
struct Keyframe {
    var camToWorld: simd_float4x4
    var worldToCam: simd_float4x4
    var w: Int, h: Int                 // RGB (уменьшенный)
    var fx: Float, fy: Float, cx: Float, cy: Float
    var rgb: [UInt8]                   // w*h*3
    var dw: Int, dh: Int               // глубина
    var depth: [Float]                 // dw*dh, метры (0 — нет данных)

    static let targetWidth = 480

    static func make(_ frame: ARFrame) -> Keyframe? {
        guard let sd = frame.sceneDepth else { return nil }
        let img = frame.capturedImage, dm = sd.depthMap
        guard CVPixelBufferGetPlaneCount(img) >= 2 else { return nil }
        CVPixelBufferLockBaseAddress(img, .readOnly); CVPixelBufferLockBaseAddress(dm, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(img, .readOnly); CVPixelBufferUnlockBaseAddress(dm, .readOnly) }
        guard let yB = CVPixelBufferGetBaseAddressOfPlane(img, 0), let cB = CVPixelBufferGetBaseAddressOfPlane(img, 1),
              let dB = CVPixelBufferGetBaseAddress(dm) else { return nil }
        let iw = CVPixelBufferGetWidthOfPlane(img, 0), ih = CVPixelBufferGetHeightOfPlane(img, 0)
        let yR = CVPixelBufferGetBytesPerRowOfPlane(img, 0), cR = CVPixelBufferGetBytesPerRowOfPlane(img, 1)
        let step = max(1, iw / targetWidth)
        let w = iw / step, h = ih / step
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for v in 0..<h {
            let sy = v * step
            for u in 0..<w {
                let sx = u * step
                let Y = Float(yB.load(fromByteOffset: sy * yR + sx, as: UInt8.self))
                let o = (sy / 2) * cR + (sx / 2) * 2
                let cb = Float(cB.load(fromByteOffset: o, as: UInt8.self)) - 128
                let cr = Float(cB.load(fromByteOffset: o + 1, as: UInt8.self)) - 128
                let i = (v * w + u) * 3
                rgb[i] = clamp8(Y + 1.402 * cr)
                rgb[i + 1] = clamp8(Y - 0.344136 * cb - 0.714136 * cr)
                rgb[i + 2] = clamp8(Y + 1.772 * cb)
            }
        }
        let dw = CVPixelBufferGetWidth(dm), dh = CVPixelBufferGetHeight(dm), dR = CVPixelBufferGetBytesPerRow(dm)
        var depth = [Float](repeating: 0, count: dw * dh)
        for v in 0..<dh {
            let line = dB.advanced(by: v * dR).assumingMemoryBound(to: Float32.self)
            for u in 0..<dw { let d = line[u]; depth[v * dw + u] = d.isFinite ? d : 0 }
        }
        let K = frame.camera.intrinsics, res = frame.camera.imageResolution
        let s = Float(w) / Float(res.width)
        let T = frame.camera.transform
        return Keyframe(camToWorld: T, worldToCam: T.inverse, w: w, h: h,
                        fx: K[0][0] * s, fy: K[1][1] * s, cx: K[2][0] * s, cy: K[2][1] * s,
                        rgb: rgb, dw: dw, dh: dh, depth: depth)
    }
}

@inline(__always) func clamp8(_ v: Float) -> UInt8 { UInt8(max(0, min(255, v))) }

/// Треугольная сетка в мировых координатах ARKit (метры, Y вверх) с цветами вершин.
struct Mesh {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var colors: [SIMD3<UInt8>] = []
    var faces: [UInt32] = []
    var triangleCount: Int { faces.count / 3 }

    static func from(anchors: [ARMeshAnchor]) -> Mesh {
        var m = Mesh()
        for a in anchors {
            let g = a.geometry, T = a.transform
            let R = simd_float3x3(SIMD3(T.columns.0.x, T.columns.0.y, T.columns.0.z),
                                  SIMD3(T.columns.1.x, T.columns.1.y, T.columns.1.z),
                                  SIMD3(T.columns.2.x, T.columns.2.y, T.columns.2.z))
            let base = UInt32(m.positions.count)
            let vs = g.vertices, ns = g.normals
            let vp = vs.buffer.contents(), np = ns.buffer.contents()
            for i in 0..<vs.count {
                let p = vp.advanced(by: vs.offset + vs.stride * i).assumingMemoryBound(to: Float.self)
                let w = T * SIMD4<Float>(p[0], p[1], p[2], 1)
                m.positions.append(SIMD3(w.x, w.y, w.z))
                let n = np.advanced(by: ns.offset + ns.stride * i).assumingMemoryBound(to: Float.self)
                m.normals.append(simd_normalize(R * SIMD3<Float>(n[0], n[1], n[2])))
            }
            let f = g.faces, fp = f.buffer.contents(), b = f.bytesPerIndex, k = f.indexCountPerPrimitive
            for t in 0..<f.count {
                for j in 0..<3 {
                    let off = (t * k + j) * b
                    let idx = b == 2 ? UInt32(fp.load(fromByteOffset: off, as: UInt16.self)) : fp.load(fromByteOffset: off, as: UInt32.self)
                    m.faces.append(base + idx)
                }
            }
        }
        m.colors = Array(repeating: SIMD3<UInt8>(150, 150, 150), count: m.positions.count)
        return m
    }

    /// Цвет вершины берётся из кадра, где она видна ближе и фронтальнее всего; перекрытые
    /// (по карте глубины LiDAR) кадры пропускаются. Вершины без подходящего кадра — серые.
    mutating func colorize(with kfs: [Keyframe], progress: (Double) -> Void) {
        guard !kfs.isEmpty else { return }
        let camPos = kfs.map { SIMD3<Float>($0.camToWorld.columns.3.x, $0.camToWorld.columns.3.y, $0.camToWorld.columns.3.z) }
        let n = positions.count
        let chunk = max(1, n / 50)
        for i in 0..<n {
            if i % chunk == 0 { progress(Double(i) / Double(n)) }
            let p = positions[i], nrm = normals[i]
            var best = -1, bestScore = Float.greatestFiniteMagnitude, bu = 0, bv = 0
            for (k, kf) in kfs.enumerated() {
                let c = kf.worldToCam * SIMD4<Float>(p, 1)
                let d = -c.z
                if d < 0.1 || d > 5 { continue }
                let u = kf.cx + kf.fx * c.x / d, v = kf.cy - kf.fy * c.y / d
                if u < 0 || v < 0 || u >= Float(kf.w - 1) || v >= Float(kf.h - 1) { continue }
                let toCam = simd_normalize(camPos[k] - p)
                let cosA = simd_dot(nrm, toCam)
                if cosA < 0.15 { continue }
                let du = Int(u * Float(kf.dw) / Float(kf.w)), dv = Int(v * Float(kf.dh) / Float(kf.h))
                let dm = kf.depth[min(kf.dh - 1, dv) * kf.dw + min(kf.dw - 1, du)]
                if dm > 0 && d - dm > 0.05 { continue }          // перекрыто чем-то ближе
                let score = d * (2.2 - cosA)
                if score < bestScore { bestScore = score; best = k; bu = Int(u); bv = Int(v) }
            }
            if best >= 0 {
                let kf = kfs[best], o = (bv * kf.w + bu) * 3
                colors[i] = SIMD3(kf.rgb[o], kf.rgb[o + 1], kf.rgb[o + 2])
            }
        }
        progress(1)
    }

    // MARK: SceneKit

    func geometry(vertexColors: Bool = true) -> SCNGeometry {
        let vs = SCNGeometrySource(vertices: positions.map { SCNVector3($0.x, $0.y, $0.z) })
        let ns = SCNGeometrySource(normals: normals.map { SCNVector3($0.x, $0.y, $0.z) })
        var sources = [vs, ns]
        if vertexColors {
            var cf = [Float](); cf.reserveCapacity(colors.count * 3)
            for c in colors { cf.append(Float(c.x) / 255); cf.append(Float(c.y) / 255); cf.append(Float(c.z) / 255) }
            let data = cf.withUnsafeBufferPointer { Data(buffer: $0) }
            sources.append(SCNGeometrySource(data: data, semantic: .color, vectorCount: colors.count, usesFloatComponents: true,
                                             componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12))
        }
        let g = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: faces, primitiveType: .triangles)])
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.isDoubleSided = true
        m.diffuse.contents = UIColor.white
        g.materials = [m]
        return g
    }

    func scene() -> SCNScene {
        let s = SCNScene()
        s.rootNode.addChildNode(SCNNode(geometry: geometry()))
        return s
    }

    // MARK: Экспорт

    /// Бинарный PLY: вершины (xyz, нормаль, RGB) и треугольники.
    func writePLY(to url: URL) throws {
        var h = "ply\nformat binary_little_endian 1.0\ncomment iPhone LiDAR mesh, ARKit world, metres, Y up\n"
        h += "element vertex \(positions.count)\nproperty float x\nproperty float y\nproperty float z\n"
        h += "property float nx\nproperty float ny\nproperty float nz\nproperty uchar red\nproperty uchar green\nproperty uchar blue\n"
        h += "element face \(triangleCount)\nproperty list uchar uint vertex_indices\nend_header\n"
        var d = Data(h.utf8)
        d.reserveCapacity(d.count + positions.count * 27 + triangleCount * 13)
        func f(_ v: Float) { withUnsafeBytes(of: v.bitPattern.littleEndian) { d.append(contentsOf: $0) } }
        for i in 0..<positions.count {
            let p = positions[i], n = normals[i], c = colors[i]
            f(p.x); f(p.y); f(p.z); f(n.x); f(n.y); f(n.z)
            d.append(c.x); d.append(c.y); d.append(c.z)
        }
        for t in 0..<triangleCount {
            d.append(3)
            for j in 0..<3 { withUnsafeBytes(of: faces[t * 3 + j].littleEndian) { d.append(contentsOf: $0) } }
        }
        try d.write(to: url)
    }

    /// OBJ с цветами вершин (расширение «v x y z r g b» — читают MeshLab, Blender, CloudCompare).
    func writeOBJ(to url: URL) throws {
        var s = "# iPhone LiDAR mesh, metres, Y up; vertex colours as v x y z r g b\n"
        s.reserveCapacity(positions.count * 60 + triangleCount * 30)
        for i in 0..<positions.count {
            let p = positions[i], c = colors[i]
            s += String(format: "v %.4f %.4f %.4f %.3f %.3f %.3f\n", p.x, p.y, p.z, Float(c.x) / 255, Float(c.y) / 255, Float(c.z) / 255)
        }
        for i in 0..<normals.count { let n = normals[i]; s += String(format: "vn %.3f %.3f %.3f\n", n.x, n.y, n.z) }
        for t in 0..<triangleCount {
            let a = faces[t * 3] + 1, b = faces[t * 3 + 1] + 1, c = faces[t * 3 + 2] + 1
            s += "f \(a)//\(a) \(b)//\(b) \(c)//\(c)\n"
        }
        try s.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Бинарный STL (без цвета) — для 3D-печати и CAD.
    func writeSTL(to url: URL) throws {
        var d = Data(count: 80)
        withUnsafeBytes(of: UInt32(triangleCount).littleEndian) { d.append(contentsOf: $0) }
        func f(_ v: Float) { withUnsafeBytes(of: v.bitPattern.littleEndian) { d.append(contentsOf: $0) } }
        for t in 0..<triangleCount {
            let a = positions[Int(faces[t * 3])], b = positions[Int(faces[t * 3 + 1])], c = positions[Int(faces[t * 3 + 2])]
            let cr = simd_cross(b - a, c - a), l = simd_length(cr)
            let n = l > 0 ? cr / l : SIMD3<Float>(0, 1, 0)
            f(n.x); f(n.y); f(n.z)
            for p in [a, b, c] { f(p.x); f(p.y); f(p.z) }
            d.append(0); d.append(0)
        }
        try d.write(to: url)
    }

    /// USDZ через SceneKit (для AR Quick Look и «Файлов»). Возвращает false, если запись не удалась.
    func writeUSDZ(to url: URL) -> Bool {
        let s = scene()
        return s.write(to: url, options: nil, delegate: nil, progressHandler: nil)
    }

    /// Чтение PLY, записанного writePLY (для просмотрщика).
    static func readPLY(_ url: URL) -> Mesh? {
        guard let data = try? Data(contentsOf: url),
              let end = data.range(of: Data("end_header\n".utf8)) else { return nil }
        let header = String(decoding: data[..<end.lowerBound], as: UTF8.self)
        func count(_ el: String) -> Int {
            for line in header.split(separator: "\n") where line.hasPrefix("element \(el) ") {
                return Int(line.split(separator: " ").last ?? "0") ?? 0
            }
            return 0
        }
        let nv = count("vertex"), nf = count("face")
        var m = Mesh()
        m.positions.reserveCapacity(nv); m.normals.reserveCapacity(nv); m.colors.reserveCapacity(nv); m.faces.reserveCapacity(nf * 3)
        var o = end.upperBound
        guard data.count >= o + nv * 27 + nf * 13 else { return nil }
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func f() -> Float { let v = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))); o += 4; return v }
            for _ in 0..<nv {
                let p = SIMD3<Float>(f(), f(), f()), n = SIMD3<Float>(f(), f(), f())
                let c = SIMD3<UInt8>(raw[o], raw[o + 1], raw[o + 2]); o += 3
                m.positions.append(p); m.normals.append(n); m.colors.append(c)
            }
            for _ in 0..<nf {
                o += 1
                for _ in 0..<3 { m.faces.append(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))); o += 4 }
            }
        }
        return m
    }
}

/// Каркас сетки ARKit для показа во время съёмки.
enum MeshWireframe {
    static func geometry(_ g: ARMeshGeometry) -> SCNGeometry {
        let vs = g.vertices, vp = vs.buffer.contents()
        let verts = (0..<vs.count).map { i -> SCNVector3 in
            let p = vp.advanced(by: vs.offset + vs.stride * i).assumingMemoryBound(to: Float.self)
            return SCNVector3(p[0], p[1], p[2])
        }
        let f = g.faces, fp = f.buffer.contents(), b = f.bytesPerIndex
        var idx = [UInt32](); idx.reserveCapacity(f.count * 3)
        for i in 0..<(f.count * f.indexCountPerPrimitive) {
            idx.append(b == 2 ? UInt32(fp.load(fromByteOffset: i * b, as: UInt16.self)) : fp.load(fromByteOffset: i * b, as: UInt32.self))
        }
        let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: verts)], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.fillMode = .lines
        m.isDoubleSided = true
        m.diffuse.contents = UIColor(red: 0.3, green: 0.95, blue: 0.6, alpha: 0.7)
        geo.materials = [m]
        return geo
    }
}
