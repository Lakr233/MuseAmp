//
//  LyricLineMenuProvider.swift
//  MuseAmp
//
//  Created by qaq on 2/7/2026.
//

import UIKit

@MainActor
final class LyricLineMenuProvider {
    enum InteractionType: CaseIterable {
        case playFromLine
        case copyLine
        case copyAllLyrics
        case selectAndCopy
    }

    struct Context {
        var allowedInteractionTypes: Set<InteractionType> = Set(InteractionType.allCases)
        /// The track the line belongs to. `Play from Here` does nothing once
        /// another track is playing, since `lineTime` is a time in this one.
        var trackID: String?
        var lineText: String
        var lineTime: TimeInterval?
        var allLines: [String]
        var selectedLineIndex: Int?
    }

    private let playbackController: PlaybackController
    #if os(iOS)
        private let feedbackGenerator = UINotificationFeedbackGenerator()
    #endif

    var onSelectAndCopy: (_ lines: [String], _ selectedIndex: Int?) -> Void = { _, _ in }

    init(playbackController: PlaybackController) {
        self.playbackController = playbackController
    }

    func menu(context: Context) -> UIMenu? {
        var playActions: [UIAction] = []
        if context.allowedInteractionTypes.contains(.playFromLine), let time = context.lineTime {
            playActions.append(UIAction(
                title: String(localized: "Play from Here"),
                subtitle: formattedPlaybackTime(time),
                image: UIImage(systemName: "play.fill"),
            ) { [weak self, trackID = context.trackID] _ in
                guard let self else { return }
                let currentTrackID = playbackController.snapshot.currentTrack?.id
                guard currentTrackID == trackID else {
                    AppLog.info(self, "playFromLine ignored, track changed from=\(trackID ?? "nil") to=\(currentTrackID ?? "nil")")
                    return
                }
                playbackController.seek(to: time)
                playbackController.play()
            })
        }

        var copyActions: [UIAction] = []
        let lineText = context.lineText.trimmingCharacters(in: .whitespacesAndNewlines)
        if context.allowedInteractionTypes.contains(.copyLine), !lineText.isEmpty {
            copyActions.append(CopyMenuProvider.copyAction(
                title: String(localized: "Copy Line"),
                symbol: "square.on.square",
                value: lineText,
            ) { [weak self] in
                self?.notifyCopySuccess()
            })
        }
        if context.allowedInteractionTypes.contains(.copyAllLyrics), !context.allLines.isEmpty {
            copyActions.append(CopyMenuProvider.copyAction(
                title: String(localized: "Copy All Lyrics"),
                symbol: "square.fill.on.square.fill",
                value: context.allLines.joined(separator: "\n"),
            ) { [weak self] in
                self?.notifyCopySuccess()
            })
        }
        if context.allowedInteractionTypes.contains(.selectAndCopy), !context.allLines.isEmpty {
            let allLines = context.allLines
            let selectedIndex = context.selectedLineIndex
            copyActions.append(UIAction(
                title: String(localized: "Select & Copy"),
                image: UIImage(systemName: "text.badge.checkmark"),
            ) { [weak self] _ in
                self?.onSelectAndCopy(allLines, selectedIndex)
            })
        }

        let sections = [playActions, copyActions].compactMap(MenuSectionProvider.inline)
        guard !sections.isEmpty else { return nil }
        return UIMenu(children: sections)
    }

    private func notifyCopySuccess() {
        #if os(iOS)
            feedbackGenerator.notificationOccurred(.success)
        #endif
    }
}
