# MuseAmp

Run builds, tests, formatting, and checks through the top-level `Makefile` rather than calling `xcodebuild` or `swift test` directly (it isolates `HOME` and `TEST_RUNNER_CFFIXED_USER_HOME` and runs repo checks):

- `make build` / `make build-ios` / `make build-catalyst` / `make build-tvos`
- `make test` / `make test-unit`
- `make format` / `make format-lint`
- `make strip-xcstrings` / `make validate-xcstrings`

## Menus

`MenuHost` (`MuseAmp/Backend/Menus/`) is the target for every context menu, page "…" button, swipe action and VoiceOver action. Screens move to it one group at a time. Every song menu has moved (Songs, album, artist and playlist pages, Search, Downloads, the queue, the mini player and Now Playing); album, artist and playlist menus and the page "…" buttons still build their own and sit on the lint allowlists below. Any new or changed menu goes through the host:

- A screen owns one `MenuHost` for its `MenuPlace` and asks it for a subject's menu (`menus.contextMenu(.song(song), rowKey: itemID)`, `menus.pageButton(.album(album))`, `menus.buttonMenu(...)`, `menus.trailingSwipe(...)`, `menus.applyAccessibilityActions(to: cell, for: ...)`); it never builds `UIMenu`/`UIAction` lists itself.
- A list names a menu by its row's item ID (`rowKey`), never an index path. It calls `menus.contextMenuWillDisplay(_:)` and `contextMenuWillEnd(animator:)`, holds its updates while `menus.isShowingContextMenu` (apply them in `afterContextMenuCloses`), and calls `dismissContextMenu(in:ifRowIsGone:)` when an update takes the open row away.
- Actions are declared once in the catalogue (`MenuCatalogue+<Group>.swift`): title, symbol, red or not, when they show and the confirmation. Each subject's order is in `MenuLayout`. Red actions come last and ask first, except Remove from Queue and Cancel Download.
- `MenuPlanner` turns a request and its facts into a `MenuPlan`; tests compare `plan.outline` strings.
- `make lint-rules` enforces this: `menus-through-host` (context menus, swipes, drags), `bar-menu-through-host` (bar buttons with a menu, and any `.menu =`) and `targeted-preview-in-helper` (`MenuPreview`). Their allowlists hold the screens not moved yet with each file's exact count, and may only shrink: lower an entry when a file loses a match.
