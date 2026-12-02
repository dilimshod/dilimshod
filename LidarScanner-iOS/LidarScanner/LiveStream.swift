import simd
import ARKit
import Network
import UIKit

/// Живая трансляция LiDAR по локальной сети.
/// http://<IP iPhone>:8080 — страница-просмотрщик (viewer.html из бандла),
/// ws://<IP iPhone>:8081  — бинарные кадры (формат LDR1, см. FramePacket).
final class LiveServer {
    static let httpPort: NWEndpoint.Port = 8080
    static let wsPort: NWEndpoint.Port = 8081

    private final class Client {
        let conn: NWConnection
        var inFlight = 0
        init(_ c: NWConnection) { conn = c }
    }

    private let q = DispatchQueue(label: "lidar.live")
    private var http: NWListener?
    private var ws: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    /// Читается из очереди обработки кадров; меняется только в `q`.
    private(set) var clientCount = 0
    var onClientsChanged: ((Int) -> Void)?
    var onError: ((String) -> Void)?

    func start() throws {
        let h = try NWListener(using: .tcp, on: Self.httpPort)
        h.newConnectionHandler = { [weak self] c in self?.serveHTTP(c) }
        h.stateUpdateHandler = { [weak self] st in if case .failed(let e) = st { self?.onError?("HTTP: \(e)") } }
        h.start(queue: q)

        let p = NWParameters.tcp
        let o = NWProtocolWebSocket.Options()
        o.autoReplyPing = true
        o.maximumMessageSize = 8_000_000
        p.defaultProtocolStack.applicationProtocols.insert(o, at: 0)
        let w = try NWListener(using: p, on: Self.wsPort)
        w.newConnectionHandler = { [weak self] c in self?.addClient(c) }
        w.stateUpdateHandler = { [weak self] st in if case .failed(let e) = st { self?.onError?("WebSocket: \(e)") } }
        w.start(queue: q)
        http = h
        ws = w
    }

    func stop() {
        http?.cancel(); http = nil
        ws?.cancel(); ws = nil
        q.async {
            self.clients.values.forEach { $0.conn.cancel() }
            self.clients.removeAll()
            self.updateCount()
        }
    }

    /// Отправляет кадр всем клиентам; медленному клиенту кадры пропускаются (не больше 2 в пути).
    func broadcast(_ data: Data) {
        q.async {
            for cl in self.clients.values where cl.inFlight < 2 {
                cl.inFlight += 1
                let md = NWProtocolWebSocket.Metadata(opcode: .binary)
                let ctx = NWConnection.ContentContext(identifier: "frame", metadata: [md])
                cl.conn.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in
                    cl.inFlight -= 1
                })
            }
        }
    }

    private func sendText(_ s: String, to c: NWConnection) {
        let md = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "text", metadata: [md])
        c.send(content: Data(s.utf8), contentContext: ctx, isComplete: true, completion: .idempotent)
    }

    private func addClient(_ c: NWConnection) {
        let id = ObjectIdentifier(c)
        let cl = Client(c)
        c.stateUpdateHandler = { [weak self] st in
            guard let self else { return }
            switch st {
            case .ready:
                self.clients[id] = cl
                self.updateCount()
                self.sendText(#"{"type":"hello","app":"LiDAR Скан","format":"LDR1","device":"\#(UIDevice.current.model)"}"#, to: c)
            case .failed, .cancelled:
                self.clients[id] = nil
                self.updateCount()
            default:
                break
            }
        }
        c.start(queue: q)
        receiveLoop(c)
    }

    private func receiveLoop(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, ctx, _, err in
            let md = ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if err != nil || md?.opcode == .close || (data == nil && ctx == nil) {
                c.cancel()
            } else {
                self?.receiveLoop(c)
            }
        }
    }

    private func updateCount() {
        clientCount = clients.count
        let n = clientCount
        onClientsChanged?(n)
    }

    private func serveHTTP(_ c: NWConnection) {
        c.start(queue: q)
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
            let req = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let path = req.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            var status = "200 OK", type = "text/html; charset=utf-8", body = Data()
            if path == "/" || path.hasPrefix("/?") || path == "/index.html" {
                if let u = Bundle.main.url(forResource: "viewer", withExtension: "html"), let d = try? Data(contentsOf: u) {
                    body = d
                } else {
                    status = "500 Internal Server Error"; body = Data("viewer.html не найден в приложении".utf8)
                }
            } else {
                status = "404 Not Found"; type = "text/plain; charset=utf-8"; body = Data("404".utf8)
            }
            var out = Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
            out.append(body)
            c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
        }
    }

    /// IPv4 адрес Wi-Fi (en0) или точки доступа iPhone (bridge*).
    static func localAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var found: String?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = ptr.pointee
            guard let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: i.ifa_name)
            guard name == "en0" || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                found = String(cString: host)
                if name == "en0" { break }
            }
        }
        return found
    }
}

