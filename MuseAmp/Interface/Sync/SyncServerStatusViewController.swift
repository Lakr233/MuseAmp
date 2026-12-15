//
//  SyncServerStatusViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AlertController
import ConfigurableKit
import MuseAmpDatabaseKit
import SnapKit
import UIKit

final class SyncServerStatusViewController: SyncStackViewController {
    enum Mode {
        case peerToPeer
        case appleTV(receiverInfo: SyncReceiverHandshakeInfo)

        var isAppleTV: Bool {
            if case .appleTV = self {
                return true
            }
            return false
        }

        var pairingCode: String? {
            if case let .appleTV(receiverInfo) = self {
                return receiverInfo.pairingCode
            }
            return nil
        }

        var screenTitle: String {
            isAppleTV ? String(localized: "Send to Apple TV") : String(localized: "Sending")
        }

        var failureAlertTitle: String.LocalizationValue {
            isAppleTV ? "Unable to Share Playlist" : "Transfer Failed"
        }

        var transferCopy: TransferCopy {
            isAppleTV ? .appleTV : .peerToPeer
        }
    }

    enum State {
        case preparing(current: Int, total: Int)
        case ready(
            connectionInfo: SyncConnectionInfo,
            songsReady: Int,
            progress: SyncSenderTransferProgress,
        )
        case interrupted(String)
    }

    let environment: AppEnvironment
    let tracks: [AudioTrackRecord]
    let mode: Mode
    let session: SyncTransferSession

    private var state: State
    private var startupTask: Task<Void, Never>?
    private lazy var backgroundInterruptionObserver = SyncBackgroundInterruptionObserver { [weak self] in
        MainActor.assumeIsolated {
            self?.handleBackgroundInterruption()
        }
    }

