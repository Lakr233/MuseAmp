//
//  SceneDelegate.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

#if targetEnvironment(macCatalyst)
    import Darwin
#endif
import UIKit

@objc(SceneDelegate)
class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    fileprivate nonisolated struct PendingImports: Sendable {
        var audioURLs: [URL] = []
        var playlistURLs: [URL] = []
        var serverProfileURLs: [URL] = []

        var isEmpty: Bool {
            audioURLs.isEmpty && playlistURLs.isEmpty && serverProfileURLs.isEmpty
        }

        mutating func take() -> PendingImports {
            let snapshot = self
            self = PendingImports()
            return snapshot
        }
    }

    var window: UIWindow?
    private var environment: AppEnvironment?
    private weak var mainController: MainController?
    private var pendingImports = PendingImports()
    private var importCoalesceTask: Task<Void, Never>?
    private var pendingReceiverInfo: SyncReceiverHandshakeInfo?

    func scene(
        _ scene: UIScene, willConnectTo _: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions,
    ) {
        guard let windowScene = (scene as? UIWindowScene) else {
            AppLog.warning(
                self,
                "Scene is not a UIWindowScene (actual type: \(type(of: scene))) - aborting window setup",
            )
            return
        }

        windowScene.sizeRestrictions?.minimumSize = CGSize(width: 650, height: 650)

        #if targetEnvironment(macCatalyst)
            if let titlebar = windowScene.titlebar {
                titlebar.titleVisibility = .hidden
                titlebar.toolbar = nil
            }
            windowScene.sizeRestrictions?.minimumSize = CGSize(width: 800, height: 650)
        #endif

        _ = enqueueURLContexts(connectionOptions.urlContexts)

        let window = UIWindow(windowScene: windowScene)
        window.clipsToBounds = true
        window.tintColor = .accent
        let bootController = BootProgressController(environmentLoader: AppDelegate.environmentLoader)
        bootController.onBootComplete = { [weak self, weak window] environment in
            guard let self, let window else {
                return
            }
            self.environment = environment
            // Activation callbacks that arrived while the environment was
            // loading were dropped, so match the scene's current state.
            let isVisible = SceneDelegate.isAppWindowVisible(activationState: window.windowScene?.activationState)
            AppLog.info(self, "onBootComplete appWindowVisible=\(isVisible)")
            environment.playbackController.setUIPublishingSuspended(!isVisible)
            let mc = MainController(environment: environment)
            mc.loadViewIfNeeded()
            mainController = mc
            Interface.transition(with: window, duration: 0.25) {
                window.rootViewController = mc
            }
            // The menu bar and the keyboard shortcuts follow the player now.
            mc.menuCommands.start()
            drainPendingImports()
            drainPendingReceiverInfo()
            // Like the imports: once MainController is in the window.
            DispatchQueue.main.async { [weak mc] in
                guard let mc else { return }
                AppDelegate.intentRoutes.attach(mc)
            }
        }
        window.rootViewController = bootController
        window.makeKeyAndVisible()
        self.window = window
    }

    func scene(_: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        guard enqueueURLContexts(contexts) else { return }
        scheduleCoalescedImport()
    }

    func sceneWillResignActive(_: UIScene) {
        environment?.playbackController.setUIPublishingSuspended(true)
        environment?.playbackController.persistPlaybackState()
    }

    func sceneDidBecomeActive(_: UIScene) {
        environment?.playbackController.setUIPublishingSuspended(false)
    }

    func sceneDidEnterBackground(_: UIScene) {
        environment?.playbackController.persistPlaybackState()
    }

    func sceneDidDisconnect(_: UIScene) {
        environment?.playbackController.setUIPublishingSuspended(true)
        environment?.playbackController.persistPlaybackState()
        #if targetEnvironment(macCatalyst)
            scheduleCatalystExitIfNeededAfterLastWindowCloses()
        #endif
    }

    /// Whether a window scene in this state shows playback to the user.
    static func isAppWindowVisible(activationState: UIScene.ActivationState?) -> Bool {
        activationState == .foregroundActive
    }
}

// MARK: - Interface Orientation

