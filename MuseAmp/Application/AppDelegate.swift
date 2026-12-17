//
//  AppDelegate.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

@_exported import SubsonicClientKit
#if canImport(CarPlay) && !targetEnvironment(macCatalyst)
    import CarPlay
#endif
#if targetEnvironment(macCatalyst)
    import Darwin
#endif
import MuseAmpPlayerKit
import UIKit

@objc(AppDelegate)
class AppDelegate: UIResponder, UIApplicationDelegate, MenuCommandResponder {
    /// Shared by the app window and the CarPlay screen, so both use one
    /// library and one player.
    let environmentLoader = AppEnvironmentLoader()

    static var environmentLoader: AppEnvironmentLoader {
        guard let delegate = UIApplication.shared.delegate as? AppDelegate else {
            AppLog.error("AppDelegate", "environmentLoader requested without an AppDelegate")
            return AppEnvironmentLoader()
        }
        return delegate.environmentLoader
    }

    /// Screens App Intents and Spotlight results open; they wait here for
    /// the window when the app is still launching.
    let intentRoutes = IntentRoutes()

    static var intentRoutes: IntentRoutes {
        guard let delegate = UIApplication.shared.delegate as? AppDelegate else {
            AppLog.error("AppDelegate", "intentRoutes requested without an AppDelegate")
            return IntentRoutes()
        }
        return delegate.intentRoutes
    }

    /// App Shortcut phrases follow library changes (iOS 17 and later).
    /// Never set while the app hosts the unit tests (`isHostingTests`).
    private(set) var intentsSystemSync: AnyObject?

    /// The app hosts the unit tests. Their library must not reach the
    /// system's App Shortcuts and Spotlight, and test runners may have no
    /// linkd to ask, which logs an error.
    static var isHostingTests: Bool {
        let environment = ProcessInfo.processInfo.environment
        return ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
            .contains { environment[$0] != nil }
    }

