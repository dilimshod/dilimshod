import simd
import RoomPlan
import SwiftUI
import UIKit

/// Режим «Комната»: RoomPlan + 2D-план с размерами (PNG и PDF).
final class RoomCaptureController: NSObject, ObservableObject, RoomCaptureViewDelegate {
    @Published private(set) var isScanning = false
    @Published private(set) var room: CapturedRoom?
    @Published var status = ""

    private(set) lazy var captureView: RoomCaptureView = {
        let v = RoomCaptureView(frame: .zero)
        v.delegate = self
        return v
    }()

    override init() { super.init() }
    required init?(coder: NSCoder) { super.init() }   // RoomCaptureViewDelegate наследует NSCoding
    func encode(with coder: NSCoder) {}

    func start() {
        guard RoomCaptureSession.isSupported else { status = "RoomPlan не поддерживается на этом iPhone"; return }
        room = nil
        captureView.captureSession.run(configuration: RoomCaptureSession.Configuration())
        isScanning = true
    }

    func stop() {
        guard isScanning else { return }
        captureView.captureSession.stop()
        isScanning = false
    }

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool { true }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        DispatchQueue.main.async {
            if let error { self.status = "Ошибка: \(error.localizedDescription)" }
            self.room = processedResult
        }
    }

    func save(to library: ScanLibrary) throws {
        guard let room else { return }
        let (id, folder) = try ScanPaths.newFolder(kind: .room)
        try room.export(to: folder.appendingPathComponent("room.usdz"), exportOptions: .parametric)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(room).write(to: folder.appendingPathComponent("room.json"))
        let plan = FloorPlan(room)
        let png = plan.image(size: CGSize(width: 1600, height: 1600))
        try png.pngData()?.write(to: folder.appendingPathComponent("floorplan.png"))
        try plan.pdf().write(to: folder.appendingPathComponent("floorplan.pdf"))
        let item = ScanItem(id: id, name: ScanPaths.defaultName(.room), kind: .room, created: Date(),
                            files: ["room.usdz", "room.json", "floorplan.png", "floorplan.pdf"],
                            info: ["Стен": "\(room.walls.count)", "Дверей": "\(room.doors.count)", "Окон": "\(room.windows.count)",
                                   "Проёмов": "\(room.openings.count)", "Объектов": "\(room.objects.count)",
                                   "Длина стен": metresText(plan.totalWallLength, digits: 1),
                                   "Площадь стен": String(format: "%.1f м²", plan.wallArea).replacingOccurrences(of: ".", with: ",")])
        Thumbnail.save(plan.image(size: CGSize(width: 640, height: 480)), to: item)
        library.add(item)
    }
}

/// Вид сверху: стены, двери, окна, мебель; подписи длин стен; масштабная линейка 1 м.
struct FloorPlan {
    struct Seg { var a: CGPoint; var b: CGPoint; var length: Float }
    var walls: [Seg] = []
    var doors: [Seg] = []
    var windows: [Seg] = []
    var openings: [Seg] = []
    var objects: [(corners: [CGPoint], label: String)] = []
    var wallArea: Float = 0
    var totalWallLength: Float { walls.reduce(0) { $0 + $1.length } }

