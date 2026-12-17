# MuseAmp

Run builds, tests, formatting, and checks through the top-level `Makefile` rather than calling `xcodebuild` or `swift test` directly (it isolates `HOME` and `TEST_RUNNER_CFFIXED_USER_HOME` and runs repo checks):

- `make build` / `make build-ios` / `make build-catalyst` / `make build-tvos`
- `make test` / `make test-unit`
- `make format` / `make format-lint`
- `make strip-xcstrings` / `make validate-xcstrings`

## Menus

`MenuHost` (`MuseAmp/Backend/Menus/`) is the target for every context menu, page "…" button, swipe action and VoiceOver action. Screens move to it one group at a time, song menus first; until a screen has moved it still builds its own menus and sits on the lint allowlists below. Any new or changed menu goes through the host:

- A screen owns one `MenuHost` for its `MenuPlace` and asks it for a subject's menu (`menus.contextMenu(.song(SongRef(row)))`, `menus.pageButton(.album(album))`, `menus.trailingSwipe(...)`); it never builds `UIMenu`/`UIAction` lists itself.
- Actions are declared once in the catalogue (`MenuCatalogue+<Group>.swift`): title, symbol, red or not, when they show and the confirmation. Each subject's order is in `MenuLayout`. Red actions come last and ask first, except Remove from Queue and Cancel Download.
- `MenuPlanner` turns a request and its facts into a `MenuPlan`; tests compare `plan.outline` strings.
- `make lint-rules` enforces this: `menus-through-host` (context menus, swipes, drags), `bar-menu-through-host` (bar buttons with a menu) and `targeted-preview-in-helper` (`MenuPreview`). Their allowlists hold the screens not moved yet and may only shrink.
