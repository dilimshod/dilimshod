import simd
import ARKit
import SceneKit
import SwiftUI

/// Управляет ARSession с LiDAR: облако точек, сетка, глубина, рулетка, анализ покрытия.
/// Кадры ARKit обрабатываются в фоновой очереди `queue`; @Published меняются только на главном потоке.
final class ScanController: NSObject, ObservableObject, ARSessionDelegate, ARSCNViewDelegate {
    @Published private(set) var mode: ScanMode = .cloud
    @Published private(set) var isRecording = true
    @Published private(set) var pointCount = 0
    @Published private(set) var meshFaces = 0
    @Published private(set) var centerDistance: Float?
    @Published private(set) var depthImage: UIImage?
    @Published var depthOverlay = true
    @Published private(set) var savedDepthFrames = 0
    @Published private(set) var measurements: [Float] = []
    @Published private(set) var waitingSecondPoint = false
    @Published private(set) var report: String?
    @Published var status = ""
    @Published private(set) var busy = false
    @Published private(set) var lidarAvailable = true
    @Published private(set) var streaming = false
    @Published private(set) var streamURL: String?
    @Published private(set) var streamClients = 0
    @Published private(set) var streamFPS = 0
    /// Изображение камеры скрыто: на экране только данные сканера.
    @Published private(set) var cameraHidden = false

    let sceneView = ARSCNView(frame: .zero)

    private let queue = DispatchQueue(label: "lidar.process", qos: .userInitiated)
    private let cloud = PointAccumulator()
    private let cloudNode = SCNNode()
    private let measureRoot = SCNNode()
    private var measurePoints: [SIMD3<Float>] = []
    private var lastRoad: RoadReport?

    // Читаются из фоновых потоков (простые значения).
    private var activeMode: ScanMode = .cloud
    private var recording = true
    private var meshVisible = false
    private var saveDepthRequested = false
    private var depthFolder: URL?
    private var depthIndex = 0
    private var frameIndex = 0
    private var lastCloudRender = Date.distantPast
    private var running = false
    private let server = LiveServer()
    private var streamOn = false
    private var hideCamera = false
    private var lastStreamTime: TimeInterval = 0
    private var sentInSecond = 0
    private var secondStart: TimeInterval = 0
    /// Целевая частота трансляции, кадров/с (кадр ≈ 0,3 МБ).
    var streamRate: Double = 10

    override init() {
        super.init()
        sceneView.session.delegate = self
        sceneView.session.delegateQueue = queue
        sceneView.delegate = self
        sceneView.automaticallyUpdatesLighting = false
        sceneView.rendersCameraGrain = false
        sceneView.scene.rootNode.addChildNode(cloudNode)
        sceneView.scene.rootNode.addChildNode(measureRoot)
        measureRoot.isHidden = true
        server.onClientsChanged = { [weak self] n in DispatchQueue.main.async { self?.streamClients = n } }
        server.onError = { [weak self] e in DispatchQueue.main.async { self?.status = "Трансляция: \(e)" } }
    }

    // MARK: Трансляция в браузер

    /// Камера продолжает работать для трекинга ARKit (без неё LiDAR-скан не собирается),
    /// но её изображение не показывается, не сохраняется и не передаётся в трансляцию.
    func toggleCamera() {
        cameraHidden.toggle()
        hideCamera = cameraHidden
        sceneView.scene.background.intensity = cameraHidden ? 0 : 1
        if cameraHidden { depthOverlay = true }
    }

    func toggleStreaming() {
        if streaming {
            server.stop()
            streaming = false
            streamOn = false
            streamURL = nil
            UIApplication.shared.isIdleTimerDisabled = false
            return
        }
        do {
            try server.start()
            streaming = true
            streamOn = true
            if let ip = LiveServer.localAddress() {
                streamURL = "http://\(ip):\(LiveServer.httpPort.rawValue)"
            } else {
                streamURL = nil
                status = "Нет Wi-Fi: подключите iPhone и компьютер к одной сети"
            }
            UIApplication.shared.isIdleTimerDisabled = true
        } catch {
            status = "Трансляция не запустилась: \(error.localizedDescription)"
        }
    }

