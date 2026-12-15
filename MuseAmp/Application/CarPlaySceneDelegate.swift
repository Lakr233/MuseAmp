//
//  CarPlaySceneDelegate.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/12.
//

#if canImport(CarPlay) && !targetEnvironment(macCatalyst)
    import CarPlay
    import UIKit

    /// Connects the CarPlay screen. CarPlay can launch the app while its
    /// window was never opened, so this boots the shared environment itself
    /// through the same loader the window uses.
    @objc(CarPlaySceneDelegate)
    final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
        private var coordinator: CarPlayTemplateCoordinator?
        private var connectTask: Task<Void, Never>?

        func templateApplicationScene(
            _: CPTemplateApplicationScene,
            didConnect interfaceController: CPInterfaceController,
        ) {
            AppLog.info(self, "CarPlay connected")
            let loader = AppDelegate.environmentLoader
            if let environment = loader.environment {
                start(environment: environment, interfaceController: interfaceController)
                return
            }

            // CarPlay expects a root template right away.
            let placeholder = CPListTemplate(title: String(localized: "Library"), sections: [])
            if #available(iOS 18.4, *) {
                placeholder.showsSpinnerWhileEmpty = true
            }
            interfaceController.setRootTemplate(placeholder, animated: false, completion: nil)
            connectTask = Task { @MainActor [weak self, weak interfaceController, weak placeholder] in
                do {
                    let environment = try await loader.load()
                    guard let self, let interfaceController, !Task.isCancelled else { return }
                    start(environment: environment, interfaceController: interfaceController)
                } catch {
                    AppLog.error("CarPlaySceneDelegate", "environment boot failed error=\(error)")
                    // Reconnecting CarPlay asks the loader again.
                    guard let placeholder, !Task.isCancelled else { return }
                    Self.showBootFailure(on: placeholder)
                }
            }
        }

        private static func showBootFailure(on placeholder: CPListTemplate) {
            if #available(iOS 18.4, *) {
                placeholder.showsSpinnerWhileEmpty = false
            }
            placeholder.emptyViewTitleVariants = [String(localized: "Error")]
            placeholder.emptyViewSubtitleVariants = []
        }

        func templateApplicationScene(
            _: CPTemplateApplicationScene,
            didDisconnectInterfaceController _: CPInterfaceController,
        ) {
            AppLog.info(self, "CarPlay disconnected")
            connectTask?.cancel()
            connectTask = nil
            coordinator?.stop()
            coordinator = nil
        }

        func sceneDidEnterBackground(_: UIScene) {
            coordinator?.persistPlaybackState()
        }

        private func start(environment: AppEnvironment, interfaceController: CPInterfaceController) {
            let coordinator = CarPlayTemplateCoordinator(
                environment: environment,
                interfaceController: interfaceController,
            )
            self.coordinator = coordinator
            coordinator.start()
        }
    }
#endif
