import simd
import RoomPlan
import SwiftUI

/// RoomPlan: параметрическая модель комнаты (стены, проёмы, мебель) с размерами.
final class RoomController: NSObject, ObservableObject, RoomCaptureViewDelegate {
    @Published private(set) var isScanning = false
    @Published private(set) var summary: String?
    private(set) var room: CapturedRoom?

    private(set) lazy var captureView: RoomCaptureView = {
        let v = RoomCaptureView(frame: .zero)
        v.delegate = self
        return v
    }()

    override init() { super.init() }

    // RoomCaptureViewDelegate наследует NSCoding.
    required init?(coder: NSCoder) { super.init() }
    func encode(with coder: NSCoder) {}

    func start() {
        guard RoomCaptureSession.isSupported else {
            summary = "RoomPlan не поддерживается на этом устройстве"
            return
        }
        room = nil
        summary = nil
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
        let r = processedResult
        let wallArea = r.walls.reduce(Float(0)) { $0 + $1.dimensions.x * $1.dimensions.y }
        let text = String(format: "Стен: %d · дверей: %d · окон: %d · проёмов: %d · объектов: %d\nПлощадь стен ≈ %.1f м²",
                          r.walls.count, r.doors.count, r.windows.count, r.openings.count, r.objects.count, wallArea)
            .replacingOccurrences(of: ".", with: ",")
        DispatchQueue.main.async {
            self.room = r
            self.summary = error.map { "Ошибка: \($0.localizedDescription)" } ?? text
        }
    }

    /// USDZ (параметрическая модель) + JSON CapturedRoom со всеми размерами и положениями.
    func export() throws -> [URL] {
        guard let room else { return [] }
        let dir = try ScanStore.newFolder("room")
        let usdz = dir.appendingPathComponent("room.usdz")
        try room.export(to: usdz, exportOptions: .parametric)
        let json = dir.appendingPathComponent("room.json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(room).write(to: json)
        return [usdz, json]
    }
}
