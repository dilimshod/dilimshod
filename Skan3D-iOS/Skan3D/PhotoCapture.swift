import simd
import RealityKit
import SceneKit
import SwiftUI

/// Фото-режим: управляемая съёмка Object Capture и фотограмметрия на самом iPhone (iOS 17+).
@MainActor
final class PhotoCaptureModel: ObservableObject {
    enum Phase: Equatable {
        case idle, ready, detecting, capturing, finishing
        case reconstructing(Double)
        case done
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var session: ObjectCaptureSession?
    @Published var shots = 0
    @Published var passDone = false

    private let library: ScanLibrary
    private var id = ""
    private var folder: URL?
    private var timer: Timer?
    private var stateTask: Task<Void, Never>?
    private var imagesDir: URL? { folder?.appendingPathComponent("Images", isDirectory: true) }
    private var checkpointDir: URL? { folder?.appendingPathComponent("Checkpoint", isDirectory: true) }

    init(library: ScanLibrary) { self.library = library }

    var maxShots: Int { session?.maximumNumberOfInputImages ?? 0 }

    func start() {
        guard session == nil, phase == .idle else { return }
        guard ObjectCaptureSession.isSupported else {
            phase = .failed("Фото-режим (Object Capture) не поддерживается на этом iPhone. Нужен iPhone с LiDAR и iOS 17+.")
            return
        }
        do {
            let (newId, url) = try ScanPaths.newFolder(kind: .photo)
            id = newId
            folder = url
            try FileManager.default.createDirectory(at: imagesDir!, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: checkpointDir!, withIntermediateDirectories: true)
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        let s = ObjectCaptureSession()
        var cfg = ObjectCaptureSession.Configuration()
        cfg.checkpointDirectory = checkpointDir
        s.start(imagesDirectory: imagesDir!, configuration: cfg)
        session = s
        stateTask = Task { [weak self] in
            for await st in s.stateUpdates {
                await self?.handle(st)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let s = self.session else { return }
                self.shots = s.numberOfShotsTaken
                self.passDone = s.userCompletedScanPass
            }
        }
    }

    private func handle(_ st: ObjectCaptureSession.CaptureState) async {
        switch st {
        case .initializing: break
        case .ready: phase = .ready
        case .detecting: phase = .detecting
        case .capturing: phase = .capturing
        case .finishing: phase = .finishing
        case .completed:
            timer?.invalidate()
            session = nil                       // освобождаем камеру и память перед реконструкцией
            await reconstruct()
        case .failed(let e):
            timer?.invalidate()
            session = nil
            phase = .failed("Съёмка прервана: \(e.localizedDescription)")
        @unknown default: break
        }
    }

    func detect() { _ = session?.startDetecting() }
    func capture() { session?.startCapturing() }
    func resetDetection() { session?.resetDetection() }
    func newPass() { session?.beginNewScanPass() }
    func finish() { session?.finish() }

    func cancel() {
        timer?.invalidate()
        stateTask?.cancel()
        if session != nil { session?.cancel() }
        session = nil
        if phase != .done, let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func reconstruct() async {
        guard let folder, let imagesDir, let checkpointDir else { return }
        phase = .reconstructing(0)
        let out = folder.appendingPathComponent("model.usdz")
        do {
            var cfg = PhotogrammetrySession.Configuration()
            cfg.checkpointDirectory = checkpointDir
            let ps = try PhotogrammetrySession(input: imagesDir, configuration: cfg)
            try ps.process(requests: [.modelFile(url: out, detail: .reduced)])
            for try await o in ps.outputs {
                switch o {
                case .requestProgress(_, let fraction):
                    phase = .reconstructing(fraction)
                case .requestError(_, let e):
                    throw e
                case .processingCancelled:
                    throw CancellationError()
                default:
                    break
                }
            }
            guard FileManager.default.fileExists(atPath: out.path) else { throw CocoaError(.fileNoSuchFile) }
            try? FileManager.default.removeItem(at: checkpointDir)
            let images = (try? FileManager.default.contentsOfDirectory(atPath: imagesDir.path).count) ?? 0
            let item = ScanItem(id: id, name: ScanPaths.defaultName(.photo), kind: .photo, created: Date(), files: ["model.usdz"],
                                info: ["Снимков": "\(images)", "Детализация": "reduced (на устройстве)",
                                       "Исходные фото": "папка Images в «Файлах»"])
            if let scene = try? SCNScene(url: out, options: nil) { Thumbnail.save(Thumbnail.render(scene), to: item) }
            library.add(item)
            phase = .done
        } catch {
            phase = .failed("Реконструкция не удалась: \(error.localizedDescription). Снимки сохранены в папке скана.")
        }
    }
}

struct PhotoCaptureView: View {
    @StateObject private var model: PhotoCaptureModel
    @Environment(\.dismiss) private var dismiss

    init(library: ScanLibrary) {
        _model = StateObject(wrappedValue: PhotoCaptureModel(library: library))
    }

    var body: some View {
        ZStack {
            if let s = model.session {
                ObjectCaptureView(session: s).ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
            }
            VStack(spacing: 12) {
                HStack {
                    Button { model.cancel(); dismiss() } label: {
                        Image(systemName: "xmark").font(.headline).padding(12).background(.ultraThinMaterial, in: Circle())
                    }
                    .disabled(isBusy)
                    Spacer()
                    if model.phase == .capturing {
                        Text("Снимков: \(model.shots)" + (model.maxShots > 0 ? " / \(model.maxShots)" : ""))
                            .font(.footnote.monospacedDigit().weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7).background(.ultraThinMaterial, in: Capsule())
                    }
                }
                Spacer()
                panel
            }
            .padding(16)
        }
        .onAppear { model.start() }
    }

    private var isBusy: Bool {
        if case .reconstructing = model.phase { return true }
        return model.phase == .finishing
    }

    @ViewBuilder private var panel: some View {
        switch model.phase {
        case .idle:
            ProgressView("Запуск камеры…")
        case .ready:
            hint("Поставьте предмет на ровную поверхность с хорошим светом. Наведите на него точку в центре экрана.")
            big("Выделить объект") { model.detect() }
        case .detecting:
            hint("Подгоните рамку вокруг предмета, затем начните съёмку.")
            HStack {
                small("Сброс") { model.resetDetection() }
                big("Начать съёмку") { model.capture() }
            }
        case .capturing:
            hint(model.passDone
                 ? "Круг завершён. Для лучшей модели снимите ещё круг выше или ниже, либо завершите."
                 : "Медленно обходите предмет по кругу, держа его в центре. Снимки делаются автоматически.")
            HStack {
                if model.passDone { small("Ещё круг") { model.newPass() } }
                big("Готово") { model.finish() }
            }
        case .finishing:
            ProgressView("Сохранение снимков…")
        case .reconstructing(let p):
            VStack(spacing: 8) {
                Text("Строю 3D-модель на iPhone").font(.headline)
                ProgressView(value: p).tint(.green)
                Text("\(Int(p * 100)) % · не закрывайте приложение").font(.footnote.monospacedDigit())
            }
            .padding(16).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        case .done:
            hint("Модель сохранена в галерее.")
            big("Открыть галерею") { dismiss() }
        case .failed(let msg):
            hint(msg)
            big("Закрыть") { model.cancel(); dismiss() }
        }
    }

    private func hint(_ s: String) -> some View {
        Text(s).font(.footnote).multilineTextAlignment(.center)
            .padding(10).frame(maxWidth: .infinity).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func big(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
    }

    private func small(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).padding(.vertical, 14).padding(.horizontal, 10) }
            .buttonStyle(.bordered)
    }
}
