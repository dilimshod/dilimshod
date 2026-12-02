import simd
import SwiftUI
import ARKit

struct ContentView: View {
    @StateObject private var scan = ScanController()
    @StateObject private var room = RoomController()
    @State private var share: ShareItem?

    var body: some View {
        ZStack {
            Group {
                if scan.mode == .room {
                    RoomViewContainer(room: room)
                } else {
                    ARViewContainer(scan: scan)
                }
            }
            .ignoresSafeArea()

            if scan.mode == .depth, scan.depthOverlay, let img = scan.depthImage {
                Color.clear
                    .overlay(Image(uiImage: img).resizable().scaledToFill())
                    .clipped()
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            if scan.mode == .measure || scan.mode == .depth {
                Color.clear
                    .overlay(Circle().stroke(.white, lineWidth: 2).frame(width: 22, height: 22)
                        .overlay(Circle().fill(.white).frame(width: 4, height: 4)))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            VStack(spacing: 10) {
                topBar
                Spacer()
                infoPanel
                modeStrip
                controls
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
        .onAppear { scan.start() }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
    }

    // MARK: Верх

    private var topBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(recordingDot ? Color.red : Color.gray).frame(width: 8, height: 8)
                Text("LiDAR · \(scan.mode.title)").font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            Spacer()
            if scan.mode != .room {
                Button { scan.toggleCamera() } label: {
                    Image(systemName: scan.cameraHidden ? "video.slash.fill" : "video.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(scan.cameraHidden ? Color.black : Color.white)
                        .padding(8)
                        .background(scan.cameraHidden ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
                }
                .accessibilityLabel(scan.cameraHidden ? "Показать камеру" : "Скрыть камеру, только сканер")
                Button { scan.toggleStreaming() } label: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(scan.streaming ? Color.black : Color.white)
                        .padding(8)
                        .background(scan.streaming ? AnyShapeStyle(Color.green) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
                }
                .accessibilityLabel("Трансляция в браузер")
            }
            if let d = scan.centerDistance, scan.mode != .room {
                Text(metres(d))
                    .font(.footnote.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .padding(.top, 4)
    }

    private var recordingDot: Bool {
        switch scan.mode {
        case .cloud, .road: return scan.isRecording
        case .room: return room.isScanning
        default: return true
        }
    }

    // MARK: Информация

    private var infoPanel: some View {
        VStack(spacing: 4) {
            if scan.streaming && scan.mode != .room {
                VStack(spacing: 2) {
                    Text(scan.streamURL ?? "Нет адреса Wi-Fi").font(.callout.monospaced().weight(.bold)).textSelection(.enabled)
                    Text("Откройте адрес в браузере на компьютере · клиентов: \(scan.streamClients) · \(scan.streamFPS) кадр/с")
                        .font(.caption)
                }
                .foregroundStyle(.green)
            }
            if scan.cameraHidden && scan.mode != .room {
                Text("Только сканер: изображение камеры не показывается и не сохраняется")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !scan.status.isEmpty {
                Text(scan.status).font(.footnote.weight(.semibold)).foregroundStyle(.yellow)
            }
            Text(scan.mode.hint).font(.footnote)
            Group {
                switch scan.mode {
                case .cloud:
                    Text("Точек: \(scan.pointCount.formatted())")
                case .road:
                    Text("Точек: \(scan.pointCount.formatted())")
                    if let r = scan.report { Text(r).multilineTextAlignment(.center) }
                case .mesh:
                    Text("Граней сетки: \(scan.meshFaces.formatted())")
                case .depth:
                    Text("Сохранено кадров: \(scan.savedDepthFrames)")
                case .measure:
                    if scan.waitingSecondPoint { Text("Поставьте вторую точку") }
                    ForEach(Array(scan.measurements.enumerated().suffix(4)), id: \.offset) { item in
                        Text("№\(item.offset + 1): \(metres(item.element))").monospacedDigit()
                    }
                case .room:
                    if let s = room.summary { Text(s).multilineTextAlignment(.center) }
                }
            }
            .font(.footnote.monospacedDigit())
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: Режимы

    private var modeStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                ForEach(ScanMode.allCases) { m in
                    Button(m.title.uppercased()) { change(to: m) }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(m == scan.mode ? Color.yellow : Color.white.opacity(0.8))
                }
            }
            .padding(.horizontal, 8)
        }
        .disabled(scan.busy)
    }

    private func change(to m: ScanMode) {
        guard m != scan.mode else { return }
        if scan.mode == .room { room.stop() }
        scan.setMode(m)
        if m == .room { room.start() }
    }

    // MARK: Кнопки

    @ViewBuilder private var controls: some View {
        HStack {
            switch scan.mode {
            case .cloud:
                RoundButton(icon: "arrow.counterclockwise") { scan.reset() }
                Spacer()
                RecordButton(on: scan.isRecording) { scan.toggleRecording() }
                Spacer()
                RoundButton(icon: "square.and.arrow.up") { export() }
            case .road:
                RoundButton(icon: "arrow.counterclockwise") { scan.reset() }
                Spacer()
                RecordButton(on: scan.isRecording) { scan.toggleRecording() }
                Spacer()
                RoundButton(icon: "waveform.path.ecg", label: "Анализ") { scan.analyzeRoad() }
                RoundButton(icon: "square.and.arrow.up") { export() }
            case .mesh:
                RoundButton(icon: "arrow.counterclockwise") { scan.reset() }
                Spacer()
                RoundButton(icon: "square.and.arrow.up") { export() }
            case .depth:
                RoundButton(icon: scan.depthOverlay ? "eye.slash" : "eye") { scan.depthOverlay.toggle() }
                Spacer()
                ShutterButton { scan.requestDepthSave() }
                Spacer()
                RoundButton(icon: "square.and.arrow.up") { export() }
            case .measure:
                RoundButton(icon: "arrow.uturn.backward") { scan.undoMeasure() }
                Spacer()
                ShutterButton(icon: "plus") { scan.addMeasurePoint() }
                Spacer()
                RoundButton(icon: "square.and.arrow.up") { export() }
            case .room:
                RoundButton(icon: "arrow.counterclockwise") { room.stop(); room.start() }
                Spacer()
                RecordButton(on: room.isScanning) { room.isScanning ? room.stop() : room.start() }
                Spacer()
                RoundButton(icon: "square.and.arrow.up") { export() }
            }
        }
        .frame(height: 80)
        .disabled(scan.busy)
        .overlay { if scan.busy { ProgressView().tint(.white) } }
    }

    private func export() {
        if scan.mode == .room {
            do {
                let urls = try room.export()
                if urls.isEmpty { scan.status = "Сначала завершите скан комнаты" } else { share = ShareItem(urls: urls) }
            } catch {
                scan.status = "Ошибка экспорта: \(error.localizedDescription)"
            }
            return
        }
        scan.export { urls in
            if !urls.isEmpty { share = ShareItem(urls: urls) }
        }
    }
}

// MARK: Компоненты

struct RoundButton: View {
    var icon: String
    var label: String? = nil
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 18, weight: .semibold))
                if let label { Text(label).font(.caption2) }
            }
            .frame(width: 52, height: 52)
            .background(.ultraThinMaterial, in: Circle())
        }
        .foregroundStyle(.white)
    }
}

struct RecordButton: View {
    var on: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(.white, lineWidth: 4).frame(width: 72, height: 72)
                RoundedRectangle(cornerRadius: on ? 6 : 28)
                    .fill(.red)
                    .frame(width: on ? 28 : 56, height: on ? 28 : 56)
            }
            .animation(.easeInOut(duration: 0.2), value: on)
        }
        .accessibilityLabel(on ? "Пауза" : "Запись")
    }
}

struct ShutterButton: View {
    var icon: String? = nil
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(.white, lineWidth: 4).frame(width: 72, height: 72)
                Circle().fill(.white).frame(width: 58, height: 58)
                if let icon { Image(systemName: icon).font(.title2.weight(.bold)).foregroundStyle(.black) }
            }
        }
    }
}

struct ARViewContainer: UIViewRepresentable {
    let scan: ScanController
    func makeUIView(context: Context) -> ARSCNView { scan.sceneView }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

struct RoomViewContainer: UIViewRepresentable {
    let room: RoomController
    func makeUIView(context: Context) -> UIView { room.captureView }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct ShareItem: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
