import simd
import ARKit
import SceneKit
import CoreImage
import UIKit

// MARK: Сетка ARKit с классификацией

enum MeshBuilder {
    static let classNames: [Int: (String, UIColor)] = [
        0: ("none", UIColor(white: 0.8, alpha: 1)),
        1: ("wall", UIColor(red: 1.0, green: 0.82, blue: 0.25, alpha: 1)),
        2: ("floor", UIColor(red: 0.25, green: 0.65, blue: 1.0, alpha: 1)),
        3: ("ceiling", UIColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1)),
        4: ("table", UIColor(red: 1.0, green: 0.37, blue: 0.56, alpha: 1)),
        5: ("seat", UIColor(red: 0.49, green: 1.0, blue: 0.42, alpha: 1)),
        6: ("window", UIColor(red: 0.37, green: 0.95, blue: 0.9, alpha: 1)),
        7: ("door", UIColor(red: 0.77, green: 0.55, blue: 1.0, alpha: 1)),
    ]

    static func vertices(_ g: ARMeshGeometry) -> [SIMD3<Float>] {
        let src = g.vertices
        let base = src.buffer.contents()
        return (0..<src.count).map { i in
            let p = base.advanced(by: src.offset + src.stride * i).assumingMemoryBound(to: Float.self)
            return SIMD3<Float>(p[0], p[1], p[2])
        }
    }

    static func faceIndices(_ g: ARMeshGeometry, _ f: Int) -> (UInt32, UInt32, UInt32) {
        let el = g.faces
        let base = el.buffer.contents()
        let n = el.indexCountPerPrimitive, b = el.bytesPerIndex
        func idx(_ k: Int) -> UInt32 {
            let off = (f * n + k) * b
            return b == 2 ? UInt32(base.load(fromByteOffset: off, as: UInt16.self)) : base.load(fromByteOffset: off, as: UInt32.self)
        }
        return (idx(0), idx(1), idx(2))
    }

    static func faceClass(_ g: ARMeshGeometry, _ f: Int) -> Int {
        guard let c = g.classification else { return 0 }
        return Int(c.buffer.contents().load(fromByteOffset: c.offset + c.stride * f, as: UInt8.self))
    }

    static func geometry(from g: ARMeshGeometry) -> SCNGeometry {
        let verts = vertices(g).map { SCNVector3(x: $0.x, y: $0.y, z: $0.z) }
        var groups: [Int: [UInt32]] = [:]
        for f in 0..<g.faces.count {
            let (a, b, c) = faceIndices(g, f)
            groups[faceClass(g, f), default: []].append(contentsOf: [a, b, c])
        }
        let keys = groups.keys.sorted()
        let elements = keys.map { SCNGeometryElement(indices: groups[$0]!, primitiveType: .triangles) }
        let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: verts)], elements: elements)
        geo.materials = keys.map { k in
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.isDoubleSided = true
            m.diffuse.contents = (classNames[k]?.1 ?? .gray).withAlphaComponent(0.55)
            return m
        }
        return geo
    }

    /// OBJ в мировых координатах ARKit (метры). Группы g — класс поверхности.
    static func writeOBJ(anchors: [ARMeshAnchor], to url: URL) throws -> Int {
        var out = "# iPhone LiDAR mesh (ARKit meshWithClassification), metres, Y up\n"
        var offset: UInt32 = 1
        var faces = 0
        for a in anchors {
            let g = a.geometry
            let vs = vertices(g)
            for v in vs {
                let w = a.transform * SIMD4<Float>(v, 1)
                out += "v \(w.x) \(w.y) \(w.z)\n"
            }
            var lastClass = -1
            for f in 0..<g.faces.count {
                let c = faceClass(g, f)
                if c != lastClass { out += "g \(classNames[c]?.0 ?? "none")\n"; lastClass = c }
                let (i, j, k) = faceIndices(g, f)
                out += "f \(i + offset) \(j + offset) \(k + offset)\n"
                faces += 1
            }
            offset += UInt32(vs.count)
        }
        try out.write(to: url, atomically: true, encoding: .utf8)
        return faces
    }
}

// MARK: Карта глубины

