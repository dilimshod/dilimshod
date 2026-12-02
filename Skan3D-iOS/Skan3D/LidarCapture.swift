import simd
import ARKit
import SceneKit
import SwiftUI

/// LiDAR-режим: ARKit строит сетку, параллельно собираются кадры-эталоны для окраски.
final class LidarCaptureController: NSObject, ObservableObject, ARSessionDelegate, ARSCNViewDelegate {
    @Published private(set) var isRecording = false
    @Published private(set) var faces = 0
    @Published private(set) var keyframeCount = 0
    @Published private(set) var progress: Double?
    @Published private(set) var stage = ""
    @Published var status = ""

    let view = ARSCNView(frame: .zero)
    static let maxKeyframes = 90

    private let queue = DispatchQueue(label: "skan3d.lidar", qos: .userInitiated)
    private var keyframes: [Keyframe] = []
    private var lastKF: (t: TimeInterval, T: simd_float4x4)?
    private var recording = false
    private var frameIndex = 0

    override init() {
        super.init()
        view.session.delegate = self
        view.session.delegateQueue = queue
        view.delegate = self
        view.automaticallyUpdatesLighting = false
        view.rendersCameraGrain = false
    }

    var supported: Bool {
        ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) && ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    }

    func startSession() {
        guard supported else { status = "Нужен iPhone с LiDAR (12 Pro и новее)"; return }
        let c = ARWorldTrackingConfiguration()
        c.sceneReconstruction = .mesh
        c.frameSemantics = [.sceneDepth]
        view.session.run(c, options: [.resetTracking, .removeExistingAnchors])
    }

    func stopSession() { view.session.pause() }

    /// Запись начинается с чистой сетки.
    func startRecording() {
        startSession()
        queue.async {
            self.keyframes.removeAll()
            self.lastKF = nil
            self.recording = true
        }
        isRecording = true
        keyframeCount = 0
    }

    // MARK: ARKit

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        frameIndex += 1
        if frameIndex % 30 == 0 {
            let f = frame.anchors.compactMap { $0 as? ARMeshAnchor }.reduce(0) { $0 + $1.geometry.faces.count }
            DispatchQueue.main.async { self.faces = f }
        }
        guard recording, keyframes.count < Self.maxKeyframes, case .normal = frame.camera.trackingState else { return }
        let T = frame.camera.transform
        if let last = lastKF {
            if frame.timestamp - last.t < 0.35 { return }
            let move = simd_distance(SIMD3(T.columns.3.x, T.columns.3.y, T.columns.3.z), SIMD3(last.T.columns.3.x, last.T.columns.3.y, last.T.columns.3.z))
            let fa = SIMD3(T.columns.2.x, T.columns.2.y, T.columns.2.z), fb = SIMD3(last.T.columns.2.x, last.T.columns.2.y, last.T.columns.2.z)
            if move < 0.08 && simd_dot(fa, fb) > cos(Float.pi / 18) { return }   // < 8 см и < 10°
        }
        guard let kf = Keyframe.make(frame) else { return }
        keyframes.append(kf)
        lastKF = (frame.timestamp, T)
        let n = keyframes.count
        DispatchQueue.main.async { self.keyframeCount = n }
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let s: String
        switch camera.trackingState {
        case .normal: s = ""
        case .notAvailable: s = "Трекинг недоступен"
        case .limited(.excessiveMotion): s = "Двигайтесь медленнее"
        case .limited(.insufficientFeatures): s = "Мало деталей в кадре"
        case .limited: s = "Инициализация…"
        }
        DispatchQueue.main.async { self.status = s }
    }

    func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        guard let m = anchor as? ARMeshAnchor else { return nil }
        return SCNNode(geometry: MeshWireframe.geometry(m.geometry))
    }

    func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let m = anchor as? ARMeshAnchor else { return }
        node.geometry = MeshWireframe.geometry(m.geometry)
    }

    // MARK: Завершение

    func finish(library: ScanLibrary, done: @escaping () -> Void) {
        let anchors = view.session.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
        guard !anchors.isEmpty else { status = "Сетка пуста — поводите iPhone над объектом"; return }
        isRecording = false
        progress = 0
        stage = "Сборка сетки"
        view.session.pause()
        queue.async {
            self.recording = false
            let kfs = self.keyframes
            self.keyframes.removeAll()
            var mesh = Mesh.from(anchors: anchors)
            self.setStage("Окраска по \(kfs.count) кадрам", 0)
            mesh.colorize(with: kfs) { p in self.setStage(nil, p * 0.8) }
            do {
                let (id, folder) = try ScanPaths.newFolder(kind: .lidar)
                self.setStage("Запись файлов", 0.82)
                try mesh.writePLY(to: folder.appendingPathComponent("model.ply"))
                try mesh.writeOBJ(to: folder.appendingPathComponent("model.obj"))
                try mesh.writeSTL(to: folder.appendingPathComponent("model.stl"))
                self.setStage(nil, 0.92)
                var files = ["model.ply", "model.obj", "model.stl"]
                if mesh.writeUSDZ(to: folder.appendingPathComponent("model.usdz")) { files.append("model.usdz") }
                let (mn, mx) = mesh.bounds
                let item = ScanItem(id: id, name: ScanPaths.defaultName(.lidar), kind: .lidar, created: Date(), files: files,
                                    info: ["Вершин": "\(mesh.positions.count)", "Треугольников": "\(mesh.triangleCount)",
                                           "Кадров для цвета": "\(kfs.count)",
                                           "Габариты": String(format: "%.2f × %.2f × %.2f м", mx.x - mn.x, mx.y - mn.y, mx.z - mn.z).replacingOccurrences(of: ".", with: ",")])
                Thumbnail.save(Thumbnail.render(mesh.scene()), to: item)
                DispatchQueue.main.async {
                    library.add(item)
                    self.progress = nil
                    done()
                }
            } catch {
                DispatchQueue.main.async { self.progress = nil; self.status = "Ошибка записи: \(error.localizedDescription)" }
            }
        }
    }

    private func setStage(_ s: String?, _ p: Double) {
        DispatchQueue.main.async {
            if let s { self.stage = s }
            self.progress = p
        }
    }
}

