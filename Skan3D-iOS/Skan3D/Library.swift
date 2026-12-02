import simd
import Foundation
import SwiftUI
import SceneKit

/// Один скан в галерее: папка Documents/Scans3D/<id>/ с meta.json, thumbnail.jpg и файлами модели.
struct ScanItem: Codable, Identifiable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case lidar, photo, room
        var id: String { rawValue }
        var title: String {
            switch self {
            case .lidar: return "LiDAR"
            case .photo: return "Фото"
            case .room: return "Комната"
            }
        }
        var subtitle: String {
            switch self {
            case .lidar: return "Цветная сетка за секунды"
            case .photo: return "Фотограмметрия объекта"
            case .room: return "План и 3D помещения"
            }
        }
        var icon: String {
            switch self {
            case .lidar: return "cube.transparent"
            case .photo: return "camera.aperture"
            case .room: return "square.split.bottomrightquarter"
            }
        }
    }

    var id: String
    var name: String
    var kind: Kind
    var created: Date
    var files: [String]
    var info: [String: String]

    var folder: URL { ScanPaths.root.appendingPathComponent(id, isDirectory: true) }
    func url(_ file: String) -> URL { folder.appendingPathComponent(file) }
    var thumbnailURL: URL { url("thumbnail.jpg") }
    var fileURLs: [URL] { files.map { url($0) }.filter { FileManager.default.fileExists(atPath: $0.path) } }
    var sizeText: String {
        var bytes: Int64 = 0
        for u in fileURLs {
            let size: Int? = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            bytes += Int64(size ?? 0)
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

enum ScanPaths {
    static var root: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Scans3D", isDirectory: true)
    }

    static func newFolder(kind: ScanItem.Kind) throws -> (id: String, url: URL) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let id = "\(f.string(from: Date()))-\(kind.rawValue)-\(UUID().uuidString.prefix(4))"
        let url = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return (id, url)
    }

    static func defaultName(_ kind: ScanItem.Kind) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMM, HH:mm"
        return "\(kind.title) · \(f.string(from: Date()))"
    }

    static func writeMeta(_ item: ScanItem) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(item).write(to: item.url("meta.json"))
    }
}

/// Галерея сканов. Меняется только на главном потоке.
final class ScanLibrary: ObservableObject {
    @Published private(set) var items: [ScanItem] = []

    init() { reload() }

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(at: ScanPaths.root, withIntermediateDirectories: true)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let dirs = (try? fm.contentsOfDirectory(at: ScanPaths.root, includingPropertiesForKeys: nil)) ?? []
        items = dirs.compactMap { d in
            guard let data = try? Data(contentsOf: d.appendingPathComponent("meta.json")) else { return nil }
            return try? dec.decode(ScanItem.self, from: data)
        }
        .sorted { $0.created > $1.created }
    }

    func add(_ item: ScanItem) {
        try? ScanPaths.writeMeta(item)
        reload()
    }

    func rename(_ item: ScanItem, to name: String) {
        var it = item
        it.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? item.name : name
        add(it)
    }

    func delete(_ item: ScanItem) {
        try? FileManager.default.removeItem(at: item.folder)
        reload()
    }

    func item(id: String) -> ScanItem? { items.first { $0.id == id } }
}

// MARK: Миниатюры

enum Thumbnail {
    /// Рендер сцены SceneKit без экрана: камера смотрит на центр модели сверху-сбоку.
    static func render(_ scene: SCNScene, size: CGSize = CGSize(width: 640, height: 480)) -> UIImage? {
        let (mn, mx) = scene.rootNode.boundingBox
        let c = SCNVector3((mn.x + mx.x) / 2, (mn.y + mx.y) / 2, (mn.z + mx.z) / 2)
        let r = max(0.05, Float(sqrt(pow(Double(mx.x - mn.x), 2) + pow(Double(mx.y - mn.y), 2) + pow(Double(mx.z - mn.z), 2))) / 2)
        let cam = SCNNode()
        cam.camera = SCNCamera()
        cam.camera?.zNear = Double(r) * 0.01
        cam.camera?.zFar = Double(r) * 20
        cam.simdPosition = SIMD3<Float>(c.x + r * 1.1, c.y + r * 0.9, c.z + r * 1.5)
        scene.rootNode.addChildNode(cam)
        cam.simdLook(at: SIMD3<Float>(c.x, c.y, c.z))
        defer { cam.removeFromParentNode() }
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = scene
        renderer.pointOfView = cam
        renderer.autoenablesDefaultLighting = true
        let old = scene.background.contents
        scene.background.contents = UIColor(white: 0.13, alpha: 1)
        let img = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
        scene.background.contents = old
        return img
    }

    static func save(_ image: UIImage?, to item: ScanItem) {
        guard let image, let data = image.jpegData(compressionQuality: 0.8) else { return }
        try? data.write(to: item.thumbnailURL)
    }
}

func metresText(_ v: Float, digits: Int = 2) -> String {
    String(format: "%.\(digits)f м", v).replacingOccurrences(of: ".", with: ",")
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct ShareItem: Identifiable {
    let id = UUID()
    let urls: [URL]
}
