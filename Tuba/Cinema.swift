import SwiftUI
import AVKit

struct Cinema: UIViewControllerRepresentable {
    let playback: Playback
    func makeCoordinator() -> Controls { Controls(playback) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.updatesNowPlayingInfoCenter = false
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = false
        vc.allowsVideoFrameAnalysis = false
        vc.player = playback.player
        context.coordinator.install(on:vc)
        return vc
    }
    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== playback.player { vc.player = playback.player }
    }
    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Controls) {
        coordinator.finish()
    }

    @MainActor final class Controls: NSObject, UIGestureRecognizerDelegate {
        private let playback: Playback
        private let feedback = UILabel()
        private var hide: Task<Void,Never>?
        init(_ p: Playback) { playback = p }

        func install(on vc: AVPlayerViewController) {
            let tap = UITapGestureRecognizer(target:self,action:#selector(doubleTap(_:)))
            tap.numberOfTapsRequired = 2
            let hold = UILongPressGestureRecognizer(target:self,action:#selector(longPress(_:)))
            hold.minimumPressDuration = 0.35
            hold.allowableMovement = 24
            for recognizer in [tap as UIGestureRecognizer,hold] {
                recognizer.delegate = self
                recognizer.cancelsTouchesInView = false
                vc.view.addGestureRecognizer(recognizer)
            }
            guard let overlay = vc.contentOverlayView else { return }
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
            var hit = touch.view
            while let view = hit, view !== surface {
                if view is UIControl || view.accessibilityTraits.contains(.button) { return false }
                hit = view.superview
            }
            let point = touch.location(in:surface)
            guard surface.bounds.contains(point), point.y < surface.bounds.height - 32 else { return false }
            return !(gesture is UILongPressGestureRecognizer) || point.x >= surface.bounds.midX
        }
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            if let other = other as? UITapGestureRecognizer, gesture is UITapGestureRecognizer {
                return other.numberOfTapsRequired >= 2
            }
            return gesture is UILongPressGestureRecognizer && other is UILongPressGestureRecognizer
        }
        @objc private func doubleTap(_ tap: UITapGestureRecognizer) {
            guard let view = tap.view, playback.duration > 0 else { return }
            let forward = tap.location(in:view).x >= view.bounds.width * 0.35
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