    #if targetEnvironment(macCatalyst)
        private var isPresentingExitConfirmation = false
    #endif

    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil,
    ) -> Bool {
        AppEnvironment.bootstrapLogging()
        // No transfer can be running yet, so any scratch directory left by
        // a crash or kill is stale.
        SyncTransferSession.removeStaleTemporaryDirectories()
        if #available(iOS 17.0, *), !Self.isHostingTests {
            let sync = AppIntentsSystemSync()
            sync.start(environmentLoader: environmentLoader)
            intentsSystemSync = sync
        }
        return true
    }

    /// The search index is the largest thing the app can give back; it is
    /// built again when Search next appears. Kept while a query is shown.
    func applicationDidReceiveMemoryWarning(_: UIApplication) {
        environmentLoader.environment?.searchSession.releaseMemoryIfIdle()
    }

    func application(
        _: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options _: UIScene.ConnectionOptions,
    ) -> UISceneConfiguration {
        #if canImport(CarPlay) && !targetEnvironment(macCatalyst)
            if connectingSceneSession.role == .carTemplateApplication {
                let configuration = UISceneConfiguration(
                    name: "CarPlay Configuration",
                    sessionRole: connectingSceneSession.role,
                )
                configuration.sceneClass = CPTemplateApplicationScene.self
                configuration.delegateClass = CarPlaySceneDelegate.self
                return configuration
            }
        #endif
        let configuration = UISceneConfiguration(
            name: "Default Configuration",
            sessionRole: connectingSceneSession.role,
        )
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    #if !targetEnvironment(macCatalyst)
        /// Before iOS 27; later versions ask `SceneDelegate` per scene.
        func application(
            _: UIApplication,
            supportedInterfaceOrientationsFor window: UIWindow?,
        ) -> UIInterfaceOrientationMask {
            SceneDelegate.supportedInterfaceOrientations(for: window?.windowScene)
        }
    #endif

    // MARK: - Menu bar and keyboard commands

    /// The Mac menu bar, and on iPad and the Duo the commands a hardware
    /// keyboard offers (hold ⌘ for the list), built from the menu
    /// catalogue by `MenuCommands`.
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system === UIMenuSystem.main else {
            return
        }
        #if targetEnvironment(macCatalyst)
            buildCatalystExitMenu(with: builder)
        #endif
        if let center = menuCommandCenter {
            center.build(builder)
        } else {
            // Still booting: the commands show, off.
            MenuCommands.build(builder) { entry in
                (nil, MenuCommands.state(of: entry, node: nil, facts: MenuFacts(), context: MenuCommandContext()))
            }
        }
    }

    /// The window's commands, once the library is open.
    private var menuCommandCenter: MenuCommandCenter? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        let window = windows.first(where: \.isKeyWindow) ?? windows.first
        return (window?.rootViewController as? MainController)?.menuCommands
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if let decision = menuCommandCenter?.canPerform(action, sender: sender) {
            return decision
        }
        if action == MenuCommands.performSelector || MenuCommands.editAction(for: action) != nil {
            return false
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        menuCommandCenter?.validate(command)
    }

    @objc func performMenuCommand(_ sender: UICommand) {
        menuCommandCenter?.perform(sender)
    }

    /// Edit › Select All in Select mode; a text field with focus answers
    /// before this does.
    override func selectAll(_: Any?) {
        menuCommandCenter?.performEdit(MenuCommands.selectAllSelector)
    }

    /// Edit › Delete in Select mode, with the page's own question.
    override func delete(_: Any?) {
        menuCommandCenter?.performEdit(MenuCommands.deleteSelector)
    }

    #if targetEnvironment(macCatalyst)
        private func buildCatalystExitMenu(with builder: any UIMenuBuilder) {
            func replaceMenu(_ identifier: UIMenu.Identifier, input: String, title: String) {
                let command = UIKeyCommand(
                    input: input,
                    modifierFlags: .command,
                    action: #selector(requestAppExitFromMenu(_:)),
                )
                command.title = title
                command.discoverabilityTitle = title
                command.wantsPriorityOverSystemBehavior = true
                builder.replace(
                    menu: identifier,
                    with: UIMenu(
                        title: "",
                        image: nil,
                        identifier: identifier,
                        options: .displayInline,
                        children: [command],
                    ),
                )
            }

            replaceMenu(.close, input: "w", title: String(localized: "Close Window"))
            replaceMenu(.quit, input: "q", title: catalystQuitMenuTitle)
        }

        @objc
        func requestAppExitFromMenu(_: Any?) {
            requestApplicationExit()
        }

        @objc
        func terminate(_: Any?) {
            requestApplicationExit()
        }

        @objc
        override func performClose(_: Any?) {
            requestApplicationExit()
        }

        func requestApplicationExit() {
            guard shouldConfirmTermination else {
                terminateImmediately()
                return
            }
            presentExitConfirmationIfNeeded()
        }

        private var shouldConfirmTermination: Bool {
            guard let environment = preferredCatalystSceneDelegate()?.appEnvironment else {
                return false
            }
            return MacCatalystTerminationPolicy.shouldConfirmTermination(
                for: environment.playbackController.snapshot,
                hasExecutingDownloads: environment.downloadManager.hasExecutingTasks,
            )
        }

        private func presentExitConfirmationIfNeeded() {
            guard !isPresentingExitConfirmation else {
                AppLog.info(self, "presentExitConfirmationIfNeeded confirmation already visible")
                return
            }
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
            guard var presenter = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController else {
                AppLog.warning(self, "presentExitConfirmationIfNeeded no presenter available")
                terminateImmediately()
                return
            }
            while let presented = presenter.presentedViewController {
                presenter = presented
            }

            isPresentingExitConfirmation = true
            ConfirmationAlertPresenter.present(
                on: presenter,
                title: String(localized: "Quit"),
                message: String(localized: "Quitting now will interrupt the current playback or download."),
                confirmTitle: String(localized: "Quit"),
                onCancel: { [weak self] in
                    self?.isPresentingExitConfirmation = false
                },
                onConfirm: { [weak self] in
                    self?.isPresentingExitConfirmation = false
                    self?.terminateImmediately()
                },
            )
        }

        private func terminateImmediately() {
            AppLog.info(self, "terminateCatalystApplication reason=requested from app delegate exit hook")
            preferredCatalystSceneDelegate()?.prepareForImmediateTermination()
            Darwin.exit(0)
        }

        private var catalystQuitMenuTitle: String {
            let fallbackName = "MuseAmp"
            let appName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                ?? (Bundle.main.object(forInfoDictionaryKey: kCFBundleNameKey as String) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                ?? fallbackName
            return String(format: String(localized: "Quit %@"), appName)
        }

        private func preferredCatalystSceneDelegate() -> SceneDelegate? {
            let delegates = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .compactMap { $0.delegate as? SceneDelegate }
            return delegates.first(where: { $0.window?.isKeyWindow == true }) ?? delegates.first
        }
    #endif
}

enum MacCatalystTerminationPolicy {
    static func shouldConfirmQuit(for snapshot: PlaybackSnapshot) -> Bool {
        snapshot.state == .playing || snapshot.state == .buffering
    }

    static func shouldConfirmTermination(
        for snapshot: PlaybackSnapshot,
        hasExecutingDownloads: Bool,
    ) -> Bool {
        shouldConfirmQuit(for: snapshot) || hasExecutingDownloads
    }

    static func shouldExitAfterSceneDisconnect(remainingWindowSceneCount: Int) -> Bool {
        remainingWindowSceneCount == 0
    }
}