    init(
        tracks: [AudioTrackRecord],
        mode: Mode = .peerToPeer,
        environment: AppEnvironment,
    ) {
        self.tracks = tracks
        self.mode = mode
        self.environment = environment
        session = environment.makeSyncTransferSession()
        state = .preparing(current: 0, total: tracks.count)
        super.init(nibName: nil, bundle: nil)
        title = mode.screenTitle
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    deinit {
        let session = self.session
        startupTask?.cancel()
        Task { @MainActor in
            await session.stopSender()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if mode.isAppleTV {
            let doneButton = UIBarButtonItem(
                image: UIImage(systemName: "checkmark"),
                style: .done,
                target: self,
                action: #selector(dismissFormSheet),
            )
            doneButton.tintColor = .accent
            navigationItem.rightBarButtonItem = doneButton
        }
        session.onSenderProgressChanged = { [weak self] progress in
            self?.applySenderProgress(progress)
        }
        backgroundInterruptionObserver.start()
        startSession()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        environment.screenAwakeCoordinator.acquire(.syncSession, owner: self)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        environment.screenAwakeCoordinator.release(.syncSession, owner: self)
        guard isLeavingNavigationStack else {
            return
        }
        startupTask?.cancel()
        startupTask = nil
        Task {
            await session.stopSender()
        }
    }

    override func setupContentViews() {
        super.setupContentViews()

        switch state {
        case let .preparing(current, total):
            setupPreparingSection(current: current, total: total)

        case let .ready(connectionInfo, songsReady, progress):
            setupReadySections(
                connectionInfo: connectionInfo,
                songsReady: songsReady,
                progress: progress,
            )

        case let .interrupted(message):
            setupInterruptedSection(message: message)
        }
    }

    @objc func dismissFormSheet() {
        navigationController?.dismiss(animated: true)
    }
}

extension SyncServerStatusViewController {
    convenience init(
        tracks: [AudioTrackRecord],
        receiverInfo: SyncReceiverHandshakeInfo,
        environment: AppEnvironment,
    ) {
        self.init(
            tracks: tracks,
            mode: .appleTV(receiverInfo: receiverInfo),
            environment: environment,
        )
    }

    struct TransferCopy {
        let waitingValue: String
        let waitingDescription: String
        let connectedValue: String
        let connectedDescription: String
        let manifestValue: String
        let manifestDescription: String
        let sendingValue: String
        let sendingDescription: String
        let sendingProgressDescription: String
        let currentTitle: String.LocalizationValue
        let currentDescription: String
        let completedValue: String
        let completedMissingDescription: String
        let completedAllDescription: String
        let completedProgressDescription: String
        let receiverDescription: String

        static var peerToPeer: Self {
            Self(
                waitingValue: String(localized: "Waiting for Receiver..."),
                waitingDescription: String(localized: "The sender is ready and waiting for another device to authenticate."),
                connectedValue: String(localized: "Receiver Connected"),
                connectedDescription: String(localized: "The receiving device authenticated successfully and is about to request metadata."),
                manifestValue: String(localized: "Sending Metadata..."),
                manifestDescription: String(localized: "The receiving device is loading the transfer manifest and preparing its download queue."),
                sendingValue: String(localized: "Sending Songs..."),
                sendingDescription: String(localized: "The receiving device is actively downloading prepared songs from this sender."),
                sendingProgressDescription: String(localized: "Prepared tracks served to the receiving device so far."),
                currentTitle: "Current",
                currentDescription: String(localized: "The song file currently being transferred."),
                completedValue: String(localized: "Sender Complete"),
                completedMissingDescription: String(localized: "The receiving device finished, but some songs were not delivered."),
                completedAllDescription: String(localized: "All prepared tracks were served successfully to the receiving device."),
                completedProgressDescription: String(localized: "Prepared tracks delivered from this sender."),
                receiverDescription: String(localized: "The device currently pulling this transfer."),
            )
        }

        static var appleTV: Self {
            Self(
                waitingValue: String(localized: "Waiting for Apple TV..."),
                waitingDescription: String(localized: "Open the receive screen on Apple TV, choose this iPhone, and enter the temporary password there."),
                connectedValue: String(localized: "Apple TV Connected"),
                connectedDescription: String(localized: "Apple TV authenticated successfully and is about to request the playlist manifest."),
                manifestValue: String(localized: "Sending Playlist Info..."),
                manifestDescription: String(localized: "Apple TV is loading the playlist metadata and preparing to pull audio files."),
                sendingValue: String(localized: "Sending Playlist..."),
                sendingDescription: String(localized: "Apple TV is actively downloading the transferable tracks for this playlist."),
                sendingProgressDescription: String(localized: "Unique audio files served from this iPhone to Apple TV so far."),
                currentTitle: "Current Song",
                currentDescription: String(localized: "The track Apple TV is pulling right now."),
                completedValue: String(localized: "iPhone Transfer Complete"),
                completedMissingDescription: String(localized: "Apple TV finished, but some audio files were not delivered."),
                completedAllDescription: String(localized: "All transferable audio files were served to Apple TV. It may still be importing them locally."),
                completedProgressDescription: String(localized: "Unique playlist files delivered from this iPhone to Apple TV."),
                receiverDescription: String(localized: "The Apple TV currently receiving this playlist session."),
            )
        }
    }
}

private extension SyncServerStatusViewController {
    func setupPreparingSection(current: Int, total: Int) {
        if mode.isAppleTV {
            addSectionHeader("Playlist")
            addInfoView(
                title: "Status",
                value: String(localized: "Preparing playlist..."),
                description: String(localized: "Packaging the current playlist and its local tracks for one Apple TV session."),
            )
            addInfoView(
                title: "Progress",
                value: "\(current) / \(max(total, 1))",
                description: String(localized: "Tracks prepared successfully for transfer."),
            )
        } else {
            addSectionHeader("Preparing")
            addInfoView(
                title: "Status",
                value: String(localized: "Preparing files..."),
                description: String(localized: "Packaging songs, artwork, and metadata before the receiver connects."),
            )
            addInfoView(
                title: "Progress",
                value: "\(current) / \(max(total, 1))",
                description: String(localized: "This counts how many tracks are ready to be shared on your local network."),
            )
        }
    }

    func setupReadySections(
        connectionInfo: SyncConnectionInfo,
        songsReady: Int,
        progress: SyncSenderTransferProgress,
    ) {
        let skippedItems = session.preparedSkippedItems
        let skippedDescription = skippedItems.areAllSourcesUnreadable
            ? String(localized: "These songs could not be read from local storage and were left out.")
            : String(localized: "These songs could not be prepared and were left out.")

        if mode.isAppleTV {
            addSectionHeader("Playlist")
            addInfoView(
                title: "Name",
                value: String(localized: "Apple TV Session"),
                description: String(localized: "The playlist that will replace the current Apple TV session."),
            )
            addInfoView(
                title: "Transferable Tracks",
                value: "\(tracks.count)",
                description: String(localized: "Only tracks that already resolve to local files on this iPhone are sent."),
            )
            if !skippedItems.isEmpty {
                addInfoView(
                    title: skippedItems.areAllSourcesUnreadable ? "Unreadable" : "Not Prepared",
                    value: "\(skippedItems.count)",
                    description: skippedDescription,
                )
                addViewSkippedActionRow()
            }

            addSenderTransferSection(progress: progress)
            addFooter("Keep both apps active. Apple TV pulls the playlist from this iPhone, so sending stops if either app leaves the foreground.")
            return
        }

        addSectionHeader("Server")
        addInfoView(
            title: "Status",
            value: String(localized: "Ready"),
            description: String(localized: "Nearby devices can find this sender right now."),
        )
        addInfoView(
            title: "Service Name",
            value: connectionInfo.serviceName,
            description: String(localized: "The receiver sees this name while browsing for devices."),
        )
        addEndpointView(connectionInfo: connectionInfo)
        addInfoView(
            title: "Password",
            value: connectionInfo.password,
            description: String(localized: "Enter this temporary code on the receiving device to begin the transfer."),
        )

        addSectionHeader("QR Code")
        if let qrImageView = makeQRCodeView(connectionInfo: connectionInfo) {
            stackView.addArrangedSubview(qrImageView)
        }
        stackView.addArrangedSubview(SeparatorView())

        addSectionHeader("Statistics")
        addInfoView(
            title: "Songs Ready",
            value: "\(songsReady)",
            description: String(localized: "Tracks prepared successfully and waiting for download."),
        )
        if !skippedItems.isEmpty {
            addInfoView(
                title: "Skipped",
                value: "\(skippedItems.count)",
                description: skippedDescription,
            )
        }

        addSenderTransferSection(progress: progress)

        addSectionHeader("Actions")
        if !skippedItems.isEmpty {
            addViewSkippedActionRow()
        }
        addActionRow(
            icon: "stop.circle",
            title: "Stop Server",
            explain: "Stop sharing songs with other devices.",
        ) { [weak self] in
            guard let self else { return }
            await session.stopSender()
            navigationController?.popViewController(animated: true)
        }
        addFooter("Keep the app active on both devices. Transfers stop if either app moves to the background.")
    }

    func setupInterruptedSection(message: String) {
        if mode.isAppleTV {
            addSectionHeader("Status")
            addInfoView(
                title: "Interrupted",
                value: message,
                description: String(localized: "The Apple TV sender stopped before the playlist finished transferring."),
            )
            addSectionHeader("Actions")
            addDoneActionRow(explain: "Return to the playlist.") { [weak self] in
                self?.navigationController?.popViewController(animated: true)
            }
        } else {
            addSectionHeader("Server")
            addInfoView(
                title: "Status",
                value: String(localized: "Interrupted"),
                description: String(localized: "The sender stopped before the transfer could finish."),
            )
            addInfoView(
                title: "Message",
                value: message,
                description: String(localized: "A little more detail about why sharing was interrupted."),
            )
            addSectionHeader("Actions")
            addDoneActionRow()
        }
    }

    func startSession() {
        startupTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            let playlistSession = mode.isAppleTV
                ? SyncPlaylistSession(
                    playlistName: String(localized: "Apple TV Session"),
                    orderedTrackIDs: tracks.map(\.trackID),
                )
                : nil
            do {
                try await session.prepareSender(
                    tracks: tracks,
                    session: playlistSession,
                    password: mode.pairingCode,
                    includeLyrics: mode.isAppleTV,
                    progress: { [weak self] current, total in
                        guard let self, case .preparing = state else {
                            return
                        }
                        state = .preparing(current: current, total: total)
                        refreshUI()
                    },
                )
                // A cancel that lands after the last song, or while the
                // listener starts, must not leave a server advertising.
                try Task.checkCancellation()
                let connectionInfo = try await session.startSender()
                try Task.checkCancellation()
                state = .ready(
                    connectionInfo: connectionInfo,
                    songsReady: session.preparedSongCount,
                    progress: session.senderProgress ?? .waiting(totalTrackCount: session.preparedSongCount),
                )
                refreshUI()
                presentSkippedNoticeIfNeeded()
            } catch {
                await session.stopSender()
                guard !Task.isCancelled else {
                    AppLog.info(self, "startSession cancelled error=\(error.localizedDescription)")
                    return
                }
                AppLog.error(self, "startSession failed: \(error.localizedDescription)")
                presentOKAlert(title: mode.failureAlertTitle, message: error.localizedDescription) { [weak self] in
                    self?.navigationController?.popViewController(animated: true)
                }
            }
        }
    }

    func presentSkippedNoticeIfNeeded() {
        let skippedItems = session.preparedSkippedItems
        guard !skippedItems.isEmpty else {
            return
        }
        let alert = AlertViewController(
            title: "Some Songs Skipped",
            message: .init(String(
                format: skippedItems.areAllSourcesUnreadable
                    ? String(localized: "%1$lld of %2$lld songs could not be read and were excluded from this transfer.")
                    : String(localized: "%1$lld of %2$lld songs could not be prepared and were excluded from this transfer."),
                skippedItems.count,
                skippedItems.count + session.preparedSongCount,
            )),
        ) { [weak self] context in
            context.addAction(title: "View Skipped Songs") {
                context.dispose {
                    self?.presentSkippedSongsList()
                }
            }
            context.addAction(title: "OK", attribute: .accent) {
                context.dispose()
            }
        }
        present(alert, animated: true)
    }

    func presentSkippedSongsList() {
        let listController = SkippedSongsViewController(
            items: session.preparedSkippedItems,
            libraryDatabase: environment.libraryDatabase,
        )
        let navigationController = UINavigationController(rootViewController: listController)
        navigationController.modalPresentationStyle = .formSheet
        present(navigationController, animated: true)
    }

    func addViewSkippedActionRow() {
        addActionRow(
            icon: "exclamationmark.triangle",
            title: "View Skipped Songs",
            explain: "Songs that were left out of this transfer.",
        ) { [weak self] in
            self?.presentSkippedSongsList()
        }
    }

    func handleBackgroundInterruption() {
        startupTask?.cancel()
        Task {
            await session.stopSender()
        }
        state = .interrupted(String(localized: "Sending was interrupted because the app moved to the background."))
        refreshUI()
    }

    func applySenderProgress(_ progress: SyncSenderTransferProgress) {
        guard case let .ready(connectionInfo, songsReady, _) = state else {
            return
        }
        state = .ready(
            connectionInfo: connectionInfo,
            songsReady: songsReady,
            progress: progress,
        )
        refreshUI()
    }

    func addSenderTransferSection(progress: SyncSenderTransferProgress) {
        let copy = mode.transferCopy
        addSectionHeader("Transfer")

        switch progress.phase {
        case .waitingForReceiver:
            addInfoView(title: "Status", value: copy.waitingValue, description: copy.waitingDescription)

        case .receiverConnected:
            addInfoView(title: "Status", value: copy.connectedValue, description: copy.connectedDescription)

        case .manifestServed:
            addInfoView(title: "Status", value: copy.manifestValue, description: copy.manifestDescription)

        case .sendingTrack:
            addInfoView(title: "Status", value: copy.sendingValue, description: copy.sendingDescription)
            addInfoView(
                title: "Progress",
                value: "\(progress.currentTrackCount) / \(max(progress.totalTrackCount, 1))",
                description: copy.sendingProgressDescription,
            )
            if let currentTrackTitle = progress.currentTrackTitle {
                addInfoView(
                    title: copy.currentTitle,
                    value: currentTrackTitle,
                    description: copy.currentDescription,
                )
            }

        case .completed:
            addInfoView(
                title: "Status",
                value: copy.completedValue,
                description: progress.isMissingTracks ? copy.completedMissingDescription : copy.completedAllDescription,
            )
            addInfoView(
                title: "Progress",
                value: "\(progress.currentTrackCount) / \(max(progress.totalTrackCount, 1))",
                description: copy.completedProgressDescription,
            )
        }

        if let receiverDeviceName = progress.receiverDeviceName {
            addInfoView(
                title: "Receiver",
                value: receiverDeviceName,
                description: copy.receiverDescription,
            )
        }
    }

    func addEndpointView(connectionInfo: SyncConnectionInfo) {
        let primaryValue = connectionInfo.fallbackEndpoints.first?.displayString
            ?? String(localized: "No Endpoint")
        addInfoView(
            title: "Primary Endpoint",
            value: primaryValue,
            description: String(localized: "Use one of these addresses if automatic discovery is not available."),
            menuBuilder: {
                connectionInfo.fallbackEndpoints.map { endpoint in
                    UIAction(
                        title: endpoint.displayString,
                        image: UIImage(systemName: "doc.on.doc"),
                    ) { _ in
                        UIPasteboard.general.string = endpoint.displayString
                    }
                }
            },
        )
    }

    func makeQRCodeView(connectionInfo: SyncConnectionInfo) -> UIView? {
        guard let qrImage = makeQRCodeImage(connectionInfo: connectionInfo) else {
            return nil
        }

        let imageView = UIImageView(image: qrImage)
        imageView.contentMode = .scaleAspectFit

        let container = UIView()
        container.addSubview(imageView)
        imageView.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.size.equalTo(CGSize(width: 240, height: 240))
        }
        container.snp.makeConstraints { make in
            make.height.equalTo(imageView.snp.height)
        }
        return container
    }

    func makeQRCodeImage(connectionInfo: SyncConnectionInfo) -> UIImage? {
        guard let data = try? JSONEncoder().encode(connectionInfo),
              let filter = CIFilter(name: "CIQRCodeGenerator")
        else {
            return nil
        }

        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else {
            return nil
        }

        let transform = CGAffineTransform(scaleX: 8, y: 8)
        return UIImage(ciImage: outputImage.transformed(by: transform))
    }
}
