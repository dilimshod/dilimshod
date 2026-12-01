import CoreGraphics
import Foundation
import SwiftUI

/// Depth heat map of one LiDAR frame in upright image orientation (≈ 192 × 256 in portrait). Immutable and shared
/// between the processing queue and the main actor.
final class LidarScanImage: @unchecked Sendable {
    let image: CGImage

    init(image: CGImage) {
        self.image = image
    }

    /// Opacity of the valid heat-map pixels (0…255); low-confidence pixels stay transparent.
    static let alpha: UInt8 = 140

    /// Renders `LidarHeatmap` (near red / orange, 2–4 m yellow / green, far blue) for the depth frame. Called on the
    /// processing queue (≤ 15 fps, ≈ 49 000 pixels).
    static func make(from depth: LidarDepthFrame) -> LidarScanImage? {
        let size = DepthMapMapping.uprightSize(sensorWidth: depth.width, sensorHeight: depth.height,
                                               clockwiseDegrees: depth.rotationDegrees)
        let pixels: [UInt8] = LidarHeatmap.render(depth: depth.depth, confidence: depth.confidence,
                                                  width: depth.width, height: depth.height, mapping: depth.mapping,
                                                  outputWidth: size.width, outputHeight: size.height, alpha: alpha)
        guard !pixels.isEmpty, let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let image = CGImage(width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: size.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info,
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { return nil }
        return LidarScanImage(image: image)
    }
}

/// "Scan view" of the LiDAR mode: the semi-transparent depth heat map over the camera picture (same aspect-fill
/// mapping as the boxes), plus an animated scan line that sweeps down the picture when the view is switched on and
/// then every few seconds (once only with Reduce Motion). Never takes touches.
struct LidarScanOverlay: View {
    let image: LidarScanImage?
    let imageSize: CGSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    /// One sweep, seconds.
    static let sweepDuration: Double = 1.4
    /// Sweep repeats with this period, seconds.
    static let sweepPeriod: Double = 4

    var body: some View {
        GeometryReader { proxy in
            let mapping = AspectFillMapping(imageSize: imageSize, viewSize: proxy.size)
            ZStack(alignment: .topLeading) {
                if let image {
                    Image(decorative: image.image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: mapping.displayedWidth, height: mapping.displayedHeight)
                        .position(x: mapping.offsetX + mapping.displayedWidth / 2,
                                  y: mapping.offsetY + mapping.displayedHeight / 2)
                }
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { timeline in
                    let elapsed: Double = timeline.date.timeIntervalSince(start)
                    let phase: Double = reduceMotion
                        ? elapsed / Self.sweepDuration
                        : elapsed.truncatingRemainder(dividingBy: Self.sweepPeriod) / Self.sweepDuration
                    Canvas { context, size in
                        guard phase >= 0, phase < 1 else { return }
                        let y = CGFloat(phase) * size.height
                        let band: CGFloat = 70
                        let bandRect = CGRect(x: 0, y: y - band, width: size.width, height: band)
                        let glow = Gradient(colors: [Color.cyan.opacity(0), Color.cyan.opacity(0.28)])
                        context.fill(Path(bandRect), with: .linearGradient(glow, startPoint: CGPoint(x: 0, y: y - band),
                                                                           endPoint: CGPoint(x: 0, y: y)))
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: y))
                        line.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(line, with: .color(Color.cyan.opacity(0.9)), lineWidth: 2)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .onAppear { start = Date() }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Small "LiDAR" badge for distances measured by LiDAR (labels, HUD, detail card).
struct LidarBadge: View {
    var source: DistanceSource = .lidar
    var fontSize: CGFloat = 8

    var body: some View {
        Text(verbatim: source == .blend ? "LiDAR≈" : "LiDAR")
            .font(.system(size: fontSize, weight: .heavy, design: .rounded))
            .foregroundStyle(.black)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Capsule(style: .continuous).fill(Color.cyan))
            .fixedSize()
            .accessibilityLabel(L("lidar.badge.a11y"))
    }
}

/// Round toggle of the scan view on the camera screen (shown only in the LiDAR mode).
struct LidarScanButton: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .opacity(RVTheme.HUD.materialOpacity)
                if isOn {
                    Circle().fill(Color.cyan.opacity(0.35))
                }
                Circle()
                    .strokeBorder(isOn ? Color.cyan : Color.white.opacity(0.18), lineWidth: isOn ? 1.5 : 0.75)
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(isOn ? Color.cyan : Color.white)
            }
            .frame(width: 30, height: 30)
            .frame(width: RVTheme.HUD.hit, height: RVTheme.HUD.hit)
            .contentShape(Rectangle())
        }
        .buttonStyle(RVPressableButtonStyle())
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityLabel(L("lidar.scan.button"))
        .accessibilityValue(isOn ? L("lidar.scan.on") : L("lidar.scan.off"))
    }
}

/// Formatting of LiDAR distances: one decimal under 10 m without "≈" ("1.8 m"); camera estimates keep "≈".
enum LidarDistanceText {
    static func gap(_ meters: Double?, source: DistanceSource) -> String {
        guard source == .lidar else { return FollowingDistanceText.gap(meters) }
        guard let meters, meters.isFinite, meters > 0 else { return "—" }
        return RVFormat.gapMeters(meters)
    }
}
