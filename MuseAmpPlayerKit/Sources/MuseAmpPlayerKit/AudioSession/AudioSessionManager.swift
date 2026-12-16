//
//  AudioSessionManager.swift
//  MuseAmpPlayerKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import AVFoundation

@MainActor
final class AudioSessionManager {
    /// `AVAudioSession.setActive` blocks while the system negotiates the
    /// session, so activation runs on this serial queue instead of the main
    /// thread. Serial ordering keeps activate/deactivate pairs in sequence.
    private static let sessionQueue = DispatchQueue(
        label: "MuseAmpPlayerKit.AudioSessionManager",
        qos: .userInitiated,
    )

    private let logger: any MusicPlayerLogger

    /// Whether this manager turned the session on and nothing has turned it
    /// off since. The playback category does not mix with other apps, so
    /// turning it on stops their audio: only a path that starts sound may
    /// call `activateIfNeeded()`.
    private(set) var isActive = false

    init(logger: any MusicPlayerLogger = NoopMusicPlayerLogger()) {
        self.logger = logger
    }

    func activateIfNeeded() {
        guard !isActive else { return }
        isActive = true
        setActive(true)
    }

    func deactivate() {
        isActive = false
        setActive(false)
    }

    /// The system turns the session off when an interruption begins, so the
    /// next start has to turn it on again.
    func noteDeactivatedBySystem() {
        isActive = false
    }

    func configure(
        onInterruptionBegan: @escaping @Sendable () -> Void,
        onInterruptionEnded: @escaping @Sendable (_ shouldResume: Bool) -> Void,
        onRouteOldDeviceUnavailable: @escaping @Sendable () -> Void,
    ) {
        #if os(iOS) || os(tvOS) || os(watchOS)
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(
                    .playback,
                    mode: .default,
                    policy: .longFormAudio,
                    options: [],
                )
                log(
                    .info,
                    "configured audio session category=\(session.category.rawValue) mode=\(session.mode.rawValue) routeSharingPolicy=\(session.routeSharingPolicy.rawValue)",
                )
            } catch {
                let nsError = error as NSError
                log(
                    .warning,
                    "failed to configure long-form audio route sharing policy error=domain=\(nsError.domain) code=\(nsError.code) description=\(nsError.localizedDescription)",
                )
                try? session.setCategory(.playback, mode: .default)
                log(
                    .info,
                    "fell back to audio session category=\(session.category.rawValue) mode=\(session.mode.rawValue) routeSharingPolicy=\(session.routeSharingPolicy.rawValue)",
                )
            }

            // Both observers stay registered for the process lifetime; nothing removes them.
            _ = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: session,
                queue: .main,
            ) { notification in
                guard let info = notification.userInfo,
                      let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: typeValue)
                else { return }

                switch type {
                case .began:
                    onInterruptionBegan()
                case .ended:
                    let optionsValue = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                    onInterruptionEnded(options.contains(.shouldResume))
                @unknown default:
                    break
                }
            }

            _ = NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: session,
                queue: .main,
            ) { notification in
                guard let info = notification.userInfo,
                      let reasonValue = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue)
                else { return }

                if reason == .oldDeviceUnavailable {
                    onRouteOldDeviceUnavailable()
                }
            }
        #endif
    }

    private func setActive(_ active: Bool) {
        #if os(iOS) || os(tvOS) || os(watchOS)
            let logger = logger
            Self.sessionQueue.async {
                do {
                    try AVAudioSession.sharedInstance().setActive(
                        active,
                        options: active ? [] : .notifyOthersOnDeactivation,
                    )
                } catch {
                    logger.log(
                        level: .warning,
                        component: "AudioSessionManager",
                        message: "failed to \(active ? "activate" : "deactivate") audio session error=\(error.localizedDescription)",
                    )
                    guard active else { return }
                    // Let the next start try again.
                    Task { @MainActor [weak self] in
                        self?.isActive = false
                    }
                }
            }
        #endif
    }

    private func log(_ level: MusicPlayerLogLevel, _ message: String) {
        logger.log(level: level, component: "AudioSessionManager", message: message)
    }
}