enum DepthColorizer {
    /// Палитра turbo (полиномиальное приближение), 0 = далеко (синий), 255 = близко (красный).
    static let lut: [(UInt8, UInt8, UInt8)] = (0..<256).map { i in
        let x = Double(i) / 255
        var t = 38394.49 - x * 14825.05; t = 33300.12 - x * t; t = 10793.56 - x * t; t = 1172.33 - x * t
        let r = 34.61 + x * t
        t = 1073.77 + x * 707.56; t = 3574.96 - x * t; t = 1225.33 - x * t; t = 557.33 + x * t
        let g = 23.31 + x * t
        t = 22569.18 - x * 6838.66; t = 27814 - x * t; t = 15327.97 - x * t; t = 3211.1 - x * t
        let b = 27.2 + x * t
        func c(_ v: Double) -> UInt8 { UInt8(max(0, min(255, v))) }
        return (c(r), c(g), c(b))
    }

    static func image(from depthMap: CVPixelBuffer, maxDepth: Float = 5) -> CGImage? {
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let w = CVPixelBufferGetWidth(depthMap), h = CVPixelBufferGetHeight(depthMap)
        let row = CVPixelBufferGetBytesPerRow(depthMap)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for v in 0..<h {
            let line = base.advanced(by: v * row).assumingMemoryBound(to: Float32.self)
            for u in 0..<w {
                let d = line[u], o = (v * w + u) * 4
                guard d.isFinite, d > 0, d <= maxDepth else { continue }   // нет данных → чёрный
                let c = lut[Int((1 - d / maxDepth) * 255)]
                px[o] = c.0; px[o + 1] = c.1; px[o + 2] = c.2; px[o + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func centerDepth(_ depthMap: CVPixelBuffer) -> Float? {
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let w = CVPixelBufferGetWidth(depthMap), h = CVPixelBufferGetHeight(depthMap)
        let d = base.advanced(by: (h / 2) * CVPixelBufferGetBytesPerRow(depthMap)).assumingMemoryBound(to: Float32.self)[w / 2]
        return d.isFinite && d > 0 ? d : nil
    }
}

/// Сохраняет кадр как набор данных: сырая глубина Float32, уверенность, RGB, параметры камеры.
enum DepthFrameWriter {
    static let ci = CIContext()

    static func save(frame: ARFrame, to dir: URL, index: Int, includeRGB: Bool = true) throws {
        guard let depth = frame.sceneDepth else { return }
        let name = String(format: "%04d", index)
        let dm = depth.depthMap
        let w = CVPixelBufferGetWidth(dm), h = CVPixelBufferGetHeight(dm)
        try copyPlane(dm, bytesPerPixel: 4).write(to: dir.appendingPathComponent("depth_\(name).bin"))
        if let conf = depth.confidenceMap {
            try copyPlane(conf, bytesPerPixel: 1).write(to: dir.appendingPathComponent("confidence_\(name).bin"))
        }
        if let cg = DepthColorizer.image(from: dm), let png = UIImage(cgImage: cg).pngData() {
            try png.write(to: dir.appendingPathComponent("depth_\(name).png"))
        }
        let rgb = CIImage(cvPixelBuffer: frame.capturedImage)
        if includeRGB, let cs = CGColorSpace(name: CGColorSpace.sRGB), let jpg = ci.jpegRepresentation(of: rgb, colorSpace: cs, options: [:]) {
            try jpg.write(to: dir.appendingPathComponent("rgb_\(name).jpg"))
        }
        let K = frame.camera.intrinsics, res = frame.camera.imageResolution
        let sx = Double(w) / Double(res.width), sy = Double(h) / Double(res.height)
        let T = frame.camera.transform
        let cols = [T.columns.0, T.columns.1, T.columns.2, T.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }.map { Double($0) }
        let meta: [String: Any] = [
            "depth_width": w, "depth_height": h,
            "depth_format": "float32 little-endian, metres, row-major, sensor (landscape) orientation",
            "confidence_format": "uint8: 0 low, 1 medium, 2 high",
            "rgb_width": Int(res.width), "rgb_height": Int(res.height),
            "intrinsics_rgb_fx_fy_cx_cy": [K[0][0], K[1][1], K[2][0], K[2][1]].map { Double($0) },
            "intrinsics_depth_fx_fy_cx_cy": [Double(K[0][0]) * sx, Double(K[1][1]) * sy, Double(K[2][0]) * sx, Double(K[2][1]) * sy],
            "camera_to_world_column_major": cols,
            "timestamp_s": frame.timestamp,
        ]
        let json = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: dir.appendingPathComponent("meta_\(name).json"))
    }

    private static func copyPlane(_ pb: CVPixelBuffer, bytesPerPixel: Int) -> Data {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
        var out = Data(capacity: w * h * bytesPerPixel)
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return out }
        for v in 0..<h {
            out.append(base.advanced(by: v * row).assumingMemoryBound(to: UInt8.self), count: w * bytesPerPixel)
        }
        return out
    }
}