extension Mesh {
    var bounds: (SIMD3<Float>, SIMD3<Float>) {
        guard let f = positions.first else { return (.zero, .zero) }
        return positions.reduce((f, f)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
    }
}

struct LidarCaptureScreen: View {
    @EnvironmentObject private var library: ScanLibrary
    @StateObject private var ctl = LidarCaptureController()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            ARViewContainer(view: ctl.view).ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Button { ctl.stopSession(); dismiss() } label: {
                        Image(systemName: "xmark").font(.headline).padding(12).background(.ultraThinMaterial, in: Circle())
                    }
                    .disabled(ctl.progress != nil)
                    Spacer()
                    Label("LiDAR", systemImage: "cube.transparent")
                        .font(.footnote.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                Spacer()
                if let p = ctl.progress {
                    VStack(spacing: 8) {
                        Text(ctl.stage).font(.headline)
                        ProgressView(value: p).tint(.green)
                        Text("\(Int(p * 100)) %").font(.footnote.monospacedDigit())
                    }
                    .padding(16).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                } else {
                    VStack(spacing: 4) {
                        if !ctl.status.isEmpty { Text(ctl.status).foregroundStyle(.yellow).font(.footnote.weight(.semibold)) }
                        Text(ctl.isRecording ? "Обходите объект медленно, снимайте со всех сторон" : "Наведите на объект или помещение и нажмите запись")
                            .font(.footnote).multilineTextAlignment(.center)
                        Text("Треугольников: \(ctl.faces.formatted()) · кадров для цвета: \(ctl.keyframeCount)/\(LidarCaptureController.maxKeyframes)")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .padding(10).frame(maxWidth: .infinity).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    HStack {
                        Spacer()
                        Button {
                            if ctl.isRecording { ctl.finish(library: library) { dismiss() } } else { ctl.startRecording() }
                        } label: {
                            ZStack {
                                Circle().stroke(.white, lineWidth: 4).frame(width: 76, height: 76)
                                RoundedRectangle(cornerRadius: ctl.isRecording ? 8 : 30)
                                    .fill(ctl.isRecording ? Color.green : Color.red)
                                    .frame(width: ctl.isRecording ? 32 : 60, height: ctl.isRecording ? 32 : 60)
                            }
                        }
                        .accessibilityLabel(ctl.isRecording ? "Готово" : "Запись")
                        Spacer()
                    }
                    Text(ctl.isRecording ? "Нажмите, чтобы завершить и сохранить" : " ").font(.caption)
                }
            }
            .padding(16)
        }
        .onAppear { ctl.startSession() }
        .onDisappear { ctl.stopSession() }
    }
}

struct ARViewContainer: UIViewRepresentable {
    let view: ARSCNView
    func makeUIView(context: Context) -> ARSCNView { view }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}