    init(_ r: CapturedRoom) {
        func seg(_ s: CapturedRoom.Surface) -> Seg {
            let t = s.transform
            let c = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
            let d = simd_normalize(SIMD3<Float>(t.columns.0.x, t.columns.0.y, t.columns.0.z))
            let a = c - d * s.dimensions.x / 2, b = c + d * s.dimensions.x / 2
            return Seg(a: CGPoint(x: CGFloat(a.x), y: CGFloat(a.z)), b: CGPoint(x: CGFloat(b.x), y: CGFloat(b.z)), length: s.dimensions.x)
        }
        walls = r.walls.map(seg)
        doors = r.doors.map(seg)
        windows = r.windows.map(seg)
        openings = r.openings.map(seg)
        wallArea = r.walls.reduce(0) { $0 + $1.dimensions.x * $1.dimensions.y }
        objects = r.objects.map { o in
            let t = o.transform
            let c = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
            let X = SIMD3<Float>(t.columns.0.x, t.columns.0.y, t.columns.0.z) * o.dimensions.x / 2
            let Z = SIMD3<Float>(t.columns.2.x, t.columns.2.y, t.columns.2.z) * o.dimensions.z / 2
            let pts = [c - X - Z, c + X - Z, c + X + Z, c - X + Z].map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.z)) }
            return (pts, Self.name(o.category))
        }
    }

    static func name(_ c: CapturedRoom.Object.Category) -> String {
        switch c {
        case .storage: return "Шкаф"
        case .refrigerator: return "Холодильник"
        case .stove: return "Плита"
        case .bed: return "Кровать"
        case .sink: return "Раковина"
        case .washerDryer: return "Стиральная"
        case .toilet: return "Унитаз"
        case .bathtub: return "Ванна"
        case .oven: return "Духовка"
        case .dishwasher: return "Посудомойка"
        case .table: return "Стол"
        case .sofa: return "Диван"
        case .chair: return "Стул"
        case .fireplace: return "Камин"
        case .television: return "ТВ"
        case .stairs: return "Лестница"
        @unknown default: return "Объект"
        }
    }

    func draw(in ctx: CGContext, size: CGSize) {
        UIColor.white.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
        let all = (walls + doors + windows + openings).flatMap { [$0.a, $0.b] } + objects.flatMap { $0.corners }
        guard let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(),
              let minY = all.map(\.y).min(), let maxY = all.map(\.y).max() else { return }
        let margin = size.width * 0.1
        let s = min((size.width - 2 * margin) / max(0.1, maxX - minX), (size.height - 2 * margin - 40) / max(0.1, maxY - minY))
        let ox = (size.width - (maxX - minX) * s) / 2, oy = 40 + (size.height - 40 - (maxY - minY) * s) / 2
        func P(_ p: CGPoint) -> CGPoint { CGPoint(x: ox + (p.x - minX) * s, y: oy + (p.y - minY) * s) }
        let lw = max(2, size.width / 220)

        for o in objects {
            let path = UIBezierPath()
            path.move(to: P(o.corners[0])); o.corners.dropFirst().forEach { path.addLine(to: P($0)) }; path.close()
            UIColor(white: 0.9, alpha: 1).setFill(); path.fill()
            UIColor(white: 0.6, alpha: 1).setStroke(); path.lineWidth = lw / 2; path.stroke()
            let c = o.corners.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x / 4, y: $0.y + $1.y / 4) }
            text(o.label, at: P(c), size: size.width / 70, color: .darkGray)
        }
        func line(_ g: Seg, _ color: UIColor, _ w: CGFloat, dash: Bool = false) {
            let p = UIBezierPath(); p.move(to: P(g.a)); p.addLine(to: P(g.b))
            p.lineWidth = w; p.lineCapStyle = .square
            if dash { p.setLineDash([w * 2, w * 1.5], count: 2, phase: 0) }
            color.setStroke(); p.stroke()
        }
        walls.forEach { line($0, .black, lw * 2.2) }
        openings.forEach { line($0, .white, lw * 2.6); line($0, .gray, lw * 0.8, dash: true) }
        doors.forEach { line($0, .white, lw * 2.6); line($0, UIColor(red: 0.85, green: 0.45, blue: 0.1, alpha: 1), lw * 1.4) }
        windows.forEach { line($0, .white, lw * 2.6); line($0, UIColor(red: 0.1, green: 0.5, blue: 0.95, alpha: 1), lw * 1.4) }
        for w in walls where w.length > 0.3 {
            let a = P(w.a), b = P(w.b)
            let dx = b.x - a.x, dy = b.y - a.y, l = max(1, hypot(dx, dy))
            let off = size.width / 40
            let m = CGPoint(x: (a.x + b.x) / 2 - dy / l * off, y: (a.y + b.y) / 2 + dx / l * off)
            text(metresText(w.length), at: m, size: size.width / 55, color: .black)
        }
        text(String(format: "Стен: %d · периметр %.1f м", walls.count, totalWallLength).replacingOccurrences(of: ".", with: ","),
             at: CGPoint(x: size.width / 2, y: 26), size: size.width / 45, color: .black)
        let bar = CGRect(x: margin, y: size.height - margin / 2, width: s, height: lw)
        UIColor.black.setFill(); UIBezierPath(rect: bar).fill()
        text("1 м", at: CGPoint(x: bar.midX, y: bar.minY - size.width / 60), size: size.width / 60, color: .black)
    }

    private func text(_ s: String, at p: CGPoint, size: CGFloat, color: UIColor) {
        let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: color]
        let str = NSAttributedString(string: s, attributes: a)
        let sz = str.size()
        str.draw(at: CGPoint(x: p.x - sz.width / 2, y: p.y - sz.height / 2))
    }

    func image(size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { draw(in: $0.cgContext, size: size) }
    }

    func pdf() -> Data {
        let rect = CGRect(x: 0, y: 0, width: 842, height: 595)    // A4 альбомная, pt
        return UIGraphicsPDFRenderer(bounds: rect).pdfData { c in
            c.beginPage()
            draw(in: c.cgContext, size: rect.size)
        }
    }
}

struct RoomCaptureScreen: View {
    @EnvironmentObject private var library: ScanLibrary
    @StateObject private var ctl = RoomCaptureController()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            RoomViewContainer(view: ctl.captureView).ignoresSafeArea()
            VStack {
                HStack {
                    Button { ctl.stop(); dismiss() } label: {
                        Image(systemName: "xmark").font(.headline).padding(12).background(.ultraThinMaterial, in: Circle())
                    }
                    Spacer()
                }
                Spacer()
                if !ctl.status.isEmpty {
                    Text(ctl.status).font(.footnote).foregroundStyle(.yellow)
                        .padding(8).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                }
                if ctl.isScanning {
                    Button { ctl.stop() } label: { Text("Готово").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14) }
                        .buttonStyle(.borderedProminent)
                } else if ctl.room != nil {
                    HStack {
                        Button { ctl.start() } label: { Text("Заново").padding(.vertical, 14).padding(.horizontal, 10) }
                            .buttonStyle(.bordered)
                        Button {
                            do { try ctl.save(to: library); dismiss() } catch { ctl.status = "Ошибка сохранения: \(error.localizedDescription)" }
                        } label: { Text("Сохранить").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14) }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    ProgressView("Обработка…")
                }
            }
            .padding(16)
        }
        .onAppear { ctl.start() }
        .onDisappear { ctl.stop() }
    }
}

struct RoomViewContainer: UIViewRepresentable {
    let view: RoomCaptureView
    func makeUIView(context: Context) -> RoomCaptureView { view }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}
