//
// AudioSessionController
//
// Owns the app's `AVAudioSession` configuration and reacts to interruptions
// and route changes so background playback behaves the way the system
// expects it to: a phone call or alarm pauses and resumes playback, and
// unplugging headphones pauses instead of continuing out loud through the
// speaker.
//

import AVFoundation
import PetrichorCore

@MainActor
final class AudioSessionController {
    private let onPause: () -> Void
    private let onResume: () -> Void
    private let onMediaServicesReset: () -> Void
    private let wantsPlayback: () -> Bool
    private var pendingMediaServicesReset: DispatchWorkItem?

    /// Resumes an interruption that ends with `.shouldResume` only when the
    /// app was playing as it began: it never starts audio that was paused when
    /// the call/alarm arrived.
    private var interruption = InterruptionResume()

    init(
        onPause: @escaping () -> Void,
        onResume: @escaping () -> Void,
        onMediaServicesReset: @escaping () -> Void,
        wantsPlayback: @escaping () -> Bool
    ) {
        self.onPause = onPause
        self.onResume = onResume
        self.onMediaServicesReset = onMediaServicesReset
        self.wantsPlayback = wantsPlayback
    }

    private var observerTokens: [NSObjectProtocol] = []

    /// Activates the session before playback starts. Returns false when the
    /// system refuses, as it does during a phone call: AVPlayer would then sit
    /// in "waiting to play" over silence while the app showed it playing.
    func activate() -> Bool {
        if observerTokens.isEmpty {
            observe()
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            } catch {
                Logger.error("Failed to set the audio session category: \(error)")
            }
        }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            // Playback the user starts closes any interruption left open.
            interruption.reset()
            return true
        } catch {
            Logger.error("The system refused to activate the audio session: \(error)")
            return false
        }
    }

    private func observe() {
        let session = AVAudioSession.sharedInstance()
        let center = NotificationCenter.default
        observerTokens = [
            center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: session,
                queue: nil
            ) { [weak self] notification in
                Self.handleInterruption(notification, target: self)
            },
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: session,
                queue: nil
            ) { [weak self] notification in
                Self.handleRouteChange(notification, target: self)
            },
            center.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Self.handleMediaServicesReset(target: self)
            }
        ]
    }

    /// Sets the category and activates the session. A media services reset
    /// discards both, so playback rebuilt after one calls this again.
    func configureSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            Logger.error("Failed to activate the audio session: \(error)")
        }
    }

    /// Posted with a nil object on iOS 27, and twice for one "Reset All Media
    /// Services": the work is debounced so the player is rebuilt once.
    nonisolated private static func handleMediaServicesReset(target: AudioSessionController?) {
        Logger.info("Audio media services were reset")
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                target?.scheduleMediaServicesReset()
            }
        }
    }

    private func scheduleMediaServicesReset() {
        pendingMediaServicesReset?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.configureSession()
                self?.onMediaServicesReset()
            }
        }
        pendingMediaServicesReset = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    isolated deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - Notifications

    // Interruption/route-change notifications are not guaranteed to arrive on
    // the main thread, but `onPause`/`onResume`/`isPlaying` touch MainActor
    // backend state. The main-queue FIFO hop mirrors
    // `AVQueuePlayerBackend.enqueueAVFoundationEvent`.

    nonisolated private static func handleInterruption(_ notification: Notification, target: AudioSessionController?) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }

        switch type {
        case .began:
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    target?.handleInterruptionBegan()
                }
            }
        case .ended:
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    target?.handleInterruptionEnded(shouldResume: shouldResume)
                }
            }
        @unknown default:
            break
        }
    }

    private func handleInterruptionBegan() {
        interruption.began(wantsPlayback: wantsPlayback())
        Logger.info("Audio interruption began, resumes on end: \(interruption.resumesOnEnd)")
        onPause()
    }

    private func handleInterruptionEnded(shouldResume: Bool) {
        let resumes = interruption.ended(shouldResume: shouldResume)
        Logger.info("Audio interruption ended, should resume: \(shouldResume), resuming: \(resumes)")
        guard resumes else { return }
        onResume()
    }

    nonisolated private static func handleRouteChange(_ notification: Notification, target: AudioSessionController?) {
        guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }

        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        Logger.info("Audio route changed, reason: \(reason.rawValue), outputs: \(outputs.map(\.portType.rawValue))")
        // Pause only when the sound would now come out of the phone itself.
        // AirPods leaving the call profile also report a lost device while
        // staying the output.
        let onPhoneOutput = outputs.contains { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver }
        if reason == .oldDeviceUnavailable, onPhoneOutput {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Headphones unplugged mid-call: the call's end must not
                    // resume playback through the speaker.
                    target?.interruption.outputMovedToPhone()
                    target?.onPause()
                }
            }
        }
    }
}
