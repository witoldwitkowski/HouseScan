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

# --- Sweet Home 3D validation -------------------------------------------------
# Needs `brew install openjdk`. The jar is downloaded once and kept out of git.

JAVA    := $(shell brew --prefix openjdk 2>/dev/null)/bin/java
JAVAC   := $(shell brew --prefix openjdk 2>/dev/null)/bin/javac
SH3DJAR := tools/SweetHome3D.jar
SH3DURL := https://downloads.sourceforge.net/project/sweethome3d/SweetHome3D/SweetHome3D-7.5/SweetHome3D-7.5.jar
# Sweet Home 3D reaches into a macOS-only package that newer JDKs no longer export.
JAVAFLAGS := --add-exports java.desktop/com.apple.eio=ALL-UNNAMED -Djava.awt.headless=true

$(SH3DJAR):
	@mkdir -p tools
	@echo "downloading Sweet Home 3D..."
	@curl -sL --max-time 300 -o $@ $(SH3DURL)

tools/sh3d-classes/Validate.class: Tools/sh3d-validate/Validate.java $(SH3DJAR)
	@mkdir -p tools/sh3d-classes
	$(JAVAC) -cp $(SH3DJAR) -d tools/sh3d-classes $<

.PHONY: validate-sh3d
validate-sh3d: samples tools/sh3d-classes/Validate.class
	$(JAVA) $(JAVAFLAGS) -cp "$(SH3DJAR):tools/sh3d-classes" \
		Validate samples/house.sh3d samples/house.sh3d.expectations

.PHONY: check
check: test validate-sh3d
	@echo "all checks passed"

# --- Device install -----------------------------------------------------------
#
# Xcode's Run button hides the reason an install failed. These print it.
#
# A phone on a newer iOS than the active Xcode cannot be installed to, so these
# targets name the Xcode to use rather than inheriting whatever xcode-select
# points at. That keeps other projects on the default toolchain. Override it on
# the command line if you move Xcode: make device XCODE=/Applications/Xcode.app

XCODE ?= /Applications/Xcode-27.3.app
DEVELOPER_DIR := $(XCODE)/Contents/Developer
export DEVELOPER_DIR

.PHONY: team device-check device

## make team TEAM=XXXXXXXXXX  — set your Apple Developer team, kept out of git.
team:
	@test -n "$(TEAM)" || { echo "usage: make team TEAM=XXXXXXXXXX"; exit 1; }
	@mkdir -p Config
	@printf '// Your Apple Developer team. Git-ignored: an account identifier, not code.\nDEVELOPMENT_TEAM = %s\n' "$(TEAM)" > Config/Local.xcconfig
	@echo "set DEVELOPMENT_TEAM=$(TEAM) in Config/Local.xcconfig"

## Why won't it install? Checks the things Xcode stays quiet about.
device-check:
	@echo "== Xcode (DEVELOPER_DIR=$(DEVELOPER_DIR)) =="; xcodebuild -version | head -1
	@echo "== developer disk image shipped with it =="; \
	  /usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' \
	    /Library/Developer/DeveloperDiskImages/iOS_DDI/version.plist 2>/dev/null \
	    || echo "none found"
	@echo "== devices =="; xcrun devicectl list devices 2>/dev/null | grep physical || true
	@echo
	@echo "If a device's iOS is NEWER than the disk image build above, Xcode cannot"
	@echo "install to it: the build will succeed and nothing will reach the phone."
	@echo "Install the Xcode that matches that iOS. Also check the phone has"
	@echo "Settings > Privacy & Security > Developer Mode turned on."

## make device DEVICE=<udid>  — build and install, printing the real error if it fails.
device:
	@test -n "$(DEVICE)" || { echo "usage: make device DEVICE=<udid>   (see: make device-check)"; exit 1; }
	xcodebuild -project HouseScan.xcodeproj -scheme HouseScan \
	  -destination "id=$(DEVICE)" -configuration Debug \
	  -derivedDataPath .build/dd-device build
	xcrun devicectl device install app --device "$(DEVICE)" \
	  .build/dd-device/Build/Products/Debug-iphoneos/HouseScan.app