    // MARK: Сессия

    func start(reset: Bool = false) {
        guard ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) else {
            lidarAvailable = false
            status = "На этом устройстве нет LiDAR"
            return
        }
        let c = ARWorldTrackingConfiguration()
        c.frameSemantics = [.sceneDepth]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            c.sceneReconstruction = .meshWithClassification
        }
        sceneView.session.run(c, options: reset ? [.resetTracking, .removeExistingAnchors] : [])
        running = true
    }

    func pause() {
        sceneView.session.pause()
        running = false
    }

    func setMode(_ m: ScanMode) {
        let old = mode
        mode = m
        activeMode = m
        meshVisible = (m == .mesh)
        cloudNode.isHidden = !(m == .cloud || m == .road)
        measureRoot.isHidden = (m != .measure)
        if m != .road { report = nil }
        if m == .road, let r = lastRoad { report = r.text }
        refreshMeshNodes()
        if m == .room {
            pause()
        } else if old == .room || !running {
            start()
        }
        if m == .cloud || m == .road { queue.async { self.renderCloud() } }
    }

    func toggleRecording() {
        isRecording.toggle()
        recording = isRecording
    }

    func reset() {
        switch mode {
        case .cloud, .road:
            clearCloud()
        case .measure:
            measurePoints.removeAll()
            rebuildMeasure()
        case .mesh:
            // Новый трекинг меняет систему координат — очищаем всё, что к ней привязано.
            start(reset: true)
            clearCloud()
            measurePoints.removeAll()
            rebuildMeasure()
            meshFaces = 0
        case .depth:
            depthFolder = nil
            depthIndex = 0
            savedDepthFrames = 0
        case .room:
            break
        }
    }

    private func clearCloud() {
        queue.async {
            self.cloud.reset()
            self.lastRoad = nil
            DispatchQueue.main.async {
                self.cloudNode.geometry = nil
                self.pointCount = 0
                self.report = nil
            }
        }
    }

    // MARK: Кадры

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        frameIndex += 1
        let m = activeMode

        if frameIndex % 4 == 0, let depth = frame.sceneDepth {
            let dist = DepthColorizer.centerDepth(depth.depthMap)
            var img: UIImage?
            if m == .depth, let cg = DepthColorizer.image(from: depth.depthMap) {
                // Карта глубины в ориентации сенсора (альбомная) — поворачиваем для портрета.
                img = UIImage(cgImage: cg, scale: 1, orientation: .right)
            }
            DispatchQueue.main.async {
                self.centerDistance = dist
                if m == .depth { self.depthImage = img }
            }
        }

        if streamOn && server.clientCount > 0 && frame.timestamp - lastStreamTime >= 1 / streamRate {
            lastStreamTime = frame.timestamp
            if let packet = FramePacket.make(frame, includeColor: !hideCamera) { server.broadcast(packet) }
            sentInSecond += 1
        }
        if frame.timestamp - secondStart >= 1 {
            let fps = sentInSecond
            sentInSecond = 0
            secondStart = frame.timestamp
            DispatchQueue.main.async { self.streamFPS = fps }
        }

        if m == .depth && saveDepthRequested {
            saveDepthRequested = false
            saveDepth(frame)
        }

        if (m == .cloud || m == .road) && recording && frameIndex % 3 == 0 {
            cloud.add(frame: frame, useRGB: !hideCamera)
            if Date().timeIntervalSince(lastCloudRender) > 0.8 { renderCloud() }
        }

        if m == .mesh && frameIndex % 30 == 0 {
            let faces = frame.anchors.compactMap { $0 as? ARMeshAnchor }.reduce(0) { $0 + $1.geometry.faces.count }
            DispatchQueue.main.async { self.meshFaces = faces }
        }
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let s: String
        switch camera.trackingState {
        case .normal: s = ""
        case .notAvailable: s = "Трекинг недоступен"
        case .limited(let reason):
            switch reason {
            case .excessiveMotion: s = "Двигайтесь медленнее"
            case .insufficientFeatures: s = "Мало деталей в кадре"
            case .initializing: s = "Инициализация…"
            case .relocalizing: s = "Восстановление позиции…"
            @unknown default: s = "Ограниченный трекинг"
            }
        }
        DispatchQueue.main.async { self.status = s }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async { self.status = error.localizedDescription }
    }

    /// Только в `queue`.
    private func renderCloud() {
        lastCloudRender = Date()
        let g = cloud.geometry(useDeviation: activeMode == .road)
        let n = cloud.count
        DispatchQueue.main.async {
            self.cloudNode.geometry = g
            self.pointCount = n
        }
    }

    // MARK: Сетка

    func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        guard let m = anchor as? ARMeshAnchor else { return nil }
        let node = SCNNode()
        if meshVisible { node.geometry = MeshBuilder.geometry(from: m.geometry) }
        node.isHidden = !meshVisible
        return node
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let m = anchor as? ARMeshAnchor else { return }
        node.isHidden = !meshVisible
        if meshVisible { node.geometry = MeshBuilder.geometry(from: m.geometry) }
    }

    private func refreshMeshNodes() {
        guard let anchors = sceneView.session.currentFrame?.anchors else { return }
        for a in anchors {
            guard let m = a as? ARMeshAnchor, let node = sceneView.node(for: m) else { continue }
            if meshVisible { node.geometry = MeshBuilder.geometry(from: m.geometry) }
            node.isHidden = !meshVisible
        }
    }

    // MARK: Глубина

    func requestDepthSave() { saveDepthRequested = true }

    /// Только в `queue`.
    private func saveDepth(_ frame: ARFrame) {
        do {
            if depthFolder == nil { depthFolder = try ScanStore.newFolder("depth") }
            depthIndex += 1
            try DepthFrameWriter.save(frame: frame, to: depthFolder!, index: depthIndex, includeRGB: !hideCamera)
            let n = depthIndex
            DispatchQueue.main.async { self.savedDepthFrames = n }
        } catch {
            DispatchQueue.main.async { self.status = "Ошибка записи: \(error.localizedDescription)" }
        }
    }

    // MARK: Рулетка

    func addMeasurePoint() {
        let center = CGPoint(x: sceneView.bounds.midX, y: sceneView.bounds.midY)
        guard let q = sceneView.raycastQuery(from: center, allowing: .estimatedPlane, alignment: .any),
              let hit = sceneView.session.raycast(q).first else {
            status = "Поверхность не найдена — подойдите ближе"
            return
        }
        let t = hit.worldTransform.columns.3
        measurePoints.append(SIMD3<Float>(t.x, t.y, t.z))
        status = ""
        rebuildMeasure()
    }

    func undoMeasure() {
        guard !measurePoints.isEmpty else { return }
        measurePoints.removeLast()
        rebuildMeasure()
    }

    private func rebuildMeasure() {
        measureRoot.childNodes.forEach { $0.removeFromParentNode() }
        var dists: [Float] = []
        for (i, p) in measurePoints.enumerated() {
            measureRoot.addChildNode(Self.sphere(at: p))
            if i % 2 == 1 {
                let a = measurePoints[i - 1]
                let d = simd_distance(a, p)
                dists.append(d)
                measureRoot.addChildNode(Self.segment(a, p))
                measureRoot.addChildNode(Self.label(metres(d), at: (a + p) / 2 + SIMD3<Float>(0, 0.025, 0)))
            }
        }
        measurements = dists
        waitingSecondPoint = measurePoints.count % 2 == 1
    }

    private static func material(_ c: UIColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = c
        return m
    }

    private static func sphere(at p: SIMD3<Float>) -> SCNNode {
        let s = SCNSphere(radius: 0.007)
        s.materials = [material(.white)]
        let n = SCNNode(geometry: s)
        n.simdPosition = p
        return n
    }

    private static func segment(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SCNNode {
        let c = SCNCylinder(radius: 0.0025, height: CGFloat(simd_distance(a, b)))
        c.materials = [material(.systemYellow)]
        let n = SCNNode(geometry: c)
        n.simdPosition = (a + b) / 2
        n.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: simd_normalize(b - a))
        return n
    }

    private static func label(_ text: String, at p: SIMD3<Float>) -> SCNNode {
        let t = SCNText(string: text, extrusionDepth: 0)
        t.font = UIFont.systemFont(ofSize: 10, weight: .semibold)
        t.flatness = 0.2
        t.materials = [material(.white)]
        let n = SCNNode(geometry: t)
        let (mn, mx) = n.boundingBox
        n.pivot = SCNMatrix4MakeTranslation((mn.x + mx.x) / 2, mn.y, 0)
        n.scale = SCNVector3(x: 0.003, y: 0.003, z: 0.003)
        n.simdPosition = p
        n.constraints = [SCNBillboardConstraint()]
        return n
    }

    // MARK: Дорога

    func analyzeRoad() {
        if isRecording { toggleRecording() }   // анализ на зафиксированном облаке
        busy = true
        queue.async {
            let r = self.cloud.analyzeRoad()
            self.lastRoad = r
            self.renderCloud()
            DispatchQueue.main.async {
                self.busy = false
                self.report = r?.text ?? "Мало точек на плоскости: отсканируйте участок покрытия"
            }
        }
    }

    // MARK: Экспорт

    func export(completion: @escaping ([URL]) -> Void) {
        let m = mode
        let meshAnchors = sceneView.session.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
        let pts = measurePoints, dists = measurements
        let depthDir = depthFolder
        busy = true
        queue.async {
            var urls: [URL] = []
            do {
                switch m {
                case .cloud:
                    guard self.cloud.count > 0 else { break }
                    let dir = try ScanStore.newFolder("cloud")
                    let u = dir.appendingPathComponent("cloud.ply")
                    try self.cloud.writePLY(to: u)
                    urls = [u]
                case .road:
                    guard self.cloud.count > 0 else { break }
                    if self.lastRoad == nil { self.lastRoad = self.cloud.analyzeRoad() }
                    let dir = try ScanStore.newFolder("road")
                    let ply = dir.appendingPathComponent("road.ply")
                    try self.cloud.writePLY(to: ply)
                    urls = [ply]
                    if let r = self.lastRoad {
                        let txt = dir.appendingPathComponent("road_report.txt")
                        try (r.text + "\n\nОценка по данным LiDAR iPhone; проверяйте рейкой/щупом.\n").write(to: txt, atomically: true, encoding: .utf8)
                        var csv = "u_m,v_m,mean_deviation_cm,points\n"
                        for c in r.cells {
                            csv += String(format: "%.2f,%.2f,%.2f,%d\n", Float(c.u) * RoadReport.cellSize, Float(c.v) * RoadReport.cellSize, c.mean * 100, c.n)
                        }
                        let g = dir.appendingPathComponent("road_grid_2cm.csv")
                        try csv.write(to: g, atomically: true, encoding: .utf8)
                        urls += [txt, g]
                    }
                case .mesh:
                    guard !meshAnchors.isEmpty else { break }
                    let dir = try ScanStore.newFolder("mesh")
                    let u = dir.appendingPathComponent("mesh.obj")
                    _ = try MeshBuilder.writeOBJ(anchors: meshAnchors, to: u)
                    urls = [u]
                case .measure:
                    guard !dists.isEmpty else { break }
                    let dir = try ScanStore.newFolder("measure")
                    var csv = "n,ax,ay,az,bx,by,bz,distance_m\n"
                    for (i, d) in dists.enumerated() {
                        let a = pts[2 * i], b = pts[2 * i + 1]
                        csv += String(format: "%d,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f,%.4f\n", i + 1, a.x, a.y, a.z, b.x, b.y, b.z, d)
                    }
                    let u = dir.appendingPathComponent("measurements.csv")
                    try csv.write(to: u, atomically: true, encoding: .utf8)
                    urls = [u]
                case .depth:
                    if let depthDir {
                        urls = (try? FileManager.default.contentsOfDirectory(at: depthDir, includingPropertiesForKeys: nil))?
                            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
                    }
                case .room:
                    break
                }
            } catch {
                DispatchQueue.main.async { self.status = "Ошибка экспорта: \(error.localizedDescription)" }
            }
            DispatchQueue.main.async {
                self.busy = false
                if urls.isEmpty && self.status.isEmpty { self.status = "Нечего экспортировать" }
                completion(urls)
            }
        }
    }
}
