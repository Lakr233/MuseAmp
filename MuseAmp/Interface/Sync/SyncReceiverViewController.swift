//
//  SyncReceiverViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AVFoundation
import ConfigurableKit
import MuseAmpDatabaseKit
import UIKit

final class SyncReceiverViewController: SyncStackViewController {
    let environment: AppEnvironment
    let session: SyncTransferSession

    init(environment: AppEnvironment) {
        self.environment = environment
        session = environment.makeSyncTransferSession()
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Receiving")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        session.onDiscoveredDevicesChanged = { [weak self] _ in
            self?.refreshUI()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        session.startBrowsing()
        refreshUI()
    }

    /// Opens receiving in its own sheet, as sending does. The sheet belongs
    /// to the window's root, so a fold or a size-class change, which
    /// rebuilds the Settings pages, leaves a running transfer on screen.
    func presentAsFormSheet(from presenter: UIViewController) {
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in
                self?.navigationController?.dismiss(animated: true)
            },
        )
        let navigationController = UINavigationController(rootViewController: self)
        navigationController.navigationBar.prefersLargeTitles = false
        navigationController.modalPresentationStyle = .formSheet
        presenter.presentOnTop(navigationController, animated: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        session.stopBrowsing()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isLeavingNavigationStack {
            session.stopReceiver()
        }
    }

    override func setupContentViews() {
        super.setupContentViews()

        addSectionHeader("Devices")
        if session.discoveredDevices.isEmpty {
            addInfoView(
                icon: "magnifyingglass",
                title: "Searching...",
                value: String(localized: "Scanning your local network"),
            )
        } else {
            for device in session.discoveredDevices {
                stackView.addArrangedSubviewWithMargin(makeDeviceView(device))
                stackView.addArrangedSubview(SeparatorView())
            }
        }

        addSectionHeader("Manual Connection")
        if canScanQRCode {
            addActionRow(
                icon: "qrcode.viewfinder",
                title: "Scan QR Code",
                explain: "Scan the sender's temporary transfer QR code.",
            ) { [weak self] in
                self?.openQRScannerIfAvailable()
            }
        }
        addActionRow(
            icon: "keyboard",
            title: "Enter Address",
            explain: "Type a host name or IP address and port.",
        ) { [weak self] in
            self?.promptManualAddress()
        }
        addFooter("Make sure both devices are on the same local network.")
    }
}

private extension SyncReceiverViewController {
    var canScanQRCode: Bool {
        #if targetEnvironment(macCatalyst)
            false
        #else
            UIImagePickerController.isSourceTypeAvailable(.camera)
        #endif
    }

    func makeDeviceView(_ device: DiscoveredDevice) -> UIView {
        let view = ConfigurableActionView { [weak self] _ in
            let this = self
            await MainActor.run {
                this?.promptPassword(
                    message: device.deviceName,
                    endpoint: device.preferredEndpoint ?? device.fallbackEndpoints.first,
                )
            }
        }
        view.configure(icon: UIImage(systemName: "iphone.gen3"))
        view.configure(title: device.deviceName)
        view.configure(
            description: String(
                format: String(localized: "%@\nTap to enter the transfer password and start importing songs from this device."),
                device.primaryDisplayAddress,
            ),
        )
        return view
    }

    func promptPassword(message: String, endpoint: SyncEndpoint?) {
        let alert = TextInputAlertPresenter.makeAlert(
            title: String(localized: "Enter Password"),
            message: message,
            placeholder: String(localized: "6-digit password"),
        ) { [weak self] password in
            guard let trimmed = password.nilIfEmpty else {
                return
            }
            self?.connect(endpoint: endpoint, password: trimmed)
        }
        presentOnTop(alert, animated: true)
    }

    func promptManualAddress() {
        let alert = TextInputAlertPresenter.makeAlert(
            title: String(localized: "Enter Address"),
            message: String(localized: "Use hostname:port, IPv4:port, or [IPv6]:port."),
            placeholder: "host-or-name:port",
        ) { [weak self] value in
            guard let self else {
                return
            }
            do {
                let endpoint = try SyncEndpoint.parse(value)
                promptPassword(message: endpoint.displayString, endpoint: endpoint)
            } catch {
                AppLog.warning(self, "promptManualAddress parse failed: \(error.localizedDescription)")
                presentOKAlert(title: "Invalid Address", message: error.localizedDescription)
            }
        }
        presentOnTop(alert, animated: true)
    }

