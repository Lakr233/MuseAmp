# MuseAmp

Run builds, tests, formatting, and checks through the top-level `Makefile` rather than calling `xcodebuild` or `swift test` directly (it isolates `HOME` and `TEST_RUNNER_CFFIXED_USER_HOME` and runs repo checks):

- `make build` / `make build-ios` / `make build-catalyst` / `make build-tvos`
- `make test` / `make test-unit`
- `make format` / `make format-lint`
- `make strip-xcstrings` / `make validate-xcstrings`

## Menus

`MenuHost` (`MuseAmp/Backend/Menus/`) is the target for every context menu, page "…" button, swipe action and VoiceOver action. Screens move to it one group at a time. Every menu has moved: song, album, artist and playlist rows everywhere, every page's "…", Select mode and Search history. The Now Playing lyric line menu and the playlist page's drag (phase 5) still build their own and sit on the lint allowlists below. Any new or changed menu goes through the host:

- A screen owns one `MenuHost` for its `MenuPlace` and asks it for a subject's menu (`menus.contextMenu(.song(song), rowKey: itemID)`, `menus.pageButton(.album(album))`, `menus.buttonMenu(...)`, `menus.trailingSwipe(...)`, `menus.applyAccessibilityActions(to: cell, for: ...)`); it never builds `UIMenu`/`UIAction` lists itself.
- A page has one "…" (`menus.pageButton(page)`), made once and never replaced. Select mode puts the host's `doneButton` and `selectionButton` in its place; a selected row's long-press is `menus.selectionContextMenu`, an unselected row in Select mode has none. What only the screen can do (Select, Select All, Sort By, Reorder, the cover) reaches it through `MenuPageHandling`, set as `menus.pageHandler`; every other verb is the host's. A list with a Select mode (the four library tabs and the album page) answers the table's two-finger multiple-selection delegate calls with `menus.beginsSelectionOnTwoFingerPan(overRow:)` and `menus.twoFingerPanDidBegin()`; a list without one does not implement them.
- Bar items on iOS 27 set `visibilityPriority` only through `UIBarButtonItem+Duo.swift` (`keepsOutOfOverflow`, `yieldsToOverflow`); a bar item has both a title and a symbol.
- A list names a menu by its row's item ID (`rowKey`), never an index path. It calls `menus.contextMenuWillDisplay(_:)` and `contextMenuWillEnd(animator:)`, holds its updates while `menus.isShowingContextMenu` (apply them in `afterContextMenuCloses`), and calls `dismissContextMenu(in:ifRowIsGone:)` when an update takes the open row away.
- Actions are declared once in the catalogue (`MenuCatalogue+<Group>.swift`): title, symbol, red or not, when they show and the confirmation. Each subject's order is in `MenuLayout`. Red actions come last and ask first, except Remove from Queue, Cancel Download and removing one recent search.
- `MenuPlanner` turns a request and its facts into a `MenuPlan`; tests compare `plan.outline` strings.
- Facts that need the database or the server (`FactKind.loadedLater`: an album's or an artist's songs, server tracks, credits) are not read when a menu opens. An item that needs one to decide whether it shows is pending and loads in a deferred element; an item that only acts on a list's songs (`readsListSongs`) shows at once and `perform` reads them when picked. Both give up after `MenuHost.factsTimeout`.
- Drag and drop goes through the host too (`MenuHost+Drag`). A list's drag delegate asks `menus.dragItems(for: subject, selection:, adding:)`; its drop delegate forwards the session's items and a `MenuDropTarget` (a playlist row, the playlist page's gap, the library, or `.refusing` for albums and artists) to `menus.tableDropProposal` / `collectionDropProposal` and `menus.performDrop`, with `isOwnDrag` when the drag started in that list (the host decides what that means). A table's own `moveRowAt` hands the move to `menus.moveRow`. It never reads providers or writes to a store itself. Drag items stay cheap: files and `.musiclist` data are made only when a destination asks, and a dropped list's songs are read off the main thread.
- `make lint-rules` enforces this: `menus-through-host` (context menus, swipes, drags), `bar-menu-through-host` (bar buttons with a menu, and any `.menu =`) and `targeted-preview-in-helper` (`MenuPreview`). Their allowlists hold the screens not moved yet with each file's exact count, and may only shrink: lower an entry when a file loses a match.
