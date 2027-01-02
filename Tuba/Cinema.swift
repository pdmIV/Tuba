import SwiftUI
import AVKit

// Keep the same render layer and PiP session through rotation, expansion and minimize.
@MainActor @Observable
final class VideoOutput: NSObject, @MainActor AVPictureInPictureControllerDelegate {
    let layer = AVPlayerLayer()
    private var pip: AVPictureInPictureController?
    private var observation: NSKeyValueObservation?
    private weak var playback: Playback?
    var mounted:Bool { playback != nil && layer.superlayer != nil }
    private(set) var possible = false
    private(set) var active = false

    func attach(_ playback: Playback) {
        self.playback = playback
        if layer.player !== playback.player { layer.player = playback.player }
        guard pip == nil, AVPictureInPictureController.isPictureInPictureSupported(),
              let controller = AVPictureInPictureController(playerLayer:layer) else { return }
        pip = controller
        controller.delegate = self
        observation = controller.observe(\.isPictureInPicturePossible, options:[.initial,.new]) { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.possible = self?.pip?.isPictureInPicturePossible == true }
        }
    }

    func toggle() {
        if active { stop() }
        else if possible { pip?.startPictureInPicture() }
    }
    func stop() { pip?.stopPictureInPicture() }
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        active = true
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        active = false
        if layer.superlayer == nil { layer.player = nil }
    }
    func pictureInPictureController(_ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        guard let playback, playback.current != nil else { completion(false); return }
        playback.expanded = true
        completion(true)
    }
}

struct AirPlayPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .white
        return picker
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

enum MinimizeDrag {
    static func threshold(height:CGFloat) -> CGFloat { min(156,max(86,height * 0.38)) }

    static func commits(distance:CGFloat,velocity:CGFloat,height:CGFloat) -> Bool {
        guard velocity > -250,distance >= 36 else { return false }
        return distance + min(70,max(0,velocity) * 0.085) >= threshold(height:height)
    }
}

struct Cinema: UIViewRepresentable {
    let playback: Playback
    let fill:Bool
    let toggleControls: () -> Void
    let minimize: () -> Void
    let drag: (CGFloat,Bool) -> Void

    final class Surface: UIView {
        var output: VideoOutput?
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            output?.layer.frame = bounds
            CATransaction.commit()
        }
    }

    func makeCoordinator() -> Controls { Controls(playback) }
    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.backgroundColor = .black
        let output = playback.picture
        surface.output = output
        output.attach(playback)
        surface.layer.addSublayer(output.layer)
        // A promoted preview can already be display-ready before this view exists.
        Task { @MainActor [weak playback] in playback?.recordFrameIfReady() }
        context.coordinator.install(on:surface)
        return surface
    }
    func updateUIView(_ view: Surface, context: Context) {
        let gravity:AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if let layer = view.output?.layer,layer.superlayer === view.layer,layer.videoGravity != gravity {
            layer.videoGravity = gravity
        }
        context.coordinator.toggleControls = toggleControls
        context.coordinator.minimize = minimize
        context.coordinator.drag = drag
    }
    static func dismantleUIView(_ view: Surface, coordinator: Controls) {
        coordinator.finish()
        guard let output = view.output, output.layer.superlayer === view.layer else { return }
        output.layer.videoGravity = .resizeAspect
        output.layer.removeFromSuperlayer()
        if !output.active { output.layer.player = nil }
    }

    @MainActor final class Controls: NSObject, UIGestureRecognizerDelegate {
        private let playback: Playback
        private let feedback = UILabel()
        private var hide: Task<Void,Never>?
        init(_ p: Playback) { playback = p }

        var toggleControls: (() -> Void)?
        var minimize: (() -> Void)?
        @objc private func singleTap() { toggleControls?() }
        var drag:((CGFloat,Bool) -> Void)?

        func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in:pan.view?.window)
            return !playback.picture.active && velocity.y > abs(velocity.x) * 1.25
        }

        @objc private func panDown(_ pan:UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let dy = max(0,pan.translation(in:view.window).y)
            switch pan.state {
            case .began,.changed:
                drag?(dy,false)
            case .ended:
                if MinimizeDrag.commits(distance:dy,velocity:pan.velocity(in:view.window).y,height:view.bounds.height) {
                    TubaHaptic.swipes.play()
                    finish()
                    minimize?()
                } else { drag?(0,true) }
            case .cancelled,.failed: drag?(0,true)
            default: break
            }
        }

        func install(on overlay: UIView) {
            let tap = UITapGestureRecognizer(target:self,action:#selector(doubleTap(_:)))
            tap.numberOfTapsRequired = 2
            let hold = UILongPressGestureRecognizer(target:self,action:#selector(longPress(_:)))
            hold.minimumPressDuration = 0.35
            hold.allowableMovement = 24
            let single = UITapGestureRecognizer(target:self,action:#selector(singleTap))
            let swipe = UIPanGestureRecognizer(target:self,action:#selector(panDown(_:)))
            swipe.maximumNumberOfTouches = 1
            single.require(toFail:tap)
            single.require(toFail:hold)
            for recognizer in [tap as UIGestureRecognizer,hold,single,swipe] {
                recognizer.delegate = self
                recognizer.cancelsTouchesInView = false
                overlay.addGestureRecognizer(recognizer)
            }
            feedback.translatesAutoresizingMaskIntoConstraints = false
            feedback.isHidden = true
            feedback.backgroundColor = .black.withAlphaComponent(0.72)
            feedback.textColor = .white
            feedback.font = .systemFont(ofSize:15,weight:.semibold)
            feedback.textAlignment = .center
            feedback.layer.cornerRadius = 17
            feedback.clipsToBounds = true
            feedback.accessibilityIdentifier = "gesture-feedback"
            overlay.addSubview(feedback)
            NSLayoutConstraint.activate([
                feedback.centerXAnchor.constraint(equalTo:overlay.centerXAnchor),
                feedback.topAnchor.constraint(equalTo:overlay.safeAreaLayoutGuide.topAnchor,constant:16),
                feedback.widthAnchor.constraint(equalToConstant:136),
                feedback.heightAnchor.constraint(equalToConstant:34)
            ])
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let surface = gesture.view else { return false }
            let point = touch.location(in:surface)
            guard surface.bounds.contains(point) else { return false }
            return !(gesture is UILongPressGestureRecognizer) || point.x >= surface.bounds.midX
        }
        @objc private func doubleTap(_ tap: UITapGestureRecognizer) {
            guard let view = tap.view, playback.duration > 0 else { return }
            let forward = tap.location(in:view).x >= view.bounds.width * 0.35
            TubaHaptic.buttons.play()
            playback.skip(forward ? 10 : -10)
            hide?.cancel()
            feedback.text = forward ? "+10 seconds" : "−10 seconds"
            feedback.isHidden = false
            hide = Task { [weak self] in
                try? await Task.sleep(for:.milliseconds(700))
                if !Task.isCancelled { self?.feedback.isHidden = true }
            }
        }
        @objc private func longPress(_ hold: UILongPressGestureRecognizer) {
            switch hold.state {
            case .began:
                guard playback.beginBoost() else { return }
                TubaHaptic.buttons.play()
                hide?.cancel()
                feedback.text = "2× speed"
                feedback.isHidden = false
            case .ended, .cancelled, .failed: finish()
            default: break
            }
        }
        func finish() {
            hide?.cancel()
            feedback.isHidden = true
            playback.endBoost()
        }
    }
}
