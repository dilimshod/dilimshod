import ARKit
import SceneKit
import SwiftUI
import UIKit

/// Camera picture of the LiDAR depth mode: an `ARSCNView` without any AR content showing the frames of
/// `LidarFrameSource.session` (ARKit owns the camera in this mode, so `CameraPreviewView` has nothing to show).
///
/// ARSCNView draws the captured image aspect-fill and centred for its interface orientation — the same geometry as
/// `AspectFillMapping` with the 4:3 upright frame size of the converted frames, so the boxes, the distance line and
/// the scan heat map line up. The visible view also tells the frame source the interface orientation (the frames are
/// rotated for it).
///
/// Like `CameraPreviewView`, `isConnected = false` keeps the view alive but shows an idle session, so the full-screen
/// view and the navigator's camera window never render the running session at the same time.
struct LidarPreviewView: UIViewRepresentable {
    let source: LidarFrameSource
    let isConnected: Bool

    func makeUIView(context: Context) -> LidarPreviewUIView {
        let view = LidarPreviewUIView(source: source)
        view.setConnected(isConnected)
        return view
    }

    func updateUIView(_ uiView: LidarPreviewUIView, context: Context) {
        uiView.setConnected(isConnected)
    }

    static func dismantleUIView(_ uiView: LidarPreviewUIView, coordinator: ()) {
        uiView.setConnected(false)
    }
}

/// Container of the `ARSCNView` (created once, never re-created on screen switches).
final class LidarPreviewUIView: UIView {
    private let source: LidarFrameSource
    private let sceneView = ARSCNView(frame: .zero)
    /// Never-run session shown while disconnected.
    private lazy var idleSession = ARSession()
    private var connected = false

    init(source: LidarFrameSource) {
        self.source = source
        super.init(frame: .zero)
        backgroundColor = .black
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        sceneView.frame = bounds
        sceneView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sceneView.scene = SCNScene()
        sceneView.automaticallyUpdatesLighting = false
        sceneView.rendersCameraGrain = false
        sceneView.rendersMotionBlur = false
        sceneView.preferredFramesPerSecond = 30
        sceneView.antialiasingMode = .none
        sceneView.isUserInteractionEnabled = false
        sceneView.backgroundColor = .black
        addSubview(sceneView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Shows the running LiDAR session (true) or an idle one (false).
    func setConnected(_ value: Bool) {
        if value {
            if sceneView.session !== source.session {
                sceneView.session = source.session
            }
        } else if sceneView.session !== idleSession {
            sceneView.session = idleSession
        }
        sceneView.isHidden = !value
        connected = value
        pushOrientation()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pushOrientation()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        pushOrientation()
    }

    /// The visible preview decides the orientation the frames are rotated to.
    private func pushOrientation() {
        guard connected, let orientation = window?.windowScene?.interfaceOrientation else { return }
        source.setInterfaceOrientation(orientation)
    }
}
