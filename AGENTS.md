# MuseAmp

Run builds, tests, formatting, and checks through the top-level `Makefile` rather than calling `xcodebuild` or `swift test` directly (it isolates `HOME` and `TEST_RUNNER_CFFIXED_USER_HOME` and runs repo checks):

- `make build` / `make build-ios` / `make build-catalyst` / `make build-tvos`
- `make test` / `make test-unit`
- `make format` / `make format-lint`
- `make strip-xcstrings` / `make validate-xcstrings`