    func connect(endpoint: SyncEndpoint?, password: String) {
        guard let endpoint else {
            presentOKAlert(
                title: "Connection Failed",
                message: String(localized: "No reachable address was available for the selected device."),
            )
            return
        }
        authenticateAndConnect(
            displayName: endpoint.displayString,
            password: password,
            surfaceLastError: true,
        ) { [endpoint] }
    }

    func openTransferProgress(endpoint: SyncEndpoint, token: String) {
        // Each transfer gets its own session, and with it its own download
        // directory: leaving this screen, or starting another transfer, then
        // never deletes files an earlier transfer has yet to import.
        navigationController?.pushViewController(
            SyncTransferProgressViewController(
                session: environment.makeSyncTransferSession(),
                endpoint: endpoint,
                token: token,
                screenAwakeCoordinator: environment.screenAwakeCoordinator,
            ),
            animated: true,
        )
    }

    func openQRScannerIfAvailable() {
        guard canScanQRCode else {
            return
        }

        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }
                guard granted else {
                    self.presentOKAlert(
                        title: "Camera Access Needed",
                        message: String(localized: "Allow camera access in Settings or use manual address entry instead."),
                    )
                    return
                }
                #if !targetEnvironment(macCatalyst)
                    let scanner = SyncQRCodeScannerViewController { [weak self] scannedValue in
                        self?.handleScannedConnectionInfo(scannedValue)
                    }
                    scanner.modalPresentationStyle = .fullScreen
                    self.present(scanner, animated: true)
                #endif
            }
        }
    }

    func handleScannedConnectionInfo(_ scannedValue: String) {
        guard let data = scannedValue.data(using: .utf8) else {
            presentOKAlert(
                title: "Invalid QR Code",
                message: String(localized: "The scanned QR code could not be read."),
            )
            return
        }

        do {
            let connectionInfo = try JSONDecoder().decode(SyncConnectionInfo.self, from: data)
            connectUsingConnectionInfo(connectionInfo)
        } catch {
            AppLog.warning(self, "handleScannedConnectionInfo decode failed: \(error.localizedDescription)")
            presentOKAlert(title: "Invalid QR Code", message: error.localizedDescription)
        }
    }

    func connectUsingConnectionInfo(_ connectionInfo: SyncConnectionInfo) {
        guard SyncConstants.isCompatible(protocolVersion: connectionInfo.protocolVersion) else {
            AppLog.warning(
                self,
                "connectUsingConnectionInfo protocol mismatch scanned=\(connectionInfo.protocolVersion ?? "nil") expected=\(SyncConstants.protocolVersion)",
            )
            presentOKAlert(
                title: "Unsupported Sender",
                message: String(localized: "This sender is using an incompatible transfer protocol version."),
            )
            return
        }

        authenticateAndConnect(
            displayName: connectionInfo.deviceName,
            password: connectionInfo.password,
            surfaceLastError: false,
        ) { [session] in
            await session.resolveEndpoints(for: connectionInfo)
        }
    }

    func authenticateAndConnect(
        displayName: String,
        password: String,
        surfaceLastError: Bool,
        resolveEndpoints: @escaping @MainActor () async -> [SyncEndpoint],
    ) {
        let progress = ProgressAlertViewController(
            title: String(localized: "Connecting"),
            message: displayName,
        )
        presentOnTop(progress, animated: true)

        Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            let endpoints = await resolveEndpoints()
            var lastErrorMessage: String?
            for endpoint in endpoints {
                do {
                    let token = try await session.authenticate(
                        endpoint: endpoint,
                        password: password,
                    )
                    progress.dismissWhenPresented { [weak self] in
                        self?.openTransferProgress(endpoint: endpoint, token: token)
                    }
                    return
                } catch {
                    if surfaceLastError {
                        AppLog.error(self, "connect failed endpoint=\(endpoint.displayString) error=\(error.localizedDescription)")
                        lastErrorMessage = error.localizedDescription
                    } else {
                        AppLog.warning(self, "connectUsingConnectionInfo failed endpoint=\(endpoint.displayString) error=\(error.localizedDescription)")
                    }
                }
            }

            let failureMessage = lastErrorMessage
                ?? String(localized: "No reachable address was available for the selected device.")
            progress.dismissWhenPresented { [weak self] in
                self?.presentOKAlert(title: "Connection Failed", message: failureMessage)
            }
        }
    }
}
