.PHONY: project open build test run xcbuild clean

# Generate CopyNest.xcodeproj from project.yml (requires: brew install xcodegen).
project:
	./scripts/generate-project.sh

# Generate the project and open it in Xcode.
open: project
	open CopyNest.xcodeproj

# Build the SwiftPM libraries (CopyNestCore, CopyNestUI) + executable.
build:
	swift build

# Run the unit/integration test suite.
test:
	swift test

# Quick unbundled smoke run via SwiftPM. No Info.plist/entitlements/LSUIElement,
# so it won't run as a sandboxed menu-bar agent — use `make xcbuild` or Xcode for
# the real app. Fine for a fast compile-and-launch check.
run:
	swift run CopyNestApp

# Compile-check the signed .app target through the generated Xcode project, with
# code signing disabled so no Developer Team is required (see DEVELOPMENT_TEAM in
# project.yml). Verifies project.yml builds; does not produce a distributable app.
xcbuild: project
	xcodebuild -project CopyNest.xcodeproj -scheme CopyNest \
		-configuration Debug CODE_SIGNING_ALLOWED=NO build

clean:
	rm -rf CopyNest.xcodeproj .build
