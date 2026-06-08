# Adding an XCUITest target to CopyNest

Read this only when a view-model / unit test genuinely cannot cover the
behaviour and you need to drive the real running app through its accessibility
tree (launch, find a button, tap, assert a label appears).

## Decide first: do you actually need XCUITest?

For CopyNest, usually not. The UI surfaces are a menu-bar `NSStatusItem` plus
SwiftUI popovers/windows. XCUITest is weak here:

- XCUITest cannot reliably see or click an `NSStatusItem` in the system menu
  bar. Status-item interaction often has to go through `System Events`
  AppleScript instead (that lives in the `copynest-ui-automation` skill, not
  here).
- Most "does the UI behave" questions are really "does the view-model produce
  the right state" — and those are cheap, fast, deterministic XCTest cases in
  `CopyNestUITests` (see `HistoryPanelViewModelTests`). Prefer those.

Use XCUITest when you need to assert on the *rendered* SwiftUI window content
(a popover row list, the settings window, the onboarding flow) reacting to real
input. Otherwise stay at the view-model layer.

## XCUITest requires the Xcode project, not SwiftPM

`swift test` cannot host a UI test runner. XCUITest needs the generated
`CopyNest.xcodeproj` and runs through `xcodebuild`. So the flow is:

1. Add a UI test target to `project.yml` (XcodeGen owns the `.app`).
2. `make project` to regenerate `CopyNest.xcodeproj`.
3. `xcodebuild ... test` against the scheme.

## 1. Add the target to project.yml

Add under `targets:` (sibling of the `CopyNest` app target):

```yaml
  CopyNestUIXCTests:
    type: bundle.ui-testing
    platform: macOS
    sources:
      - path: Tests/CopyNestUIXCTests
    dependencies:
      - target: CopyNest
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: ai.copynest.CopyNestUIXCTests
        TEST_TARGET_NAME: CopyNest
        SWIFT_VERSION: "6.0"
```

Then add the test target to the scheme's `test` action:

```yaml
schemes:
  CopyNest:
    build:
      targets:
        CopyNest: all
        CopyNestUIXCTests: [test]
    test:
      targets:
        - CopyNestUIXCTests
    run:
      config: Debug
    archive:
      config: Release
```

Note the directory is `Tests/CopyNestUIXCTests/` — distinct from the existing
SwiftPM `Tests/CopyNestUITests/` (view-model unit tests). Don't merge them;
SwiftPM must not try to compile XCUITest sources.

## 2. Make the SwiftUI views reachable: accessibility identifiers

XCUITest finds elements by accessibility identifier. Without them you're
matching on fragile localized labels. Add stable ids in the views:

```swift
HistoryRow(item: item)
    .accessibilityIdentifier("history.row.\(item.id)")

SearchField(text: $query)
    .accessibilityIdentifier("history.search")
```

Treat the identifier as API the test depends on; don't rename it casually.

## 3. Write the test

```swift
// (GPL header)
import XCTest

final class HistoryPanelUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testSearchFiltersRows() {
        let app = XCUIApplication()
        app.launchArguments += ["-uiTesting", "1"]   // see launch-argument note below
        app.launch()

        let search = app.textFields["history.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.typeText("hello")
        // assert on rows...
    }
}
```

**Launch argument for a hermetic UI test:** a clipboard manager must not run UI
tests against the user's real history or capture the real pasteboard. Gate the
app on a launch argument (e.g. `-uiTesting 1`) so it boots with an in-memory
store and pasteboard polling disabled. Wire this in the app entry point.

**Menu-bar caveat again:** if the test needs to *open* the panel and the app is
a pure `LSUIElement` menu-bar agent with no dock/window on launch, XCUITest may
have nothing to attach to. Either expose a test-only window under the launch
argument, or drive the status item from the `copynest-ui-automation` skill.

## 4. Run it

```bash
make project
xcodebuild -project CopyNest.xcodeproj -scheme CopyNest \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO test
```

UI tests need Accessibility permission for the test runner. CI must run on a
real (or properly provisioned) macOS host, not a headless one.

After this works, update `CLAUDE.md` §7 and the `Makefile` (a `make uitest`
target) so the command is documented for the next session.