/// Бинарный кадр LDR1 (little-endian):
///   0  UInt32 magic 0x3152444C ("LDR1")
///   4  UInt16 depthW, UInt16 depthH, UInt16 colorW, UInt16 colorH
///  12  Float32 fx, fy, cx, cy — для разрешения карты глубины
///  28  Float32 ×16 — camera→world, по столбцам (ARKit: метры, Y вверх, камера смотрит по −Z)
///  92  Float64 timestamp (с)
/// 100  UInt8 tracking (0 норм., 1 огранич., 2 нет), 3 байта выравнивания
/// 104  UInt16 depth[mm] × W·H, затем UInt8 confidence × W·H (0/1/2), затем RGB × colorW·colorH
/// Изображения в ориентации сенсора (альбомной), строки сверху вниз.
enum FramePacket {
    static let magic: UInt32 = 0x3152_444C

    static func make(_ frame: ARFrame, includeColor: Bool = true) -> Data? {
        guard let depth = frame.sceneDepth else { return nil }
        let dm = depth.depthMap, img = frame.capturedImage, conf = depth.confidenceMap
        guard CVPixelBufferGetPlaneCount(img) >= 2 else { return nil }
        CVPixelBufferLockBaseAddress(dm, .readOnly)
        CVPixelBufferLockBaseAddress(img, .readOnly)
        if let conf { CVPixelBufferLockBaseAddress(conf, .readOnly) }
        defer {
            CVPixelBufferUnlockBaseAddress(dm, .readOnly)
            CVPixelBufferUnlockBaseAddress(img, .readOnly)
            if let conf { CVPixelBufferUnlockBaseAddress(conf, .readOnly) }
        }
        guard let dBase = CVPixelBufferGetBaseAddress(dm),
              let yBase = CVPixelBufferGetBaseAddressOfPlane(img, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(img, 1) else { return nil }
        let w = CVPixelBufferGetWidth(dm), h = CVPixelBufferGetHeight(dm), dRow = CVPixelBufferGetBytesPerRow(dm)
        let iw = CVPixelBufferGetWidthOfPlane(img, 0), ih = CVPixelBufferGetHeightOfPlane(img, 0)
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(img, 0), cRow = CVPixelBufferGetBytesPerRowOfPlane(img, 1)

        var mm = [UInt16](repeating: 0, count: w * h)
        var cf = [UInt8](repeating: 2, count: w * h)
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        let cfBase = conf.flatMap { CVPixelBufferGetBaseAddress($0) }
        let cfRow = conf.map { CVPixelBufferGetBytesPerRow($0) } ?? 0
        for v in 0..<h {
            let line = dBase.advanced(by: v * dRow).assumingMemoryBound(to: Float32.self)
            let iv = min(ih - 1, v * ih / h)
            for u in 0..<w {
                let i = v * w + u
                let d = line[u]
                mm[i] = d.isFinite && d > 0 ? UInt16(min(65_535, d * 1000)) : 0
                if let cfBase { cf[i] = cfBase.load(fromByteOffset: v * cfRow + u, as: UInt8.self) }
                guard includeColor else { continue }
                let iu = min(iw - 1, u * iw / w)
                let Y = Float(yBase.load(fromByteOffset: iv * yRow + iu, as: UInt8.self))
                let cOff = (iv / 2) * cRow + (iu / 2) * 2
                let cb = Float(cBase.load(fromByteOffset: cOff, as: UInt8.self)) - 128
                let cr = Float(cBase.load(fromByteOffset: cOff + 1, as: UInt8.self)) - 128
                rgb[i * 3] = clamp8(Y + 1.402 * cr)
                rgb[i * 3 + 1] = clamp8(Y - 0.344136 * cb - 0.714136 * cr)
                rgb[i * 3 + 2] = clamp8(Y + 1.772 * cb)
            }
        }

        var data = Data(capacity: 104 + w * h * 6)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func putF(_ v: Float) { put(v.bitPattern) }
        put(magic)
        put(UInt16(w)); put(UInt16(h))
        put(UInt16(includeColor ? w : 0)); put(UInt16(includeColor ? h : 0))   // 0×0 — камера скрыта, RGB не передаётся
        let K = frame.camera.intrinsics, res = frame.camera.imageResolution
        let sx = Float(w) / Float(res.width), sy = Float(h) / Float(res.height)
        putF(K[0][0] * sx); putF(K[1][1] * sy); putF(K[2][0] * sx); putF(K[2][1] * sy)
        let T = frame.camera.transform
        for c in [T.columns.0, T.columns.1, T.columns.2, T.columns.3] { putF(c.x); putF(c.y); putF(c.z); putF(c.w) }
        put(frame.timestamp.bitPattern)
        let tracking: UInt8
        switch frame.camera.trackingState {
        case .normal: tracking = 0
        case .limited: tracking = 1
        case .notAvailable: tracking = 2
        }
        data.append(contentsOf: [tracking, 0, 0, 0])
        mm.withUnsafeBytes { data.append(contentsOf: $0) }   // устройства Apple — little-endian
        data.append(contentsOf: cf)
        if includeColor { data.append(contentsOf: rgb) }
        return data
    }
}