#if !targetEnvironment(macCatalyst)
    extension SceneDelegate {
        /// The Info.plist allows landscape so that wide displays such as the
        /// iPhone Duo inner display can fill the screen, but regular iPhones
        /// and the Duo outer display stay portrait. This decides orientation
        /// support, not layout, so reading the size of the scene's own screen
        /// (the Duo has two) is intended here.
        static func supportedInterfaceOrientations(for windowScene: UIWindowScene?) -> UIInterfaceOrientationMask {
            guard UIDevice.current.userInterfaceIdiom == .phone else {
                // Same as INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad.
                return .all
            }
            guard let screenBounds = windowScene?.screen.bounds else {
                return .portrait
            }
            let shorterSide = min(screenBounds.width, screenBounds.height)
            return shorterSide >= 600 ? .allButUpsideDown : .portrait
        }

        @available(iOS 27.0, *)
        func supportedInterfaceOrientations(for windowScene: UIWindowScene) -> UIInterfaceOrientationMask {
            Self.supportedInterfaceOrientations(for: windowScene)
        }

        /// Folding or unfolding iPhone Duo moves the scene to the other
        /// display without a relaunch, so the supported orientations change.
        @available(iOS 26.0, *)
        func windowScene(_: UIWindowScene, didUpdateEffectiveGeometry _: UIWindowScene.Geometry) {
            window?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
    }
#endif

// MARK: - File Import Handling

private extension SceneDelegate {
    func isImportableAudioFile(_ url: URL) -> Bool {
        AudioFileImporter.importableAudioExtensions.contains(url.pathExtension.lowercased())
    }

    func isImportablePlaylistFile(_ url: URL) -> Bool {
        url.pathExtension.caseInsensitiveCompare(String(PlaylistTransferFileType.fileExtension.dropFirst())) == .orderedSame
    }

    func isImportableServerProfileFile(_ url: URL) -> Bool {
        url.pathExtension.caseInsensitiveCompare("subsonicconfig") == .orderedSame
    }

    /// Queues importable files and routes Apple TV links. Returns whether any
    /// file was queued for import.
    func enqueueURLContexts(_ contexts: Set<UIOpenURLContext>) -> Bool {
        var didEnqueueImport = false
        for context in contexts {
            let url = context.url
            if url.isFileURL, isImportableAudioFile(url) {
                pendingImports.audioURLs.append(url)
                didEnqueueImport = true
            } else if url.isFileURL, isImportablePlaylistFile(url) {
                pendingImports.playlistURLs.append(url)
                didEnqueueImport = true
            } else if url.isFileURL, isImportableServerProfileFile(url) {
                pendingImports.serverProfileURLs.append(url)
                didEnqueueImport = true
            } else if let receiverInfo = parseAppleTVURL(url) {
                handleAppleTVReceiverInfo(receiverInfo)
            }
        }
        return didEnqueueImport
    }

    func dispatchImports(_ imports: PendingImports) {
        if !imports.audioURLs.isEmpty {
            mainController?.performFileImport(urls: imports.audioURLs)
        }
        if !imports.playlistURLs.isEmpty {
            mainController?.performPlaylistImport(urls: imports.playlistURLs)
        }
        if let serverProfileURL = imports.serverProfileURLs.first {
            if imports.serverProfileURLs.count > 1 {
                AppLog.warning(self, "Multiple server profile files received; importing the first one only")
            }
            mainController?.performServerProfileImport(url: serverProfileURL)
        }
    }

    func drainPendingImports() {
        guard !pendingImports.isEmpty else { return }
        let imports = pendingImports.take()
        // Dispatch to the next run loop iteration so MainController's view
        // is fully in the window hierarchy before we present the import alert.
        DispatchQueue.main.async { [weak self] in
            self?.dispatchImports(imports)
        }
    }

    func parseAppleTVURL(_ url: URL) -> SyncReceiverHandshakeInfo? {
        guard url.scheme == "museamp", url.host == "tv" else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let base64 = components.queryItems?.first(where: { $0.name == "data" })?.value,
              let data = Data(base64Encoded: base64)
        else {
            AppLog.warning(self, "parseAppleTVURL invalid data in URL")
            return nil
        }

        do {
            let info = try JSONDecoder().decode(SyncReceiverHandshakeInfo.self, from: data)
            guard SyncConstants.isCompatible(protocolVersion: info.protocolVersion) else {
                AppLog.warning(self, "parseAppleTVURL protocol mismatch version=\(info.protocolVersion)")
                return nil
            }
            return info
        } catch {
            AppLog.error(self, "parseAppleTVURL decode failed: \(error.localizedDescription)")
            return nil
        }
    }

    func handleAppleTVReceiverInfo(_ receiverInfo: SyncReceiverHandshakeInfo) {
        guard mainController != nil else {
            pendingReceiverInfo = receiverInfo
            return
        }
        presentAppleTVReceiverInfo(receiverInfo)
    }

    func drainPendingReceiverInfo() {
        guard let receiverInfo = pendingReceiverInfo else { return }
        pendingReceiverInfo = nil
        presentAppleTVReceiverInfo(receiverInfo)
    }

    func presentAppleTVReceiverInfo(_ receiverInfo: SyncReceiverHandshakeInfo) {
        DispatchQueue.main.async { [weak self] in
            self?.mainController?.presentAppleTVContentPicker(receiverInfo: receiverInfo)
        }
    }

    /// iOS may deliver files from the Files app across multiple rapid
    /// `openURLContexts` calls (one per file). Coalesce them into a single
    /// import batch by waiting briefly before dispatching.
    func scheduleCoalescedImport() {
        importCoalesceTask?.cancel()
        importCoalesceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, mainController != nil, !pendingImports.isEmpty else { return }
            dispatchImports(pendingImports.take())
        }
    }
}

#if targetEnvironment(macCatalyst)
    extension SceneDelegate {
        var appEnvironment: AppEnvironment? {
            environment
        }

        private func scheduleCatalystExitIfNeededAfterLastWindowCloses() {
            Task { @MainActor [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: .milliseconds(200))
                let remainingWindowSceneCount = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .count
                guard MacCatalystTerminationPolicy.shouldExitAfterSceneDisconnect(
                    remainingWindowSceneCount: remainingWindowSceneCount,
                ) else {
                    AppLog.info(
                        self,
                        "sceneDidDisconnect keeping app alive remainingWindowScenes=\(remainingWindowSceneCount)",
                    )
                    return
                }
                prepareForImmediateTermination()
                AppLog.info(self, "sceneDidDisconnect last window closed - exiting app")
                Darwin.exit(0)
            }
        }

        func prepareForImmediateTermination() {
            environment?.playbackController.persistPlaybackState()
            environment?.playbackController.setUIPublishingSuspended(true)
        }
    }
#endif
