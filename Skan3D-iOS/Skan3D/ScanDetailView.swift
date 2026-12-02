import simd
import QuickLook
import SceneKit
import SwiftUI

struct ScanDetailView: View {
    @EnvironmentObject private var library: ScanLibrary
    @Environment(\.dismiss) private var dismiss
    let id: String

    @State private var scene: SCNScene?
    @State private var loadError: String?
    @State private var showPlan = false
    @State private var measuring = false
    @State private var distance: Float?
    @State private var resetToken = 0
    @State private var share: ShareItem?
    @State private var quickLook: URL?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false

    private var item: ScanItem? { library.item(id: id) }

    var body: some View {
        Group {
            if let item {
                content(item)
            } else {
                Text("Скан удалён").foregroundStyle(.secondary)
            }
        }
        .task { await load() }
    }

    private func content(_ item: ScanItem) -> some View {
        VStack(spacing: 0) {
            if item.kind == .room {
                Picker("Вид", selection: $showPlan) {
                    Text("3D").tag(false)
                    Text("План").tag(true)
                }
                .pickerStyle(.segmented).padding(.horizontal, 16).padding(.bottom, 8)
            }
            ZStack {
                if showPlan, let img = UIImage(contentsOfFile: item.url("floorplan.png").path) {
                    ScrollView([.horizontal, .vertical]) { Image(uiImage: img).resizable().scaledToFit().frame(minWidth: 360) }
                        .background(Color.white)
                } else if let scene {
                    ModelViewer(scene: scene, measuring: measuring, resetToken: resetToken) { distance = $0 }
                } else if let loadError {
                    Text(loadError).foregroundStyle(.secondary).padding()
                } else {
                    ProgressView("Загрузка модели…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.08))
            .overlay(alignment: .top) {
                if measuring {
                    Text(distance.map { "Расстояние: \(metresText($0, digits: 3))" } ?? "Коснитесь двух точек на модели")
                        .font(.callout.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule()).padding(10)
                }
            }
            infoBar(item)
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button { newName = item.name; renaming = true } label: { Label("Переименовать", systemImage: "pencil") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Удалить", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .alert("Название скана", isPresented: $renaming) {
            TextField("Название", text: $newName)
            Button("Сохранить") { library.rename(item, to: newName) }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить скан и все его файлы?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { library.delete(item); dismiss() }
        }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .sheet(item: Binding(get: { quickLook.map { QLItem(url: $0) } }, set: { quickLook = $0?.url })) { q in
            QuickLookView(url: q.url).ignoresSafeArea()
        }
    }

    private func infoBar(_ item: ScanItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                tool(measuring ? "Готово" : "Замер", measuring ? "checkmark" : "ruler") {
                    measuring.toggle(); distance = nil; resetToken += 1
                }
                .disabled(scene == nil || showPlan)
                if let usdz = item.fileURLs.first(where: { $0.pathExtension == "usdz" }) {
                    tool("В AR", "arkit") { quickLook = usdz }
                }
                tool("Экспорт", "square.and.arrow.up") { share = ShareItem(urls: item.fileURLs) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(item.kind.title)
                    ForEach(item.info.sorted(by: { $0.key < $1.key }), id: \.key) { chip("\($0.key): \($0.value)") }
                    chip("Файлы: " + item.files.map { ($0 as NSString).pathExtension.uppercased() }.joined(separator: ", "))
                    chip(item.sizeText)
                }
            }
        }
        .padding(16)
        .background(.bar)
    }

    private func tool(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) { Image(systemName: icon).font(.title3); Text(title).font(.caption.weight(.semibold)) }
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private func chip(_ s: String) -> some View {
        Text(s).font(.caption).padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color(white: 0.16), in: Capsule())
    }

    private func load() async {
        guard scene == nil, let item else { return }
        let result: Result<SCNScene, Error> = await Task.detached(priority: .userInitiated) { () -> Result<SCNScene, Error> in
            if item.kind == .lidar, let mesh = Mesh.readPLY(item.url("model.ply")) {
                return .success(mesh.scene())
            }
            let name = item.kind == .room ? "room.usdz" : "model.usdz"
            do { return .success(try SCNScene(url: item.url(name), options: nil)) } catch { return .failure(error) }
        }.value
        switch result {
        case .success(let s): scene = s
        case .failure(let e): loadError = "Не удалось открыть модель: \(e.localizedDescription)"
        }
    }
}

// MARK: Просмотрщик SceneKit с замером

struct ModelViewer: UIViewRepresentable {
    let scene: SCNScene
    let measuring: Bool
    let resetToken: Int
    let onDistance: (Float?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.scene = scene
        v.allowsCameraControl = true
        v.autoenablesDefaultLighting = true
        v.backgroundColor = UIColor(white: 0.08, alpha: 1)
        v.antialiasingMode = .multisampling4X
        v.defaultCameraController.interactionMode = .orbitTurntable
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        v.addGestureRecognizer(tap)
        context.coordinator.view = v
        scene.rootNode.addChildNode(context.coordinator.marks)
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastReset != resetToken {
            context.coordinator.lastReset = resetToken
            context.coordinator.clear()
        }
    }

    final class Coordinator: NSObject {
        var parent: ModelViewer
        weak var view: SCNView?
        let marks = SCNNode()
        var points: [SIMD3<Float>] = []
        var lastReset = 0

        init(_ p: ModelViewer) { parent = p }

        var radius: Float {
            let (mn, mx) = parent.scene.rootNode.boundingBox
            return max(0.02, simd_distance(SIMD3(mn.x, mn.y, mn.z), SIMD3(mx.x, mx.y, mx.z)) / 2)
        }

        func clear() {
            points.removeAll()
            marks.childNodes.forEach { $0.removeFromParentNode() }
        }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard parent.measuring, let v = view else { return }
            let hits = v.hitTest(g.location(in: v), options: [.searchMode: SCNHitTestSearchMode.closest.rawValue, .ignoreHiddenNodes: true])
            guard let hit = hits.first(where: { $0.node.parent !== marks && $0.node !== marks }) else { return }
            if points.count >= 2 { clear() }
            let p = SIMD3<Float>(hit.worldCoordinates.x, hit.worldCoordinates.y, hit.worldCoordinates.z)
            points.append(p)
            let s = SCNSphere(radius: CGFloat(radius * 0.012))
            s.firstMaterial?.diffuse.contents = UIColor.systemYellow
            s.firstMaterial?.lightingModel = .constant
            let n = SCNNode(geometry: s); n.simdPosition = p
            marks.addChildNode(n)
            if points.count == 2 {
                let a = points[0], b = points[1], d = simd_distance(a, b)
                let c = SCNCylinder(radius: CGFloat(radius * 0.004), height: CGFloat(d))
                c.firstMaterial?.diffuse.contents = UIColor.systemYellow
                c.firstMaterial?.lightingModel = .constant
                let ln = SCNNode(geometry: c)
                ln.simdPosition = (a + b) / 2
                if d > 0 { ln.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: simd_normalize(b - a)) }
                marks.addChildNode(ln)
                parent.onDistance(d)
            } else {
                parent.onDistance(nil)
            }
        }
    }
}

// MARK: AR Quick Look

struct QLItem: Identifiable { let url: URL; var id: String { url.path } }

struct QuickLookView: UIViewControllerRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator(url) }
    func makeUIViewController(context: Context) -> UINavigationController {
        let q = QLPreviewController()
        q.dataSource = context.coordinator
        return UINavigationController(rootViewController: q)
    }
    func updateUIViewController(_ vc: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(_ u: URL) { url = u }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}
