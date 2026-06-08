#!/usr/bin/env bash
# Regenerate CopyNest.xcodeproj from project.yml using XcodeGen.
# The .xcodeproj is a generated artifact (gitignored); project.yml is the source of truth.
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen not found. Install it with: brew install xcodegen" >&2
  exit 1
fi

xcodegen generate
echo "Generated CopyNest.xcodeproj — open it with: open CopyNest.xcodeproj"
