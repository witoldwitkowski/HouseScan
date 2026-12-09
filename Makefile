# HouseScan — build and test
#
# The pure logic lives in the HouseScanCore Swift package and is tested on the Mac,
# so the whole non-device test suite runs in seconds without a simulator.
# The iOS app target is built with xcodebuild against the generated Xcode project.

SHELL := /bin/bash
PROJECT := HouseScan.xcodeproj
SCHEME := HouseScan
SIM := platform=iOS Simulator,name=HouseScan-Test-iPhone

.PHONY: all core test test-core project app app-device samples clean quiet-check

all: test samples

## Build and test the pure-logic core on the Mac (fast path).
core:
	@swift build 2>&1 | grep -E "error:|warning:" || true
	@swift build >/dev/null 2>&1 && echo "core: build OK" || (swift build 2>&1 | grep -E "error:" | head -40; exit 1)

test-core:
	@set -o pipefail; swift test 2>&1 | grep -vE "^\s*$$" | tail -40

test: test-core

## Regenerate the Xcode project from project.yml.
project:
	@xcodegen generate --quiet && echo "project: generated $(PROJECT)"

## Build the iOS app for the simulator.
app: project
	@set -o pipefail; xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-destination 'generic/platform=iOS Simulator' -configuration Debug \
		build 2>&1 | grep -E "error:|warning:|BUILD" | head -40

## Build the iOS app for a physical device (automatic signing).
app-device: project
	@set -o pipefail; xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-destination 'generic/platform=iOS' -configuration Debug \
		-allowProvisioningUpdates build 2>&1 | grep -E "error:|BUILD" | head -40

## Generate every sample export from the synthetic test house into samples/.
samples:
	@swift run -c release housescan-samples samples

clean:
	@rm -rf .build build $(PROJECT)
