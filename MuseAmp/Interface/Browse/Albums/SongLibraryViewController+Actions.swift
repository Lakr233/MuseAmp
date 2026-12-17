//
//  SongLibraryViewController+Actions.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

// MARK: - Actions

extension SongLibraryViewController {
    func sortAlbums(by option: SortOption) {
        sortOption = option
        AppPreferences.setStoredSortOption(option, forKey: AppPreferences.libraryAlbumSortOptionKey)
        reloadAlbums()
    }
}
